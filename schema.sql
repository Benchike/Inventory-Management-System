-- ============================================================
-- Kiru Energy — Platform Schema
-- Two independent inventory systems:
--   "company"  →  items / documents / counters
--   "lif"      →  lif_items / lif_documents / lif_counters
--
-- Run once (or re-run) in Supabase → SQL Editor → New query.
-- All statements use IF NOT EXISTS / OR REPLACE so they are safe to re-run.
-- ============================================================

-- ============================================================
-- RESTRICTED ACCESS — only these people can read or change the lif_* tables,
-- the All On grant invoices and the sales targets.
-- Keep this list in step with lif-access.js.
-- ============================================================
create or replace function public.is_lif_member()
returns boolean language sql stable as $$
  select lower(coalesce(auth.jwt() ->> 'email', '')) in (
    'benokpala@ourkiru.com',
    'cole@ourkiru.com'
  );
$$;

-- ============================================================
-- COMPANY INVENTORY
-- ============================================================

create table if not exists public.items (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  sku         text default '',
  category    text default '',
  unit        text default 'Unit',
  qty         numeric default 0,
  cost        numeric default 0,
  reorder     numeric default 0,
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);

create table if not exists public.documents (
  id             uuid primary key default gen_random_uuid(),
  kind           text not null check (kind in ('po','mro')),
  no             text not null,
  doc_date       date not null default current_date,
  status         text not null default 'draft',
  supplier       text default '',
  requested_by   text default '',
  project        text default '',
  note           text default '',
  lines          jsonb not null default '[]'::jsonb,
  prepared_by    text default '',
  approved_by    text default '',
  approver_title text default '',
  signature      text default '',
  applied_date   date,
  payment_receipt text default '',
  purpose        text default '',
  created_by     text default '',
  created_at     timestamptz default now()
);

-- Safe column additions for existing deployments
alter table public.documents add column if not exists payment_receipt text default '';
alter table public.documents add column if not exists purpose text default '';
alter table public.documents add column if not exists logistics jsonb not null default '[]'::jsonb;

create table if not exists public.counters (
  kind  text primary key,
  value integer not null default 0
);
insert into public.counters (kind, value) values ('po',0), ('mro',0)
  on conflict (kind) do nothing;

create index if not exists documents_kind_idx on public.documents (kind, created_at desc);

create table if not exists public.bos_packages (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  description text default '',
  components  jsonb not null default '[]'::jsonb,
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);

alter table public.bos_packages enable row level security;
drop policy if exists bos_packages_rw on public.bos_packages;
create policy bos_packages_rw on public.bos_packages for all to authenticated using (true) with check (true);

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'bos_packages'
  ) then
    alter publication supabase_realtime add table public.bos_packages;
  end if;
end $$;

-- ============================================================
-- COMPANY INVOICING
-- ============================================================

create table if not exists public.invoices (
  id            uuid primary key default gen_random_uuid(),
  inv_no        text not null unique,
  inv_date      date not null default current_date,
  due_date      date,
  client_name   text default '',
  client_addr   text default '',
  panel_name    text default '',
  panel_cap     numeric default 0,
  panel_qty     numeric default 0,
  panel_price   numeric default 0,
  inv_name      text default '',
  inv_cap       numeric default 0,
  inv_qty       numeric default 0,
  inv_price     numeric default 0,
  batt_name     text default '',
  batt_cap      numeric default 0,
  batt_qty      numeric default 0,
  batt_price    numeric default 0,
  add_items     jsonb not null default '[]'::jsonb,
  total_amt     numeric not null default 0,
  bank_name       text default 'Wema Bank',
  account_name    text default 'Kiru Energy Ltd',
  account_number  text default '127429081',
  sign_name       text default 'Benedict Okpala',
  sign_title      text default 'CEO',
  signature       text default '',
  status        text not null default 'draft' check (status in ('draft','issued')),
  issued_at     timestamptz,
  created_by    text default '',
  created_at    timestamptz default now(),
  updated_at    timestamptz default now()
);

-- Safe column additions for existing deployments
alter table public.invoices add column if not exists bank_name      text default 'Wema Bank';
alter table public.invoices add column if not exists account_name   text default 'Kiru Energy Ltd';
alter table public.invoices add column if not exists account_number text default '127429081';
alter table public.invoices add column if not exists sign_name      text default 'Benedict Okpala';
alter table public.invoices add column if not exists sign_title     text default 'CEO';
alter table public.invoices add column if not exists signature      text default '';
alter table public.invoices add column if not exists panel_price    numeric default 0;
alter table public.invoices add column if not exists inv_price      numeric default 0;
alter table public.invoices add column if not exists batt_price     numeric default 0;
alter table public.invoices add column if not exists panel_name     text default '';
alter table public.invoices add column if not exists inv_name       text default '';
alter table public.invoices add column if not exists batt_name      text default '';
alter table public.invoices add column if not exists template text default 'standard';
alter table public.invoices add column if not exists audit jsonb not null default '[]'::jsonb;
alter table public.invoices add column if not exists diagram text default '';
alter table public.invoices add column if not exists terms text default '';

create index if not exists invoices_status_idx on public.invoices (status, created_at desc);

create table if not exists public.invoice_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_invoice_no()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.invoice_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.invoice_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'KIRU-INV-' || dkey || '-' || lpad(v::text, 4, '0');
end $$;

alter table public.invoices          enable row level security;
alter table public.invoice_counters  enable row level security;
drop policy if exists invoices_rw         on public.invoices;
drop policy if exists invoice_counters_r  on public.invoice_counters;
create policy invoices_rw         on public.invoices          for all    to authenticated using (true) with check (true);
create policy invoice_counters_r  on public.invoice_counters  for select to authenticated using (true);

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'invoices'
  ) then
    alter publication supabase_realtime add table public.invoices;
  end if;
end $$;

-- ============================================================
-- COMPANY RECEIPT GENERATOR
-- ============================================================

create table if not exists public.receipts (
  id              uuid primary key default gen_random_uuid(),
  rc_no           text not null unique,
  rc_date         date not null default current_date,
  client_name     text default '',
  client_addr     text default '',
  items           jsonb not null default '[]'::jsonb,
  total_amt       numeric not null default 0,
  pay_method      text default 'Bank Transfer',
  pay_ref         text default '',
  amount_paid     numeric not null default 0,
  bank_name       text default 'Wema Bank',
  account_name    text default 'Kiru Energy Ltd',
  account_number  text default '127429081',
  sign_name       text default 'Benedict Okpala',
  sign_title      text default 'Director',
  signature       text default '',
  created_by      text default '',
  created_at      timestamptz default now(),
  updated_at      timestamptz default now()
);

alter table public.receipts add column if not exists sign_name  text default 'Benedict Okpala';
alter table public.receipts add column if not exists sign_title text default 'Director';
alter table public.receipts add column if not exists signature  text default '';

-- Part payment / payment plan agreement
alter table public.receipts add column if not exists receipt_type text not null default 'full';
do $$
begin
  if not exists (
    select 1 from pg_constraint where conrelid = 'public.receipts'::regclass and conname = 'receipts_type_check'
  ) then
    alter table public.receipts add constraint receipts_type_check check (receipt_type in ('full','part'));
  end if;
end $$;
alter table public.receipts add column if not exists balance_due_date    date;
alter table public.receipts add column if not exists balance_due_date_to date;
alter table public.receipts add column if not exists payment_terms       text default '';

-- Editable Terms & Conditions (NULL = default terms, '' = hidden)
alter table public.receipts add column if not exists terms_conditions text;

create index if not exists receipts_created_idx on public.receipts (created_at desc);

create table if not exists public.receipt_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_receipt_no()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.receipt_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.receipt_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'KIRU-RCT-' || dkey || '-' || lpad(v::text, 4, '0');
end $$;

alter table public.receipts          enable row level security;
alter table public.receipt_counters  enable row level security;
drop policy if exists receipts_rw          on public.receipts;
drop policy if exists receipt_counters_r   on public.receipt_counters;
create policy receipts_rw          on public.receipts          for all    to authenticated using (true) with check (true);
create policy receipt_counters_r   on public.receipt_counters  for select to authenticated using (true);

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'receipts'
  ) then
    alter publication supabase_realtime add table public.receipts;
  end if;
end $$;

-- ============================================================
-- SITE ASSESSMENT MANAGER
-- ============================================================

create table if not exists public.site_assessments (
  id                uuid primary key default gen_random_uuid(),
  ref_no            text not null unique,
  assess_date       date not null default current_date,
  assessor          text default '',
  cust_name         text default '',
  cust_phone        text default '',
  cust_email        text default '',
  cust_addr         text default '',
  purpose           text default 'Home Use',
  supply_interval   text default '',
  building          text default 'Bungalow',
  floor             text default 'Ground Floor',
  apartment         text default 'Self contain',
  grid_band         text default '',
  grid_config       text default 'Single-phase',
  grid_hours        numeric default 0,
  periods           jsonb not null default '[]'::jsonb,
  offgrid           text default 'No',
  remote_mon        text default 'No',
  meter_type        text default 'Prepaid',
  grid_voltage      text default '',
  alt_type          text default 'None',
  alt_cap           text default '',
  loads             jsonb not null default '[]'::jsonb,
  photos            jsonb not null default '{}'::jsonb,
  notes             text default '',
  daily_kwh         numeric not null default 0,
  created_by        text default '',
  created_at        timestamptz default now(),
  updated_at        timestamptz default now()
);

create index if not exists site_assessments_created_idx on public.site_assessments (created_at desc);

create table if not exists public.site_assessment_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_site_assessment_ref()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.site_assessment_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.site_assessment_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'KIRU-SA-' || dkey || '-' || lpad(v::text, 3, '0');
end $$;

alter table public.site_assessments          enable row level security;
alter table public.site_assessment_counters  enable row level security;
drop policy if exists site_assessments_rw          on public.site_assessments;
drop policy if exists site_assessment_counters_r   on public.site_assessment_counters;
create policy site_assessments_rw          on public.site_assessments          for all    to authenticated using (true) with check (true);
create policy site_assessment_counters_r   on public.site_assessment_counters  for select to authenticated using (true);

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'site_assessments'
  ) then
    alter publication supabase_realtime add table public.site_assessments;
  end if;
end $$;

-- ============================================================
-- COMPANY TASK TRACKER
-- ============================================================

create table if not exists public.tasks (
  id            uuid primary key default gen_random_uuid(),
  title         text not null,
  description   text default '',
  assignee      text default '',
  due_date      date,
  priority      text not null default 'Medium' check (priority in ('Low','Medium','High','Urgent')),
  status        text not null default 'To Do' check (status in ('To Do','In Progress','Done')),
  sort_order    integer not null default 0,
  created_by    text default '',
  created_at    timestamptz default now(),
  updated_at    timestamptz default now(),
  completed_at  timestamptz
);

create index if not exists tasks_status_idx on public.tasks (status, sort_order);

alter table public.tasks enable row level security;
drop policy if exists tasks_rw on public.tasks;
create policy tasks_rw on public.tasks for all to authenticated using (true) with check (true);

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'tasks'
  ) then
    alter publication supabase_realtime add table public.tasks;
  end if;
end $$;

-- ============================================================
-- COMPANY PPE REGISTER (property, plant & equipment acquired)
-- ============================================================

create table if not exists public.ppe_assets (
  id                uuid primary key default gen_random_uuid(),
  tag               text not null default '',
  name              text not null default '',
  category          text not null default 'IT Equipment',
  serial_no         text default '',
  date_acquired     date,
  cost              numeric not null default 0,
  supplier          text default '',
  location          text default '',
  custodian         text default '',
  status            text not null default 'In Use' check (status in ('In Use','In Storage','Under Maintenance','Disposed')),
  useful_life_years numeric default 0,
  disposed_date     date,
  disposed_value    numeric,
  notes             text default '',
  photo             text default '',
  created_by        text default '',
  created_at        timestamptz default now(),
  updated_at        timestamptz default now()
);

create index if not exists ppe_assets_status_idx on public.ppe_assets (status, created_at desc);

create table if not exists public.ppe_counters (
  counter_key text primary key,
  value       integer not null default 0
);

create or replace function public.next_ppe_tag()
returns text language plpgsql security definer as $$
declare v integer;
begin
  update public.ppe_counters set value = value + 1 where counter_key = 'global' returning value into v;
  if v is null then
    insert into public.ppe_counters(counter_key, value) values ('global', 1) returning value into v;
  end if;
  return 'KIRU-PPE-' || lpad(v::text, 4, '0');
end $$;

alter table public.ppe_assets    enable row level security;
alter table public.ppe_counters  enable row level security;
drop policy if exists ppe_assets_rw   on public.ppe_assets;
drop policy if exists ppe_counters_r  on public.ppe_counters;
create policy ppe_assets_rw   on public.ppe_assets    for all    to authenticated using (true) with check (true);
create policy ppe_counters_r  on public.ppe_counters  for select to authenticated using (true);

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'ppe_assets'
  ) then
    alter publication supabase_realtime add table public.ppe_assets;
  end if;
end $$;

-- ============================================================
-- LIF INVENTORY
-- ============================================================

create table if not exists public.lif_items (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  sku         text default '',
  category    text default '',
  unit        text default 'Unit',
  qty         numeric default 0,
  cost        numeric default 0,
  reorder     numeric default 0,
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);

create table if not exists public.lif_documents (
  id             uuid primary key default gen_random_uuid(),
  kind           text not null check (kind in ('po','mro')),
  no             text not null,
  doc_date       date not null default current_date,
  status         text not null default 'draft',
  supplier       text default '',
  requested_by   text default '',
  project        text default '',
  note           text default '',
  lines          jsonb not null default '[]'::jsonb,
  prepared_by    text default '',
  approved_by    text default '',
  approver_title text default '',
  signature      text default '',
  applied_date   date,
  payment_receipt text default '',
  purpose        text default '',
  created_by     text default '',
  created_at     timestamptz default now()
);
alter table public.lif_documents add column if not exists logistics jsonb not null default '[]'::jsonb;

create table if not exists public.lif_counters (
  kind  text primary key,
  value integer not null default 0
);
insert into public.lif_counters (kind, value) values ('po',0), ('mro',0)
  on conflict (kind) do nothing;

create index if not exists lif_documents_kind_idx on public.lif_documents (kind, created_at desc);

create table if not exists public.lif_bos_packages (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  description text default '',
  components  jsonb not null default '[]'::jsonb,
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);

alter table public.lif_bos_packages enable row level security;
drop policy if exists lif_bos_packages_rw on public.lif_bos_packages;
create policy lif_bos_packages_rw on public.lif_bos_packages for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_bos_packages'
  ) then
    alter publication supabase_realtime add table public.lif_bos_packages;
  end if;
end $$;

-- ============================================================
-- LIF DEPLOYMENT COSTS (Phase 1 capital cost register)
-- ============================================================

create table if not exists public.lif_deployment_costs (
  id          uuid primary key default gen_random_uuid(),
  ref         text not null default '',
  customer    text not null default '',
  location    text default '',
  site_date   date,
  evidence_link  text default '',
  evidence_links jsonb not null default '[]'::jsonb,
  media_links    jsonb not null default '[]'::jsonb,
  cls         text not null default 'SGS' check (cls in ('SGS','GBS')),
  config      text not null default 'separate' check (config in ('separate','aio')),
  panels      jsonb not null default '{"q":0,"p":0,"cap":""}'::jsonb,
  inverter    jsonb not null default '{"q":0,"p":0,"cap":""}'::jsonb,
  battery     jsonb not null default '{"q":0,"p":0,"cap":""}'::jsonb,
  generator   jsonb not null default '{"q":0,"p":0,"cap":""}'::jsonb,
  bos         jsonb not null default '{"q":1,"p":0,"cap":""}'::jsonb,
  iot         jsonb not null default '{"q":1,"p":0,"cap":""}'::jsonb,
  period      text default '',
  sort_order  integer not null default 0,
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);

alter table public.lif_deployment_costs add column if not exists evidence_link text default '';
alter table public.lif_deployment_costs add column if not exists evidence_links jsonb not null default '[]'::jsonb;
alter table public.lif_deployment_costs add column if not exists media_links jsonb not null default '[]'::jsonb;

create index if not exists lif_deployment_costs_sort_idx on public.lif_deployment_costs (sort_order);

alter table public.lif_deployment_costs enable row level security;
drop policy if exists lif_deployment_costs_rw on public.lif_deployment_costs;
create policy lif_deployment_costs_rw on public.lif_deployment_costs for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_deployment_costs'
  ) then
    alter publication supabase_realtime add table public.lif_deployment_costs;
  end if;
