-- ============================================================
-- INVOICE GENERATOR: special discount (₦) taken off the total cost.
-- total_amt keeps storing the total amount payable (after the discount).
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================
alter table public.invoices add column if not exists discount numeric not null default 0;
