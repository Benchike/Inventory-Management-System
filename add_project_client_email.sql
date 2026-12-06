-- ============================================================
-- PROJECT MANAGER: client email on each project (Overview tab)
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================
alter table public.project_sites add column if not exists client_email text not null default '';
