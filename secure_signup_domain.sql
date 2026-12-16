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

-- Check: accounts that are NOT @ourkiru.com (should return no rows).
-- If anything shows up that you don't recognise, delete it in
-- Authentication → Users.
select id, email, created_at, last_sign_in_at
  from auth.users
 where lower(coalesce(email,'')) not like '%@ourkiru.com'
 order by created_at desc;
