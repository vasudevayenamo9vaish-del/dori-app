-- =============================================================================
-- 10_profiles_private_and_realtime.sql
--
-- 1. Adds the optional private Realtime channel policy (`dori_feed_topics_join`)
--    needed when VITE_REALTIME_PRIVATE=true for matches_badge & weather feed.
-- 2. Implements README Option B: moves sensitive columns (dob, device_token,
--    blocked_users) into owner-only `public.profiles_private`, backfills data,
--    keeps age server-derived, updates block/discover/delete functions, and
--    revokes SELECT on those 3 private columns from `public.profiles`.
-- =============================================================================

begin;

-- 1. Private Realtime policy for feed topics (required with VITE_REALTIME_PRIVATE=true).
drop policy if exists "dori_feed_topics_join" on realtime.messages;
create policy "dori_feed_topics_join" on realtime.messages
  as permissive for select to authenticated
  using ((select realtime.topic()) in ('matches_badge', 'public:weather_check_ins'));

-- 2. Owner-only private profile table.
create table if not exists public.profiles_private (
  id uuid primary key references public.profiles(id) on delete cascade,
  dob date,
  device_token text,
  blocked_users jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default timezone('utc'::text, now())
);

alter table public.profiles_private enable row level security;

drop policy if exists "dori_profiles_private_select_own" on public.profiles_private;
create policy "dori_profiles_private_select_own" on public.profiles_private
  as permissive for select to authenticated
  using (id = (select auth.uid()));

drop policy if exists "dori_profiles_private_insert_own" on public.profiles_private;
create policy "dori_profiles_private_insert_own" on public.profiles_private
  as permissive for insert to authenticated
  with check (id = (select auth.uid()));

drop policy if exists "dori_profiles_private_update_own" on public.profiles_private;
create policy "dori_profiles_private_update_own" on public.profiles_private
  as permissive for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

drop policy if exists "dori_profiles_private_delete_own" on public.profiles_private;
create policy "dori_profiles_private_delete_own" on public.profiles_private
  as permissive for delete to authenticated
  using (id = (select auth.uid()));

-- 3. Backfill existing private fields from public.profiles.
insert into public.profiles_private (id, dob, device_token, blocked_users)
select id, dob, device_token, coalesce(blocked_users, '[]'::jsonb)
from public.profiles
on conflict (id) do update
  set dob = coalesce(public.profiles_private.dob, excluded.dob),
      device_token = coalesce(public.profiles_private.device_token, excluded.device_token),
      blocked_users = case
        when public.profiles_private.blocked_users = '[]'::jsonb then excluded.blocked_users
        else public.profiles_private.blocked_users
      end;

-- Scrub old copies on public.profiles now that profiles_private owns them.
update public.profiles
set dob = null,
    device_token = null,
    blocked_users = '[]'::jsonb
where dob is not null
   or device_token is not null
   or blocked_users is distinct from '[]'::jsonb;

-- 4. Keep public.profiles.age derived from profiles_private.dob on the server.
create or replace function public.dori_profiles_private_sync_age()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.dob is not null then
    update public.profiles
    set age = pg_catalog.date_part(
                'year',
                pg_catalog.age(((now() at time zone 'utc')::date)::timestamp, new.dob::timestamp)
              )::int
    where id = new.id;
  end if;
  return new;
end;
$$;

revoke execute on function public.dori_profiles_private_sync_age() from public, anon, authenticated;

drop trigger if exists dori_profiles_private_sync_age on public.profiles_private;
create trigger dori_profiles_private_sync_age
  after insert or update of dob on public.profiles_private
  for each row execute function public.dori_profiles_private_sync_age();

create or replace function public.dori_profiles_derive_age()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  d date;
begin
  if new.dob is not null and pg_catalog.btrim(new.dob::text) <> '' then
    begin
      d := new.dob::text::date;
    exception when others then
      d := null;
    end;
  end if;

  if d is null then
    select pp.dob into d
    from public.profiles_private pp
    where pp.id = new.id;
  end if;

  if d is not null then
    new.age := pg_catalog.date_part(
                 'year',
                 pg_catalog.age(((now() at time zone 'utc')::date)::timestamp, d::timestamp)
               )::int;
  end if;
  return new;
end;
$$;

revoke execute on function public.dori_profiles_derive_age() from public, anon, authenticated;

-- 5. Point dori_is_blocked_with() and discover_profiles() at profiles_private.
create or replace function public.dori_is_blocked_with(other_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles_private pp
    cross join lateral pg_catalog.jsonb_array_elements_text(
      case
        when pg_catalog.jsonb_typeof(pp.blocked_users) = 'array' then pp.blocked_users
        else '[]'::jsonb
      end
    ) as b(blocked_id)
    where (pp.id::text = auth.uid()::text and b.blocked_id = other_id)
       or (pp.id::text = other_id and b.blocked_id = auth.uid()::text)
  );
$$;

revoke execute on function public.dori_is_blocked_with(text) from public, anon;
grant execute on function public.dori_is_blocked_with(text) to authenticated;

drop function if exists public.discover_profiles();
create function public.discover_profiles()
returns table (
  id uuid,
  first_name text,
  age integer,
  gender text,
  country text,
  bio text,
  avatar_url text,
  current_mood text,
  looking_for text
)
language sql
stable
security definer
set search_path = ''
as $$
  with me as (
    select coalesce(array(
             select b.v
             from public.profiles_private x
             cross join lateral pg_catalog.jsonb_array_elements_text(
               case
                 when pg_catalog.jsonb_typeof(x.blocked_users) = 'array' then x.blocked_users
                 else '[]'::jsonb
               end
             ) as b(v)
             where x.id::text = auth.uid()::text
           ), '{}'::text[]) as blocked
  )
  select p.id, p.first_name, p.age, p.gender, p.country, p.bio, p.avatar_url, p.current_mood, p.looking_for
  from public.profiles p
  cross join me
  where auth.uid() is not null
    and p.id::text <> auth.uid()::text
    and not (p.id::text = any (me.blocked))
    and not exists (
      select 1
      from public.profiles_private pp
      cross join lateral pg_catalog.jsonb_array_elements_text(
        case
          when pg_catalog.jsonb_typeof(pp.blocked_users) = 'array' then pp.blocked_users
          else '[]'::jsonb
        end
      ) as pb(v)
      where pp.id = p.id
        and pb.v = auth.uid()::text
    )
$$;

revoke execute on function public.discover_profiles() from public, anon;
grant execute on function public.discover_profiles() to authenticated;

-- 6. Update delete_user() to also clean up profiles_private.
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

  delete from public.profiles_private
  where id = uid;

  delete from public.profiles
  where id = uid;

  delete from auth.users
  where id = uid;
end;
$$;

revoke execute on function public.delete_user() from public, anon;
grant execute on function public.delete_user() to authenticated;

-- 7. Revoke SELECT on private columns from public.profiles (table-level revoke + explicit column grant).
revoke select on table public.profiles from anon, authenticated;

do $$
declare
  col text;
begin
  for col in
    select column_name
    from information_schema.columns
    where table_schema = 'public' and table_name = 'profiles'
      and column_name in ('dob', 'device_token', 'blocked_users')
  loop
    execute format('revoke select (%I) on table public.profiles from anon, authenticated', col);
  end loop;
end
$$;

grant select (id, first_name, age, bio, avatar_url, current_mood, looking_for, created_at, country, gender)
  on table public.profiles to anon, authenticated;

notify pgrst, 'reload schema';

commit;
