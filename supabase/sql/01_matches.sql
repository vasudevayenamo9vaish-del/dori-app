-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 01_matches.sql  -  connection requests (public.matches)
--
-- What this enforces for end users (roles anon / authenticated):
--   * Only the two parties of a match can see, change or delete it.
--   * A new request must come from the caller, start as 'pending', not target
--     the caller, and is refused if either side has blocked the other.
--   * id, requester_id and receiver_id never change after creation.
--   * Allowed status changes (anything else is refused):
--       pending  -> accepted   receiver only
--       pending  -> declined   either party   (decline / withdraw)
--       accepted -> declined   either party   (unmatch / block)
--       declined -> pending    requester only, and only if neither side has
--                              blocked the other (re-request via the upsert)
--       X        -> X          no-op, allowed
--       accepted -> pending    by the requester: kept as 'accepted' silently
--                              (the Discover search can re-send a request to
--                              someone already connected; see README)
--       declined -> accepted   refused (a declined request must be re-sent)
--
-- Type notes: ids may be uuid or text, status may be text or an enum, and
-- blocked_users is jsonb (JSON array of user ids). Comparisons against auth.uid()
-- and against string literals therefore go through ::text.
-- =============================================================================

begin;

-- Stop early with a clear message if the table or a needed column is missing.
do $$
begin
  if to_regclass('public.matches') is null then
    raise exception 'dori 01: table public.matches does not exist';
  end if;
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'matches'
        and column_name in ('id', 'requester_id', 'receiver_id', 'status')) <> 4 then
    raise exception 'dori 01: public.matches must have id, requester_id, receiver_id, status';
  end if;
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'profiles'
        and column_name in ('id', 'blocked_users')) <> 2 then
    raise exception 'dori 01: public.profiles must have id and blocked_users';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.matches'::regclass) then
    raise warning 'dori 01: RLS is DISABLED on public.matches. The trigger below still guards INSERT/UPDATE, but the SELECT/DELETE policies have no effect until RLS is enabled (see README).';
  end if;
end
$$;


-- -----------------------------------------------------------------------------
-- Helper: has the caller blocked other_id, or has other_id blocked the caller?
-- Answers only about the calling user (auth.uid()), so it cannot be used to
-- look up block lists of other pairs. SECURITY DEFINER so it works even if the
-- caller can no longer read other users' blocked_users (README option B).
-- Reads jsonb arrays safely via jsonb_array_elements_text.
-- (03_discover_rpc.sql uses the same rule inline, for all rows at once.)
-- -----------------------------------------------------------------------------
create or replace function public.dori_is_blocked_with(other_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    cross join lateral pg_catalog.jsonb_array_elements_text(
      case
        when pg_catalog.jsonb_typeof(p.blocked_users) = 'array' then p.blocked_users
        else '[]'::jsonb
      end
    ) as b(blocked_id)
    where (p.id::text = auth.uid()::text and b.blocked_id = other_id)
       or (p.id::text = other_id and b.blocked_id = auth.uid()::text)
  );
$$;

revoke execute on function public.dori_is_blocked_with(text) from public, anon;
grant execute on function public.dori_is_blocked_with(text) to authenticated;


-- -----------------------------------------------------------------------------
-- Trigger: identity and status-transition rules.
-- A policy's WITH CHECK cannot see the old row, so transitions live here.
--
-- Who is checked: only statements running as the API end-user roles
-- (current_user in anon/authenticated). This function is SECURITY INVOKER on
-- purpose, so current_user is the role of the request. Skipped are:
--   * service_role (server/edge functions with the service key),
--   * postgres / SQL editor,
--   * foreign-key cascades and SECURITY DEFINER functions, which run as the
--     table/function owner (e.g. an account delete that cascades into matches).
-- auth.role() was not used as the gate because it still says 'authenticated'
-- inside those owner-run cascades and would block them.
-- -----------------------------------------------------------------------------
create or replace function public.dori_matches_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  me           text    := auth.uid()::text;
  new_status   text    := new.status::text;
  old_status   text;
  is_requester boolean;
  is_receiver  boolean;
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;

  if me is null then
    raise exception 'Not signed in' using errcode = '42501';
  end if;

  if tg_op = 'INSERT' then
    if new.requester_id::text is distinct from me then
      raise exception 'A request must be sent by the signed-in user' using errcode = '42501';
    end if;
    if new_status is distinct from 'pending' then
      raise exception 'A new request must have status pending' using errcode = '42501';
    end if;
    if new.receiver_id is null or new.receiver_id::text = me then
      raise exception 'Invalid receiver' using errcode = '42501';
    end if;
    if public.dori_is_blocked_with(new.receiver_id::text) then
      raise exception 'Request not allowed' using errcode = '42501';
    end if;
    return new;
  end if;

  -- UPDATE (also the DO UPDATE branch of the Discover upsert)
  old_status   := old.status::text;
  is_requester := coalesce(old.requester_id::text = me, false);
  is_receiver  := coalesce(old.receiver_id::text = me, false);

  if not (is_requester or is_receiver) then
    raise exception 'Not a party of this match' using errcode = '42501';
  end if;

  if new.id is distinct from old.id
     or new.requester_id is distinct from old.requester_id
     or new.receiver_id is distinct from old.receiver_id then
    raise exception 'id, requester_id and receiver_id cannot be changed' using errcode = '42501';
  end if;

  if new_status is not distinct from old_status then
    return new;                                         -- no-op
  end if;

  if old_status = 'pending' and new_status = 'accepted' and is_receiver then
    return new;
  end if;

  if old_status in ('pending', 'accepted') and new_status = 'declined' then
    return new;                                         -- either party
  end if;

  if old_status = 'declined' and new_status = 'pending' and is_requester then
    if public.dori_is_blocked_with(old.receiver_id::text) then
      raise exception 'Request not allowed' using errcode = '42501';
    end if;
    return new;
  end if;

  if old_status = 'accepted' and new_status = 'pending' and is_requester then
    new.status := old.status;                           -- keep the connection
    return new;
  end if;

  raise exception 'Status change % -> % is not allowed', old_status, new_status
    using errcode = '42501';
