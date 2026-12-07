-- ============================================================
-- LIF TIMESHEET: Engineering and Operations team members are now "Solar Installer"
-- (was "Technician" / "Senior Technician"). Updates every existing timesheet entry.
-- Run in Supabase → SQL Editor → New query. Safe to re-run.
-- ============================================================
update public.lif_timesheet_entries
   set role_title = 'Solar Installer', updated_at = now()
 where role_title in ('Technician', 'Senior Technician');

-- Check: should show Solar Installer and Project Engineer only
select role_title, member_name, count(*) as entries
  from public.lif_timesheet_entries
 where department = 'Engineering and Operations'
 group by role_title, member_name order by role_title, member_name;
