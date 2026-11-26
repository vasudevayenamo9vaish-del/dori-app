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
--   * Edits / deletes are NOT restricted here (the app never does either; see
--     README option C).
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
