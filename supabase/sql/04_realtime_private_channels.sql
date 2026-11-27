-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 04_realtime_private_channels.sql  -  Realtime Authorization for chat channels
--
-- What this enforces on PRIVATE Realtime channels:
--   * Topic 'chat_<matches.id>': only the two parties of an ACCEPTED match may
--     receive (SELECT) and send (INSERT) Broadcast messages (typing, call
--     signalling, hug). Presence is not used by the app and is not allowed.
--   * Any other private topic: this file grants nothing.
--
-- It has NO effect on public channels. The app's chat channel stays public
-- until the client is built with VITE_REALTIME_PRIVATE=true, and the public
-- path is only closed once "Allow public access" is disabled in
-- Realtime > Settings (see README, "Realtime" section, for the order).
--
-- realtime.messages ships with RLS enabled and no policies (deny by default),
-- so access is granted by PERMISSIVE policies; a RESTRICTIVE guard makes sure
-- no other (possibly broader) policy opens chat_ topics to non-parties.
-- Postgres Changes (the INSERT feed of public.messages on the same channel) is
-- authorised separately by the RLS of public.messages (file 02).
-- =============================================================================

begin;

do $$
begin
  if to_regclass('realtime.messages') is null then
    raise exception 'dori 04: realtime.messages does not exist (Realtime Authorization not available on this project?)';
  end if;
  if to_regprocedure('realtime.topic()') is null then
    raise exception 'dori 04: function realtime.topic() does not exist';
  end if;
end
$$;


-- Receive broadcasts on chat_<id> (party of an accepted match).
drop policy if exists "dori_chat_broadcast_receive" on realtime.messages;
create policy "dori_chat_broadcast_receive" on realtime.messages
  as permissive for select to authenticated
  using (
    realtime.messages.extension = 'broadcast'
    and exists (
      select 1
      from public.matches m
      where 'chat_' || m.id::text = (select realtime.topic())
        and m.status::text = 'accepted'
        and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
    )
  );

-- Send broadcasts on chat_<id> (party of an accepted match).
drop policy if exists "dori_chat_broadcast_send" on realtime.messages;
create policy "dori_chat_broadcast_send" on realtime.messages
  as permissive for insert to authenticated
  with check (
    realtime.messages.extension = 'broadcast'
    and exists (
      select 1
      from public.matches m
      where 'chat_' || m.id::text = (select realtime.topic())
        and m.status::text = 'accepted'
        and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
    )
  );


-- Guard: on chat_ topics nothing beyond the rule above, whatever other
-- policies exist. Other topics are left to whatever policies you have.
drop policy if exists "dori_chat_guard_select" on realtime.messages;
create policy "dori_chat_guard_select" on realtime.messages
  as restrictive for select to anon, authenticated
  using (
    left(coalesce((select realtime.topic()), ''), 5) <> 'chat_'
    or (
      realtime.messages.extension = 'broadcast'
      and exists (
        select 1
        from public.matches m
        where 'chat_' || m.id::text = (select realtime.topic())
          and m.status::text = 'accepted'
          and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
      )
    )
  );

drop policy if exists "dori_chat_guard_insert" on realtime.messages;
create policy "dori_chat_guard_insert" on realtime.messages
  as restrictive for insert to anon, authenticated
  with check (
    left(coalesce((select realtime.topic()), ''), 5) <> 'chat_'
    or (
      realtime.messages.extension = 'broadcast'
      and exists (
        select 1
        from public.matches m
        where 'chat_' || m.id::text = (select realtime.topic())
          and m.status::text = 'accepted'
          and (select auth.uid())::text in (m.requester_id::text, m.receiver_id::text)
      )
    )
  );


-- -----------------------------------------------------------------------------
-- OPTIONAL - for 'matches_badge' / 'public:weather_check_ins'.
-- The client joins these two as PRIVATE channels whenever it is built with
-- VITE_REALTIME_PRIVATE=true (the same switch as chat_<id>), not only after
-- "Allow public access" is disabled.
-- Those channels carry only Postgres Changes (authorised by table RLS), but a
-- private join may still be refused without a read policy on realtime.messages
-- (UNVERIFIED - not confirmed from the docs, test it). If it is refused, the
-- pending-request badge and the live weather feed stop updating. This lets
-- signed-in users join them; nobody may send on them. Uncomment before turning
-- the switch on, unless a test showed the join works without it:
--
-- drop policy if exists "dori_feed_topics_join" on realtime.messages;
-- create policy "dori_feed_topics_join" on realtime.messages
--   as permissive for select to authenticated
--   using ((select realtime.topic()) in ('matches_badge', 'public:weather_check_ins'));
-- -----------------------------------------------------------------------------

commit;