end $$;

-- ============================================================
-- LIF PHASE 1 INSTALLATIONS (deployment / commissioning register)
-- ============================================================

create table if not exists public.lif_phase1_installations (
  id            uuid primary key default gen_random_uuid(),
  ref           text not null default '',
  business      text not null default '',
  gender        text not null default '',
  category      text not null default 'SME' check (category in ('Residential','SME')),
  cluster       text default '',
  cls           text not null default 'SGS' check (cls in ('SGS','GBS')),
  pv_qty        numeric not null default 0,
  pv_w          numeric not null default 0,
  inv_kw        numeric not null default 0,
  bat_kwh       numeric not null default 0,
  comm_date     date,
  status        text not null default 'Commissioned',
  beneficiaries numeric not null default 0,
  media_link    text default '',
  iot_link      text default '',
  checks        jsonb not null default '[true,true,true,true,true]'::jsonb,
  period        text default '',
  sort_order    integer not null default 0,
  created_at    timestamptz default now(),
  updated_at    timestamptz default now()
);

create index if not exists lif_phase1_installations_sort_idx on public.lif_phase1_installations (sort_order);

alter table public.lif_phase1_installations enable row level security;
drop policy if exists lif_phase1_installations_rw on public.lif_phase1_installations;
create policy lif_phase1_installations_rw on public.lif_phase1_installations for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_phase1_installations'
  ) then
    alter publication supabase_realtime add table public.lif_phase1_installations;
  end if;
end $$;

-- ============================================================
-- LIF REPORT META (letterhead / top-level fields for the Phase 1
-- Deployment Report and Deployment Cost Manager tools)
-- ============================================================

create table if not exists public.lif_report_meta (
  report_key  text primary key,
  data        jsonb not null default '{}'::jsonb,
  updated_at  timestamptz default now()
);

alter table public.lif_report_meta enable row level security;
drop policy if exists lif_report_meta_rw on public.lif_report_meta;
create policy lif_report_meta_rw on public.lif_report_meta for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_report_meta'
  ) then
    alter publication supabase_realtime add table public.lif_report_meta;
  end if;
end $$;

-- ============================================================
-- LIF TIME SHEET (work days logged per team member)
-- ============================================================

create table if not exists public.lif_timesheet_entries (
  id          uuid primary key default gen_random_uuid(),
  work_date   date not null default current_date,
  member_name text not null default '',
  role_title  text default '',
  department  text default '',
  day_rate    numeric not null default 0,
  days        numeric not null default 1,
  notes       text default '',
  created_by  text default '',
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);

alter table public.lif_timesheet_entries drop column if exists site;

create index if not exists lif_timesheet_entries_date_idx on public.lif_timesheet_entries (work_date desc);

alter table public.lif_timesheet_entries enable row level security;
drop policy if exists lif_timesheet_entries_rw on public.lif_timesheet_entries;
create policy lif_timesheet_entries_rw on public.lif_timesheet_entries for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_timesheet_entries'
  ) then
    alter publication supabase_realtime add table public.lif_timesheet_entries;
  end if;
end $$;

-- ============================================================
-- LIF EXPENSE TRACKER (project expenses incurred)
-- ============================================================

create table if not exists public.lif_expenses (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null default '',
  expense_date   date not null default current_date,
  category       text not null default 'Logistics / Site Expense' check (category in ('Operating / Digital Services','Installation / Site Labour','Logistics / Site Expense','Fixed Asset / Field Equipment','Fixed Asset / Communication','Bank / Operating Cost','Safety / Field Equipment','Vehicle / Operating Cost','Printing / Marketing','Travels and Transportation','Marketing and Campaign')),
  description    text not null default '',
  amount         numeric not null default 0,
  fx_rate        numeric not null default 0,
  site           text default '',
  vendor         text default '',
  payment_method text default '',
  receipt        text default '',
  purchase_docs  jsonb not null default '[]'::jsonb,
  notes          text default '',
  created_by     text default '',
  created_at     timestamptz default now(),
  updated_at     timestamptz default now()
);

alter table public.lif_expenses add column if not exists fx_rate numeric not null default 0;
alter table public.lif_expenses add column if not exists purchase_docs jsonb not null default '[]'::jsonb;
alter table public.lif_expenses alter column category set default 'Logistics / Site Expense';
do $$
declare r record;
begin
  for r in (select conname from pg_constraint where conrelid = 'public.lif_expenses'::regclass and contype = 'c')
  loop
    execute format('alter table public.lif_expenses drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.lif_expenses add constraint lif_expenses_category_check
  check (category in ('Operating / Digital Services','Installation / Site Labour','Logistics / Site Expense','Fixed Asset / Field Equipment','Fixed Asset / Communication','Bank / Operating Cost','Safety / Field Equipment','Vehicle / Operating Cost','Printing / Marketing','Travels and Transportation','Marketing and Campaign'));

create index if not exists lif_expenses_date_idx on public.lif_expenses (expense_date desc);

create table if not exists public.lif_expense_counters (
  counter_key text primary key,
  value       integer not null default 0
);

create or replace function public.next_expense_ref()
returns text language plpgsql security definer as $$
declare v integer;
begin
  update public.lif_expense_counters set value = value + 1 where counter_key = 'global' returning value into v;
  if v is null then
    insert into public.lif_expense_counters(counter_key, value) values ('global', 1) returning value into v;
  end if;
  return 'KIRU-EXP-' || lpad(v::text, 4, '0');
end $$;

alter table public.lif_expenses          enable row level security;
alter table public.lif_expense_counters  enable row level security;
drop policy if exists lif_expenses_rw         on public.lif_expenses;
drop policy if exists lif_expense_counters_r  on public.lif_expense_counters;
create policy lif_expenses_rw         on public.lif_expenses          for all    to authenticated using (public.is_lif_member()) with check (public.is_lif_member());
create policy lif_expense_counters_r  on public.lif_expense_counters  for select to authenticated using (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_expenses'
  ) then
    alter publication supabase_realtime add table public.lif_expenses;
  end if;
end $$;

-- ============================================================
-- FUNCTIONS — COMPANY
-- ============================================================

create or replace function public.next_doc_no(p_kind text)
returns text language plpgsql security definer as $$
declare v integer; prefix text;
begin
  update public.counters set value = value + 1 where kind = p_kind returning value into v;
  if v is null then
    insert into public.counters(kind, value) values (p_kind, 1) returning value into v;
  end if;
  prefix := case when p_kind = 'po' then 'PO' else 'MRO' end;
  return 'KIRU-' || prefix || '-' || to_char(now(),'YYYYMM') || '-' || lpad(v::text, 3, '0');
end $$;

create or replace function public.apply_document(p_id uuid)
returns void language plpgsql security definer as $$
declare d record; ln jsonb; pkg record; comp jsonb;
begin
  select * into d from public.documents where id = p_id for update;
  if d is null then raise exception 'Document not found'; end if;
  if d.status <> 'draft' then raise exception 'Document already applied'; end if;
  for ln in select * from jsonb_array_elements(d.lines) loop
    if (ln ? 'packageId') and (ln->>'packageId') is not null then
      select * into pkg from public.bos_packages where id = (ln->>'packageId')::uuid;
      if pkg is not null then
        for comp in select * from jsonb_array_elements(pkg.components) loop
          update public.items
             set qty = coalesce(qty,0) + (case when d.kind = 'po' then 1 else -1 end)
                       * coalesce((comp->>'qty')::numeric,0) * coalesce((ln->>'qty')::numeric,0),
                 updated_at = now()
           where id = (comp->>'itemId')::uuid;
        end loop;
      end if;
    elsif d.kind = 'po' then
      update public.items
         set qty = coalesce(qty,0) + coalesce((ln->>'qty')::numeric,0),
             cost = case when coalesce((ln->>'cost')::numeric,0) > 0 then (ln->>'cost')::numeric else cost end,
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    else
      update public.items
         set qty = coalesce(qty,0) - coalesce((ln->>'qty')::numeric,0),
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    end if;
  end loop;
  update public.documents
     set status = case when d.kind = 'po' then 'received' else 'issued' end,
         applied_date = current_date
   where id = p_id;
end $$;

create or replace function public.unissue_document(p_id uuid)
returns void language plpgsql security definer as $$
declare d record; ln jsonb; pkg record; comp jsonb;
begin
  select * into d from public.documents where id = p_id for update;
  if d is null then raise exception 'Document not found'; end if;
  if d.status = 'draft' then raise exception 'Document is already a draft'; end if;
  for ln in select * from jsonb_array_elements(d.lines) loop
    if (ln ? 'packageId') and (ln->>'packageId') is not null then
      select * into pkg from public.bos_packages where id = (ln->>'packageId')::uuid;
      if pkg is not null then
        for comp in select * from jsonb_array_elements(pkg.components) loop
          update public.items
             set qty = coalesce(qty,0) + (case when d.kind = 'po' then -1 else 1 end)
                       * coalesce((comp->>'qty')::numeric,0) * coalesce((ln->>'qty')::numeric,0),
                 updated_at = now()
           where id = (comp->>'itemId')::uuid;
        end loop;
      end if;
    elsif d.kind = 'po' then
      update public.items
         set qty = coalesce(qty,0) - coalesce((ln->>'qty')::numeric,0),
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    else
      update public.items
         set qty = coalesce(qty,0) + coalesce((ln->>'qty')::numeric,0),
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    end if;
  end loop;
  update public.documents
     set status = 'draft', applied_date = null
   where id = p_id;
end $$;

-- ============================================================
-- FUNCTIONS — LIF
-- ============================================================

create or replace function public.lif_next_doc_no(p_kind text)
returns text language plpgsql security definer as $$
declare v integer; prefix text;
begin
  update public.lif_counters set value = value + 1 where kind = p_kind returning value into v;
  if v is null then
    insert into public.lif_counters(kind, value) values (p_kind, 1) returning value into v;
  end if;
  prefix := case when p_kind = 'po' then 'PO' else 'MRO' end;
  return 'LIF-' || prefix || '-' || to_char(now(),'YYYYMM') || '-' || lpad(v::text, 3, '0');
end $$;

create or replace function public.lif_apply_document(p_id uuid)
returns void language plpgsql security definer as $$
declare d record; ln jsonb; pkg record; comp jsonb;
begin
  select * into d from public.lif_documents where id = p_id for update;
  if d is null then raise exception 'Document not found'; end if;
  if d.status <> 'draft' then raise exception 'Document already applied'; end if;
  for ln in select * from jsonb_array_elements(d.lines) loop
    if (ln ? 'packageId') and (ln->>'packageId') is not null then
      select * into pkg from public.lif_bos_packages where id = (ln->>'packageId')::uuid;
      if pkg is not null then
        for comp in select * from jsonb_array_elements(pkg.components) loop
          update public.lif_items
             set qty = coalesce(qty,0) + (case when d.kind = 'po' then 1 else -1 end)
                       * coalesce((comp->>'qty')::numeric,0) * coalesce((ln->>'qty')::numeric,0),
                 updated_at = now()
           where id = (comp->>'itemId')::uuid;
        end loop;
      end if;
    elsif d.kind = 'po' then
      update public.lif_items
         set qty = coalesce(qty,0) + coalesce((ln->>'qty')::numeric,0),
             cost = case when coalesce((ln->>'cost')::numeric,0) > 0 then (ln->>'cost')::numeric else cost end,
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    else
      update public.lif_items
         set qty = coalesce(qty,0) - coalesce((ln->>'qty')::numeric,0),
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    end if;
  end loop;
  update public.lif_documents
     set status = case when d.kind = 'po' then 'received' else 'issued' end,
         applied_date = current_date
   where id = p_id;
end $$;

create or replace function public.lif_unissue_document(p_id uuid)
returns void language plpgsql security definer as $$
declare d record; ln jsonb; pkg record; comp jsonb;
begin
  select * into d from public.lif_documents where id = p_id for update;
  if d is null then raise exception 'Document not found'; end if;
  if d.status = 'draft' then raise exception 'Document is already a draft'; end if;
  for ln in select * from jsonb_array_elements(d.lines) loop
    if (ln ? 'packageId') and (ln->>'packageId') is not null then
      select * into pkg from public.lif_bos_packages where id = (ln->>'packageId')::uuid;
      if pkg is not null then
        for comp in select * from jsonb_array_elements(pkg.components) loop
          update public.lif_items
             set qty = coalesce(qty,0) + (case when d.kind = 'po' then -1 else 1 end)
                       * coalesce((comp->>'qty')::numeric,0) * coalesce((ln->>'qty')::numeric,0),
                 updated_at = now()
           where id = (comp->>'itemId')::uuid;
        end loop;
      end if;
    elsif d.kind = 'po' then
      update public.lif_items
         set qty = coalesce(qty,0) - coalesce((ln->>'qty')::numeric,0),
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    else
      update public.lif_items
         set qty = coalesce(qty,0) + coalesce((ln->>'qty')::numeric,0),
             updated_at = now()
       where id = (ln->>'itemId')::uuid;
    end if;
  end loop;
  update public.lif_documents
     set status = 'draft', applied_date = null
   where id = p_id;
end $$;

-- ============================================================
-- ROW LEVEL SECURITY
-- ============================================================

alter table public.items          enable row level security;
alter table public.documents      enable row level security;
alter table public.counters       enable row level security;
alter table public.lif_items      enable row level security;
alter table public.lif_documents  enable row level security;
alter table public.lif_counters   enable row level security;

drop policy if exists items_rw          on public.items;
drop policy if exists documents_rw      on public.documents;
drop policy if exists counters_r        on public.counters;
drop policy if exists lif_items_rw      on public.lif_items;
drop policy if exists lif_documents_rw  on public.lif_documents;
drop policy if exists lif_counters_r    on public.lif_counters;

create policy items_rw          on public.items          for all to authenticated using (true) with check (true);
create policy documents_rw      on public.documents      for all to authenticated using (true) with check (true);
create policy counters_r        on public.counters        for select to authenticated using (true);
create policy lif_items_rw      on public.lif_items      for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());
create policy lif_documents_rw  on public.lif_documents  for all to authenticated using (public.is_lif_member()) with check (public.is_lif_member());
create policy lif_counters_r    on public.lif_counters    for select to authenticated using (public.is_lif_member());

-- ============================================================
-- REALTIME
-- ============================================================

alter publication supabase_realtime add table public.items;
alter publication supabase_realtime add table public.documents;
alter publication supabase_realtime add table public.lif_items;
alter publication supabase_realtime add table public.lif_documents;

-- ============================================================
-- PROJECT SITE MANAGER
-- ============================================================

create table if not exists public.project_sites (
  id                    uuid primary key default gen_random_uuid(),
  site_no               text not null unique,
  shop_location         text default '',
  state_region          text default '',
  contact_person        text default '',
  phone_number          text default '',
  lease_term            text default '',
  stage                 text not null default 'Site Survey' check (stage in ('Site Survey','Installation In Progress','Installation Complete','Commissioned','Active – In Service')),
  survey_date           date,
  install_start_date    date,
  install_complete_date date,
  commissioning_date    date,
  pre_install_photos    jsonb not null default '[]'::jsonb,
  post_install_photos   jsonb not null default '[]'::jsonb,
  notes                 text default '',
  created_by            text default '',
  created_at            timestamptz default now(),
  updated_at            timestamptz default now()
);

-- Media links replace the old per-photo upload galleries above (kept, unused, for existing data).
alter table public.project_sites add column if not exists pre_install_media_link  text default '';
alter table public.project_sites add column if not exists post_install_media_link text default '';

-- Collapsed into a single link covering all site photos/videos (old columns above kept, unused).
alter table public.project_sites add column if not exists media_link text default '';

create index if not exists project_sites_stage_idx on public.project_sites (stage);

create table if not exists public.project_site_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_project_site_no()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.project_site_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.project_site_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'KIRU-SITE-' || dkey || '-' || lpad(v::text, 3, '0');
end $$;

create table if not exists public.project_site_complaints (
  id               uuid primary key default gen_random_uuid(),
  site_id          uuid not null references public.project_sites(id) on delete cascade,
  date_reported    date not null default current_date,
  description      text not null default '',
  status           text not null default 'Open' check (status in ('Open','In Progress','Resolved')),
  resolution_notes text default '',
  created_by       text default '',
  created_at       timestamptz default now(),
  updated_at       timestamptz default now()
);
create index if not exists project_site_complaints_site_idx on public.project_site_complaints (site_id, date_reported desc);

