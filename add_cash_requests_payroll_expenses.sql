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
