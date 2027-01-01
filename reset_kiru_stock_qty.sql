-- =====================================================================
--  Set every Kiru Workspace stock quantity to 0, ready for a new count.
--  Run in Supabase → SQL Editor → New query. Can be used again any time.
--
--  Only the quantity changes. No item is deleted, and names, codes, costs
--  and reorder levels stay as they are. LIF stock (lif_items) is NOT touched.
--
--  Every run first saves the current quantities in items_qty_backups.
--  To undo the latest reset (this also replaces any quantity entered since,
--  for the items that were reset), run:
--    update public.items i set qty = b.qty, updated_at = now()
--      from public.items_qty_backups b
--     where b.item_id = i.id
--       and b.saved_at = (select max(saved_at) from public.items_qty_backups);
-- =====================================================================
begin;

create table if not exists public.items_qty_backups (
  saved_at  timestamptz not null default now(),
  item_id   uuid not null,
  name      text,
  sku       text,
  qty       numeric,
  primary key (saved_at, item_id)
);
alter table public.items_qty_backups enable row level security;   -- no rules: only readable here in the SQL Editor

lock table public.items in share row exclusive mode;              -- nobody can change stock between the backup and the reset

insert into public.items_qty_backups (item_id, name, sku, qty)
select id, name, sku, qty from public.items where qty is distinct from 0;

update public.items set qty = 0, updated_at = now() where qty is distinct from 0;

commit;

-- Check: items_not_zero should be 0
select count(*) as items_kept,
       count(*) filter (where qty is distinct from 0) as items_not_zero,
       (select count(*) from public.items_qty_backups where saved_at = (select max(saved_at) from public.items_qty_backups)) as quantities_in_latest_backup
  from public.items;