create table if not exists public.project_site_maintenance (
  id             uuid primary key default gen_random_uuid(),
  site_id        uuid not null references public.project_sites(id) on delete cascade,
  visit_date     date not null default current_date,
  visit_type     text not null default 'Routine' check (visit_type in ('Routine','Corrective','Preventive','Inspection')),
  technician     text default '',
  notes          text default '',
  next_visit_due date,
  created_by     text default '',
  created_at     timestamptz default now(),
  updated_at     timestamptz default now()
);
create index if not exists project_site_maintenance_site_idx on public.project_site_maintenance (site_id, visit_date desc);

alter table public.project_sites             enable row level security;
alter table public.project_site_counters     enable row level security;
alter table public.project_site_complaints   enable row level security;
alter table public.project_site_maintenance  enable row level security;
drop policy if exists project_sites_rw             on public.project_sites;
drop policy if exists project_site_counters_r       on public.project_site_counters;
drop policy if exists project_site_complaints_rw    on public.project_site_complaints;
drop policy if exists project_site_maintenance_rw   on public.project_site_maintenance;
create policy project_sites_rw             on public.project_sites             for all    to authenticated using (true) with check (true);
create policy project_site_counters_r      on public.project_site_counters     for select to authenticated using (true);
create policy project_site_complaints_rw   on public.project_site_complaints   for all    to authenticated using (true) with check (true);
create policy project_site_maintenance_rw  on public.project_site_maintenance  for all    to authenticated using (true) with check (true);

do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='project_sites') then
    alter publication supabase_realtime add table public.project_sites;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='project_site_complaints') then
    alter publication supabase_realtime add table public.project_site_complaints;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='project_site_maintenance') then
    alter publication supabase_realtime add table public.project_site_maintenance;
  end if;
end $$;

-- ============================================================
-- PROJECT SITE MANAGER — FINANCE (expenses, deposits, margin)
-- ============================================================

alter table public.project_sites add column if not exists project_cost numeric not null default 0;

create table if not exists public.project_site_expenses (
  id           uuid primary key default gen_random_uuid(),
  site_id      uuid not null references public.project_sites(id) on delete cascade,
  expense_date date not null default current_date,
  category     text not null default 'Equipment' check (category in ('Equipment','Logistics','Installer Labour','Miscellaneous')),
  description  text not null default '',
  qty          text not null default '1',
  unit_cost    numeric not null default 0,
  amount       numeric not null default 0,
  created_by   text default '',
  created_at   timestamptz default now(),
  updated_at   timestamptz default now()
);
create index if not exists project_site_expenses_site_idx on public.project_site_expenses (site_id, expense_date desc);

alter table public.project_site_expenses
  alter column qty type text using qty::text,
  alter column qty set default '1';

do $$
declare r record;
begin
  for r in (select conname from pg_constraint where conrelid = 'public.project_site_expenses'::regclass and contype = 'c')
  loop
    execute format('alter table public.project_site_expenses drop constraint %I', r.conname);
  end loop;
end $$;
alter table public.project_site_expenses add constraint project_site_expenses_category_check
  check (category in ('Equipment','Logistics','Installer Labour','Miscellaneous'));

create table if not exists public.project_site_deposits (
  id           uuid primary key default gen_random_uuid(),
  site_id      uuid not null references public.project_sites(id) on delete cascade,
  deposit_date date not null default current_date,
  amount       numeric not null default 0,
  method       text default '',
  reference    text default '',
  notes        text default '',
  created_by   text default '',
  created_at   timestamptz default now(),
  updated_at   timestamptz default now()
);
create index if not exists project_site_deposits_site_idx on public.project_site_deposits (site_id, deposit_date desc);

alter table public.project_site_maintenance add column if not exists cost numeric not null default 0;

alter table public.project_site_expenses enable row level security;
alter table public.project_site_deposits enable row level security;
drop policy if exists project_site_expenses_rw on public.project_site_expenses;
drop policy if exists project_site_deposits_rw on public.project_site_deposits;
create policy project_site_expenses_rw on public.project_site_expenses for all to authenticated using (true) with check (true);
create policy project_site_deposits_rw on public.project_site_deposits for all to authenticated using (true) with check (true);

do $$ begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='project_site_expenses') then
    alter publication supabase_realtime add table public.project_site_expenses;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='project_site_deposits') then
    alter publication supabase_realtime add table public.project_site_deposits;
  end if;
end $$;

-- ============================================================
-- LIF INTERNATIONAL INVOICE GENERATOR
-- ============================================================

create table if not exists public.lif_intl_invoices (
  id               uuid primary key default gen_random_uuid(),
  inv_no           text not null unique,
  inv_date         date not null default current_date,
  due_date         date,
  currency         text not null default 'GBP',
  payment_terms    text default 'Due upon receipt',
  doc_title        text not null default 'INVOICE',
  company_name     text default 'Kiru Energy Ltd',
  company_reg      text default 'RC 1619891',
  company_addr     text default '44 Bourdillon Road, Ikoyi, Lagos, Nigeria',
  company_email    text default 'Business@ourkiru.com',
  company_phone    text default '+234-813-026-6232',
  supplier_id      text default '',
  po_number        text default '',
  tax_id           text default '',
  bill_name        text default '',
  bill_org         text default '',
  bill_addr        text default '',
  line_items       jsonb not null default '[]'::jsonb,
  total_amt        numeric not null default 0,
  beneficiary_name text default 'Kiru Energy Ltd',
  beneficiary_addr text default '',
  bank_name        text default '',
  bank_addr        text default '',
  account_number   text default '',
  iban             text default '',
  swift_bic        text default '',
  sort_code        text default '',
  routing_number   text default '',
  use_intermediary boolean not null default false,
  int_bank_name    text default '',
  int_swift        text default '',
  int_account      text default '',
  ref_note         text default 'Please quote invoice number {invoiceNo} and PO number {poNumber} as payment reference. Unless otherwise agreed, bank charges outside Nigeria are payable by the remitter.',
  notes            text default '',
  footer_note      text default 'Kiru Energy Ltd is registered in Nigeria (RC 1619891) · www.ourkiru.com',
  sign_name        text default 'Benedict Okpala',
  sign_title       text default 'Director',
  signature        text default '',
  status           text not null default 'draft' check (status in ('draft','issued')),
  issued_at        timestamptz,
  created_by       text default '',
  created_at       timestamptz default now(),
  updated_at       timestamptz default now()
);

alter table public.lif_intl_invoices add column if not exists doc_title     text not null default 'INVOICE';
alter table public.lif_intl_invoices add column if not exists company_name  text default 'Kiru Energy Ltd';
alter table public.lif_intl_invoices add column if not exists company_reg   text default 'RC 1619891';
alter table public.lif_intl_invoices add column if not exists company_addr text default '44 Bourdillon Road, Ikoyi, Lagos, Nigeria';
alter table public.lif_intl_invoices add column if not exists company_email text default 'Business@ourkiru.com';
alter table public.lif_intl_invoices add column if not exists company_phone text default '+234-813-026-6232';
alter table public.lif_intl_invoices add column if not exists footer_note   text default 'Kiru Energy Ltd is registered in Nigeria (RC 1619891) · www.ourkiru.com';
alter table public.lif_intl_invoices add column if not exists ref_note      text default 'Please quote invoice number {invoiceNo} and PO number {poNumber} as payment reference. Unless otherwise agreed, bank charges outside Nigeria are payable by the remitter.';

create index if not exists lif_intl_invoices_status_idx on public.lif_intl_invoices (status, created_at desc);

create table if not exists public.lif_intl_invoice_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_intl_invoice_no()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.lif_intl_invoice_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.lif_intl_invoice_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'KIRU-INTL-' || dkey || '-' || lpad(v::text, 4, '0');
end $$;

alter table public.lif_intl_invoices          enable row level security;
alter table public.lif_intl_invoice_counters  enable row level security;
drop policy if exists lif_intl_invoices_rw          on public.lif_intl_invoices;
drop policy if exists lif_intl_invoice_counters_r   on public.lif_intl_invoice_counters;
create policy lif_intl_invoices_rw          on public.lif_intl_invoices          for all    to authenticated using (public.is_lif_member()) with check (public.is_lif_member());
create policy lif_intl_invoice_counters_r   on public.lif_intl_invoice_counters  for select to authenticated using (public.is_lif_member());

do $$ begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_intl_invoices'
  ) then
    alter publication supabase_realtime add table public.lif_intl_invoices;
  end if;
end $$;

-- ============================================================
-- PAWAHAUZ ENERGY SURVEY
-- ============================================================

create table if not exists public.pawahauz_sites (
  id           uuid primary key default gen_random_uuid(),
  name         text not null,
  address      text default '',
  total_units  integer not null default 0,
  assumptions  jsonb not null default '{}'::jsonb,
  created_by   text default '',
  created_at   timestamptz default now()
);

create table if not exists public.pawahauz_surveys (
  id             uuid primary key default gen_random_uuid(),
  site_id        uuid not null references public.pawahauz_sites(id) on delete cascade,
  ref_no         text not null unique,
  survey_date    date not null default current_date,
  surveyor       text default '',
  resident_name  text default '',
  phone          text default '',
  email          text default '',
  unit_no        text default '',
  floor          text default '',
  apt_type       text default '',
  occupants      integer not null default 0,
  occupancy      text default '',
  grid_band      text default '',
  grid_hours     numeric not null default 0,
  grid_spend     numeric not null default 0,
  backup_type    text default 'None',
  backup_size    text default '',
  fuel_spend     numeric not null default 0,
  gen_hours      numeric not null default 0,
  interest       text default 'Very interested',
  pay_pref       text default '',
  max_spend      numeric not null default 0,
  supply_hours   text default '',
  appliances     jsonb not null default '[]'::jsonb,
  notes          text default '',
  daily_kwh      numeric not null default 0,
  peak_w         numeric not null default 0,
  created_by     text default '',
  created_at     timestamptz default now(),
  updated_at     timestamptz default now()
);

create index if not exists pawahauz_surveys_site_idx on public.pawahauz_surveys (site_id, created_at);

create table if not exists public.pawahauz_survey_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_pawahauz_survey_ref()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.pawahauz_survey_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.pawahauz_survey_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'PH-SV-' || dkey || '-' || lpad(v::text, 3, '0');
end $$;

alter table public.pawahauz_sites            enable row level security;
alter table public.pawahauz_surveys          enable row level security;
alter table public.pawahauz_survey_counters  enable row level security;
drop policy if exists pawahauz_sites_rw            on public.pawahauz_sites;
drop policy if exists pawahauz_surveys_rw          on public.pawahauz_surveys;
drop policy if exists pawahauz_survey_counters_r   on public.pawahauz_survey_counters;
create policy pawahauz_sites_rw            on public.pawahauz_sites            for all    to authenticated using (true) with check (true);
create policy pawahauz_surveys_rw          on public.pawahauz_surveys          for all    to authenticated using (true) with check (true);
create policy pawahauz_survey_counters_r   on public.pawahauz_survey_counters  for select to authenticated using (true);

-- ============================================================
-- PAWAHAUZ — PUBLIC FIELD SURVEY LINK
-- ============================================================
alter table public.pawahauz_sites add column if not exists access_code text;
update public.pawahauz_sites set access_code = upper(substr(md5(gen_random_uuid()::text), 1, 10))
 where access_code is null or access_code = '';
alter table public.pawahauz_sites alter column access_code set default upper(substr(md5(gen_random_uuid()::text), 1, 10));
create unique index if not exists pawahauz_sites_access_code_idx on public.pawahauz_sites (access_code);

alter table public.pawahauz_surveys add column if not exists edit_token    uuid not null default gen_random_uuid();
alter table public.pawahauz_surveys add column if not exists submitted_via text not null default 'platform';

-- Site name for a valid link code (nothing else is exposed)
create or replace function public.pawahauz_site_by_code(p_code text)
returns table(id uuid, name text, address text)
language sql stable security definer set search_path = public as $$
  select s.id, s.name, s.address from public.pawahauz_sites s
   where length(coalesce(p_code,'')) >= 6 and s.access_code = upper(trim(p_code));
$$;

