-- S5 fixes: run once in Supabase > SQL Editor.
-- Lets a student delete their OWN uploaded files from the private 'documents'
-- bucket. The app needs this to clean up a file when saving its database
-- record fails, so no orphan files are left in storage.

drop policy if exists "Students delete own files" on storage.objects;

create policy "Students delete own files" on storage.objects
  for delete to authenticated using (
    bucket_id = 'documents'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
