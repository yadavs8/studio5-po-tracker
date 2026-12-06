-- migration_019: the doc generator records work orders and payments. Decision 0013.
-- Site Pune = 51111111-…-0001 (seed_test.sql); INV-1 (₹1,18,000, issued) is on Pune.

-- 1. Signed-in users (even staff) and the public key cannot call the functions.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000a1","role":"authenticated"}', true);
set local role authenticated;
do $$ begin
  begin
    perform public.docgen_record_work_order('{}'::jsonb);
    assert false, 'staff must not be able to call docgen_record_work_order';
  exception when insufficient_privilege then null; end;
  begin
    perform public.docgen_record_payment('{}'::jsonb);
    assert false, 'staff must not be able to call docgen_record_payment';
  exception when insufficient_privilege then null; end;
end $$;
reset role;
set local role anon;
do $$ begin
  begin
    perform public.docgen_record_payment('{}'::jsonb);
    assert false, 'anon must not be able to call docgen_record_payment';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

-- 2. The doc generator's server (service role).
set local role service_role;
do $$
declare v_pi uuid; v_po uuid; v_pay uuid; v_doc uuid; rec record; bal_before numeric; bal_after numeric;
begin
  -- an open PI on Pune with no work order yet (PI first, then the client's work order)
  insert into proforma_invoice (site_id, pi_number, pi_date, amount, status)
  values ('51111111-0000-0000-0000-000000000001', 'PI-WO-1', '2026-11-01', 59000, 'sent') returning pi_id into v_pi;

  v_po := public.docgen_record_work_order(jsonb_build_object(
    'site_id', '51111111-0000-0000-0000-000000000001', 'po_number', 'WO-77', 'po_date', '2026-11-05',
    'total_value_with_gst', 59000, 'taxable_value', 50000, 'gst_amount', 9000, 'scope_description', 'Lobby ceiling',
    'file_url', 'po/abc_WO-77.pdf', 'file_name', 'WO-77.pdf', 'pi_ids', jsonb_build_array(v_pi)));
  select * into rec from purchase_order where po_id = v_po;
  assert rec.status = 'active' and rec.total_value_with_gst = 59000 and rec.po_number = 'WO-77', 'work order saved';
  assert rec.document_id is not null, 'file filed';
  select * into rec from document where document_id = rec.document_id;
  assert rec.document_type = 'po' and rec.site_id = '51111111-0000-0000-0000-000000000001' and rec.po_id = v_po, 'document filed under the site and the work order';
  assert (select po_id from proforma_invoice where pi_id = v_pi) = v_po, 'the PI is linked to its work order';

  -- same number on the same site: refused
  begin
    perform public.docgen_record_work_order(jsonb_build_object('site_id', '51111111-0000-0000-0000-000000000001',
      'po_number', 'wo-77', 'po_date', '2026-11-06', 'total_value_with_gst', 1000));
    assert false, 'a duplicate work order number must be refused';
  exception when unique_violation then null; end;
  -- bad input: plain refusals
  begin
    perform public.docgen_record_work_order(jsonb_build_object('site_id', '51111111-0000-0000-0000-000000000001', 'po_number', 'WO-78', 'po_date', '2026-11-06', 'total_value_with_gst', 0));
    assert false, 'a zero work order value must be refused';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.docgen_record_work_order(jsonb_build_object('site_id', '00000000-0000-0000-0000-000000000099', 'po_number', 'WO-79', 'po_date', '2026-11-06', 'total_value_with_gst', 10));
    assert false, 'an unknown site must be refused';
  exception when no_data_found then null; end;

  -- a payment matched to INV-1, with its advice file: saved through record_payment, balance drops
  select remaining_balance into bal_before from v_invoice_settlement where invoice_id = '11111111-0000-0000-0000-0000000000a1';
  v_pay := public.docgen_record_payment(jsonb_build_object(
    'site_id', '51111111-0000-0000-0000-000000000001', 'payment_date', '2026-11-20', 'amount', 10000,
    'reference', 'UTR-DG-1', 'file_url', 'payment_advice/x.pdf', 'file_name', 'x.pdf',
    'allocations', jsonb_build_array(jsonb_build_object('invoice_id', '11111111-0000-0000-0000-0000000000a1', 'amount', 10000))));
  select * into rec from payment where payment_id = v_pay;
  assert rec.amount_received = 10000 and rec.payment_mode = 'bank_transfer' and rec.payment_type = 'invoice_settlement' and rec.utr_or_reference = 'UTR-DG-1', 'payment saved with the defaults';
  assert (select document_type from document where document_id = rec.document_id) = 'payment_advice', 'advice filed';
  select remaining_balance into bal_after from v_invoice_settlement where invoice_id = '11111111-0000-0000-0000-0000000000a1';
  assert bal_after = bal_before - 10000, 'the invoice balance drops by the matched amount';

  -- matching more than an invoice exists for is refused by the tracker's own rules (all or nothing)
  begin
    perform public.docgen_record_payment(jsonb_build_object('site_id', '51111111-0000-0000-0000-000000000001', 'payment_date', '2026-11-21', 'amount', 5,
      'allocations', jsonb_build_array(jsonb_build_object('invoice_id', '11111111-0000-0000-0000-0000000000a1', 'amount', 0))));
    assert false, 'a zero match must be refused';
  exception when raise_exception then null; end;
  assert not exists (select 1 from payment where payment_date = '2026-11-21'), 'nothing saved when the call fails';
  -- no amount: refused
  begin
    perform public.docgen_record_payment(jsonb_build_object('site_id', '51111111-0000-0000-0000-000000000001', 'payment_date', '2026-11-21', 'amount', 0));
    assert false, 'a zero payment must be refused';
  exception when invalid_parameter_value then null; end;
end $$;
reset role;