-- Submit a new survey through a link code; returns id, ref_no and a private edit token
create or replace function public.pawahauz_submit_survey(p_code text, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_site uuid; v_ref text; v_id uuid; v_tok uuid;
begin
  if length(coalesce(p_code,'')) < 6 then raise exception 'This survey link is not valid'; end if;
  select id into v_site from public.pawahauz_sites where access_code = upper(trim(p_code));
  if v_site is null then raise exception 'This survey link is not valid any more'; end if;
  if length(p_data::text) > 200000 then raise exception 'Survey is too large'; end if;
  v_ref := public.next_pawahauz_survey_ref();
  insert into public.pawahauz_surveys (site_id, ref_no, survey_date, surveyor, resident_name, phone, email, unit_no, floor, apt_type,
      occupants, occupancy, grid_band, grid_hours, grid_spend, backup_type, backup_size, fuel_spend, gen_hours,
      interest, pay_pref, max_spend, supply_hours, appliances, notes, daily_kwh, peak_w, created_by, submitted_via)
  select v_site, v_ref, coalesce(r.survey_date, current_date), coalesce(r.surveyor,''), coalesce(r.resident_name,''), coalesce(r.phone,''),
      coalesce(r.email,''), coalesce(r.unit_no,''), coalesce(r.floor,''), coalesce(r.apt_type,''),
      coalesce(r.occupants,0), coalesce(r.occupancy,''), coalesce(r.grid_band,''), coalesce(r.grid_hours,0), coalesce(r.grid_spend,0),
      coalesce(r.backup_type,'None'), coalesce(r.backup_size,''), coalesce(r.fuel_spend,0), coalesce(r.gen_hours,0),
      coalesce(r.interest,''), coalesce(r.pay_pref,''), coalesce(r.max_spend,0), coalesce(r.supply_hours,''),
      coalesce(r.appliances,'[]'::jsonb), coalesce(r.notes,''), coalesce(r.daily_kwh,0), coalesce(r.peak_w,0),
      'field link' || case when coalesce(r.surveyor,'') <> '' then ': ' || r.surveyor else '' end, 'field link'
    from jsonb_populate_record(null::public.pawahauz_surveys, p_data) r
  returning id, edit_token into v_id, v_tok;
  return jsonb_build_object('id', v_id, 'ref_no', v_ref, 'edit_token', v_tok);
end $$;

-- Update a survey submitted through a link (needs its edit token)
create or replace function public.pawahauz_update_survey(p_id uuid, p_token uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare r public.pawahauz_surveys;
begin
  if length(p_data::text) > 200000 then raise exception 'Survey is too large'; end if;
  r := jsonb_populate_record(null::public.pawahauz_surveys, p_data);
  update public.pawahauz_surveys s set
      survey_date = coalesce(r.survey_date, s.survey_date), surveyor = coalesce(r.surveyor,''),
      resident_name = coalesce(r.resident_name,''), phone = coalesce(r.phone,''), email = coalesce(r.email,''),
      unit_no = coalesce(r.unit_no,''), floor = coalesce(r.floor,''), apt_type = coalesce(r.apt_type,''),
      occupants = coalesce(r.occupants,0), occupancy = coalesce(r.occupancy,''),
      grid_band = coalesce(r.grid_band,''), grid_hours = coalesce(r.grid_hours,0), grid_spend = coalesce(r.grid_spend,0),
      backup_type = coalesce(r.backup_type,'None'), backup_size = coalesce(r.backup_size,''), fuel_spend = coalesce(r.fuel_spend,0),
      gen_hours = coalesce(r.gen_hours,0), interest = coalesce(r.interest,''), pay_pref = coalesce(r.pay_pref,''),
      max_spend = coalesce(r.max_spend,0), supply_hours = coalesce(r.supply_hours,''),
      appliances = coalesce(r.appliances,'[]'::jsonb), notes = coalesce(r.notes,''),
      daily_kwh = coalesce(r.daily_kwh,0), peak_w = coalesce(r.peak_w,0), updated_at = now()
   where s.id = p_id and s.edit_token = p_token;
  if not found then raise exception 'Survey not found'; end if;
end $$;

-- Re-open a survey submitted through a link (needs its edit token)
create or replace function public.pawahauz_get_survey(p_id uuid, p_token uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select to_jsonb(s) - 'edit_token' - 'created_by'
    from public.pawahauz_surveys s where s.id = p_id and s.edit_token = p_token;
$$;

revoke all on function public.pawahauz_site_by_code(text)                from public;
revoke all on function public.pawahauz_submit_survey(text, jsonb)        from public;
revoke all on function public.pawahauz_update_survey(uuid, uuid, jsonb)  from public;
revoke all on function public.pawahauz_get_survey(uuid, uuid)            from public;
grant execute on function public.pawahauz_site_by_code(text)               to anon, authenticated;
grant execute on function public.pawahauz_submit_survey(text, jsonb)       to anon, authenticated;
grant execute on function public.pawahauz_update_survey(uuid, uuid, jsonb) to anon, authenticated;
grant execute on function public.pawahauz_get_survey(uuid, uuid)           to anon, authenticated;
-- next_pawahauz_survey_ref is only called from inside the functions above
revoke all on function public.next_pawahauz_survey_ref() from public, anon;
grant execute on function public.next_pawahauz_survey_ref() to authenticated;

-- ============================================================
-- ALL ON GRANT INVOICES (Kiru Workspace)
-- ============================================================

create table if not exists public.allon_invoices (
  id               uuid primary key default gen_random_uuid(),
  inv_no           text not null unique,
  inv_date         date not null default current_date,
  currency         text not null default 'USD',
  grant_ref        text default '',
  attn             text default 'Finance Manager',
  bill_org         text default 'All On Partnerships for Energy Access Ltd/Gte',
  bill_addr        text default '',
  line_items       jsonb not null default '[]'::jsonb,
  total_amt        numeric not null default 0,
  corr_name        text default '',
  corr_addr        text default '',
  corr_swift       text default '',
  corr_iban        text default '',
  ben_bank_name    text default '',
  ben_sort_code    text default '',
  ben_account      text default '',
  ben_swift        text default '',
  fin_account_name text default 'Kiru Energy Ltd',
  fin_account_no   text default '',
  fin_bank_name    text default '',
  fin_address      text default '',
  ngn_account_name text default 'Kiru Energy Ltd',
  ngn_account_no   text default '',
  ngn_bank_name    text default '',
  notes            text default '',
  sign_name        text default 'Benedict Okpala',
  sign_title       text default 'Managing Director',
  signature        text default '',
  status           text not null default 'draft' check (status in ('draft','issued')),
  issued_at        timestamptz,
  created_by       text default '',
  created_at       timestamptz default now(),
  updated_at       timestamptz default now()
);

create index if not exists allon_invoices_created_idx on public.allon_invoices (created_at desc);

create table if not exists public.allon_invoice_counters (
  day_key text primary key,
  value   integer not null default 0
);

create or replace function public.next_allon_invoice_no()
returns text language plpgsql security definer as $$
declare v integer; dkey text;
begin
  dkey := to_char(now(),'YYYYMMDD');
  update public.allon_invoice_counters set value = value + 1 where day_key = dkey returning value into v;
  if v is null then
    insert into public.allon_invoice_counters(day_key, value) values (dkey, 1) returning value into v;
  end if;
  return 'KIRU-ALLON-' || dkey || '-' || lpad(v::text, 4, '0');
end $$;

alter table public.allon_invoices          enable row level security;
alter table public.allon_invoice_counters  enable row level security;
drop policy if exists allon_invoices_rw          on public.allon_invoices;
drop policy if exists allon_invoice_counters_r   on public.allon_invoice_counters;
create policy allon_invoices_rw          on public.allon_invoices          for all    to authenticated using (public.is_lif_member()) with check (public.is_lif_member());
create policy allon_invoice_counters_r   on public.allon_invoice_counters  for select to authenticated using (public.is_lif_member());

alter table public.lif_phase1_installations add column if not exists gender text not null default '';

-- ============================================================
-- PAWAHAUZ SURVEY — GRID POWER AVAILABLE
-- ============================================================

alter table public.pawahauz_surveys add column if not exists grid_available text not null default '';
update public.pawahauz_surveys set grid_available = 'Yes'
 where grid_available = '' and (grid_band <> '' or grid_hours > 0 or grid_spend > 0);

-- field-link functions now store grid_available too
create or replace function public.pawahauz_submit_survey(p_code text, p_data jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_site uuid; v_ref text; v_id uuid; v_tok uuid;
begin
  if length(coalesce(p_code,'')) < 6 then raise exception 'This survey link is not valid'; end if;
  select id into v_site from public.pawahauz_sites where access_code = upper(trim(p_code));
  if v_site is null then raise exception 'This survey link is not valid any more'; end if;
  if length(p_data::text) > 200000 then raise exception 'Survey is too large'; end if;
  v_ref := public.next_pawahauz_survey_ref();
  insert into public.pawahauz_surveys (site_id, ref_no, survey_date, surveyor, resident_name, phone, email, unit_no, floor, apt_type,
      occupants, occupancy, grid_available, grid_band, grid_hours, grid_spend, backup_type, backup_size, fuel_spend, gen_hours,
      interest, pay_pref, max_spend, supply_hours, appliances, notes, daily_kwh, peak_w, created_by, submitted_via)
  select v_site, v_ref, coalesce(r.survey_date, current_date), coalesce(r.surveyor,''), coalesce(r.resident_name,''), coalesce(r.phone,''),
      coalesce(r.email,''), coalesce(r.unit_no,''), coalesce(r.floor,''), coalesce(r.apt_type,''),
      coalesce(r.occupants,0), coalesce(r.occupancy,''), coalesce(r.grid_available,''), coalesce(r.grid_band,''), coalesce(r.grid_hours,0), coalesce(r.grid_spend,0),
      coalesce(r.backup_type,'None'), coalesce(r.backup_size,''), coalesce(r.fuel_spend,0), coalesce(r.gen_hours,0),
      coalesce(r.interest,''), coalesce(r.pay_pref,''), coalesce(r.max_spend,0), coalesce(r.supply_hours,''),
      coalesce(r.appliances,'[]'::jsonb), coalesce(r.notes,''), coalesce(r.daily_kwh,0), coalesce(r.peak_w,0),
      'field link' || case when coalesce(r.surveyor,'') <> '' then ': ' || r.surveyor else '' end, 'field link'
    from jsonb_populate_record(null::public.pawahauz_surveys, p_data) r
  returning id, edit_token into v_id, v_tok;
  return jsonb_build_object('id', v_id, 'ref_no', v_ref, 'edit_token', v_tok);
end $$;

create or replace function public.pawahauz_update_survey(p_id uuid, p_token uuid, p_data jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare r public.pawahauz_surveys;
begin
  if length(p_data::text) > 200000 then raise exception 'Survey is too large'; end if;
  r := jsonb_populate_record(null::public.pawahauz_surveys, p_data);
  update public.pawahauz_surveys s set
      survey_date = coalesce(r.survey_date, s.survey_date), surveyor = coalesce(r.surveyor,''),
      resident_name = coalesce(r.resident_name,''), phone = coalesce(r.phone,''), email = coalesce(r.email,''),
      unit_no = coalesce(r.unit_no,''), floor = coalesce(r.floor,''), apt_type = coalesce(r.apt_type,''),
      occupants = coalesce(r.occupants,0), occupancy = coalesce(r.occupancy,''),
      grid_available = coalesce(r.grid_available,''), grid_band = coalesce(r.grid_band,''), grid_hours = coalesce(r.grid_hours,0), grid_spend = coalesce(r.grid_spend,0),
      backup_type = coalesce(r.backup_type,'None'), backup_size = coalesce(r.backup_size,''), fuel_spend = coalesce(r.fuel_spend,0),
      gen_hours = coalesce(r.gen_hours,0), interest = coalesce(r.interest,''), pay_pref = coalesce(r.pay_pref,''),
      max_spend = coalesce(r.max_spend,0), supply_hours = coalesce(r.supply_hours,''),
      appliances = coalesce(r.appliances,'[]'::jsonb), notes = coalesce(r.notes,''),
      daily_kwh = coalesce(r.daily_kwh,0), peak_w = coalesce(r.peak_w,0), updated_at = now()
   where s.id = p_id and s.edit_token = p_token;
  if not found then raise exception 'Survey not found'; end if;
end $$;


create table if not exists public.pawahauz_finance_scenarios (
  id          uuid primary key default gen_random_uuid(),
  name        text not null,
  inputs      jsonb not null default '{}'::jsonb,
  created_by  text default '',
  created_at  timestamptz default now(),
  updated_at  timestamptz default now()
);
alter table public.pawahauz_finance_scenarios enable row level security;
drop policy if exists pwf_scenarios_rw on public.pawahauz_finance_scenarios;
create policy pwf_scenarios_rw on public.pawahauz_finance_scenarios for all to authenticated using (true) with check (true);

-- Component warranties shown on the invoice (years, or free text such as '10 years')
alter table public.invoices add column if not exists panel_warranty text default '';
alter table public.invoices add column if not exists inv_warranty   text default '';
alter table public.invoices add column if not exists batt_warranty  text default '';

-- ============================================================
-- NOTES & REMINDERS — private notes with an optional reminder time
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
--
-- Every user only ever sees their own notes (row-level security on user_id).
-- ============================================================

create table if not exists public.user_notes (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null default auth.uid() references auth.users(id) on delete cascade,
  title       text not null default '',
  body        text not null default '',
  remind_at   timestamptz,
  reminded    boolean not null default false,   -- true once the reminder alert has been shown
  done        boolean not null default false,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists user_notes_user_idx on public.user_notes (user_id, remind_at);

alter table public.user_notes enable row level security;
drop policy if exists user_notes_own on public.user_notes;
create policy user_notes_own on public.user_notes
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- ============================================================
-- TASK MANAGEMENT (see add_task_management.sql)
-- ============================================================
-- ============================================================
-- TASK MANAGEMENT — own tasks + assigning tasks to other users
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
--
-- Who can assign tasks to others: team_members.can_assign = true
--   (set below for Benedict Okpala, Abayomi Cole and Joseph Alleh).
-- Everyone else can create and manage their own tasks, and update the status
-- of tasks assigned to them.
-- ============================================================

-- 1) Team directory (so people can be picked from a list). Filled from auth.users.
create table if not exists public.team_members (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  email      text not null,
  full_name  text not null default '',
  can_assign boolean not null default false
);

alter table public.team_members enable row level security;
drop policy if exists team_members_read on public.team_members;
create policy team_members_read on public.team_members for select to authenticated using (true);
-- no insert/update/delete policies: only the trigger below (and the SQL editor) can change it,
-- so nobody can grant themselves the right to assign.

create or replace function public.sync_team_member() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.team_members (user_id, email, full_name, can_assign)
  values (
    new.id, coalesce(new.email, ''),
    coalesce(nullif(trim(coalesce(new.raw_user_meta_data->>'first_name','') || ' ' || coalesce(new.raw_user_meta_data->>'last_name','')), ''),
             new.raw_user_meta_data->>'full_name', ''),
    lower(coalesce(new.email,'')) in ('benokpala@ourkiru.com','cole@ourkiru.com','joseph.alleh@ourkiru.com')
  )
  on conflict (user_id) do update
    set email = excluded.email,
        full_name = case when excluded.full_name <> '' then excluded.full_name else public.team_members.full_name end;
  return new;
end $$;

drop trigger if exists trg_sync_team_member on auth.users;
create trigger trg_sync_team_member
  after insert or update of email, raw_user_meta_data on auth.users
  for each row execute function public.sync_team_member();

-- back-fill existing accounts
insert into public.team_members (user_id, email, full_name)
select u.id, coalesce(u.email, ''),
       coalesce(nullif(trim(coalesce(u.raw_user_meta_data->>'first_name','') || ' ' || coalesce(u.raw_user_meta_data->>'last_name','')), ''),
                u.raw_user_meta_data->>'full_name', '')
from auth.users u
on conflict (user_id) do update
  set email = excluded.email,
      full_name = case when excluded.full_name <> '' then excluded.full_name else public.team_members.full_name end;

-- 2) People who can assign tasks to others
update public.team_members set can_assign = true
where lower(email) in ('benokpala@ourkiru.com', 'cole@ourkiru.com');

-- Joseph Alleh
update public.team_members set can_assign = true where lower(email) = 'joseph.alleh@ourkiru.com';

create or replace function public.can_assign_tasks() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select can_assign from public.team_members where user_id = auth.uid()), false)
$$;
grant execute on function public.can_assign_tasks() to authenticated;

-- 3) Tasks: who made it and who it is for
alter table public.tasks add column if not exists assignee_id   uuid references auth.users(id) on delete set null;
alter table public.tasks add column if not exists created_by_id uuid default auth.uid() references auth.users(id) on delete set null;
-- assign_ack_at: when the assignee acknowledged a task given to them (null = still new: shows the bell + pop-up alarm).
-- Tasks that already exist when this column is first added count as acknowledged.
do $$ begin
  if not exists (select 1 from information_schema.columns where table_schema='public' and table_name='tasks' and column_name='assign_ack_at') then
    alter table public.tasks add column assign_ack_at timestamptz;
    update public.tasks set assign_ack_at = now();
  end if;
end $$;

create index if not exists tasks_assignee_idx on public.tasks (assignee_id);
create index if not exists tasks_creator_idx  on public.tasks (created_by_id);

-- Existing tasks have no owner: they stay visible to everyone, as before.
alter table public.tasks enable row level security;
do $$ declare p record; begin
  for p in select policyname from pg_policies where schemaname='public' and tablename='tasks' loop
    execute format('drop policy %I on public.tasks', p.policyname);
  end loop;
end $$;

-- see: your own, ones assigned to you, everything if you are an assigner, and old ownerless ones
create policy tasks_select on public.tasks for select to authenticated using (
  created_by_id = auth.uid() or assignee_id = auth.uid() or public.can_assign_tasks()
  or (created_by_id is null and assignee_id is null)
);
-- create: as yourself; only assigners can give a task to someone else
create policy tasks_insert on public.tasks for insert to authenticated with check (
  created_by_id = auth.uid()
  and (assignee_id is null or assignee_id = auth.uid() or public.can_assign_tasks())
);
-- change: the creator, the assignee, an assigner, or old ownerless tasks
create policy tasks_update on public.tasks for update to authenticated using (
  created_by_id = auth.uid() or assignee_id = auth.uid() or public.can_assign_tasks()
  or (created_by_id is null and assignee_id is null)
) with check (
  assignee_id is null or assignee_id = auth.uid() or public.can_assign_tasks()
  or created_by_id is null
);
-- delete: the creator, an assigner, or old ownerless tasks
create policy tasks_delete on public.tasks for delete to authenticated using (
  created_by_id = auth.uid() or public.can_assign_tasks()
  or (created_by_id is null and assignee_id is null)
);

-- Check: these people can assign tasks
select full_name, email, can_assign from public.team_members order by can_assign desc, full_name;

-- ============================================================
-- PROJECT MANAGER (formerly Project Site Manager)
--  1) "System use case" on every project: Business / Home / Both
--  2) Equipment lines can be picked from the company inventory; the quantity used is
--     taken off the inventory stock automatically (and given back if the line is
--     changed, unlinked or deleted).
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================

-- 1) System use case
alter table public.project_sites
  add column if not exists system_use_case text not null default '' check (system_use_case in ('', 'Business', 'Home', 'Both'));

-- 2) Link expense lines to inventory items
alter table public.project_site_expenses add column if not exists item_id uuid references public.items(id) on delete set null;
alter table public.project_site_expenses add column if not exists inv_qty numeric not null default 0;   -- quantity currently taken from stock for this line
create index if not exists project_site_expenses_item_idx on public.project_site_expenses (item_id);

-- Sets what this expense line takes from stock, in one step:
--   gives back whatever the line took before, then takes p_qty of p_item (p_item null = nothing).
--   Refuses (and changes nothing) if there is not enough stock. Returns the stock left.
create or replace function public.apply_project_expense_stock(p_expense uuid, p_item uuid, p_qty numeric)
returns numeric language plpgsql security definer set search_path = public as $$
declare e record; avail numeric; left_qty numeric := null;
begin
  select * into e from public.project_site_expenses where id = p_expense for update;
  if not found then raise exception 'Expense line not found'; end if;

  if e.item_id is not null and coalesce(e.inv_qty, 0) > 0 then
    update public.items set qty = qty + e.inv_qty, updated_at = now() where id = e.item_id;
  end if;

  if p_item is not null and coalesce(p_qty, 0) > 0 then
    select qty into avail from public.items where id = p_item for update;
    if not found then raise exception 'Inventory item not found'; end if;
    if coalesce(avail, 0) < p_qty then
      raise exception 'Not enough stock: only % in stock', coalesce(avail, 0);   -- rolls back the give-back above too
    end if;
    update public.items set qty = qty - p_qty, updated_at = now() where id = p_item returning qty into left_qty;
    update public.project_site_expenses set item_id = p_item, inv_qty = p_qty where id = p_expense;
  else
    update public.project_site_expenses set item_id = p_item, inv_qty = 0 where id = p_expense;
    if p_item is not null then select qty into left_qty from public.items where id = p_item; end if;
  end if;
  return left_qty;
