-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 02_messages.sql  -  chat messages (public.messages)
--
-- What this enforces for end users (roles anon / authenticated):
--   * A message can be read only by the two parties of its match.
--   * A message can be written only as yourself (sender_id = caller), only into
--     a match you are a party of, and only while that match is 'accepted'.
--     (The client only opens a chat for accepted matches, Chats.jsx:193/442;
--     no message is sent with a pending request.)
--   * created_at is set by the server (now()) on insert; a client-sent value
--     is ignored. The push endpoint's 2-minute freshness check relies on it.
--   * Messages are immutable: end users cannot UPDATE them (restrictive
--     policy, plus a trigger that also holds when RLS is off).
--   * Deletes are NOT restricted here (the app never deletes; see README
--     option C).
--   The client inserts only {match_id, sender_id, text} and never updates
--   messages (Chats.jsx), so nothing changes for the app.
--
-- Restrictive policies only take effect when RLS is enabled on the table.
-- RLS is NOT enabled here automatically: see the commented block at the end
-- and 00_preflight Q2/Q3.
-- =============================================================================

begin;

do $$
begin
  if to_regclass('public.messages') is null then
    raise exception 'dori 02: table public.messages does not exist';
  end if;
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'messages'
        and column_name in ('match_id', 'sender_id')) <> 2 then
    raise exception 'dori 02: public.messages must have match_id and sender_id';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.messages'::regclass) then
    raise warning 'dori 02: RLS is DISABLED on public.messages. The policies below have NO effect until RLS is enabled (see the end of this file and the README).';
  end if;
end
$$;


-- Read: only a party of the match.
drop policy if exists "dori_messages_select_restrict" on public.messages;
create policy "dori_messages_select_restrict" on public.messages
  as restrictive for select to anon, authenticated
  using (
    exists (
      select 1
      from public.matches m
      where m.id = messages.match_id
        and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
    )
  );

-- Write: as yourself, into an accepted match you are a party of.
drop policy if exists "dori_messages_insert_restrict" on public.messages;
create policy "dori_messages_insert_restrict" on public.messages
  as restrictive for insert to anon, authenticated
  with check (
    sender_id::text = (select auth.uid())::text
    and exists (
      select 1
      from public.matches m
      where m.id = messages.match_id
        and m.status::text = 'accepted'
        and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
    )
  );

-- No edits by end users.
drop policy if exists "dori_messages_update_restrict" on public.messages;
create policy "dori_messages_update_restrict" on public.messages
  as restrictive for update to anon, authenticated
  using (false);


-- -----------------------------------------------------------------------------
-- Triggers. Same end-user gate as 01_matches.sql: only statements running as
-- anon / authenticated (current_user; the functions are SECURITY INVOKER) are
-- affected. The service role, the SQL editor (postgres), foreign-key cascades
-- and SECURITY DEFINER functions run as other roles and are not changed.
-- -----------------------------------------------------------------------------

-- Server-side timestamp on insert.
create or replace function public.dori_messages_set_created_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('anon', 'authenticated') then
    new.created_at := now();
  end if;
  return new;
end;
$$;

revoke execute on function public.dori_messages_set_created_at() from public, anon, authenticated;

-- Created only if messages.created_at exists (otherwise the trigger would fail
-- on every insert).
do $$
begin
  drop trigger if exists dori_messages_set_created_at on public.messages;
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'messages'
               and column_name = 'created_at') then
    create trigger dori_messages_set_created_at
      before insert on public.messages
      for each row execute function public.dori_messages_set_created_at();
  else
    raise notice 'dori 02: public.messages has no created_at column - trigger dori_messages_set_created_at not created.';
  end if;
end
$$;

-- Messages are immutable for end users, also when RLS is off.
create or replace function public.dori_messages_no_update()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('anon', 'authenticated') then
    raise exception 'Messages cannot be edited' using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke execute on function public.dori_messages_no_update() from public, anon, authenticated;

drop trigger if exists dori_messages_no_update on public.messages;
create trigger dori_messages_no_update
  before update on public.messages
  for each row execute function public.dori_messages_no_update();


-- Permissive companions with the same conditions as the restrictive ones.
-- They widen nothing, but they mean that enabling RLS (below) does not lock
-- the app out if the table has no permissive policies yet.
drop policy if exists "dori_messages_select" on public.messages;
create policy "dori_messages_select" on public.messages
  as permissive for select to authenticated
  using (
    exists (
      select 1
      from public.matches m
      where m.id = messages.match_id
        and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
    )
  );

drop policy if exists "dori_messages_insert" on public.messages;
create policy "dori_messages_insert" on public.messages
  as permissive for insert to authenticated
  with check (
    sender_id::text = (select auth.uid())::text
    and exists (
      select 1
      from public.matches m
      where m.id = messages.match_id
        and m.status::text = 'accepted'
        and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
    )
  );


-- -----------------------------------------------------------------------------
-- ENABLE RLS - only after checking 00_preflight:
--   Q2 says rls_enabled = false for messages  -> the policies above are inert.
--   Q3 lists the policies on messages          -> anything the app needs that is
--                                                 not covered above?
-- The two permissive companions cover every app path (Chats.jsx select of a
-- match's messages, insert + returning select of your own message, realtime
-- postgres_changes INSERT). Server code using the service-role key is not
-- affected (it bypasses RLS). Uncomment to enable:
--
-- alter table public.messages enable row level security;
-- -----------------------------------------------------------------------------

commit;

-- Last result grid: is RLS on? (false = the policies above are inert)
select 'public.messages' as table_name, relrowsecurity as rls_enabled
from pg_class where oid = 'public.messages'::regclass;
