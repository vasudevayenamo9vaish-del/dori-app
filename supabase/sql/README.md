# Dori database hardening (Supabase SQL)

> **Status: NONE OF THIS HAS BEEN RUN.** These files were written without any
> access to the live database. The live schema, column types and policies are
> unknown. Nothing here has been applied to or tested against your database.
> Read each file, run `00_preflight.sql` first, and compare its output with the
> assumptions below before you run anything else.
>
> What was checked offline, for reference only:
> - All files parse with the Postgres parser (libpg-query).
> - Files 01 to 08 were executed twice against an in-process Postgres (PGlite)
>   with hand-made stand-ins for Supabase's `auth`, `storage` and `realtime`
>   schemas. 71 behaviour checks passed with uuid ids, and again with text ids
>   and text arrays.
>
> The stand-ins are not Supabase. The real PostgREST, Storage and Realtime
> services, and your real policies, were not involved.

The app talks to Supabase directly from the browser with the public anon key.
That means Row Level Security (RLS) and grants are the only thing standing
between one user and another user's data. These files tighten that boundary.

## How the files are built

- **Restrictive policies.** Your existing policies cannot be seen from here.
  Permissive policies are OR-ed together, so adding another one cannot narrow
  access. Every restriction here is therefore written `AS RESTRICTIVE`, or as a
  trigger. Restrictive policies are AND-ed with whatever else exists, so they
  hold no matter which other policies are live. One consequence: **a
  restrictive policy only works on a table where RLS is enabled.** Each table
  file warns (`raise warning`) when RLS is off. It also ends with a small
  result grid `rls_enabled true/false`, in case the editor does not show
  warnings. See "If RLS is off on a table" below.
- **Permissive companions.** For the app's own writes on `matches`,
  `messages`, `profiles` (insert and update of your own row), `weather_check_ins`
  (insert) and `reports` (insert), a permissive policy with exactly the same
  condition is created next to the restrictive one. `(old OR X) AND X = X`, so
  it grants nothing extra. It means you can drop old broad policies, or enable
  RLS, without locking the app out.
- **Re-runnable.** Every file can be run again: `create or replace`,
  `drop ... if exists` then `create`, and guard blocks that stop with a clear
  error if a table or column is missing. Each file is one transaction, so it
  applies completely or not at all. File 08 has two transactions.
- **Unknown types.** Ids may be uuid or text, `status` text or an enum, and
  `blocked_users` uuid[] or text[]. Comparisons against `auth.uid()` or against
  string literals go through `::text`. Arrays are read with
  `unnest(blocked_users)` and the elements compared as `::text`, which works
  for both array types.
- **Only end users are restricted.** All policies target the roles `anon` and
  `authenticated`. The service role (server code with
  `SUPABASE_SERVICE_ROLE_KEY`) and the SQL editor (`postgres`) are not
  affected.

## The files

| File | What it does |
|---|---|
| `00_preflight.sql` | Read-only queries: columns and types, RLS on/off, live policies, grants, the upsert's unique index, triggers, foreign keys, `delete_user`, the realtime publication, the avatars bucket. |
| `01_matches.sql` | Only the two parties can see or change a match. Requests must come from you, start as `pending`, and are refused if either side blocked the other. A trigger makes the ids immutable and allows only the status changes in the table below. |
| `02_messages.sql` | Messages are readable only by the two parties. You can write only as yourself, and only into an `accepted` match. The server sets `created_at` (`now()`). Messages cannot be edited by users: a restrictive policy blocks it, and a trigger that also works with RLS off. RLS enable is included but commented out. |
| `03_discover_rpc.sql` | `discover_profiles()`: Discover cards with public columns only. Excludes you and blocks in both directions. |
| `04_realtime_private_channels.sql` | Private Realtime channel `chat_<match id>`: only the parties of an accepted match may receive or send broadcasts. |
| `05_weather_check_ins.sql` | The mood feed no longer exposes who posted (column privileges), and you can only post as yourself. |
| `06_storage_avatars.sql` | In the `avatars` bucket you can only upload, overwrite or delete files named `<your id>-...`. JPEG/PNG/WebP only, 1 MB max. |
| `07_profiles.sql` | You can only create or change your own profile. `age` is computed from `dob` on the server. Optional block B blocks signed-out reads. |
| `08_reports_and_delete_user.sql` | Reports can be filed only as yourself and cannot be read back by users. Includes a reference `delete_user()`, commented out. The file only restricts who may execute your existing one. |

