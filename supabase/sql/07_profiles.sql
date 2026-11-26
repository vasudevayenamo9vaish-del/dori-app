-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 07_profiles.sql  -  user profiles (public.profiles)
--
-- What this enforces:
--   * A user can create only their own profile row (id = auth.uid()).
--   * A user can change only their own profile row, and cannot change its id
--     to someone else's.
--   * age is derived from dob on the server whenever dob or age is written
--     (when dob is set and parses as a date), so a client-sent age is ignored.
--   * BLOCK B (optional, clearly marked): signed-out (anon) requests can no
--     longer read profiles. Read the README before applying block B - it
--     changes what the GitHub keep-alive ping and some root scripts see.
--
-- Not enforced here (product decisions, see README): an 18+ minimum age, and
-- hiding private columns (device_token, dob, blocked_users) from other users.
-- =============================================================================

begin;

do $$
begin
  if to_regclass('public.profiles') is null then
    raise exception 'dori 07: table public.profiles does not exist';
  end if;
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'profiles'
        and column_name in ('id', 'dob', 'age')) <> 3 then
    raise exception 'dori 07: public.profiles must have id, dob and age';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.profiles'::regclass) then
    raise warning 'dori 07: RLS is DISABLED on public.profiles. The policies below have no effect until RLS is enabled (see README).';
  end if;
end
$$;


-- ===================== BLOCK A: own-row writes + age ========================

drop policy if exists "dori_profiles_insert_restrict" on public.profiles;
create policy "dori_profiles_insert_restrict" on public.profiles
  as restrictive for insert to anon, authenticated
  with check (id::text = (select auth.uid())::text);

drop policy if exists "dori_profiles_update_restrict" on public.profiles;
create policy "dori_profiles_update_restrict" on public.profiles
  as restrictive for update to anon, authenticated
  using (id::text = (select auth.uid())::text)
  with check (id::text = (select auth.uid())::text);

-- Permissive companions with the same conditions (widen nothing; keep the
-- app's own-row writes working if RLS is enabled on a table without them).
drop policy if exists "dori_profiles_insert" on public.profiles;
create policy "dori_profiles_insert" on public.profiles
  as permissive for insert to authenticated
  with check (id::text = (select auth.uid())::text);

drop policy if exists "dori_profiles_update" on public.profiles;
create policy "dori_profiles_update" on public.profiles
  as permissive for update to authenticated
  using (id::text = (select auth.uid())::text)
  with check (id::text = (select auth.uid())::text);


-- Server-side age. Same rule as the client's calculateAge(): full years
-- between dob and today, one less if this year's birthday has not happened
-- yet (Feb-29 birthdays count on Mar 1 in non-leap years, like the client).
-- "Today" is the UTC date; the client uses the device's local date, so the
-- two can differ by one around a birthday for users far from UTC.
-- Never raises: an empty or unparsable dob leaves age as sent (that can only
-- happen if dob is a text column; a date column rejects bad input earlier).
-- Applies to every role, including the service role - it only corrects age.
create or replace function public.dori_profiles_derive_age()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  d date;
begin
  if tg_op = 'UPDATE'
     and new.dob is not distinct from old.dob
     and new.age is not distinct from old.age then
    return new;                      -- neither dob nor age written: nothing to do
  end if;

  if new.dob is null or pg_catalog.btrim(new.dob::text) = '' then
    return new;
  end if;

  begin
    d := new.dob::text::date;
  exception when others then
    return new;
  end;

  new.age := pg_catalog.date_part(
               'year',
               pg_catalog.age(((now() at time zone 'utc')::date)::timestamp, d::timestamp)
             )::int;
  return new;
end;
$$;

revoke execute on function public.dori_profiles_derive_age() from public, anon, authenticated;

drop trigger if exists dori_profiles_derive_age on public.profiles;
create trigger dori_profiles_derive_age
  before insert or update on public.profiles
  for each row execute function public.dori_profiles_derive_age();


-- ===================== BLOCK B (OPTIONAL): no anon reads =====================
-- Signed-out requests see no profile rows (the query succeeds with an empty
-- result; it does not error). The app itself only reads profiles when signed
-- in. Affected outside the app: .github/workflows/keep-alive.yml and the root
-- check_* / test_* / count_profiles scripts that use the anon key.
-- To skip block B, delete or comment out the next two statements.

drop policy if exists "dori_profiles_select_deny_anon" on public.profiles;
create policy "dori_profiles_select_deny_anon" on public.profiles
  as restrictive for select to anon
  using (false);

-- ============================================================================

-- -----------------------------------------------------------------------------
-- ENABLE RLS - only if 00_preflight Q2 shows rls_enabled = false here.
-- Signed-in users must still read all profiles (Discover fallback, chat list
-- names/avatars), which is broader than anything above, so that policy stays
-- in this commented block. Check Q3 first; uncomment both if needed:
--
-- drop policy if exists "dori_profiles_select" on public.profiles;
-- create policy "dori_profiles_select" on public.profiles
--   as permissive for select to authenticated using (true);
-- alter table public.profiles enable row level security;
-- -----------------------------------------------------------------------------

commit;

-- Last result grid: is RLS on? (false = the policies above are inert)
select 'public.profiles' as table_name, relrowsecurity as rls_enabled
from pg_class where oid = 'public.profiles'::regclass;
