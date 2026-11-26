-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 05_weather_check_ins.sql  -  anonymous mood feed (public.weather_check_ins)
--
-- APPLY ONLY AFTER the client that selects explicit columns is live on ALL
-- platforms (web AND the installed Android/iOS builds). The old client runs
-- select('*') on this table, which fails with "permission denied" once the
-- table-level SELECT is revoked.
--
-- What this enforces:
--   * API users (anon / authenticated) can read only the columns the feed
--     shows: id, text, country, created_at. user_id (who posted) is no longer
--     readable - neither via REST nor in Realtime postgres_changes payloads
--     (Realtime strips columns the subscriber's role cannot select).
--   * INSERT stays allowed (the app inserts user_id, text, country), but only
--     with user_id = the signed-in user.
-- =============================================================================

begin;

do $$
declare
  missing text;
begin
  if to_regclass('public.weather_check_ins') is null then
    raise exception 'dori 05: table public.weather_check_ins does not exist';
  end if;
  select string_agg(c, ', ') into missing
  from unnest(array['id', 'text', 'country', 'created_at', 'user_id']) as c
  where not exists (
    select 1 from information_schema.columns ic
    where ic.table_schema = 'public' and ic.table_name = 'weather_check_ins' and ic.column_name = c
  );
  if missing is not null then
    raise exception 'dori 05: public.weather_check_ins is missing column(s): %', missing;
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.weather_check_ins'::regclass) then
    raise warning 'dori 05: RLS is DISABLED on public.weather_check_ins. The column privileges below still apply, but the INSERT policy has no effect until RLS is enabled (see README).';
  end if;
end
$$;


-- Column-level read access. Table-level SELECT covers every column, so it is
-- revoked and replaced by a grant on the feed columns only. Any existing
-- column-level SELECT grants on other columns are revoked too.
revoke select on table public.weather_check_ins from anon, authenticated;

do $$
declare
  col text;
begin
  for col in
    select column_name
    from information_schema.columns
    where table_schema = 'public' and table_name = 'weather_check_ins'
      and column_name not in ('id', 'text', 'country', 'created_at')
  loop
    execute format('revoke select (%I) on table public.weather_check_ins from anon, authenticated', col);
  end loop;
end
$$;

grant select (id, text, country, created_at) on table public.weather_check_ins to anon, authenticated;
-- INSERT privileges are left exactly as they are.


-- Posting: only as yourself.
drop policy if exists "dori_weather_insert_restrict" on public.weather_check_ins;
create policy "dori_weather_insert_restrict" on public.weather_check_ins
  as restrictive for insert to anon, authenticated
  with check (user_id::text = (select auth.uid())::text);

-- Permissive companion with the same condition: widens nothing, but keeps the
-- app's insert working if RLS is enabled on a table that has no INSERT policy.
drop policy if exists "dori_weather_insert" on public.weather_check_ins;
create policy "dori_weather_insert" on public.weather_check_ins
  as permissive for insert to authenticated
  with check (user_id::text = (select auth.uid())::text);

notify pgrst, 'reload schema';

-- -----------------------------------------------------------------------------
-- ENABLE RLS - only if 00_preflight Q2 shows rls_enabled = false here.
-- The feed also needs a SELECT policy, and "everyone may read the feed rows"
-- is broader than anything above, so it stays in this commented block. Check
-- Q3 first; uncomment both if the table has no RLS today:
--
-- drop policy if exists "dori_weather_select" on public.weather_check_ins;
-- create policy "dori_weather_select" on public.weather_check_ins
--   as permissive for select to anon, authenticated using (true);
-- alter table public.weather_check_ins enable row level security;
-- -----------------------------------------------------------------------------

commit;

-- Last result grid: is RLS on? (false = the INSERT policy is inert)
select 'public.weather_check_ins' as table_name, relrowsecurity as rls_enabled
from pg_class where oid = 'public.weather_check_ins'::regclass;