## Apply order and timing

1. `00_preflight.sql`: run each query and save the output. **Q3 (live
   policies) is your rollback reference.**
2. `01_matches.sql`, `02_messages.sql`: work with the current client.
3. `03_discover_rpc.sql`: works with any client. The new Discover client calls
   `rpc('discover_profiles')` and falls back to a direct read of public columns
   while the function is missing (PGRST202 or 404).
4. `04_realtime_private_channels.sql`: has no effect until the client uses
   private channels (see "Realtime" below).
5. `06_storage_avatars.sql`, `07_profiles.sql`, `08_reports_and_delete_user.sql`:
   work with the current client. Read the 07 block B notes and the 08 PART 2
   notes first.
6. `05_weather_check_ins.sql`: **only after** the new client, which selects
   `id, text, country, created_at` instead of `*`, is live on web **and** on
   the installed Android/iOS builds. Old builds fail to load the feed after 05.

Running in numeric order is fine as long as 05 waits for the client release.

## Check before each file (assumption, preflight query, dependent file)

| Assumption | Preflight | File |
|---|---|---|
| `matches` has `id, requester_id, receiver_id, status`. Status values are only `pending/accepted/declined`. | Q1, Q17 | 01, 02, 04 |
| A unique constraint or index on `matches(requester_id, receiver_id)` exists (the Discover upsert needs it). | Q7 | 01 |
| `profiles.blocked_users` is an array (uuid[] or text[]), not jsonb or text. Otherwise 01 and 03 fail at create time. | Q1, Q16 | 01, 03 |
| `messages.match_id` has the same type as `matches.id` (compared directly). | Q1 | 02 |
| `profiles` has `id, first_name, age, gender, country, bio, avatar_url, current_mood, looking_for`. | Q1 | 03 |
| `profiles.dob` is a date, or text in `YYYY-MM-DD`. `age` is a number. | Q1, Q16 | 07 |
| `weather_check_ins` has `id, text, country, created_at, user_id`. | Q1 | 05 |
| `reports` has `reporter_id`. | Q1 | 08 |
| RLS is enabled on profiles, matches, messages, weather_check_ins, reports. If not, restrictive policies there do nothing. | Q2 | all |
| Existing permissive policies already allow the app's normal reads and writes. Restrictive policies only narrow. | Q3 | all |
| No existing trigger on these tables already rewrites `status` or `age`. | Q8 | 01, 07 |
| Foreign keys into `auth.users` / `profiles` / `matches` are CASCADE. NO ACTION or RESTRICT makes account deletion fail. SET NULL on matches is fine because cascades run as the owner, which the trigger skips. | Q9 | 08 |
| `delete_user()` exists with no arguments and returns void. | Q10 | 08 |
| `matches`, `messages`, `weather_check_ins` are in the `supabase_realtime` publication. | Q12 | 04, 05 |
| Bucket `avatars` exists and is public. Existing files are named `<owner id>-...`. | Q14, Q15 | 06 |

## Client writes, walked through the new rules

