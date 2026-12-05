-- يُطبَّق بعد مخطط المنصة: مشغّلات الإشعار للجداول الأربعة المنشورة في Realtime
do $$
declare t text;
begin
  foreach t in array array['attendance', 'payments', 'sessions', 'scores', 'day_closings'] loop
    execute format('drop trigger if exists dev_rt_%1$s on public.%1$I', t);
    execute format('create trigger dev_rt_%1$s after insert or update or delete on public.%1$I for each row execute function dev.notify_change()', t);
  end loop;
end $$;
