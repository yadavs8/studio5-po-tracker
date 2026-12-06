-- ============================================================================
-- Studio5 migration 019 — the doc generator's "Site file": work orders and payments from there.
-- Decision: .rea/decisions/0013-doc-generator-site-file.md
--
-- WHY  The owner works from the doc generator (it makes the PIs and tax invoices). The client's work
--      order and every payment received still had to be entered here, in a second app. The doc
--      generator now shows one site's whole file (PI → work order → invoices → payments) and can
--      record the work order and the payments itself; this app keeps the accounts.
--
-- WHAT  Two functions for the doc generator's server, callable ONLY with the service-role key
--       (never by signed-in users or the public key — RLS and every policy are unchanged):
--   1. docgen_record_work_order(jsonb)  the client's work order = a purchase_order (status active), its
--      file filed as a 'po' document under the site, and the site's open PIs it answers linked to it
--      (proforma_invoice.po_id, only where it is still empty). A second work order with the same number
--      on the same site is refused. The PO total must be > 0 (existing check).
--   2. docgen_record_payment(jsonb)     a payment received, with its optional advice file, saved by THIS
--      app's own record_payment() — the same all-or-nothing payment + invoice matching the Payments page
--      uses, so the five-tier rules (PROJECT_RULES.md) are applied in one place.
--   Both refuse a site that does not exist and give plain messages.
--
-- HOW TO RUN  Paste into the SQL editor of studio5-portal and run once. Safe to run again.
--             Run after migration_018.
-- ROLLBACK  drop function public.docgen_record_work_order(jsonb), public.docgen_record_payment(jsonb);
--           (records already made stay; they are ordinary work orders / payments)
-- ============================================================================
begin;

create or replace function public.docgen_record_work_order(p jsonb)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_site   uuid := nullif(p->>'site_id', '')::uuid;
  v_number text := nullif(trim(p->>'po_number'), '');
  v_date   date := nullif(p->>'po_date', '')::date;
  v_total  numeric := nullif(p->>'total_value_with_gst', '')::numeric;
  v_doc    uuid;
  v_po     uuid;
begin
  if v_site is null or not exists (select 1 from site where site_id = v_site) then
    raise exception 'That site is not in the PO tracker.' using errcode = 'P0002';
  end if;
  if v_number is null then raise exception 'Enter the work order number.' using errcode = '22023'; end if;
  if v_date is null then raise exception 'Enter the work order date.' using errcode = '22023'; end if;
  if v_total is null or v_total <= 0 then raise exception 'Enter the work order value (with GST).' using errcode = '22023'; end if;
  if exists (select 1 from purchase_order where site_id = v_site and lower(po_number) = lower(v_number)) then
    raise exception 'Work order % is already recorded for this site.', v_number using errcode = '23505';
  end if;

  if nullif(p->>'file_url', '') is not null then
    insert into document (file_url, file_name, document_type, site_id, doc_number, doc_date, notes)
    values (p->>'file_url', nullif(p->>'file_name', ''), 'po', v_site, v_number, v_date, 'Uploaded from the doc generator')
    returning document_id into v_doc;
  end if;

  insert into purchase_order (site_id, po_number, po_date, scope_description, taxable_value, gst_amount,
                              total_value_with_gst, document_id, status)
  values (v_site, v_number, v_date, nullif(trim(p->>'scope_description'), ''),
          nullif(p->>'taxable_value', '')::numeric, nullif(p->>'gst_amount', '')::numeric,
          v_total, v_doc, 'active')
  returning po_id into v_po;

  if v_doc is not null then
    update document set po_id = v_po, linked_type = 'purchase_order', linked_id = v_po where document_id = v_doc;
  end if;

  -- The PIs this work order answers (PI first, then the client's work order): link those still unlinked.
  update proforma_invoice set po_id = v_po
  where site_id = v_site and po_id is null
    and pi_id in (select (x #>> '{}')::uuid from jsonb_array_elements(coalesce(p->'pi_ids', '[]'::jsonb)) x);

  return v_po;
end $$;

create or replace function public.docgen_record_payment(p jsonb)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_site uuid := nullif(p->>'site_id', '')::uuid;
  v_date date := nullif(p->>'payment_date', '')::date;
  v_amt  numeric := nullif(p->>'amount', '')::numeric;
  v_doc  uuid;
begin
  if v_site is null or not exists (select 1 from site where site_id = v_site) then
    raise exception 'That site is not in the PO tracker.' using errcode = 'P0002';
  end if;
  if v_date is null then raise exception 'Enter the payment date.' using errcode = '22023'; end if;
  if v_amt is null or v_amt <= 0 then raise exception 'Enter the amount received.' using errcode = '22023'; end if;

  if nullif(p->>'file_url', '') is not null then
    insert into document (file_url, file_name, document_type, site_id, doc_date, notes)
    values (p->>'file_url', nullif(p->>'file_name', ''), 'payment_advice', v_site, v_date, 'Uploaded from the doc generator')
    returning document_id into v_doc;
  end if;

  return public.record_payment(
    v_site, nullif(p->>'po_id', '')::uuid, v_date, v_amt,
    coalesce(nullif(p->>'payment_type', ''), 'invoice_settlement')::payment_type,
    coalesce(nullif(p->>'payment_mode', ''), 'bank_transfer')::payment_mode,
    p->>'reference', p->>'remarks', v_doc,
    coalesce(p->'allocations', '[]'::jsonb));
end $$;

revoke execute on function public.docgen_record_work_order(jsonb) from public, anon, authenticated;
revoke execute on function public.docgen_record_payment(jsonb)    from public, anon, authenticated;
grant  execute on function public.docgen_record_work_order(jsonb) to service_role;
grant  execute on function public.docgen_record_payment(jsonb)    to service_role;

commit;