| Client call | Path through the rules | Result |
|---|---|---|
| Discover upsert `{requester_id: me, receiver_id: X, status: 'pending'}`, `onConflict: 'requester_id,receiver_id'`, no `ignoreDuplicates`. New pair. | INSERT restrictive: me, pending, not self, not blocked. Trigger INSERT checks pass. | Allowed |
| Same upsert, existing row is `pending` (me requester) | Proposed row passes the INSERT check (Postgres checks it even on conflict). SELECT and UPDATE policies pass (party). Trigger: pending to pending is a no-op. | Allowed, unchanged |
| Same upsert, existing row is `declined` (re-request) | Trigger: declined to pending by the requester, no block. | Allowed |
| Same, but either side has blocked the other | The INSERT check on the proposed row fails, and the trigger would also refuse. | Error. The client shows "Error sending request". |
| Same upsert, existing row is `accepted` (possible from Discover search, which does not hide connected users) | Trigger keeps `accepted`. | Succeeds, connection unchanged. The client shows its toast. |
| Upsert when X had already requested me (row X to me) | Different row (me to X), so it goes through INSERT. | Allowed (two rows, as today) |
| Chats.jsx:48 / :223 `update({status:'accepted'})` (receiver) | Trigger: pending to accepted by the receiver. | Allowed |
| Chats.jsx:229 decline (receiver), :235 withdraw (requester) | Trigger: pending to declined by either party. | Allowed |
| Chats.jsx:259 unmatch, :290 block + unmatch | Trigger: accepted to declined by either party. | Allowed |
| Chats.jsx:286 / Profile.jsx:116 `profiles.update({blocked_users})` on own row | 07 UPDATE restrictive: id = me. | Allowed |
| Chats.jsx:293 `reports.insert({reporter_id: me, ...})` with no `.select()` | 08 INSERT: reporter = me. No read-back is needed. | Allowed |
| Chats.jsx:330 `messages.insert({match_id, sender_id: me, text}).select()` | 02 INSERT: sender = me, party, match accepted. The trigger sets `created_at = now()`; the client never sends it. The `.select()` passes the party read rule. | Allowed. Refused for a match that is not accepted. |
| Any `messages.update(...)` by a user (the app has none) | 02: the restrictive UPDATE policy matches no rows. With RLS off, the trigger refuses (42501). | Refused. The service role and owner are not affected. |
| Chats.jsx:245 fetch messages; Realtime INSERT feed on `messages` | 02 SELECT: party. | Allowed for both parties |
| Chats fetchMatches (with embedded requester/receiver profiles), BottomNav badge and its `matches` feed | 01 SELECT: party. Profiles remain readable when signed in. | Allowed |
| Onboarding / AuthContext `profiles.insert({id: me, ...})`, including the auto-profile (`age 25, dob 2000-01-01`) | 07 INSERT: id = me. The trigger recomputes age. | Allowed. The auto-profile's age is stored as **26** (as of Nov 2026), not 25. |
| Profile save, Home mood, push token update (`profiles.update` on own row) | 07 UPDATE: id = me. Age is recomputed when dob or age is sent. | Allowed |
| Avatar `upload('<me>-<ts>.jpeg', jpeg blob, {upsert: true})` | 06: name starts with `<me>-`, `image/jpeg`, about 100 KB or less. | Allowed. Requires the existing policies to grant INSERT, SELECT and UPDATE. |
| Weather `insert({user_id: me, text, country})` | 05 INSERT: user_id = me. INSERT grants are unchanged. | Allowed |
| Weather `select('id, text, country, created_at')` (new client) | 05 column grants. | Allowed. Old `select('*')` gets "permission denied". |
| `rpc('discover_profiles')`, `rpc('delete_user')` | 03 / 08: executable by `authenticated`. 08 does not replace your `delete_user`. | Allowed |
| Push endpoint (`api/_lib/notifyCore.js`, body `{match_id, message_id}`): reads the match, the message (`id, match_id, sender_id, text, created_at`) and the sender name with the caller's JWT, and the receiver's `device_token` with the service key if set, otherwise with the caller's JWT | 01 SELECT: party. 02 SELECT: party (the caller reads its own message). Profiles are readable by signed-in users (block B only affects anon). | Works with or without `SUPABASE_SERVICE_ROLE_KEY` today. The key becomes required only with option B below. The 2-minute freshness check on `created_at` holds only once 02 is applied (server-set `created_at`, no edits); before that, a user can forge or rewrite `created_at`. |

