-- ============================================================
-- PROJECT MANAGER: unit of measure on Equipment expense lines (Finance tab)
-- Filled from the inventory item when one is picked, typed by hand otherwise.
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================
alter table public.project_site_expenses add column if not exists uom text not null default '';
