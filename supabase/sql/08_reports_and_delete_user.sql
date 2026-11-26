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


-- ===================== PART 2: delete_user() (REFERENCE) =====================
-- COMPARE WITH YOUR EXISTING FUNCTION FROM 00_preflight Q10 BEFORE REPLACING.
-- The replacement below is COMMENTED OUT on purpose: running this file must
-- not overwrite a function nobody here has seen. If your current function
-- does more (e.g. deletes storage files, or rows that are not removed by
-- ON DELETE CASCADE - see Q9), keep that logic. If Q10 shows a different
-- return type, "create or replace" fails; then drop the old function first
-- (drop function public.delete_user();) on purpose.
--
-- What the reference does: deletes the CALLER's own auth user and nothing
-- else. Rows in public tables go only through their foreign keys' ON DELETE
-- rules (Q9). Must be created by a role that can delete from auth.users (the
-- SQL editor's postgres role can). To use it, uncomment:
--
-- create or replace function public.delete_user()
-- returns void
-- language sql
-- volatile
-- security definer
-- set search_path = ''
-- as $$
--   delete from auth.users where id = auth.uid();
-- $$;

-- Always safe: whatever delete_user() exists, only signed-in users may call it.
begin;

do $$
begin
  if to_regprocedure('public.delete_user()') is null then
    raise warning 'dori 08: public.delete_user() does not exist - account deletion in the app fails until it is created (see PART 2).';
  else
    revoke execute on function public.delete_user() from public, anon;
    grant execute on function public.delete_user() to authenticated;
  end if;
end
$$;

commit;