Line numbers in this table refer to the `main` branch. The client is being
changed in parallel, so they may have moved.

## Matches: status transitions (01 trigger)

| From | To | Who | Result |
|---|---|---|---|
| (new row) | pending | requester = caller | allowed, unless either side has blocked the other |
| (new row) | accepted / declined | anyone | refused |
| pending | accepted | receiver | allowed |
| pending | accepted | requester | refused |
| pending | declined | either party | allowed (decline / withdraw) |
| accepted | declined | either party | allowed (unmatch / block) |
| declined | pending | requester | allowed, unless either side has blocked the other |
| declined | pending | receiver | refused (the receiver sends a new request instead, which creates a separate row) |
| declined | accepted | anyone | **refused**: a declined request must be re-sent and accepted again |
| accepted | pending | requester | kept as `accepted`, no error (see below) |
| accepted | pending | receiver | refused |
| X | X | either party | allowed (no-op) |
| any change to `id`, `requester_id`, `receiver_id` | | anyone | refused |
| any update | | not a party | refused |

Decisions:
- **Blocks are symmetric.** A request is refused if *either* side has blocked
  the other, and Discover hides blocks in both directions. To reconnect, the
  blocker must unblock first (Profile, blocked list).
- **accepted to pending is kept as accepted, not raised.** Discover's search
  mode does not filter out existing connections, so pressing Connect on
  someone you are already connected with sends this upsert. Raising would show
  an error alert, and allowing it would silently turn a live chat back into a
  request.
- **Who is checked by the trigger:** only statements running as `anon` or
  `authenticated` (`current_user`). The trigger function is SECURITY INVOKER,
  so `current_user` is the API role. The service role, the SQL editor,
  foreign-key cascades and SECURITY DEFINER functions run as other roles (the
  owner) and are not blocked. That matters for account deletion. `auth.role()`
  was not used as the gate because it still reports `authenticated` inside
  those owner-run cascades.
- Errors use SQLSTATE `42501`, which PostgREST returns as HTTP 403.

## Discover RPC: what the client receives

`supabase.rpc('discover_profiles')` returns `data` as **an array of plain
objects**, each with exactly these keys:
`id, first_name, age, gender, country, bio, avatar_url, current_mood, looking_for`.
Values keep the column types of `profiles`, because the function is generated
with each column's real type. An empty array means no rows, or not signed in.
Callers receive no other columns (`dob`, `device_token`, `blocked_users`, ...).
PostgREST filters and ordering on the rpc work, but the client does not need
them. If a column type of `profiles` changes later, run 03 again.

Client switch: Discover falls back to a direct read of the same columns while
the function does not exist. Once 03 is applied, the fallback is unused. It
can be removed in a later client release.

## Realtime

What the app uses:
- `chat_<match id>`: Broadcast (typing, call signalling, hug) plus Postgres
  Changes on `messages`.
- `matches_badge`: Postgres Changes on `matches` only.
- `public:weather_check_ins`: Postgres Changes on `weather_check_ins` only.

Rules:
- Postgres Changes are authorised by the RLS of the table itself (files 01,
  02, 05), on public and private channels alike. Policies on
  `realtime.messages` apply only to Broadcast and Presence on **private**
  channels.
- `04_realtime_private_channels.sql` lets only the parties of an accepted
  match join and send on the private `chat_<id>` channel.

