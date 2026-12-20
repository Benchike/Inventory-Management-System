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