end $$;
grant execute on function public.apply_project_expense_stock(uuid, uuid, numeric) to authenticated;

-- Deleting an expense line (or its whole project) gives the stock back.
create or replace function public.release_project_expense_stock() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.item_id is not null and coalesce(old.inv_qty, 0) > 0 then
    update public.items set qty = qty + old.inv_qty, updated_at = now() where id = old.item_id;
  end if;
  return old;
end $$;

drop trigger if exists trg_release_project_expense_stock on public.project_site_expenses;
create trigger trg_release_project_expense_stock
  before delete on public.project_site_expenses
  for each row execute function public.release_project_expense_stock();

-- ============================================================
-- PROJECT MANAGER: client email on each project (Overview tab)
-- (same as add_project_client_email.sql)
-- ============================================================
alter table public.project_sites add column if not exists client_email text not null default '';

-- ============================================================
-- PROJECT MANAGER: unit of measure on Equipment expense lines (Finance tab)
-- (same as add_project_expense_uom.sql)
-- ============================================================
alter table public.project_site_expenses add column if not exists uom text not null default '';

-- ============================================================
-- INVOICE GENERATOR: extra sets of solar panels / inverters / batteries
-- (same as add_invoice_extra_equipment.sql)
-- ============================================================
alter table public.invoices add column if not exists extra_equip jsonb not null default '[]'::jsonb;

-- Invoice generator: special discount (add_invoice_discount.sql)
alter table public.invoices add column if not exists discount numeric not null default 0;


-- ============================================================
-- SITE DELIVERIES — customer sign-off for items delivered to a site
-- pending installation. Run once in Supabase → SQL Editor → New query.
-- Safe to re-run.
--
-- The rep fills the delivery note, then the customer signs on the rep's
-- phone. Once a note is signed it is locked: the database refuses any
-- further change to it, and the signing time is stamped by the server.
-- ============================================================

create table if not exists public.site_deliveries (
  id                    uuid primary key default gen_random_uuid(),
  no                    text not null unique,
  delivery_date         date not null default current_date,
  delivery_time         text default '',
  customer_name         text not null default '',
  customer_phone        text default '',
  customer_email        text default '',
  site_address          text not null default '',
  mro_id                uuid,
  mro_no                text default '',
  delivered_by          text not null default '',
  rep_phone             text default '',
  vehicle               text default '',
  expected_install_date date,
  lines                 jsonb not null default '[]'::jsonb,   -- [{itemId,name,unit,qty,serials,condition,remark}]
  note                  text default '',
  photos                jsonb not null default '[]'::jsonb,   -- compressed JPEG data URLs
  status                text not null default 'pending' check (status in ('pending','signed')),
  receiver_name         text default '',
  receiver_role         text default '',
  receiver_phone        text default '',
  customer_signature    text default '',
  all_good              boolean,
  sign_location         jsonb,
  signed_at             timestamptz,
  created_by            text default '',
  created_at            timestamptz default now(),
  updated_at            timestamptz default now()
);
create index if not exists site_deliveries_created_idx on public.site_deliveries (created_at desc);

create table if not exists public.lif_site_deliveries (like public.site_deliveries including all);

-- one counter per workspace prefix: KIRU-DN-0001, LIF-DN-0001
create table if not exists public.site_delivery_counters (
  counter_key text primary key,
  value       integer not null default 0
);

create or replace function public.next_delivery_no(p_prefix text)
returns text language plpgsql security definer as $$
declare v integer; k text := case when upper(p_prefix) = 'LIF' then 'LIF' else 'KIRU' end;
begin
  update public.site_delivery_counters set value = value + 1 where counter_key = k returning value into v;
  if v is null then
    insert into public.site_delivery_counters(counter_key, value) values (k, 1)
    on conflict (counter_key) do update set value = public.site_delivery_counters.value + 1
    returning value into v;
  end if;
  return k || '-DN-' || lpad(v::text, 4, '0');
end $$;

-- signed notes are final; signing time comes from the server clock
create or replace function public.site_deliveries_guard()
returns trigger language plpgsql as $$
begin
  if old.status = 'signed' then
    raise exception 'This delivery note has been signed by the customer and can no longer be changed';
  end if;
  if new.status = 'signed' then
    if coalesce(new.customer_signature, '') = '' or coalesce(trim(new.receiver_name), '') = '' then
      raise exception 'A signed delivery note needs the receiver''s name and signature';
    end if;
    new.signed_at := now();
  end if;
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists site_deliveries_guard on public.site_deliveries;
create trigger site_deliveries_guard before update on public.site_deliveries
  for each row execute function public.site_deliveries_guard();
drop trigger if exists lif_site_deliveries_guard on public.lif_site_deliveries;
create trigger lif_site_deliveries_guard before update on public.lif_site_deliveries
  for each row execute function public.site_deliveries_guard();

alter table public.site_deliveries         enable row level security;
alter table public.lif_site_deliveries     enable row level security;
alter table public.site_delivery_counters  enable row level security;
drop policy if exists site_deliveries_rw         on public.site_deliveries;
drop policy if exists lif_site_deliveries_rw     on public.lif_site_deliveries;
drop policy if exists site_delivery_counters_r   on public.site_delivery_counters;
create policy site_deliveries_rw       on public.site_deliveries        for all    to authenticated using (true) with check (true);
create policy lif_site_deliveries_rw   on public.lif_site_deliveries    for all    to authenticated using (public.is_lif_member()) with check (public.is_lif_member());
create policy site_delivery_counters_r on public.site_delivery_counters for select to authenticated using (true);

do $$ begin
  if not exists (select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'site_deliveries') then
    alter publication supabase_realtime add table public.site_deliveries;
  end if;
  if not exists (select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'lif_site_deliveries') then
    alter publication supabase_realtime add table public.lif_site_deliveries;
  end if;
end $$;

-- ============================================================
-- SECURITY: only @ourkiru.com addresses can create a Kiru account.
-- The sign-up page already checks the domain and the team access code, but only in the
-- browser, so anyone could call Supabase sign-up directly with any email, confirm it,
-- and then read every table (all policies allow any signed-in user).
-- This makes the database itself refuse other domains.
-- Run in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================
create or replace function public.enforce_kiru_signup_domain()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.email is null or lower(new.email) not like '%@ourkiru.com' then
    raise exception 'Sign-up is restricted to @ourkiru.com email addresses';
  end if;
  return new;
end $$;

drop trigger if exists kiru_signup_domain on auth.users;
create trigger kiru_signup_domain
  before insert or update of email on auth.users
  for each row execute function public.enforce_kiru_signup_domain();

-- >>> add_admin_dashboard.sql (same content)
-- ============================================================
-- ADMIN DASHBOARD — choose which tools each person can use
-- Run once in Supabase → SQL Editor → New query. Safe to re-run
-- (re-running never overwrites access you have already set in the dashboard).
--
-- * The admin (is_admin() below) always has every tool.
-- * Everyone else has exactly the tools ticked for them in admin.html.
--   The database enforces it: without the tool, its tables return nothing.
-- * On the first run everybody keeps what they can use today.
-- * A new account starts with the "new members" list set in the dashboard.
--
-- The tool names used here are the "key" values in access.js.
-- This replaces the email list that used to be in lif-access.js / is_lif_member().
-- ============================================================

-- 1) Who is an admin. To add one: add the email here, re-run this file, and add it to ADMINS in access.js.
create or replace function public.is_admin()
returns boolean language sql stable as $$
  select lower(coalesce(auth.jwt() ->> 'email', '')) in ('benokpala@ourkiru.com');
$$;

-- 2) Tables. There are no write policies: changes only go through the admin_* functions below.
create table if not exists public.user_access (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  tools      text[]  not null default '{}',
  suspended  boolean not null default false,
  updated_at timestamptz not null default now()
);
create table if not exists public.access_defaults (
  id    boolean primary key default true check (id),
  tools text[] not null default '{}'
);
create table if not exists public.access_log (
  id          bigint generated always as identity primary key,
  at          timestamptz not null default now(),
  admin_email text not null default '',
  target      text not null default '',
  changes     jsonb not null default '{}'::jsonb
);
alter table public.user_access     enable row level security;
alter table public.access_defaults enable row level security;
alter table public.access_log      enable row level security;
drop policy if exists user_access_read     on public.user_access;
drop policy if exists access_defaults_read on public.access_defaults;
drop policy if exists access_log_read      on public.access_log;
create policy user_access_read     on public.user_access     for select to authenticated using (user_id = auth.uid() or public.is_admin());
create policy access_defaults_read on public.access_defaults for select to authenticated using (public.is_admin());
create policy access_log_read      on public.access_log      for select to authenticated using (public.is_admin());

-- 3) First run: keep today's access
insert into public.access_defaults (id, tools) values (true, array[
  'inventory','crm','invoices','receipts','tasks','site_assessments','projects','ppe','notes',
  'pawahauz_survey','pawahauz_finance'])
on conflict (id) do nothing;

insert into public.user_access (user_id, tools)
select u.id, d.tools || case when lower(coalesce(u.email,'')) in ('benokpala@ourkiru.com','cole@ourkiru.com')
    then array['allon_invoices','sales_targets','lif_deployment_report','lif_costs','lif_timesheet','lif_intl_invoices','lif_expenses']
    else '{}'::text[] end
from auth.users u cross join public.access_defaults d
on conflict (user_id) do nothing;

-- new accounts start with the "new members" list
create or replace function public.add_user_access() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.user_access (user_id, tools)
  select new.id, d.tools from public.access_defaults d
  on conflict (user_id) do nothing;
  return new;
end $$;
drop trigger if exists trg_add_user_access on auth.users;
create trigger trg_add_user_access after insert on auth.users
  for each row execute function public.add_user_access();

-- 4) The checks used by every rule below
create or replace function public.has_any_tool(p_tools text[])
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin() or exists (
    select 1 from public.user_access a
     where a.user_id = auth.uid() and not a.suspended and a.tools && p_tools);
$$;
create or replace function public.has_tool(p_tool text)
returns boolean language sql stable security definer set search_path = public as $$
  select public.has_any_tool(array[p_tool]);
$$;
-- any table still using the old LIF rule (e.g. the LIF stock tables, which have no page) is admin-only
create or replace function public.is_lif_member()
returns boolean language sql stable as $$ select public.is_admin(); $$;

-- 5) Tables open to the whole team until now: add the tool check on top of their existing rules
do $$
declare r record;
begin
  for r in select * from (values
    ('documents','inventory'), ('counters','inventory'), ('bos_packages','inventory'),
    ('site_deliveries','inventory'), ('site_delivery_counters','inventory'),
    ('crm_leads','crm'),
    ('invoices','invoices'), ('invoice_counters','invoices'),
    ('receipts','receipts'), ('receipt_counters','receipts'),
    ('tasks','tasks'),
    ('site_assessments','site_assessments'), ('site_assessment_counters','site_assessments'),
    ('project_sites','projects'), ('project_site_counters','projects'), ('project_site_complaints','projects'),
    ('project_site_maintenance','projects'), ('project_site_expenses','projects'), ('project_site_deposits','projects'),
    ('ppe_assets','ppe'), ('ppe_counters','ppe'),
    ('user_notes','notes'),
    ('pawahauz_sites','pawahauz_survey'), ('pawahauz_surveys','pawahauz_survey'), ('pawahauz_survey_counters','pawahauz_survey'),
    ('pawahauz_finance_scenarios','pawahauz_finance')
  ) v(t, tool) loop
    if to_regclass('public.' || r.t) is null then raise notice 'table % does not exist — skipped', r.t; continue; end if;
    execute format('alter table public.%I enable row level security', r.t);
    execute format('drop policy if exists kiru_access on public.%I', r.t);
    execute format('create policy kiru_access on public.%I as restrictive for all to authenticated
                    using ((select public.has_tool(%L))) with check ((select public.has_tool(%L)))', r.t, r.tool, r.tool);
  end loop;
end $$;

-- Stock items: the Project Manager also reads them (to pick equipment), but only the Inventory Manager changes them
drop policy if exists kiru_access_read   on public.items;
drop policy if exists kiru_access_insert on public.items;
drop policy if exists kiru_access_update on public.items;
drop policy if exists kiru_access_delete on public.items;
create policy kiru_access_read   on public.items as restrictive for select to authenticated using ((select public.has_any_tool(array['inventory','projects'])));
create policy kiru_access_insert on public.items as restrictive for insert to authenticated with check ((select public.has_tool('inventory')));
create policy kiru_access_update on public.items as restrictive for update to authenticated using ((select public.has_tool('inventory')));
create policy kiru_access_delete on public.items as restrictive for delete to authenticated using ((select public.has_tool('inventory')));

-- 6) Tables that were limited to the LIF email list: now decided per tool
do $$
declare r record; p record; cond text;
begin
  for r in select * from (values
    ('lif_phase1_installations', array['lif_deployment_report']),
    ('lif_deployment_costs',     array['lif_costs']),
    ('lif_timesheet_entries',    array['lif_timesheet']),
    ('lif_report_meta',          array['lif_deployment_report','lif_costs','lif_timesheet']),
    ('lif_intl_invoices',        array['lif_intl_invoices']),
    ('lif_intl_invoice_counters',array['lif_intl_invoices']),
    ('lif_expenses',             array['lif_expenses']),
    ('lif_expense_counters',     array['lif_expenses']),
    ('allon_invoices',           array['allon_invoices']),
    ('allon_invoice_counters',   array['allon_invoices']),
    ('sales_targets',            array['sales_targets'])
  ) v(t, tools) loop
    if to_regclass('public.' || r.t) is null then raise notice 'table % does not exist — skipped', r.t; continue; end if;
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = r.t loop
      execute format('drop policy %I on public.%I', p.policyname, r.t);
    end loop;
    execute format('alter table public.%I enable row level security', r.t);
    cond := format('(select public.has_any_tool(%L::text[]))', r.tools);
    if r.t like '%counters' then
      execute format('create policy %I on public.%I for select to authenticated using (%s)', r.t || '_r', r.t, cond);
    else
      execute format('create policy %I on public.%I for all to authenticated using (%s) with check (%s)', r.t || '_rw', r.t, cond, cond);
    end if;
  end loop;
end $$;

-- The staff directory: not for paused accounts
drop policy if exists kiru_access on public.team_members;
create policy kiru_access on public.team_members as restrictive for select to authenticated
  using (not coalesce((select a.suspended from public.user_access a where a.user_id = auth.uid()), false) or public.is_admin());

-- 7) The numbering functions skip table rules, so guard the counters they write to.
--    (No check when there is no signed-in web user, i.e. the SQL editor. The Pawahauz survey counter is left
--    out because site engineers use it through the field link without an account.)
create or replace function public.guard_counter() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(auth.jwt() ->> 'role', '') not in ('', 'service_role') and not public.has_tool(tg_argv[0]) then
    raise exception 'You do not have access to this tool';
  end if;
  return new;
end $$;
do $$
declare r record;
begin
  for r in select * from (values
    ('counters','inventory'), ('site_delivery_counters','inventory'), ('invoice_counters','invoices'),
    ('receipt_counters','receipts'), ('site_assessment_counters','site_assessments'), ('ppe_counters','ppe'),
    ('project_site_counters','projects'), ('lif_counters','lif_inventory'), ('lif_expense_counters','lif_expenses'),
    ('lif_intl_invoice_counters','lif_intl_invoices'), ('allon_invoice_counters','allon_invoices')
  ) v(t, tool) loop
    if to_regclass('public.' || r.t) is null then continue; end if;
    execute format('drop trigger if exists kiru_guard on public.%I', r.t);
    execute format('create trigger kiru_guard before insert or update on public.%I for each row execute function public.guard_counter(%L)', r.t, r.tool);
  end loop;
end $$;

-- Receiving / issuing documents changes stock: run these with the caller's own access instead of bypassing it
alter function public.apply_document(uuid)       security invoker;
alter function public.unissue_document(uuid)     security invoker;
alter function public.lif_apply_document(uuid)   security invoker;
alter function public.lif_unissue_document(uuid) security invoker;