Order of switches:
1. Apply 04.
2. Build the client with `VITE_REALTIME_PRIVATE=true`. All three channels then
   join with `config: { private: true }` after `realtime.setAuth()`:
   `chat_<id>` (Chats.jsx), `matches_badge` (BottomNav.jsx) and
   `public:weather_check_ins` (Weather.jsx). Without the switch all three stay
   public, as before.
   **Do not turn this switch on before 04 is applied**, or chat broadcasts
   (typing, calls, hug) stop working. Until then the chat channel stays public:
   anyone with the anon key who knows a match id can listen to and send
   broadcasts on it. Chat messages themselves stay protected by 02.
   **`matches_badge` and `public:weather_check_ins` carry only Postgres
   Changes.** It is **unverified** whether a private join of such a channel
   needs a read policy on `realtime.messages`. If it does, the pending-request
   badge and the live weather feed stop updating as soon as the switch is on.
   So, at the same time as the switch: either enable the optional
   `dori_feed_topics_join` policy commented out at the end of 04, or first test
   on a staging project that both channels still receive events without it.
3. Only when every installed client is built with the switch on: in the
   dashboard, Realtime > Settings, disable **"Allow public access"**. Until you
   do, public channels still work for anyone. After you do, every non-private
   join is rejected with `PrivateOnly`, including `matches_badge` and
   `public:weather_check_ins` from older clients that still join them as
   public channels.

Note from the Realtime docs: channel access is checked when a channel is
joined and then cached for the connection. After an unmatch, the other party
can keep receiving broadcasts on an already-open channel until they rejoin or
refresh their token.

## Weather feed and Realtime payloads

The Realtime architecture docs state that Postgres Changes runs the row
through the subscriber's own permissions and **strips columns the
subscriber's role cannot select** before sending. After 05, `user_id` is
therefore no longer included in `weather_check_ins` INSERT payloads. Nothing
else is needed.

If a test shows `user_id` still arriving, here are two options. Neither is
implemented.
- Remove the table from the publication
  (`alter publication supabase_realtime drop table public.weather_check_ins;`)
  and let the client poll.
- Use a trigger that broadcasts only `id, text, country, created_at` from the
  database (`realtime.send`) to a topic the client subscribes to.

## What each file could break, and how to roll it back

Rollback always means restoring what Q3 showed. These statements undo exactly
what each file created:

- **01**: Could break the upsert if the unique index from Q7 is missing (that
  is already true today). Could break any status change the app makes outside
  the table above, and any requests between users with blocks.
  ```sql
  drop trigger if exists dori_matches_guard on public.matches;
  drop policy if exists "dori_matches_select_restrict" on public.matches;
  drop policy if exists "dori_matches_insert_restrict" on public.matches;
  drop policy if exists "dori_matches_update_restrict" on public.matches;
  drop policy if exists "dori_matches_delete_restrict" on public.matches;
  drop policy if exists "dori_matches_select" on public.matches;
  drop policy if exists "dori_matches_insert" on public.matches;
  drop policy if exists "dori_matches_update" on public.matches;
  drop function if exists public.dori_matches_guard();
  drop function if exists public.dori_is_blocked_with(text);
  ```
- **02**: Messages into non-accepted matches are refused. A client-sent
  `created_at` is replaced by the server time. Users can no longer edit
  messages. If you enabled RLS and something else reads `messages` with a user
  key, it is now limited.
  ```sql
  drop trigger if exists dori_messages_set_created_at on public.messages;
  drop trigger if exists dori_messages_no_update on public.messages;
  drop function if exists public.dori_messages_set_created_at();
  drop function if exists public.dori_messages_no_update();
  drop policy if exists "dori_messages_update_restrict" on public.messages;
  drop policy if exists "dori_messages_select_restrict" on public.messages;
  drop policy if exists "dori_messages_insert_restrict" on public.messages;
  drop policy if exists "dori_messages_select" on public.messages;
  drop policy if exists "dori_messages_insert" on public.messages;
  -- if you enabled it and must undo: alter table public.messages disable row level security;
  ```
- **03**: Additive. Breaks nothing.
  `drop function if exists public.discover_profiles();` (the client falls back).
