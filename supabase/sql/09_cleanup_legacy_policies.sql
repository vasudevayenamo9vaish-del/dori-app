-- =============================================================================
-- 09_cleanup_legacy_policies.sql
--
-- Run AFTER 01_matches.sql and 02_messages.sql have succeeded.
-- Removes the legacy broad permissive policies found in 00_preflight Q3 and
-- ensures matches + weather_check_ins are in the supabase_realtime publication
-- so live badge counts and mood check-in updates arrive in real time.
-- =============================================================================

begin;

-- 1. Drop legacy broad policies on public.matches (replaced by 01_matches.sql).
drop policy if exists "Users can manage their matches" on public.matches;
drop policy if exists "Users can insert matches" on public.matches;
drop policy if exists "Users can update their own matches" on public.matches;
drop policy if exists "Users can delete their own matches" on public.matches;

-- 2. Drop legacy wide-open MVP read policy on public.messages (replaced by 02_messages.sql).
drop policy if exists "Users can read all messages for now (MVP)." on public.messages;

commit;

-- 3. Ensure matches and weather_check_ins are in supabase_realtime publication.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'matches'
  ) then
    alter publication supabase_realtime add table public.matches;
  end if;

  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'weather_check_ins'
  ) then
    alter publication supabase_realtime add table public.weather_check_ins;
  end if;
end
$$;