-- Taking stock for a project line: same as before, plus the access check
create or replace function public.apply_project_expense_stock(p_expense uuid, p_item uuid, p_qty numeric)
returns numeric language plpgsql security definer set search_path = public as $$
declare e record; avail numeric; left_qty numeric := null;
begin
  if not public.has_tool('projects') then raise exception 'You do not have access to this tool'; end if;
  select * into e from public.project_site_expenses where id = p_expense for update;
  if not found then raise exception 'Expense line not found'; end if;

  if e.item_id is not null and coalesce(e.inv_qty, 0) > 0 then
    update public.items set qty = qty + e.inv_qty, updated_at = now() where id = e.item_id;
  end if;

  if p_item is not null and coalesce(p_qty, 0) > 0 then
    select qty into avail from public.items where id = p_item for update;
    if not found then raise exception 'Inventory item not found'; end if;
    if coalesce(avail, 0) < p_qty then
      raise exception 'Not enough stock: only % in stock', coalesce(avail, 0);   -- rolls back the give-back above too
    end if;
    update public.items set qty = qty - p_qty, updated_at = now() where id = p_item returning qty into left_qty;
    update public.project_site_expenses set item_id = p_item, inv_qty = p_qty where id = p_expense;
  else
    update public.project_site_expenses set item_id = p_item, inv_qty = 0 where id = p_expense;
    if p_item is not null then select qty into left_qty from public.items where id = p_item; end if;
  end if;
  return left_qty;
end $$;

-- 8) What the pages ask for: my own access
create or replace function public.my_access()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'admin',     public.is_admin(),
    'suspended', coalesce(a.suspended, false) and not public.is_admin(),
    'tools',     case when a.suspended then '[]'::jsonb else to_jsonb(coalesce(a.tools, '{}'::text[])) end)
  from (select auth.uid() as uid) me left join public.user_access a on a.user_id = me.uid;
$$;

-- 9) Admin functions. Each one refuses anybody who is not an admin.
create or replace function public.admin_list_users()
returns table (user_id uuid, email text, full_name text, created_at timestamptz, last_sign_in_at timestamptz,
               confirmed boolean, tools text[], suspended boolean, can_assign boolean, is_admin boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Admins only'; end if;
  return query
    select u.id, coalesce(u.email,'')::text, coalesce(t.full_name,'')::text, u.created_at, u.last_sign_in_at,
           u.email_confirmed_at is not null, coalesce(a.tools,'{}'::text[]), coalesce(a.suspended,false), coalesce(t.can_assign,false),
           lower(coalesce(u.email,'')) = 'benokpala@ourkiru.com'
      from auth.users u
      left join public.user_access a  on a.user_id = u.id
      left join public.team_members t on t.user_id = u.id
     order by 3, 2;
end $$;

create or replace function public.admin_save_user(p_user uuid, p_tools text[], p_suspended boolean, p_can_assign boolean)
returns void language plpgsql security definer set search_path = public as $$
declare old_tools text[]; old_susp boolean; old_assign boolean; v_email text; new_tools text[]; c jsonb := '{}'::jsonb; x text[];
begin
  if not public.is_admin() then raise exception 'Admins only'; end if;
  select u.email into v_email from auth.users u where u.id = p_user;
  if v_email is null then raise exception 'This account no longer exists'; end if;
  if p_user = auth.uid() then raise exception 'Your own admin access cannot be changed here'; end if;
  select coalesce(array_agg(distinct k order by k), '{}') into new_tools from unnest(p_tools) k where k <> '';
  select a.tools, a.suspended into old_tools, old_susp from public.user_access a where a.user_id = p_user for update;
  select t.can_assign into old_assign from public.team_members t where t.user_id = p_user;

  insert into public.user_access (user_id, tools, suspended, updated_at) values (p_user, new_tools, coalesce(p_suspended,false), now())
  on conflict (user_id) do update set tools = excluded.tools, suspended = excluded.suspended, updated_at = now();
  update public.team_members set can_assign = coalesce(p_can_assign,false) where user_id = p_user;

  select array_agg(k) into x from unnest(new_tools) k where k <> all (coalesce(old_tools,'{}'));
  if x is not null then c := c || jsonb_build_object('added', x); end if;
  select array_agg(k) into x from unnest(coalesce(old_tools,'{}')) k where k <> all (new_tools);
  if x is not null then c := c || jsonb_build_object('removed', x); end if;
  if coalesce(old_susp,false)   <> coalesce(p_suspended,false)  then c := c || jsonb_build_object('suspended', p_suspended); end if;
  if coalesce(old_assign,false) <> coalesce(p_can_assign,false) then c := c || jsonb_build_object('can_assign', p_can_assign); end if;
  if c <> '{}'::jsonb then
    insert into public.access_log (admin_email, target, changes) values (auth.jwt() ->> 'email', v_email, c);
  end if;
end $$;

create or replace function public.admin_save_defaults(p_tools text[])
returns void language plpgsql security definer set search_path = public as $$
declare old_tools text[]; new_tools text[]; a text[]; r text[];
begin
  if not public.is_admin() then raise exception 'Admins only'; end if;
  select coalesce(array_agg(distinct k order by k), '{}') into new_tools from unnest(p_tools) k where k <> '';
  select d.tools into old_tools from public.access_defaults d;
  insert into public.access_defaults (id, tools) values (true, new_tools) on conflict (id) do update set tools = excluded.tools;
  select array_agg(k) into a from unnest(new_tools) k where k <> all (coalesce(old_tools,'{}'));
  select array_agg(k) into r from unnest(coalesce(old_tools,'{}')) k where k <> all (new_tools);
  if a is not null or r is not null then
    insert into public.access_log (admin_email, target, changes)
    values (auth.jwt() ->> 'email', 'New members', jsonb_strip_nulls(jsonb_build_object('added', a, 'removed', r)));
  end if;
end $$;

revoke all on function public.my_access()                                      from public, anon;
revoke all on function public.admin_list_users()                               from public, anon;
revoke all on function public.admin_save_user(uuid, text[], boolean, boolean)  from public, anon;
revoke all on function public.admin_save_defaults(text[])                      from public, anon;
grant execute on function public.my_access()                                     to authenticated;
grant execute on function public.admin_list_users()                              to authenticated;
grant execute on function public.admin_save_user(uuid, text[], boolean, boolean) to authenticated;
grant execute on function public.admin_save_defaults(text[])                     to authenticated;

-- Display names (home page greeting, task lists, admin dashboard). The team directory follows automatically.
update auth.users set raw_user_meta_data = coalesce(raw_user_meta_data,'{}'::jsonb)
  || jsonb_build_object('first_name','Benedict','last_name','Okpala','full_name','Benedict Okpala')
where lower(email) = 'benokpala@ourkiru.com';
update auth.users set raw_user_meta_data = coalesce(raw_user_meta_data,'{}'::jsonb)
  || jsonb_build_object('first_name','Abayomi','last_name','Cole','full_name','Abayomi Cole')
where lower(email) = 'cole@ourkiru.com';

-- Check: everyone's starting access
select u.email, cardinality(a.tools) as tools, a.suspended, a.tools as tool_list
  from public.user_access a join auth.users u on u.id = a.user_id order by u.email;

-- >>> add_cash_requests_payroll_expenses.sql (same content)
-- ============================================================
-- CASH REQUESTS, PAYROLL AND OPERATING EXPENSES
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- Run add_admin_dashboard.sql BEFORE this one.
--
-- * Cash requests (cash requisition / expense reimbursement): switched on for everybody.
--   People see their own requests. The approvers see all of them, and either one can approve, decline or mark as paid.
-- * Operating expenses: starts with Benedict Okpala and Abayomi Cole. Anyone else given it sees only what they recorded.
-- * Payroll: starts with the admin only.
-- Change who has them in the admin dashboard. Re-running this file never changes access you have set.
-- ============================================================
do $$ begin
  if to_regprocedure('public.has_tool(text)') is null then
    raise exception 'Run add_admin_dashboard.sql first, then run this file again.';
  end if;
  -- first run only: switch the tools on
  if to_regclass('public.cash_requests') is null then
    update public.access_defaults set tools = tools || '{requests}'::text[] where not tools @> '{requests}';
    update public.user_access     set tools = tools || '{requests}'::text[] where not tools @> '{requests}';
    update public.user_access a   set tools = a.tools || '{expenses}'::text[]
      from auth.users u where u.id = a.user_id and not a.tools @> '{expenses}'
       and lower(u.email) in ('benokpala@ourkiru.com','cole@ourkiru.com');
  end if;
end $$;

-- Who approves cash requests. To change it: edit the emails and re-run this file.
create or replace function public.is_finance_approver()
returns boolean language sql stable security definer set search_path = public as $$
  select lower(coalesce(auth.jwt() ->> 'email', '')) in ('benokpala@ourkiru.com','cole@ourkiru.com')
     and (public.is_admin() or not coalesce((select a.suspended from public.user_access a where a.user_id = auth.uid()), false));
$$;

create or replace function public.my_display_name()
returns text language sql stable security definer set search_path = public as $$
  select coalesce((select nullif(trim(t.full_name), '') from public.team_members t where t.user_id = auth.uid()),
                  split_part(coalesce(auth.jwt() ->> 'email', ''), '@', 1));
$$;

-- Attached receipts: up to 5 pictures or PDFs, about 12 MB in all
create or replace function public.receipts_ok(r jsonb)
returns boolean language sql immutable as $$
  select case when jsonb_typeof(r) <> 'array' then false
    else jsonb_array_length(r) <= 5 and length(r::text) < 12500000
     and not exists (select 1 from jsonb_array_elements(r) x
                      where coalesce(x ->> 'data', '') !~ '^data:(image/(jpeg|png|webp)|application/pdf);base64,[A-Za-z0-9+/=]+$') end;
$$;

-- ---------- 1) Cash requests ----------
create sequence if not exists public.cash_request_seq;
create table if not exists public.cash_requests (
  id              uuid primary key default gen_random_uuid(),
  ref             text not null unique,
  kind            text not null check (kind in ('Cash Requisition','Expense Reimbursement')),
  status          text not null default 'Pending' check (status in ('Pending','Approved','Paid','Declined','Cancelled')),
  requester_id    uuid references auth.users(id) on delete set null,
  requester_name  text not null default '',
  amount          numeric(14,2) not null check (amount > 0),
  category        text not null default 'Other',
  purpose         text not null check (trim(purpose) <> ''),
  project         text not null default '',
  on_date         date,                       -- requisition: needed by; reimbursement: date spent
  pay_to          text not null default '',   -- bank, account number, account name
  receipts        jsonb not null default '[]'::jsonb check (public.receipts_ok(receipts)),
  receipt_count   integer generated always as (jsonb_array_length(receipts)) stored,
  submitted_at    timestamptz not null default now(),
  decided_by      text not null default '',
  decided_at      timestamptz,
  decision_note   text not null default '',
  paid_by         text not null default '',
  paid_at         timestamptz,
  paid_on         date,
  pay_method      text not null default '',
  pay_ref         text not null default '',
  seen_at         timestamptz,                -- when the requester acknowledged the latest decision
  created_at      timestamptz not null default now()
);
create index if not exists cash_requests_status_idx    on public.cash_requests (status, submitted_at desc);
create index if not exists cash_requests_requester_idx on public.cash_requests (requester_id);

-- There are no insert or update rules: requests only change through the functions below.
alter table public.cash_requests enable row level security;
drop policy if exists cash_requests_read   on public.cash_requests;
drop policy if exists cash_requests_delete on public.cash_requests;
create policy cash_requests_read on public.cash_requests for select to authenticated
  using ((select public.has_tool('requests')) and (requester_id = auth.uid() or (select public.is_finance_approver())));
create policy cash_requests_delete on public.cash_requests for delete to authenticated using ((select public.is_admin()));

-- ---------- 2) Operating expenses ----------
create sequence if not exists public.operating_expense_seq;
create table if not exists public.operating_expenses (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null unique,
  expense_date   date not null default current_date,
  category       text not null default 'Other',
  description    text not null check (trim(description) <> ''),
  amount         numeric(14,2) not null check (amount > 0),
  spent_by       text not null default '',
  project        text not null default '',
  pay_method     text not null default '',
  receipts       jsonb not null default '[]'::jsonb check (public.receipts_ok(receipts)),
  receipt_count  integer generated always as (jsonb_array_length(receipts)) stored,
  request_id     uuid unique references public.cash_requests(id) on delete cascade,   -- recorded from a paid cash request
  request_ref    text not null default '',
  created_by_id  uuid references auth.users(id) on delete set null,
  created_by     text not null default '',
  created_at     timestamptz not null default now(),
  updated_by     text not null default '',
  updated_at     timestamptz not null default now()
);
create index if not exists operating_expenses_date_idx on public.operating_expenses (expense_date desc);

alter table public.operating_expenses enable row level security;
drop policy if exists operating_expenses_read   on public.operating_expenses;
drop policy if exists operating_expenses_insert on public.operating_expenses;
drop policy if exists operating_expenses_update on public.operating_expenses;
drop policy if exists operating_expenses_delete on public.operating_expenses;
create policy operating_expenses_read on public.operating_expenses for select to authenticated
  using ((select public.has_tool('expenses')) and (created_by_id = auth.uid() or (select public.is_finance_approver())));
create policy operating_expenses_insert on public.operating_expenses for insert to authenticated
  with check ((select public.has_tool('expenses')) and created_by_id = auth.uid() and request_id is null);
create policy operating_expenses_update on public.operating_expenses for update to authenticated
  using ((select public.has_tool('expenses')) and (created_by_id = auth.uid() or (select public.is_finance_approver())));
create policy operating_expenses_delete on public.operating_expenses for delete to authenticated using ((select public.is_admin()));

-- ---------- 3) Payroll ----------
create sequence if not exists public.staff_payment_seq;
create table if not exists public.staff_payments (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null unique,
  pay_date       date not null default current_date,
  staff_name     text not null check (trim(staff_name) <> ''),
  staff_type     text not null check (staff_type in ('Full-time','Contract')),
  pay_type       text not null check (pay_type in ('Monthly salary','Contract fee','Commission','One-off fee','Bonus','Allowance','Other')),
  period         text not null default '' check (period = '' or period ~ '^\d{4}-(0[1-9]|1[0-2])$'),   -- the month it is for
  amount         numeric(14,2) not null check (amount > 0),
  pay_method     text not null default '',
  pay_ref        text not null default '',
  note           text not null default '',
  created_by_id  uuid references auth.users(id) on delete set null,
  created_by     text not null default '',
  created_at     timestamptz not null default now(),
  updated_by     text not null default '',
  updated_at     timestamptz not null default now()
);
create index if not exists staff_payments_date_idx on public.staff_payments (pay_date desc);

alter table public.staff_payments enable row level security;
drop policy if exists staff_payments_read   on public.staff_payments;
drop policy if exists staff_payments_insert on public.staff_payments;
drop policy if exists staff_payments_update on public.staff_payments;
drop policy if exists staff_payments_delete on public.staff_payments;
create policy staff_payments_read   on public.staff_payments for select to authenticated using ((select public.has_tool('payroll')));
create policy staff_payments_insert on public.staff_payments for insert to authenticated with check ((select public.has_tool('payroll')));
create policy staff_payments_update on public.staff_payments for update to authenticated using ((select public.has_tool('payroll')));
create policy staff_payments_delete on public.staff_payments for delete to authenticated using ((select public.is_admin()));

-- Numbers and "who recorded it" are filled in by the database, so they cannot be faked from a browser
create or replace function public.finance_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
declare n bigint;
begin
  if tg_op = 'INSERT' then
    n := nextval(tg_argv[1]::regclass);
    new.ref := tg_argv[0] || lpad(n::text, greatest(4, length(n::text)), '0');
    new.created_by_id := auth.uid();
    new.created_by := public.my_display_name();
    new.created_at := now();
  else
    new.ref := old.ref;
    if new.created_by_id is not null then new.created_by_id := old.created_by_id; end if;   -- cleared when that account is deleted
    new.created_by := old.created_by;
    new.created_at := old.created_at;
    if tg_table_name = 'operating_expenses' then
      new.request_id := old.request_id;
      new.request_ref := old.request_ref;
      if old.request_id is not null then new.amount := old.amount; end if;   -- always the amount that was paid
    end if;
  end if;
  new.updated_by := public.my_display_name();
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists finance_stamp on public.operating_expenses;
drop trigger if exists finance_stamp on public.staff_payments;
create trigger finance_stamp before insert or update on public.operating_expenses
  for each row execute function public.finance_stamp('EXP-', 'public.operating_expense_seq');
create trigger finance_stamp before insert or update on public.staff_payments
  for each row execute function public.finance_stamp('PAY-', 'public.staff_payment_seq');