- **04**: No effect while clients use public channels. With
  `VITE_REALTIME_PRIVATE=true`, chat broadcasts work only for accepted matches.
  ```sql
  drop policy if exists "dori_chat_broadcast_receive" on realtime.messages;
  drop policy if exists "dori_chat_broadcast_send" on realtime.messages;
  drop policy if exists "dori_chat_guard_select" on realtime.messages;
  drop policy if exists "dori_chat_guard_insert" on realtime.messages;
  ```
- **05**: Old clients (`select('*')`) can no longer load the feed. Anything
  else reading `user_id` with a user key fails.
  ```sql
  drop policy if exists "dori_weather_insert_restrict" on public.weather_check_ins;
  drop policy if exists "dori_weather_insert" on public.weather_check_ins;
  grant select on table public.weather_check_ins to anon, authenticated;
  ```
- **06**: Uploads under other names, other image types or above 1 MB are
  refused. Existing files named differently (Q15) can no longer be overwritten
  or deleted by users. They stay readable.
  ```sql
  drop policy if exists "dori_avatars_insert_restrict" on storage.objects;
  drop policy if exists "dori_avatars_update_restrict" on storage.objects;
  drop policy if exists "dori_avatars_delete_restrict" on storage.objects;
  update storage.buckets set allowed_mime_types = null, file_size_limit = null where id = 'avatars';
  -- (or the values Q14 showed)
  ```
- **07**: The stored age may change for existing users the next time they
  save (it becomes the true age from dob). Block B: signed-out reads of
  profiles return nothing (see keep-alive).
  ```sql
  drop trigger if exists dori_profiles_derive_age on public.profiles;
  drop function if exists public.dori_profiles_derive_age();
  drop policy if exists "dori_profiles_insert_restrict" on public.profiles;
  drop policy if exists "dori_profiles_update_restrict" on public.profiles;
  drop policy if exists "dori_profiles_insert" on public.profiles;
  drop policy if exists "dori_profiles_update" on public.profiles;
  drop policy if exists "dori_profiles_select_deny_anon" on public.profiles;
  ```
- **08**: Nothing in the app reads reports. Your `delete_user` is not replaced
  unless you uncomment PART 2. Account deletion depends on Q9 (foreign keys).
  If Q10 showed anon could execute it, that is now revoked.
  ```sql
  drop policy if exists "dori_reports_insert_restrict" on public.reports;
  drop policy if exists "dori_reports_select_deny" on public.reports;
  drop policy if exists "dori_reports_insert" on public.reports;
  -- delete_user: if you replaced it, re-create from the definition saved from Q10.
  ```

## If RLS is off on a table

Restrictive policies do nothing on a table without RLS. The last result grid
of each table file (and preflight Q2) shows whether RLS is on. Enabling RLS on
a table that has no permissive policy locks every API user out of it, so each
file has a commented `enable row level security` block. Use it after reading
Q3:

| Table | Already covered by the file's permissive companions | Also needed before enabling (in the commented block) |
|---|---|---|
| `matches` | select, insert, update (party / own request) | nothing |
| `messages` | select, insert (party, accepted) | nothing |
| `profiles` | insert, update (own row) | `select to authenticated using (true)`: Discover fallback, chat names and avatars |
| `weather_check_ins` | insert (own user_id) | `select to anon, authenticated using (true)`: the feed |
| `reports` | insert (own reporter_id) | nothing (the app never reads reports) |

`reports` was created by hand (see `create_reports_table.cjs`), so RLS is
likely off there. Until it is enabled, the 08 PART 1 policies do nothing.

## Keep-alive ping (07 block B)

