-- =====================================================================
--  One-off: reset every Kiru Workspace stock quantity to 0
--  (pending a manual stock count / re-entry).
--
--  Scope: public.items only. LIF stock (public.lif_items) is NOT touched.
--  Run once in the Supabase SQL Editor.
--
--  A backup of the current quantities is saved first in
--  public.items_qty_backup_20261206 so the old figures can be looked up
--  or restored. To restore:
--    update public.items i set qty = b.qty, updated_at = now()
--      from public.items_qty_backup_20261206 b where b.id = i.id;
--  Once you no longer need it:
--    drop table public.items_qty_backup_20261206;
-- =====================================================================

begin;

create table if not exists public.items_qty_backup_20261206 as
  select id, name, sku, qty, now() as backed_up_at
  from public.items;

update public.items
   set qty = 0,
       updated_at = now()
 where coalesce(qty, 0) <> 0;

commit;

-- Check: should return 0 rows
select id, name, qty from public.items where coalesce(qty, 0) <> 0;
