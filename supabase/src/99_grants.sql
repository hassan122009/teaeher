-- ============================================================================
-- 99_grants.sql — صلاحيات التنفيذ، Realtime، تخزين الصور
-- ============================================================================

-- لا أحد ينفّذ دوال public افتراضيًا، ثم نمنح بشكل صريح
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on all functions in schema public to authenticated;

-- البوابة وفحص الاتصال فقط متاحان للزائر (anon)
revoke execute on function public.me() from anon;
grant execute on function public.portal_data(text, text) to anon, authenticated;
grant execute on function public.schema_version() to anon, authenticated;

-- الدوال الداخلية (مخطط app) تُستدعى من سياسات RLS ودوال القراءة
revoke execute on all functions in schema app from public, anon;
grant execute on all functions in schema app to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Realtime: التزامن اللحظي بين أجهزة المعلم والمساعد
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    foreach t in array array['attendance', 'payments', 'sessions', 'scores', 'day_closings'] loop
      begin
        execute format('alter publication supabase_realtime add table public.%I', t);
      exception when duplicate_object then null;
      end;
    end loop;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- Storage: صور الطلاب (bucket خاص؛ كل معلم في مجلد باسم org_id)
-- ---------------------------------------------------------------------------
do $$
begin
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('student-photos', 'student-photos', false, 1048576, array['image/jpeg', 'image/png', 'image/webp'])
  on conflict (id) do nothing;

  drop policy if exists student_photos_select on storage.objects;
  drop policy if exists student_photos_insert on storage.objects;
  drop policy if exists student_photos_update on storage.objects;
  drop policy if exists student_photos_delete on storage.objects;

  create policy student_photos_select on storage.objects for select to authenticated
    using (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text);
  create policy student_photos_insert on storage.objects for insert to authenticated
    with check (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text);
  create policy student_photos_update on storage.objects for update to authenticated
    using (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text)
    with check (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text);
  create policy student_photos_delete on storage.objects for delete to authenticated
    using (bucket_id = 'student-photos' and (storage.foldername(name))[1] = (select app.my_org())::text and (select app.is_owner()));
exception when others then
  raise notice 'تعذر إعداد تخزين الصور تلقائيًا (%). أنشئ bucket باسم student-photos يدويًا من لوحة Storage.', sqlerrm;
end $$;

-- تحديث ذاكرة PostgREST المؤقتة للمخطط
notify pgrst, 'reload schema';
