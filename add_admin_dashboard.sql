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
