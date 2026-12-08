-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 03_discover_rpc.sql  -  public.discover_profiles()
-- (Self-contained; it does not depend on objects from 01/02.)
--
-- What it does: gives the Discover screen the profile cards it needs WITHOUT
-- the private columns (device_token, dob, blocked_users, ...). Returns exactly
--   id, first_name, age, gender, country, bio, avatar_url, current_mood, looking_for
-- for every profile except
--   * the caller,
--   * profiles the caller has blocked,
--   * profiles that have blocked the caller.
-- Returns no rows when there is no signed-in user. Executable by
-- 'authenticated' only.
--
-- Why it is created from a DO block: RETURNS TABLE needs concrete column
-- types, and the live types are unknown (age may be int or text, gender may be
-- an enum, ...). The DO block reads each column's real type from the catalog
-- and creates the function with exactly those types, so supabase-js receives
-- normal row objects (an array of { id, first_name, ... }), and PostgREST
-- filters / order on the rpc keep working. If a column type changes later,
-- re-run this file.
-- =============================================================================

begin;

do $do$
declare
  cols     text[] := array['id', 'first_name', 'age', 'gender', 'country', 'bio',
                           'avatar_url', 'current_mood', 'looking_for'];
  col      text;
  col_type text;
  ret_list text := '';
  sel_list text := '';
begin
  if to_regclass('public.profiles') is null then
    raise exception 'dori 03: table public.profiles does not exist';
  end if;

  -- Fully qualify type names (e.g. public.gender_enum) in the generated DDL.
  perform set_config('search_path', '', true);

  foreach col in array cols loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod)
      into col_type
      from pg_catalog.pg_attribute a
     where a.attrelid = 'public.profiles'::regclass
       and a.attname = col
       and a.attnum > 0
       and not a.attisdropped;

    if col_type is null then
      raise exception 'dori 03: column public.profiles.% does not exist', col;
    end if;

    ret_list := ret_list || case when ret_list = '' then '' else ', ' end
                || pg_catalog.format('%I %s', col, col_type);
    sel_list := sel_list || case when sel_list = '' then '' else ', ' end
                || pg_catalog.format('p.%I', col);
  end loop;

  -- Dropped first so a re-run can change the return types.
  execute 'drop function if exists public.discover_profiles()';

  execute pg_catalog.format($fn$
    create function public.discover_profiles()
    returns table (%s)
    language sql
    stable
    security definer
    set search_path = ''
    as $body$
      with me as (
        -- ids the caller has blocked, as text (from jsonb array)
        select coalesce(array(
                 select b.v
                 from public.profiles x
                 cross join lateral pg_catalog.jsonb_array_elements_text(
                   case
                     when pg_catalog.jsonb_typeof(x.blocked_users) = 'array' then x.blocked_users
                     else '[]'::jsonb
                   end
                 ) as b(v)
                 where x.id::text = auth.uid()::text
               ), '{}'::text[]) as blocked
      )
      select %s
      from public.profiles p
      cross join me
      where auth.uid() is not null
        and p.id::text <> auth.uid()::text
        and not (p.id::text = any (me.blocked))
        and not exists (
          select 1
          from pg_catalog.jsonb_array_elements_text(
            case
              when pg_catalog.jsonb_typeof(p.blocked_users) = 'array' then p.blocked_users
              else '[]'::jsonb
            end
          ) as pb(v)
          where pb.v = auth.uid()::text
        )
    $body$
  $fn$, ret_list, sel_list);

  execute 'revoke execute on function public.discover_profiles() from public, anon';
  execute 'grant execute on function public.discover_profiles() to authenticated';
  execute $c$comment on function public.discover_profiles() is
    'Discover cards: public profile columns only; excludes caller and blocks in both directions. See supabase/sql/README.md.'$c$;
end
$do$;

-- Ask PostgREST to pick up the new function right away.
notify pgrst, 'reload schema';

commit;
