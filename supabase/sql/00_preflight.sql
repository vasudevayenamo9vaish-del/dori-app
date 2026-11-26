-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 00_preflight.sql
--
-- READ-ONLY. Nothing in this file changes the database. Run each query on its
-- own (the SQL editor shows only the last result of a multi-statement run) and
-- compare the output with the "Assumptions" table in supabase/sql/README.md.
-- =============================================================================


-- Q1. Columns and types of the tables the hardening files touch.
--     Check: ids are uuid (or text), matches.status is text/enum, blocked_users
--     is an ARRAY (uuid[] or text[]), dob is date (or text), age is integer.
select table_name, column_name, data_type, udt_name, is_nullable, column_default
from information_schema.columns
where table_schema = 'public'
  and table_name in ('profiles', 'matches', 'messages', 'weather_check_ins', 'reports')
order by table_name, ordinal_position;


-- Q2. Is RLS enabled (and forced) on each table?
--     Restrictive policies only take effect where relrowsecurity = true.
select n.nspname as schema, c.relname as table_name,
       c.relrowsecurity as rls_enabled, c.relforcerowsecurity as rls_forced
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where (n.nspname = 'public' and c.relname in ('profiles', 'matches', 'messages', 'weather_check_ins', 'reports'))
   or (n.nspname = 'storage' and c.relname in ('objects', 'buckets'))
   or (n.nspname = 'realtime' and c.relname = 'messages')
order by 1, 2;


-- Q3. Every live policy on these tables (permissive and restrictive).
--     Save this output: it is your rollback reference.
select schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check
from pg_policies
where (schemaname = 'public' and tablename in ('profiles', 'matches', 'messages', 'weather_check_ins', 'reports'))
   or (schemaname = 'storage' and tablename = 'objects')
   or (schemaname = 'realtime' and tablename = 'messages')
order by schemaname, tablename, cmd, policyname;


-- Q4. Table-level privileges for anon / authenticated.
select table_name, grantee, string_agg(privilege_type, ', ' order by privilege_type) as privileges
from information_schema.role_table_grants
where table_schema = 'public'
  and table_name in ('profiles', 'matches', 'messages', 'weather_check_ins', 'reports')
  and grantee in ('anon', 'authenticated')
group by table_name, grantee
order by table_name, grantee;


-- Q5. Column-level grants for anon / authenticated on profiles and weather_check_ins.
--     (Normally empty or "all columns" because Supabase grants at table level.)
select table_name, grantee, column_name, privilege_type
from information_schema.column_privileges
where table_schema = 'public'
  and table_name in ('profiles', 'weather_check_ins')
  and grantee in ('anon', 'authenticated')
order by table_name, grantee, column_name, privilege_type;


-- Q6. Can anon read profiles at all? (privilege check; RLS is separate, see Q3)
select has_table_privilege('anon', 'public.profiles', 'select')          as anon_can_select_profiles,
       has_table_privilege('authenticated', 'public.profiles', 'select') as authenticated_can_select_profiles;


-- Q7. Unique constraint / index behind the Discover upsert
--     (onConflict: 'requester_id,receiver_id'). 01_matches.sql assumes it exists.
select i.indexrelid::regclass as index_name, i.indisunique, i.indisprimary,
       pg_get_indexdef(i.indexrelid) as definition
from pg_index i
where i.indrelid = 'public.matches'::regclass
order by 1;


-- Q8. Existing (non-internal) triggers on these tables.
--     A trigger that already rewrites status or age would interact with 01 / 07.
select event_object_table as table_name, trigger_name, action_timing, event_manipulation, action_statement
from information_schema.triggers
where event_object_schema = 'public'
  and event_object_table in ('profiles', 'matches', 'messages', 'weather_check_ins', 'reports')
order by 1, 2, 4;


-- Q9. Foreign keys pointing at profiles / auth.users / matches, with delete rules.
--     delete_user() (file 08) depends on these: NO ACTION/RESTRICT blocks the
--     account delete; CASCADE / SET NULL are fine (cascades run as the table
--     owner, which the 01 trigger does not check).
select con.conrelid::regclass  as referencing_table,
       con.conname             as constraint_name,
       con.confrelid::regclass as referenced_table,
       case con.confdeltype
         when 'a' then 'NO ACTION' when 'r' then 'RESTRICT' when 'c' then 'CASCADE'
         when 'n' then 'SET NULL'  when 'd' then 'SET DEFAULT' end as on_delete,
       pg_get_constraintdef(con.oid) as definition
from pg_constraint con
where con.contype = 'f'
  and con.confrelid in ('auth.users'::regclass, 'public.profiles'::regclass, 'public.matches'::regclass)
order by 1, 2;


-- Q10. Current definition of delete_user and who may execute it.
select p.oid::regprocedure as signature,
       p.prosecdef as security_definer,
       p.proconfig as settings,
       pg_get_userbyid(p.proowner) as owner,
       pg_get_function_result(p.oid) as returns,
       has_function_privilege('anon', p.oid, 'execute') as anon_can_execute,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated_can_execute,
       pg_get_functiondef(p.oid) as definition
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'delete_user';


-- Q11. Functions this hardening creates (should be empty before the first run).
select p.oid::regprocedure as signature, p.prosecdef as security_definer
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname in ('discover_profiles', 'dori_is_blocked_with', 'dori_matches_guard', 'dori_profiles_derive_age');


-- Q12. Tables in the supabase_realtime publication (postgres_changes source).
select schemaname, tablename
from pg_publication_tables
where pubname = 'supabase_realtime'
order by 1, 2;


-- Q13. Replica identity of realtime tables ('f' = full sends old rows too).
select c.relname, c.relreplident
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'public' and c.relname in ('matches', 'messages', 'weather_check_ins');


-- Q14. Storage bucket settings for avatars.
select id, name, public, allowed_mime_types, file_size_limit
from storage.buckets
where id = 'avatars' or name = 'avatars';


-- Q15. Object names in avatars that would NOT match the "<uid>-..." rule of
--      06_storage_avatars.sql (existing files stay readable; only their
--      owner-side overwrite/delete would be refused).
select name, owner, created_at
from storage.objects
where bucket_id = 'avatars'
  and (owner is null or not starts_with(name, owner::text || '-'))
order by created_at desc
limit 50;


-- Q16. Shape of blocked_users values and dob values that would not parse as a date.
select id, pg_typeof(blocked_users) as blocked_users_type, blocked_users
from public.profiles
where blocked_users is not null
limit 5;

select id, dob::text as dob_text, age
from public.profiles
where dob is not null
  and dob::text !~ '^\d{4}-\d{2}-\d{2}'
limit 20;


-- Q17. matches.status values actually in use (01 assumes pending/accepted/declined).
select status::text as status, count(*) from public.matches group by 1 order by 1;
