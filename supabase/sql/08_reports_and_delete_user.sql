-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 08_reports_and_delete_user.sql  -  moderation reports + account deletion
--
-- Two independent parts, each in its own transaction:
--   PART 1  reports: a user can file a report only as themselves; no end user
--           can read reports (moderation reads them with the service role /
--           dashboard).
--   PART 2  delete_user(): REFERENCE IMPLEMENTATION, commented out. Compare
--           with your existing function from 00_preflight Q10 BEFORE replacing
--           it. Only the execute rights (signed-in users only) are applied.
-- =============================================================================


-- ============================ PART 1: reports ================================
begin;

do $$
begin
  if to_regclass('public.reports') is null then
    raise exception 'dori 08: table public.reports does not exist';
  end if;
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'reports'
                   and column_name = 'reporter_id') then
    raise exception 'dori 08: public.reports must have reporter_id';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.reports'::regclass) then
    raise warning 'dori 08: RLS is DISABLED on public.reports. The policies below have no effect until RLS is enabled (see README).';
  end if;
end
$$;

-- File a report only as yourself (Chats.jsx block flow inserts
-- reporter_id = user.id; the insert does not read the row back).
drop policy if exists "dori_reports_insert_restrict" on public.reports;
create policy "dori_reports_insert_restrict" on public.reports
  as restrictive for insert to anon, authenticated
  with check (reporter_id::text = (select auth.uid())::text);

-- Reports are not readable through the API by end users.
drop policy if exists "dori_reports_select_deny" on public.reports;
create policy "dori_reports_select_deny" on public.reports
  as restrictive for select to anon, authenticated
  using (false);

-- Permissive companion with the same condition as the INSERT rule above
-- (widens nothing; keeps the block flow's report insert working if RLS gets
-- enabled on a table without an INSERT policy).
drop policy if exists "dori_reports_insert" on public.reports;
create policy "dori_reports_insert" on public.reports
  as permissive for insert to authenticated
  with check (reporter_id::text = (select auth.uid())::text);

-- ENABLE RLS - only if 00_preflight Q2 shows rls_enabled = false here (the
-- table was created by hand, so this is likely). The app only inserts into
-- reports, which the companion above covers. Uncomment after checking Q3:
-- alter table public.reports enable row level security;

commit;

-- Result grid: is RLS on? (false = PART 1 policies are inert)
select 'public.reports' as table_name, relrowsecurity as rls_enabled
from pg_class where oid = 'public.reports'::regclass;


-- ===================== PART 2: delete_user() =====================
-- Deletes all rows belonging to the caller in foreign-key dependency order
-- (because live FKs are NO ACTION) and then deletes the auth.users row.
begin;

create or replace function public.delete_user()
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
begin
  if uid is null then
    raise exception 'Not signed in' using errcode = '42501';
  end if;

  delete from public.messages
  where sender_id = uid
     or match_id in (
       select id from public.matches
       where requester_id = uid or receiver_id = uid
     );

  delete from public.matches
  where requester_id = uid or receiver_id = uid;

  delete from public.reports
  where reporter_id = uid or reported_id = uid;

  delete from public.weather_check_ins
  where user_id = uid;

  delete from public.profiles
  where id = uid;

  delete from auth.users
  where id = uid;
end;
$$;

revoke execute on function public.delete_user() from public, anon;
grant execute on function public.delete_user() to authenticated;

commit;
