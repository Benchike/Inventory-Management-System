-- ============================================================
-- INVOICE GENERATOR: extra sets of solar panels / inverters / batteries on one invoice
-- (for systems that mix capacities). Stored as a list:
--   [{"kind":"panel|inverter|battery","name":"...","cap":450,"qty":4,"price":120000,"warr":"10"}, ...]
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================
alter table public.invoices add column if not exists extra_equip jsonb not null default '[]'::jsonb;
