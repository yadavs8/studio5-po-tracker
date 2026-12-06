# 0013 — The doc generator is the front door; this app keeps the accounts

Status: accepted (2026-12-06). Owner chose option A: "one front door, two engines". Builds on 0011.

The owner works from the doc generator (it makes the PIs and tax invoices). Their flow: PI → the client's work order →
work → tax invoice → payments. Instead of merging the apps (rebuilding allocations, TDS / GST-TDS, retention, the money
views and the Tally sync elsewhere), the doc generator gets a **Site file** screen: one site's PI → work order → invoices →
payments with every file, read from this database's own money views, and two writes:

- **Work order** = a `purchase_order` (status active) with its file filed as a `po` document, and the site's open PIs it
  answers linked (`proforma_invoice.po_id`, only where empty). Same number twice on a site is refused.
- **Payment received** goes through this app's own `record_payment()` (all-or-nothing payment + invoice matching), so the
  five-tier rules stay in one place.

Both are `docgen_record_work_order(jsonb)` / `docgen_record_payment(jsonb)` (migration_019): SECURITY DEFINER, service-role
key only, like 0011's functions. RLS and every policy are unchanged; this app's own screens keep working as before.