-- ---------- 4) What people can do with a request ----------
-- Send a new request, or change your own while it is still waiting (or was declined: it is then sent again)
create or replace function public.save_cash_request(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid := nullif(p ->> 'id', '')::uuid; r public.cash_requests; n bigint;
begin
  if not public.has_tool('requests') then raise exception 'You do not have access to this tool'; end if;
  if v_id is null then
    n := nextval('public.cash_request_seq');
    insert into public.cash_requests (ref, kind, requester_id, requester_name, amount, category, purpose, project, on_date, pay_to, receipts)
    values ('REQ-' || lpad(n::text, greatest(4, length(n::text)), '0'), p ->> 'kind', auth.uid(), public.my_display_name(),
            (p ->> 'amount')::numeric, coalesce(nullif(p ->> 'category', ''), 'Other'), trim(p ->> 'purpose'), trim(coalesce(p ->> 'project', '')),
            nullif(p ->> 'on_date', '')::date, trim(coalesce(p ->> 'pay_to', '')), coalesce(p -> 'receipts', '[]'::jsonb))
    returning id into v_id;
    return v_id;
  end if;
  select * into r from public.cash_requests where id = v_id for update;
  if not found or r.requester_id is distinct from auth.uid() then raise exception 'This is not your request'; end if;
  if r.status not in ('Pending','Declined') then raise exception 'This request is already %, so it can no longer be changed', lower(r.status); end if;
  update public.cash_requests set
    kind = p ->> 'kind', amount = (p ->> 'amount')::numeric, category = coalesce(nullif(p ->> 'category', ''), 'Other'),
    purpose = trim(p ->> 'purpose'), project = trim(coalesce(p ->> 'project', '')), on_date = nullif(p ->> 'on_date', '')::date,
    pay_to = trim(coalesce(p ->> 'pay_to', '')), receipts = coalesce(p -> 'receipts', r.receipts),
    status = 'Pending', submitted_at = now(), decided_by = '', decided_at = null, decision_note = '', seen_at = null
  where id = v_id;
  return v_id;
end $$;

create or replace function public.cancel_cash_request(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r public.cash_requests;
begin
  select * into r from public.cash_requests where id = p_id for update;
  if not found or r.requester_id is distinct from auth.uid() or not public.has_tool('requests') then raise exception 'This is not your request'; end if;
  if r.status <> 'Pending' then raise exception 'This request is already %, so it can no longer be cancelled', lower(r.status); end if;
  update public.cash_requests set status = 'Cancelled' where id = p_id;
end $$;

-- Approvers only. p_action: approve | pay | decline. "pay" on a waiting request approves it at the same time.
-- p_seen_at is the submitted_at the approver was looking at: if the request was changed since, nothing happens.
create or replace function public.decide_cash_request(p_id uuid, p_action text, p_seen_at timestamptz, p_note text default '',
  p_paid_on date default null, p_method text default '', p_pay_ref text default '', p_add_expense boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare r public.cash_requests; me text := public.my_display_name();
begin
  if not public.is_finance_approver() then raise exception 'Only the approvers can do this'; end if;
  select * into r from public.cash_requests where id = p_id for update;
  if not found then raise exception 'This request no longer exists'; end if;
  if r.submitted_at is distinct from p_seen_at then raise exception 'This request was changed after you opened it. Check it again first.'; end if;

  if p_action = 'approve' and r.status = 'Pending' then
    update public.cash_requests set status = 'Approved', decided_by = me, decided_at = now(), decision_note = trim(coalesce(p_note, '')) where id = p_id;
  elsif p_action = 'decline' and r.status in ('Pending','Approved') then
    if trim(coalesce(p_note, '')) = '' then raise exception 'Give a reason for declining'; end if;
    update public.cash_requests set status = 'Declined', decided_by = me, decided_at = now(), decision_note = trim(p_note) where id = p_id;
  elsif p_action = 'pay' and r.status in ('Pending','Approved') then
    update public.cash_requests set status = 'Paid', paid_by = me, paid_at = now(), paid_on = coalesce(p_paid_on, current_date),
      pay_method = trim(coalesce(p_method, '')), pay_ref = trim(coalesce(p_pay_ref, '')),
      decided_by = case when r.status = 'Pending' then me else r.decided_by end,
      decided_at = case when r.status = 'Pending' then now() else r.decided_at end
    where id = p_id;
    if p_add_expense then
      insert into public.operating_expenses (ref, expense_date, category, description, amount, spent_by, project, pay_method, receipts, request_id, request_ref)
      values ('', case when r.kind = 'Expense Reimbursement' then coalesce(r.on_date, p_paid_on, current_date) else coalesce(p_paid_on, current_date) end,
              r.category, r.purpose, r.amount, r.requester_name, r.project, trim(coalesce(p_method, '')), r.receipts, r.id, r.ref)
      on conflict (request_id) do nothing;
    end if;
  else
    raise exception 'This request is already %', lower(r.status) || case when r.status in ('Approved','Declined') and r.decided_by <> '' then ' by ' || r.decided_by
      when r.status = 'Paid' and r.paid_by <> '' then ', marked by ' || r.paid_by else '' end;
  end if;
  -- the requester is told about it, unless they did it themselves
  update public.cash_requests set seen_at = case when requester_id = auth.uid() then now() end where id = p_id;
end $$;

create or replace function public.ack_cash_requests(p_ids uuid[])
returns void language sql security definer set search_path = public as $$
  update public.cash_requests set seen_at = now() where id = any(p_ids) and requester_id = auth.uid() and seen_at is null;
$$;

do $$ declare f text; begin
  foreach f in array array['is_finance_approver()','my_display_name()','save_cash_request(jsonb)','cancel_cash_request(uuid)',
    'decide_cash_request(uuid,text,timestamptz,text,date,text,text,boolean)','ack_cash_requests(uuid[])'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

-- ---------- 5) Live updates (this is what makes the alerts immediate) ----------
do $$ declare t text; begin
  foreach t in array array['cash_requests','operating_expenses','staff_payments'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- Check: who has the new tools
select u.email, a.tools @> '{requests}' as cash_requests, a.tools @> '{expenses}' as operating_expenses,
       a.tools @> '{payroll}' or lower(u.email) = 'benokpala@ourkiru.com' as payroll
  from public.user_access a join auth.users u on u.id = a.user_id order by u.email;

-- >>> add_recruitment.sql (same content)
-- ============================================================
-- RECRUITMENT: open roles, application forms, applicants and interviews
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- Run add_admin_dashboard.sql and add_cash_requests_payroll_expenses.sql BEFORE this one.
--
-- * Starts with Benedict Okpala and Abayomi Cole. Switch it on for others in the admin dashboard.
-- * Applicants have no account. They can only read open roles and send one application per role:
--   the tables and the CVs stay closed to anyone without the Recruitment tool.
-- * CVs are kept in a private Supabase Storage bucket (job-cvs), not in the database.
-- * Adds the Solar Engineer, Social Media Sales Executive and Sales Manager roles, open for applications.
-- ============================================================
do $$ begin
  if to_regprocedure('public.has_tool(text)') is null or to_regprocedure('public.my_display_name()') is null then
    raise exception 'Run add_admin_dashboard.sql and add_cash_requests_payroll_expenses.sql first, then run this file again.';
  end if;
  -- first run only: switch the tool on
  if to_regclass('public.job_roles') is null then
    update public.user_access a set tools = a.tools || '{recruitment}'::text[]
      from auth.users u where u.id = a.user_id and not a.tools @> '{recruitment}'
       and lower(u.email) in ('benokpala@ourkiru.com','cole@ourkiru.com');
  end if;
end $$;

-- Extra questions on a form: [{id, type, label, required, options}]
-- type: text | long | number | link | yesno | one (choose one) | many (choose any) | rating (rate yourself on each option)
create or replace function public.job_questions_ok(q jsonb)
returns boolean language sql immutable as $$
  select case when jsonb_typeof(q) is distinct from 'array' then false
    else jsonb_array_length(q) <= 25
     and (select count(distinct x ->> 'id') from jsonb_array_elements(q) x) = jsonb_array_length(q)
     and not exists (select 1 from jsonb_array_elements(q) x where
           coalesce(x ->> 'id', '') = '' or trim(coalesce(x ->> 'label', '')) = '' or length(x ->> 'label') > 300
        or coalesce(x ->> 'type', '') not in ('text','long','number','link','yesno','one','many','rating')
        or case when x ->> 'type' in ('one','many','rating')
             then jsonb_typeof(x -> 'options') is distinct from 'array' or jsonb_array_length(x -> 'options') not between 1 and 20 else false end) end;
$$;

-- ---------- 1) Tables ----------
create table if not exists public.job_roles (
  id               uuid primary key default gen_random_uuid(),
  slug             text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),   -- the end of the application link
  title            text not null check (trim(title) <> ''),
  status           text not null default 'Draft' check (status in ('Draft','Open','Closed')),
  engagement       text not null default '',
  compensation     text not null default '',
  pay_note         text not null default '',
  overview         text not null default '',
  responsibilities text[] not null default '{}',
  requirements     text[] not null default '{}',
  questions        jsonb not null default '[]'::jsonb check (public.job_questions_ok(questions)),
  cv_mode          text not null default 'required' check (cv_mode in ('required','optional','none')),
  closes_on        date,                                  -- last day to apply; empty = until closed by hand
  created_by       text not null default '',
  created_at       timestamptz not null default now(),
  updated_by       text not null default '',
  updated_at       timestamptz not null default now()
);

create sequence if not exists public.job_application_seq;
create table if not exists public.job_applications (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null unique,
  role_id        uuid not null references public.job_roles(id) on delete restrict,   -- a role with applications can be closed, not deleted
  stage          text not null default 'New' check (stage in ('New','Shortlisted','Interview','Offer','Hired','Not selected')),
  score          integer check (score between 1 and 5),
  full_name      text not null,
  email          text not null,
  phone          text not null,
  location       text not null default '',
  qualification  text not null default '',
  course         text not null default '',
  school         text not null default '',
  years          integer not null default 0 check (years between 0 and 60),
  current_job    text not null default '',
  answers        jsonb not null default '[]'::jsonb,       -- [{type, label, a}] with the questions as they were when sent
  cv_path        text unique,
  cv_name        text not null default '',
  cv_at          timestamptz,                              -- when the CV file arrived
  created_at     timestamptz not null default now()
);
alter table public.job_applications add column if not exists date_of_birth date;   -- empty on applications sent before this was asked
create unique index if not exists job_applications_once_idx on public.job_applications (role_id, lower(email));
create index if not exists job_applications_date_idx on public.job_applications (created_at desc);

create table if not exists public.job_application_log (
  id             bigint generated always as identity primary key,
  application_id uuid not null references public.job_applications(id) on delete cascade,
  at             timestamptz not null default now(),
  by_name        text not null default '',
  kind           text not null check (kind in ('note','change')),
  body           text not null
);
create index if not exists job_application_log_idx on public.job_application_log (application_id, id);

create table if not exists public.job_interviews (
  id             uuid primary key default gen_random_uuid(),
  application_id uuid not null references public.job_applications(id) on delete cascade,
  starts_at      timestamptz not null,
  minutes        integer not null default 30 check (minutes between 5 and 480),
  mode           text not null check (mode in ('In person','Video call','Phone call')),
  place          text not null default '',                 -- address or meeting link
  interviewers   text not null default '',
  status         text not null default 'Booked' check (status in ('Booked','Done','Did not attend','Cancelled')),
  feedback       text not null default '',
  booked_by      text not null default '',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists job_interviews_time_idx on public.job_interviews (starts_at);
create index if not exists job_interviews_app_idx  on public.job_interviews (application_id);

-- ---------- 2) Rules ----------
-- Applications, notes and interviews have no insert or update rules: they only change through the functions below.
alter table public.job_roles           enable row level security;
alter table public.job_applications    enable row level security;
alter table public.job_application_log enable row level security;
alter table public.job_interviews      enable row level security;
drop policy if exists job_roles_rw            on public.job_roles;
drop policy if exists job_applications_read   on public.job_applications;
drop policy if exists job_applications_delete on public.job_applications;
drop policy if exists job_application_log_read on public.job_application_log;
drop policy if exists job_interviews_read     on public.job_interviews;
create policy job_roles_rw on public.job_roles for all to authenticated
  using ((select public.has_tool('recruitment'))) with check ((select public.has_tool('recruitment')));
create policy job_applications_read     on public.job_applications    for select to authenticated using ((select public.has_tool('recruitment')));
create policy job_applications_delete   on public.job_applications    for delete to authenticated using ((select public.is_admin()));
create policy job_application_log_read  on public.job_application_log for select to authenticated using ((select public.has_tool('recruitment')));
create policy job_interviews_read       on public.job_interviews      for select to authenticated using ((select public.has_tool('recruitment')));

create or replace function public.job_role_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.created_by := public.my_display_name(); new.created_at := clock_timestamp();
  else new.created_by := old.created_by; new.created_at := old.created_at; end if;
  new.updated_by := public.my_display_name(); new.updated_at := now();
  return new;
end $$;
drop trigger if exists job_role_stamp on public.job_roles;
create trigger job_role_stamp before insert or update on public.job_roles for each row execute function public.job_role_stamp();

-- ---------- 3) What applicants can do (no account needed) ----------
create or replace function public.job_is_open(r public.job_roles)
returns boolean language sql stable as $$
  select r.status = 'Open' and (r.closes_on is null or r.closes_on >= (now() at time zone 'Africa/Lagos')::date);
$$;

create or replace function public.open_jobs()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('slug', r.slug, 'title', r.title, 'engagement', r.engagement, 'compensation', r.compensation,
                                               'overview', r.overview, 'closes_on', r.closes_on) order by r.created_at), '[]'::jsonb)
    from public.job_roles r where public.job_is_open(r);
$$;

