-- NOT APPLIED. NOT TESTED against the live database. Review before running. Run in the Supabase SQL editor in numeric order.
-- =============================================================================
-- 06_storage_avatars.sql  -  avatar uploads (storage bucket 'avatars')
--
-- What this enforces in bucket 'avatars' (other buckets are not affected):
--   * Upload, overwrite (upsert), rename/move and delete only for objects whose
--     name starts with "<your user id>-". The app uploads flat names
--     `${user.id}-${Date.now()}.jpeg` (Profile.jsx), so its own uploads pass.
--     The full object name is checked (not storage.filename(name)), so a
--     "folder/<uid>-x" path does not pass either.
--   * Reading (public URLs) is unchanged.
--   * Bucket limits: JPEG/PNG/WebP only, max 1 MB per file.
--
-- Upsert needs INSERT + SELECT + UPDATE to be granted by your existing
-- (permissive) policies; this file only narrows them. Check 00_preflight Q3.
-- =============================================================================

begin;

do $$
begin
  if not exists (select 1 from storage.buckets where id = 'avatars') then
    raise exception 'dori 06: storage bucket avatars does not exist';
  end if;
end
$$;


drop policy if exists "dori_avatars_insert_restrict" on storage.objects;
create policy "dori_avatars_insert_restrict" on storage.objects
  as restrictive for insert to anon, authenticated
  with check (
    bucket_id <> 'avatars'
    or starts_with(name, (select auth.uid())::text || '-')
  );

drop policy if exists "dori_avatars_update_restrict" on storage.objects;
create policy "dori_avatars_update_restrict" on storage.objects
  as restrictive for update to anon, authenticated
  using (
    bucket_id <> 'avatars'
    or starts_with(name, (select auth.uid())::text || '-')
  )
  with check (
    bucket_id <> 'avatars'
    or starts_with(name, (select auth.uid())::text || '-')
  );

drop policy if exists "dori_avatars_delete_restrict" on storage.objects;
create policy "dori_avatars_delete_restrict" on storage.objects
  as restrictive for delete to anon, authenticated
  using (
    bucket_id <> 'avatars'
    or starts_with(name, (select auth.uid())::text || '-')
  );


-- Bucket limits. The client resizes to max 300x300 px and encodes JPEG at
-- quality 0.8 (Profile.jsx), i.e. typically well under 100 KB; 1 MB leaves
-- plenty of headroom. PNG/WebP are allowed in case the client changes format.
update storage.buckets
set allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'],
    file_size_limit    = 1048576   -- 1 MB, in bytes
where id = 'avatars';

commit;