end;
$$;

revoke execute on function public.dori_matches_guard() from public, anon, authenticated;

drop trigger if exists dori_matches_guard on public.matches;
create trigger dori_matches_guard
  before insert or update on public.matches
  for each row execute function public.dori_matches_guard();


-- -----------------------------------------------------------------------------
-- Restrictive policies: hold no matter which permissive policies exist.
-- -----------------------------------------------------------------------------
drop policy if exists "dori_matches_select_restrict" on public.matches;
create policy "dori_matches_select_restrict" on public.matches
  as restrictive for select to anon, authenticated
  using ((select auth.uid())::text in (requester_id::text, receiver_id::text));

drop policy if exists "dori_matches_insert_restrict" on public.matches;
create policy "dori_matches_insert_restrict" on public.matches
  as restrictive for insert to anon, authenticated
  with check (
    requester_id::text = (select auth.uid())::text
    and status::text = 'pending'
    and requester_id::text <> receiver_id::text
    and not public.dori_is_blocked_with(receiver_id::text)
  );

drop policy if exists "dori_matches_update_restrict" on public.matches;
create policy "dori_matches_update_restrict" on public.matches
  as restrictive for update to anon, authenticated
  using ((select auth.uid())::text in (requester_id::text, receiver_id::text))
  with check ((select auth.uid())::text in (requester_id::text, receiver_id::text));

drop policy if exists "dori_matches_delete_restrict" on public.matches;
create policy "dori_matches_delete_restrict" on public.matches
  as restrictive for delete to anon, authenticated
  using ((select auth.uid())::text in (requester_id::text, receiver_id::text));


-- -----------------------------------------------------------------------------
-- Permissive companions with exactly the same conditions. They grant nothing
-- beyond the restrictive policies above ((old OR X) AND X = X), but they make
-- the app keep working if the owner later drops the old broad policies
-- ("Users can manage their matches", ...). No permissive DELETE on purpose:
-- the app never deletes matches.
-- -----------------------------------------------------------------------------
drop policy if exists "dori_matches_select" on public.matches;
create policy "dori_matches_select" on public.matches
  as permissive for select to authenticated
  using ((select auth.uid())::text in (requester_id::text, receiver_id::text));

drop policy if exists "dori_matches_insert" on public.matches;
create policy "dori_matches_insert" on public.matches
  as permissive for insert to authenticated
  with check (
    requester_id::text = (select auth.uid())::text
    and status::text = 'pending'
    and requester_id::text <> receiver_id::text
    and not public.dori_is_blocked_with(receiver_id::text)
  );

drop policy if exists "dori_matches_update" on public.matches;
create policy "dori_matches_update" on public.matches
  as permissive for update to authenticated
  using ((select auth.uid())::text in (requester_id::text, receiver_id::text))
  with check ((select auth.uid())::text in (requester_id::text, receiver_id::text));


-- Only if 00_preflight Q2 shows rls_enabled = false for matches. The policies
-- above (restrictive + permissive companions) cover every app path, so enabling
-- is expected to be safe, but check Q3 first.
-- alter table public.matches enable row level security;

commit;

-- Last result grid: is RLS on? (false = SELECT/DELETE policies are inert)
select 'public.matches' as table_name, relrowsecurity as rls_enabled
from pg_class where oid = 'public.matches'::regclass;