-- One role with its form. A closed role gives only its title; a draft is shown only to people with the Recruitment tool (preview).
create or replace function public.open_job(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case
    when public.job_is_open(r) or public.has_tool('recruitment') then
      jsonb_build_object('open', public.job_is_open(r), 'slug', r.slug, 'title', r.title, 'engagement', r.engagement, 'compensation', r.compensation,
        'pay_note', r.pay_note, 'overview', r.overview, 'responsibilities', r.responsibilities, 'requirements', r.requirements,
        'questions', r.questions, 'cv_mode', r.cv_mode, 'closes_on', r.closes_on, 'dob', true)
    when r.status <> 'Draft' then jsonb_build_object('open', false, 'title', r.title) end
  from public.job_roles r where r.slug = lower(trim(p_slug));
$$;

-- Send an application. Gives back its number and the one place its CV may be uploaded to.
create or replace function public.submit_job_application(p_slug text, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r public.job_roles; q jsonb; a jsonb; v text; opts jsonb; given jsonb; res jsonb := '[]'::jsonb; n bigint; v_path text; v_ref text; v_years text; v_dob date;
  ext text := lower(coalesce(p ->> 'cv_ext', ''));
  f_name text := trim(coalesce(p ->> 'full_name', '')); f_mail text := lower(trim(coalesce(p ->> 'email', ''))); f_phone text := trim(coalesce(p ->> 'phone', ''));
begin
  if p is null or length(p::text) > 60000 then raise exception 'The application is too long'; end if;
  select * into r from public.job_roles where slug = lower(trim(p_slug));
  if not found or not public.job_is_open(r) then raise exception 'This role is no longer taking applications'; end if;

  if length(f_name) not between 3 and 120 then raise exception 'Enter your full name'; end if;
  if f_mail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(f_mail) > 200 then raise exception 'Enter a valid email address'; end if;
  if length(regexp_replace(f_phone, '\D', '', 'g')) not between 7 and 15 or length(f_phone) > 30 then raise exception 'Enter a valid phone number'; end if;
  begin v_dob := (p ->> 'date_of_birth')::date; exception when others then v_dob := null; end;
  if v_dob is null or v_dob < current_date - interval '91 years' or v_dob > current_date - interval '15 years' + interval '1 day' then raise exception 'Enter your date of birth'; end if;
  if trim(coalesce(p ->> 'location', '')) = '' then raise exception 'Enter where you live'; end if;
  if trim(coalesce(p ->> 'qualification', '')) = '' then raise exception 'Choose your highest qualification'; end if;
  if trim(coalesce(p ->> 'course', '')) = '' then raise exception 'Enter your course of study, or None'; end if;
  if trim(coalesce(p ->> 'school', '')) = '' then raise exception 'Enter the school you attended'; end if;
  if trim(coalesce(p ->> 'current_job', '')) = '' then raise exception 'Enter your current or last job, or None'; end if;
  v_years := trim(coalesce(p ->> 'years', ''));
  if v_years !~ '^\d{1,2}$' or v_years::int > 60 then raise exception 'Enter your years of experience'; end if;

  if exists (select 1 from public.job_applications where role_id = r.id and lower(email) = f_mail) then
    raise exception 'An application with this email address has already been sent for this role'; end if;
  if (select count(*) from public.job_applications where role_id = r.id and created_at > now() - interval '1 hour') >= 300 then
    raise exception 'Too many applications are coming in right now. Please try again in an hour.'; end if;

  given := case when jsonb_typeof(p -> 'answers') = 'object' then p -> 'answers' else '{}'::jsonb end;
  for q in select x from jsonb_array_elements(r.questions) x loop
    a := given -> (q ->> 'id'); opts := coalesce(q -> 'options', '[]'::jsonb);
    if q ->> 'type' = 'many' then
      if a is null or jsonb_typeof(a) <> 'array' then a := '[]'::jsonb; end if;
      if not opts @> a then raise exception 'This form was updated. Reload the page and check your answers.'; end if;
      if jsonb_array_length(a) = 0 then a := null; end if;
    elsif q ->> 'type' = 'rating' then
      if a is null or jsonb_typeof(a) <> 'object' then a := '{}'::jsonb; end if;
      select jsonb_agg(jsonb_build_object('item', o, 'level', a -> (o #>> '{}')) order by i) filter (where a ->> (o #>> '{}') in ('None','Basic','Good','Expert'))
        into a from jsonb_array_elements(opts) with ordinality z(o, i);
      if coalesce((q ->> 'required')::boolean, false) and coalesce(jsonb_array_length(a), 0) < jsonb_array_length(opts) then a := null; end if;
    else
      v := trim(coalesce(a #>> '{}', ''));
      if length(v) > (case q ->> 'type' when 'long' then 3000 when 'link' then 500 else 300 end) then raise exception 'This answer is too long: %', q ->> 'label'; end if;
      if v <> '' and q ->> 'type' = 'number' and v !~ '^\d{1,12}(\.\d{1,2})?$' then raise exception 'Enter a number for: %', q ->> 'label'; end if;
      if v <> '' and q ->> 'type' = 'link' and v !~* '^https?://[^\s/]+\.[^\s]+$' then raise exception 'Paste a full link for: %', q ->> 'label'; end if;
      if v <> '' and ((q ->> 'type' = 'yesno' and v not in ('Yes','No')) or (q ->> 'type' = 'one' and not opts ? v)) then
        raise exception 'This form was updated. Reload the page and check your answers.'; end if;
      a := case when v = '' then null else to_jsonb(v) end;
    end if;
    if a is null and coalesce((q ->> 'required')::boolean, false) then raise exception 'Please answer: %', q ->> 'label'; end if;
    res := res || jsonb_build_array(jsonb_build_object('type', q ->> 'type', 'label', q ->> 'label', 'a', a));
  end loop;

  if r.cv_mode = 'none' then ext := ''; end if;
  if ext = '' and r.cv_mode = 'required' then raise exception 'Attach your CV'; end if;
  if ext <> '' then
    if ext not in ('pdf','doc','docx','jpg','png') then raise exception 'The CV must be a PDF, Word document or photo'; end if;
    v_path := r.slug || '/' || gen_random_uuid() || '.' || ext;
  end if;

  n := nextval('public.job_application_seq');
  v_ref := 'APP-' || lpad(n::text, greatest(4, length(n::text)), '0');
  begin
    insert into public.job_applications (ref, role_id, full_name, email, phone, date_of_birth, location, qualification, course, school, years, current_job, answers, cv_path, cv_name)
    values (v_ref, r.id, f_name, f_mail, f_phone, v_dob, left(trim(p ->> 'location'), 150), left(trim(p ->> 'qualification'), 100), left(trim(coalesce(p ->> 'course', '')), 150),
            left(trim(coalesce(p ->> 'school', '')), 150), v_years::int, left(trim(coalesce(p ->> 'current_job', '')), 200), res, v_path, left(coalesce(p ->> 'cv_name', ''), 150));
  exception when unique_violation then raise exception 'An application with this email address has already been sent for this role';
  end;
  return jsonb_build_object('ref', v_ref, 'cv_path', v_path);
end $$;

-- A file is accepted only at the path given to an application whose CV has not arrived yet
create or replace function public.job_cv_expected(p_path text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.job_applications where cv_path = p_path and cv_at is null and created_at > now() - interval '7 days');
$$;
create or replace function public.job_cv_received(p_path text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from storage.objects where bucket_id = 'job-cvs' and name = p_path) then
    update public.job_applications set cv_at = now() where cv_path = p_path and cv_at is null;
    return true;
  end if;
  return false;
end $$;

-- ---------- 4) What the recruiting team can do ----------
create or replace function public.review_job_application(p_id uuid, p_stage text default null, p_score integer default null, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare r public.job_applications; me text := public.my_display_name();
begin
  if not public.has_tool('recruitment') then raise exception 'You do not have access to this tool'; end if;
  select * into r from public.job_applications where id = p_id for update;
  if not found then raise exception 'This application no longer exists'; end if;
  if p_stage is not null and p_stage <> r.stage then
    update public.job_applications set stage = p_stage where id = p_id;
    insert into public.job_application_log (application_id, by_name, kind, body) values (p_id, me, 'change', 'Moved from ' || r.stage || ' to ' || p_stage);
  end if;
  if p_score is not null then update public.job_applications set score = nullif(p_score, 0) where id = p_id; end if;
  if trim(coalesce(p_note, '')) <> '' then
    insert into public.job_application_log (application_id, by_name, kind, body) values (p_id, me, 'note', left(trim(p_note), 3000));
  end if;
end $$;

-- Book an interview, or change one (id given). Booking moves a New or Shortlisted applicant to Interview.
create or replace function public.save_job_interview(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid := nullif(p ->> 'id', '')::uuid; i public.job_interviews; app public.job_applications; me text := public.my_display_name();
  t timestamptz := (p ->> 'starts_at')::timestamptz; w text;
begin
  if not public.has_tool('recruitment') then raise exception 'You do not have access to this tool'; end if;
  w := to_char(t at time zone 'Africa/Lagos', 'FMDD Mon YYYY, HH24:MI');
  if v_id is null then
    select * into app from public.job_applications where id = (p ->> 'application_id')::uuid for update;
    if not found then raise exception 'This application no longer exists'; end if;
    insert into public.job_interviews (application_id, starts_at, minutes, mode, place, interviewers, booked_by)
    values (app.id, t, (p ->> 'minutes')::int, p ->> 'mode', trim(coalesce(p ->> 'place', '')), trim(coalesce(p ->> 'interviewers', '')), me) returning id into v_id;
    insert into public.job_application_log (application_id, by_name, kind, body) values (app.id, me, 'change', 'Interview booked for ' || w);
    if app.stage in ('New','Shortlisted') then update public.job_applications set stage = 'Interview' where id = app.id; end if;
    return v_id;
  end if;
  select * into i from public.job_interviews where id = v_id for update;
  if not found then raise exception 'This interview no longer exists'; end if;
  update public.job_interviews set starts_at = t, minutes = (p ->> 'minutes')::int, mode = p ->> 'mode', place = trim(coalesce(p ->> 'place', '')),
    interviewers = trim(coalesce(p ->> 'interviewers', '')), status = p ->> 'status', feedback = trim(coalesce(p ->> 'feedback', '')), updated_at = now() where id = v_id;
  if t <> i.starts_at then
    insert into public.job_application_log (application_id, by_name, kind, body) values (i.application_id, me, 'change', 'Interview moved to ' || w); end if;
  if p ->> 'status' <> i.status then
    insert into public.job_application_log (application_id, by_name, kind, body) values (i.application_id, me, 'change', 'Interview of ' || w || ': ' || lower(p ->> 'status')); end if;
  return v_id;
end $$;

do $$ declare f text; begin
  foreach f in array array['open_jobs()','open_job(text)','submit_job_application(text,jsonb)','job_cv_expected(text)','job_cv_received(text)'] loop
    execute 'revoke all on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to anon, authenticated';
  end loop;
  foreach f in array array['review_job_application(uuid,text,integer,text)','save_job_interview(jsonb)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

-- ---------- 5) CV storage: private, 2 MB a file ----------
do $$ begin
  if to_regclass('storage.buckets') is null then raise notice 'No storage here, CVs skipped'; return; end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('job-cvs', 'job-cvs', false, 2097152, array['application/pdf','application/msword',
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document','image/jpeg','image/png'])
  on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
  drop policy if exists job_cvs_upload on storage.objects;
  drop policy if exists job_cvs_read   on storage.objects;
  drop policy if exists job_cvs_delete on storage.objects;
  create policy job_cvs_upload on storage.objects for insert to anon, authenticated with check (bucket_id = 'job-cvs' and public.job_cv_expected(name));
  create policy job_cvs_read   on storage.objects for select to authenticated using (bucket_id = 'job-cvs' and (select public.has_tool('recruitment')));
  create policy job_cvs_delete on storage.objects for delete to authenticated using (bucket_id = 'job-cvs' and (select public.is_admin()));
end $$;

-- ---------- 6) Live updates ----------
do $$ declare t text; begin
  foreach t in array array['job_roles','job_applications','job_interviews'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------- 7) The first roles ----------
insert into public.job_roles (slug, title, status, engagement, compensation, pay_note, overview, responsibilities, requirements, questions)
select 'solar-engineer', 'Solar Engineer', 'Open', 'Full-time, on-site', '₦400,000–₦500,000', 'Based on experience and skill level',
  'Lead solar installations and coordinate the engineering installers and logistics teams to deliver safe, high-quality projects on schedule.',
  array['Lead site assessments, installation planning, work schedules and resource allocation.',
        'Manage and supervise field engineers and installers throughout project execution.',
        'Coordinate equipment movement, site logistics and material readiness for each job.',
        'Oversee system installation, testing, commissioning and customer handover.',
        'Resolve site-level technical issues and enforce electrical safety and quality standards.',
        'Track project progress, manage site documentation and report delivery issues promptly.'],
  array['Degree/HND in Electrical/Electronics Engineering or a related discipline.',
        'Proven hands-on experience installing solar PV, inverters and lithium batteries.',
        'Experience leading installation teams and coordinating equipment logistics.',
        'Strong system-sizing, troubleshooting, electrical protection and safety knowledge.'],
  $q$[
    {"id":"installed","type":"many","required":true,"label":"Which of these have you installed yourself?","options":["Solar panels","Inverters","Lithium batteries","None of these yet"]},
    {"id":"largest","type":"one","required":true,"label":"What is the largest solar system you have worked on?","options":["None yet","Below 5 kVA","5 to 10 kVA","11 to 30 kVA","Above 30 kVA"]},
    {"id":"team","type":"one","required":true,"label":"What is the largest installation team you have led?","options":["I have not led a team","1 to 3 people","4 to 8 people","More than 8 people"]},
    {"id":"skills","type":"rating","required":true,"label":"Rate your skill level","options":["System sizing","Troubleshooting","Electrical protection","Site safety","Planning site logistics"]},
    {"id":"project","type":"long","required":true,"label":"Tell us about one solar installation you worked on: its size, what you did, and a problem you solved."},
    {"id":"start","type":"one","required":true,"label":"How soon can you start?","options":["Immediately","Within 2 weeks","Within 1 month","More than 1 month"]}
  ]$q$::jsonb
where not exists (select 1 from public.job_roles);

-- Second role: added once, and only if it is not there yet
insert into public.job_roles (slug, title, status, engagement, compensation, overview, responsibilities, requirements, cv_mode, questions)
select 'social-media-sales-executive', 'Social Media Sales Executive', 'Open', 'Part-time, hybrid', '₦200,000 + commission',
  'Generate and convert sales leads through engaging content, digital campaigns and direct interaction with prospective customers.',
  array['Create engaging social media content, including short videos, visuals and captions.',
        'Manage company pages, content calendars and digital marketing campaigns.',
        'Generate and follow up leads through social media, WhatsApp and online enquiries.',
        'Explain products clearly, qualify prospects and support conversion to sales.',
        'Work with the sales team on offers, customer stories and campaign messaging.',
        'Report on content performance, leads, enquiries and sales conversions.'],
  array['Proven experience in digital marketing and content creation is required.',
        'Ability to shoot/edit short-form video, write copy and create visual content.',
        'Experience with lead generation, social media ads and online selling.',
        'Good communication, follow-up and customer engagement skills.',
        'Experience in solar sales is a plus.'],
  'none', $q$[
    {"id":"video1","type":"link","required":true,"label":"Link to the best video you have made for social media"},
    {"id":"video2","type":"link","required":true,"label":"Link to a second video you made"},
    {"id":"video3","type":"link","required":true,"label":"Link to a third video you made"},
    {"id":"part","type":"long","required":true,"label":"For your best video, what did you do yourself, and what result did it bring (views, enquiries or sales)?"},
    {"id":"platforms","type":"many","required":true,"label":"Which of these have you managed for a business?","options":["Instagram","TikTok","Facebook","YouTube","LinkedIn","X","WhatsApp Business","None yet"]},
    {"id":"solar","type":"one","required":true,"label":"Have you sold solar products before?","options":["Yes, for 1 year or more","Yes, for less than 1 year","No, but I have sold other products","No, I am new to sales"]},
    {"id":"skills","type":"rating","required":true,"label":"Rate your skill level","options":["Shooting and editing short videos","Writing captions and sales messages","Designing graphics","Running paid ads","Following up leads"]},
    {"id":"reply","type":"long","required":true,"label":"A customer writes on WhatsApp: \"Your solar price is too high. I have seen a cheaper one.\" Write the reply you would send."},
    {"id":"hours","type":"one","required":true,"label":"This is a part-time role. How many hours a week can you give it?","options":["Below 10","10 to 20","21 to 30","More than 30"]},
    {"id":"start","type":"one","required":true,"label":"How soon can you start?","options":["Immediately","Within 2 weeks","Within 1 month","More than 1 month"]}
  ]$q$::jsonb
where not exists (select 1 from public.job_roles where slug = 'social-media-sales-executive');

-- Third role: added once, and only if it is not there yet
insert into public.job_roles (slug, title, status, engagement, compensation, overview, responsibilities, requirements, questions)
select 'sales-manager', 'Sales Manager', 'Open', 'Full-time, on-site in Lagos', '₦500,000 a month',
  'Kiru Energy is seeking an experienced, results-driven Sales Manager to lead field sales operations, grow customer acquisition, and expand our solar energy business across commercial markets in Lagos.',
  array['Recruit, train, supervise, and manage field sales executives.',
        'Develop and execute sales plans to achieve revenue and acquisition targets.',
        'Expand customer reach across commercial markets and new locations.',
        'Build relationships with market associations and business partners.',
        'Monitor team KPIs, sales pipelines, collections, and CRM reporting.'],
  array['Proven sales management experience with a strong record of meeting targets.',
        'Experience recruiting and leading field sales teams.',
        'Strong communication, negotiation, coaching, and leadership skills.',
        'Solar/renewable energy industry experience and technical knowledge are added advantages.'],
  $q$[
    {"id":"team","type":"one","required":true,"label":"What is the largest field sales team you have managed?","options":["I have not managed a team","1 to 5 people","6 to 15 people","More than 15 people"]},
    {"id":"hired","type":"one","required":true,"label":"How many salespeople have you recruited and trained yourself?","options":["None yet","1 to 5","6 to 15","More than 15"]},
    {"id":"result","type":"long","required":true,"label":"Tell us about your best sales result as a manager: the target, what your team achieved, and how you did it."},
    {"id":"markets","type":"many","required":true,"label":"Which of these have you sold to?","options":["Market traders and shop owners","Market associations","Offices and companies","Homes and estates","None of these yet"]},
    {"id":"solar","type":"one","required":true,"label":"Have you worked in solar or renewable energy before?","options":["Yes, for 1 year or more","Yes, for less than 1 year","No"]},
    {"id":"skills","type":"rating","required":true,"label":"Rate your skill level","options":["Recruiting and training salespeople","Planning sales and setting targets","Negotiating and closing sales","Collecting payments","CRM and sales reports","Solar product knowledge"]},
    {"id":"plan","type":"long","required":true,"label":"Halfway through the month, your team has reached only 30% of its target. What would you do in the next two weeks?"},
    {"id":"start","type":"one","required":true,"label":"How soon can you start?","options":["Immediately","Within 2 weeks","Within 1 month","More than 1 month"]}
  ]$q$::jsonb
where not exists (select 1 from public.job_roles where slug = 'sales-manager');

-- Check: the open roles and who can see applications
select 'Role: ' || title as item, status as detail from public.job_roles
union all
select 'Access: ' || u.email, 'Recruitment' from public.user_access a join auth.users u on u.id = a.user_id
 where a.tools @> '{recruitment}' or lower(u.email) = 'benokpala@ourkiru.com';