`.github/workflows/keep-alive.yml` pings
`/rest/v1/profiles?select=id&limit=1` with the anon key every 3 days. After
block B that request **still succeeds (HTTP 200) but returns `[]`**, because
RLS filters rows rather than raising an error. The request still reaches the
database, so it most likely keeps the project from pausing, but that is an
assumption. The same applies to the root scripts that read profiles with the
anon key (`check_gg_blocks.cjs`, `check_ids.cjs`, `count_profiles.cjs`,
`test_chain.cjs`, `test_discover*.cjs`): they now see no rows.

To keep a clean keep-alive that needs no table access, create a trivial
function and ping that instead. It is not part of the files, so add it
yourself if you want it:
```sql
create or replace function public.ping() returns text
language sql stable set search_path = '' as $$ select 'ok' $$;
revoke execute on function public.ping() from public;
grant execute on function public.ping() to anon, authenticated;
```
Then change the workflow to `curl -s -X POST "<project url>/rest/v1/rpc/ping"`
with the same headers.

## Options not implemented (product or owner decisions)

- **A. 18+ minimum age.** Could be added to the 07 trigger (refuse when the
  derived age is under 18). Not done: product decision.
- **B. Owner-only table for private columns (stronger design).** Today any
  signed-in user can still read other users' `device_token`, `dob` and
  `blocked_users` by querying `profiles` directly. 03 only stops the app from
  doing so. Column privileges on `profiles` would break the client's own
  `select('*')`. The clean fix:
  - Move `device_token`, `dob` and `blocked_users` into a new table, e.g.
    `profiles_private(id references profiles, ...)`, with RLS "own row only".
  - Change the client where it reads or writes those columns (AuthContext,
    Profile, Chats block, Discover, push registration).
  - `dori_is_blocked_with()` and `discover_profiles()` are SECURITY DEFINER and
    keep working after pointing them at the new table.
  - The push endpoint can read the receiver's token server-side with
    `SUPABASE_SERVICE_ROLE_KEY` (api/_lib/notifyCore.js reads it), which still
    works once users can no longer read each other's tokens.
- **C. Lock down DELETE on `messages`, and UPDATE/DELETE on
  `weather_check_ins` and `reports`,** with `using (false)` restrictive
  policies, and limit `profiles` DELETE to the own row. The app never does
  these. Not added, because they were outside the agreed scope. (UPDATE on
  `messages` is already locked by 02.) Check Q3 for permissive policies that
  allow them. Example:
  `create policy "dori_messages_delete_deny" on public.messages as restrictive for delete to anon, authenticated using (false);`
- **D. One push per message.** The push endpoint only accepts a message from
  the last 2 minutes, but inside that window the same `message_id` can be
  pushed again and again. To prevent that, the server records each push with
  the service role. Either add a `notified_at` column to `messages`, or create
  a small table keyed by message id (e.g. `message_pushes(message_id primary
  key, pushed_at)`) that only the service role can write. The endpoint then
  sends only if it can claim the message first, e.g.
  `update ... set notified_at = now() where id = $1 and notified_at is null
  returning id`, or an insert that fails on the duplicate key. This needs a
  small change in `api/_lib/notifyCore.js` and `SUPABASE_SERVICE_ROLE_KEY` on
  the server. Users must not be able to write the marker.

## The old root files

`fix_matches_rls.sql` and `fix_matches_rls_all.sql` were removed. They created
or suggested policies that let either party do anything with a match
(including any status change and deletes). They are replaced by
`01_matches.sql`. If Q3 shows any of these live policies, review them and drop
them once 01 is in place:

- "Users can manage their matches" (FOR ALL)
- "Users can update their own matches"
- "Users can delete their own matches"

The 01 restrictive policies and trigger already limit them, so dropping is
cleanup rather than urgent. The 01 permissive companions keep the app working
after the drop. Deleting matches is then not possible for end users, which the
app does not need.

## Smoke tests (run after a file, each one rolls back)

Replace the placeholders with real ids. Each block simulates a signed-in user
and undoes everything at the end. When a step errors, the rest of the block is
skipped. Then run `rollback;` by hand.

```sql
-- 01: a requester must not be able to accept their own request
begin;
select set_config('request.jwt.claims', '{"sub":"<REQUESTER_UUID>","role":"authenticated"}', true);
set local role authenticated;
update public.matches set status = 'accepted' where id = '<PENDING_MATCH_ID>';  -- expect: ERROR 42501
rollback;

-- 02: a non-party sees no messages of a match
begin;
select set_config('request.jwt.claims', '{"sub":"<OTHER_USER_UUID>","role":"authenticated"}', true);
set local role authenticated;
select count(*) from public.messages where match_id = '<MATCH_ID>';            -- expect: 0
rollback;

-- 03: the rpc returns only the 9 public columns and never the caller
begin;
select set_config('request.jwt.claims', '{"sub":"<USER_UUID>","role":"authenticated"}', true);
set local role authenticated;
select * from public.discover_profiles() limit 5;
rollback;

-- 05: user_id is not readable
begin;
set local role authenticated;
select user_id from public.weather_check_ins limit 1;                          -- expect: permission denied
rollback;

-- 07: the server recomputes age
begin;
select set_config('request.jwt.claims', '{"sub":"<USER_UUID>","role":"authenticated"}', true);
set local role authenticated;
update public.profiles set age = 99 where id = '<USER_UUID>' returning dob, age; -- expect: age from dob, not 99
rollback;
```

## What was checked in the docs, and what is assumed

Confirmed from current docs (Supabase docs, the Supabase Realtime repository
docs, PostgreSQL docs, via Context7):
- Realtime Authorization uses RLS policies on `realtime.messages`.
  `realtime.topic()` returns the channel topic, and the `extension` column is
  `'broadcast'` or `'presence'`. The table ships with RLS enabled and no
  policies, so private channels deny by default.
- Private channels are only enforced after disabling **"Allow public access"**
  in Realtime Settings. With it disabled, non-private joins are rejected with
  `PrivateOnly`.
- Channel access is cached per connection until rejoin or a new token.
- Postgres Changes deliver only rows the subscriber may read under the table's
  RLS, on public and private channels. Columns the role cannot select are
  stripped. DELETE events are not RLS-checked (only the primary key is sent).
- Storage: upload needs INSERT on `storage.objects`. Upsert additionally needs
  SELECT and UPDATE. `storage.filename()` and `storage.foldername()` exist as
  helpers. They are not used, because the full name is checked.
- SECURITY DEFINER functions should `set search_path = ''`, schema-qualify
  everything, and have EXECUTE revoked from `public` and `anon`.
- PostgreSQL: restrictive policies are AND-ed, and at least one permissive
  policy must allow access. `INSERT ... ON CONFLICT DO UPDATE` checks the
  proposed row against INSERT policies even when a conflict happens, checks
  the existing and new rows against SELECT policies, and on the update path
  checks UPDATE USING on the existing row (it errors rather than skipping) and
  UPDATE WITH CHECK on the new row.

Assumed (not verified):
- Whether joining a *private* channel used only for Postgres Changes needs a
  read policy on `realtime.messages`. This is why the optional block is at the
  end of 04. It matters as soon as the client is built with
  `VITE_REALTIME_PRIVATE=true`, because `matches_badge` and
  `public:weather_check_ins` then join as private (see "Realtime").
- That `current_user` inside an invoker trigger is the API role (`anon` or
  `authenticated`, set by PostgREST/Storage/Realtime). Also that foreign-key
  cascades and SECURITY DEFINER functions run as the owner.
- That supabase-js `insert()` without `.select()` does not read the row back,
  so the reports and weather inserts need no SELECT right.
- That the SQL editor role can create policies on `storage.objects` and
  `realtime.messages`, and can delete from `auth.users`.
- That the database time zone question does not matter: 07 uses the UTC date
  explicitly.
- That an empty-result keep-alive request still counts as activity.
- Everything in the "Check before each file" table.
