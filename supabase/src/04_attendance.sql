-- ============================================================================
-- 04_attendance.sql — اليوم ووضع الحصة: المسح، الواجب، الإغلاق، التحصيل
-- ============================================================================

-- رصيد الطالب الحالي (المستحق - المدفوع)
create or replace function app.balance_of(p_student uuid) returns numeric
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce((select sum(amount) from public.charges  where student_id = p_student and voided_at is null), 0)
       - coalesce((select sum(amount) from public.payments where student_id = p_student and voided_at is null), 0)
$$;

-- ---------------------------------------------------------------------------
-- احتساب المستحق عند الحضور حسب نمط الدفع (بالحصة / شهري / باقة)
-- ---------------------------------------------------------------------------
create or replace function app.bill_attendance(p_att_id uuid, p_staff uuid) returns numeric
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  a public.attendance;
  ses public.sessions;
  g public.groups;
  e public.enrollments;
  v_amount numeric := 0;
  v_ch uuid;
begin
  select * into a from public.attendance where id = p_att_id;
  if a.id is null or a.status not in ('present', 'late') or a.consumed_pkg then
    return 0;
  end if;
  if a.charge_id is not null and exists (select 1 from public.charges where id = a.charge_id and voided_at is null) then
    return 0;
  end if;
  select * into ses from public.sessions where id = a.session_id;
  select * into g from public.groups where id = ses.group_id;
  select * into e from public.enrollments where student_id = a.student_id and group_id = ses.group_id and status = 'active';

  if a.is_guest or e.id is null then
    v_amount := coalesce(ses.price, 0);
    if v_amount > 0 then
      insert into public.charges (org_id, student_id, center_id, group_id, session_id, attendance_id, kind, description, amount, due_on, created_by)
      values (a.org_id, a.student_id, ses.center_id, ses.group_id, ses.id, a.id, 'session',
              'حصة ' || g.name || ' (ضيف)', v_amount, ses.session_date, p_staff)
      returning id into v_ch;
      update public.attendance set charge_id = v_ch where id = a.id;
    end if;
    return v_amount;
  end if;

  if g.billing_mode = 'per_session' then
    v_amount := app.enrollment_price(e, g);
    if v_amount > 0 then
      insert into public.charges (org_id, student_id, center_id, group_id, session_id, attendance_id, kind, description, amount, due_on, created_by)
      values (a.org_id, a.student_id, ses.center_id, ses.group_id, ses.id, a.id, 'session',
              'حصة ' || g.name, v_amount, ses.session_date, p_staff)
      returning id into v_ch;
      update public.attendance set charge_id = v_ch where id = a.id;
    end if;
  elsif g.billing_mode = 'monthly' then
    perform app.ensure_monthly_charges(a.org_id, ses.session_date, g.id);
    v_amount := 0;
  else -- package
    if e.pkg_remaining <= 0 then
      v_amount := app.enrollment_price(e, g);
      if v_amount > 0 then
        insert into public.charges (org_id, student_id, center_id, group_id, session_id, attendance_id, kind, description, amount, due_on, created_by)
        values (a.org_id, a.student_id, ses.center_id, ses.group_id, ses.id, a.id, 'package',
                'باقة ' || g.package_sessions || ' حصص — ' || g.name, v_amount, ses.session_date, p_staff)
        returning id into v_ch;
        update public.attendance set charge_id = v_ch where id = a.id;
      end if;
      update public.enrollments set pkg_remaining = g.package_sessions where id = e.id;
    end if;
    update public.enrollments set pkg_remaining = pkg_remaining - 1 where id = e.id;
    update public.attendance set consumed_pkg = true where id = a.id;
  end if;
  return v_amount;
end $$;

-- إلغاء مستحق حضور (عند التراجع أو التحويل إلى غياب)
create or replace function app.unbill_attendance(p_att_id uuid, p_staff uuid, p_reason text) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  a public.attendance;
  ch public.charges;
begin
  select * into a from public.attendance where id = p_att_id;
  if a.id is null then return; end if;
  if a.charge_id is not null then
    select * into ch from public.charges where id = a.charge_id;
    if ch.id is not null and ch.voided_at is null then
      update public.charges set voided_at = now(), voided_by = p_staff, void_reason = p_reason where id = ch.id;
    end if;
    if ch.kind = 'package' then
      -- أُلغيت الباقة التي بدأها هذا الحضور
      update public.enrollments set pkg_remaining = 0
       where student_id = a.student_id and group_id = a.group_id and status = 'active';
    elsif a.consumed_pkg then
      update public.enrollments set pkg_remaining = pkg_remaining + 1
       where student_id = a.student_id and group_id = a.group_id and status = 'active';
    end if;
  elsif a.consumed_pkg then
    update public.enrollments set pkg_remaining = pkg_remaining + 1
     where student_id = a.student_id and group_id = a.group_id and status = 'active';
  end if;
  update public.attendance set charge_id = null, consumed_pkg = false where id = a.id;
end $$;

-- ---------------------------------------------------------------------------
-- بطاقة الطالب المختصرة (تُعاد بعد كل مسح)
-- ---------------------------------------------------------------------------
create or replace function app.student_card(p_stu public.students, p_ses public.sessions, p_att public.attendance) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  v_last jsonb;
begin
  select jsonb_build_object('status', a.homework, 'date', se.session_date)
    into v_last
    from public.attendance a join public.sessions se on se.id = a.session_id
   where a.student_id = p_stu.id and a.deleted_at is null and a.homework is not null
     and se.id <> p_ses.id and se.session_date <= p_ses.session_date
   order by se.session_date desc, se.start_time desc limit 1;
  return jsonb_build_object(
    'student', jsonb_build_object('id', p_stu.id, 'name', p_stu.name, 'code', p_stu.code,
                                  'photo_url', p_stu.photo_url, 'status', p_stu.status),
    'group', (select jsonb_build_object('id', g.id, 'name', g.name) from public.groups g where g.id = p_ses.group_id),
    'balance', app.balance_of(p_stu.id),
    'last_homework', v_last,
    'attendance', case when p_att.id is null then null else
        jsonb_build_object('id', p_att.id, 'status', p_att.status, 'homework', p_att.homework,
                           'scanned_at', p_att.scanned_at, 'is_guest', p_att.is_guest) end
  );
end $$;

-- ---------------------------------------------------------------------------
-- حصص اليوم (قراءة؛ تحترم RLS)
-- ---------------------------------------------------------------------------
create or replace function public.get_today(p_date date default null) returns jsonb
language plpgsql stable set search_path = public, pg_temp as $$
declare
  v_org uuid := app.my_org();
  d date;
begin
  if v_org is null then
    perform app.fail('الحساب غير مرتبط بمساحة عمل.', 'not_staff');
  end if;
  d := coalesce(p_date, app.org_today(v_org));
  return jsonb_build_object(
    'date', d,
    'sessions', coalesce((
      select jsonb_agg(to_jsonb(x) order by x.start_time, x.group_name)
        from (
          select s.id, s.group_id, g.name as group_name, g.grade, g.next_homework, s.center_id, c.name as center_name,
                 to_char(s.start_time, 'HH24:MI') as start_time, to_char(s.end_time, 'HH24:MI') as end_time,
                 s.status, s.kind, s.price, s.note,
                 (select count(*) from public.enrollments e
                   where e.group_id = s.group_id and e.status = 'active' and e.starts_on <= s.session_date) as expected,
                 (select count(*) from public.attendance a
                   where a.session_id = s.id and a.deleted_at is null and a.status in ('present', 'late')) as present,
                 (select coalesce(sum(p.amount), 0) from public.payments p
                   where p.session_id = s.id and p.voided_at is null) as collected
            from public.sessions s
            join public.groups g on g.id = s.group_id
            join public.centers c on c.id = s.center_id
           where s.session_date = d
        ) x), '[]'::jsonb),
    'collected_today', coalesce((select sum(p.amount) from public.payments p where p.paid_on = d and p.voided_at is null), 0)
  );
end $$;

-- ---------------------------------------------------------------------------
-- قائمة طلاب الحصة (المتوقعون + من حضر) — تُستخدم للعدّاد والقوائم ووضع عدم الاتصال
-- ---------------------------------------------------------------------------
create or replace function public.session_roster(p_session_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  ses public.sessions;
  g public.groups;
  v_rows jsonb;
  v_counts jsonb;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then
    perform app.fail('الحصة غير موجودة.', 'session_not_found');
  end if;
  perform app.assert_center(s, ses.center_id);
  select * into g from public.groups where id = ses.group_id;

  with exp as (
    select e.student_id from public.enrollments e
     where e.group_id = ses.group_id and e.status = 'active' and e.starts_on <= ses.session_date
  ), att as (
    select * from public.attendance a where a.session_id = ses.id and a.deleted_at is null
  ), ids as (
    select student_id, bool_or(enrolled) as enrolled
      from (select student_id, true as enrolled from exp union all select student_id, false from att) u
     group by student_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'student_id', st.id, 'name', st.name, 'code', st.code, 'photo_url', st.photo_url, 'student_status', st.status,
           'enrolled', ids.enrolled,
           'attendance_id', a.id, 'status', a.status, 'scanned_at', a.scanned_at, 'homework', a.homework,
           'is_guest', coalesce(a.is_guest, false), 'method', a.method,
           'balance', app.balance_of(st.id)
         ) order by st.name), '[]'::jsonb)
    into v_rows
    from ids
    join public.students st on st.id = ids.student_id and st.deleted_at is null
    left join att a on a.student_id = st.id;

  select jsonb_build_object(
           'expected', (select count(*) from public.enrollments e
                         where e.group_id = ses.group_id and e.status = 'active' and e.starts_on <= ses.session_date),
           'present',  count(*) filter (where a.status in ('present', 'late')),
           'late',     count(*) filter (where a.status = 'late'),
           'excused',  count(*) filter (where a.status = 'excused'),
           'absent',   count(*) filter (where a.status = 'absent'),
           'guests',   count(*) filter (where a.is_guest and a.status in ('present', 'late')),
           'collected', (select coalesce(sum(p.amount), 0) from public.payments p where p.session_id = ses.id and p.voided_at is null)
         )
    into v_counts
    from public.attendance a where a.session_id = ses.id and a.deleted_at is null;

  return jsonb_build_object(
    'session', jsonb_build_object(
        'id', ses.id, 'group_id', ses.group_id, 'group_name', g.name, 'grade', g.grade, 'billing_mode', g.billing_mode,
        'next_homework', g.next_homework,
        'center_id', ses.center_id, 'center_name', (select name from public.centers where id = ses.center_id),
        'date', ses.session_date, 'start_time', to_char(ses.start_time, 'HH24:MI'), 'end_time', to_char(ses.end_time, 'HH24:MI'),
        'status', ses.status, 'kind', ses.kind, 'price', ses.price, 'note', ses.note),
    'counts', v_counts,
    'rows', v_rows
  );
end $$;

-- ---------------------------------------------------------------------------
-- تسجيل الحضور بمسح الكارت أو كتابة الكود أو اختيار الطالب
-- (يعيد دائمًا نتيجة منظّمة: level = green | yellow | red)
-- ---------------------------------------------------------------------------
create or replace function public.checkin(
  p_session_id uuid,
  p_code text default null,
  p_student_id uuid default null,
  p_method text default 'qr',
  p_at timestamptz default null,
  p_force boolean default false
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  ses public.sessions;
  stu public.students;
  crd public.cards;
  enr public.enrollments;
  att public.attendance;
  v_code text := nullif(btrim(app.norm_digits(coalesce(p_code, ''))), '');
  v_now timestamptz := least(coalesce(p_at, now()), now());
  v_status text := 'present';
  v_guest boolean := false;
  v_method text := case when p_method in ('qr', 'code', 'manual') then p_method else 'manual' end;
  v_late int := coalesce(nullif(app.org_setting(s.org_id, 'late_minutes', '0'), '')::int, 0);
  v_tz text;
  v_local timestamp;
  v_billed numeric := 0;
  v_warn jsonb := '[]'::jsonb;
  v_groups text;
  v_reason text;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then
    return app.res('red', 'session_not_found', 'الحصة غير موجودة.');
  end if;
  perform app.assert_center(s, ses.center_id);
  if ses.status = 'cancelled' then
    return app.res('red', 'session_cancelled', 'هذه الحصة ملغاة.');
  end if;
  if ses.status = 'closed' then
    return app.res('red', 'session_closed', 'الحصة مغلقة — أعد فتحها لتسجيل الحضور.');
  end if;

  -- تحديد الطالب
  if p_student_id is not null then
    select * into stu from public.students where id = p_student_id and org_id = s.org_id;
    if stu.id is null or stu.deleted_at is not null then
      return app.res('red', 'student_not_found', 'الطالب غير موجود.');
    end if;
  elsif v_code is not null then
    select * into crd from public.cards where org_id = s.org_id and code = v_code;
    if crd.id is null then
      return app.res('red', 'unknown_code', 'الكود ' || v_code || ' غير موجود بين الكروت المطبوعة.', jsonb_build_object('code', v_code));
    end if;
    if crd.status = 'new' then
      return app.res('yellow', 'unregistered', 'كارت جديد غير مسجّل لأي طالب — أكمل التسجيل.', jsonb_build_object('code', v_code));
    end if;
    select * into stu from public.students where id = crd.student_id and org_id = s.org_id;
    if crd.status = 'void' then
      return app.res('red', 'void_card', 'كارت ملغى (بدل فاقد). اطلب من الطالب كارته الجديد.',
                     jsonb_build_object('code', v_code, 'student_name', stu.name, 'current_code', stu.code));
    end if;
    if stu.id is null or stu.deleted_at is not null then
      return app.res('red', 'student_not_found', 'الطالب غير موجود.');
    end if;
  else
    return app.res('red', 'no_input', 'اكتب الكود أو امسح الكارت.');
  end if;

  -- تسجيل مكرر؟
  select * into att from public.attendance where session_id = ses.id and student_id = stu.id and deleted_at is null;
  if att.id is not null and att.status in ('present', 'late') then
    return app.res('yellow', 'duplicate', 'تم تسجيل ' || stu.name || ' من قبل في هذه الحصة.',
                   app.student_card(stu, ses, att));
  end if;

  -- هل هو مسجّل في مجموعة الحصة؟
  select * into enr from public.enrollments where student_id = stu.id and group_id = ses.group_id and status = 'active';
  v_guest := enr.id is null;

  if (v_guest or stu.status <> 'active') and not coalesce(p_force, false) then
    select string_agg(g.name, '، ') into v_groups
      from public.enrollments e join public.groups g on g.id = e.group_id
     where e.student_id = stu.id and e.status in ('active', 'paused') and g.deleted_at is null;
    v_reason := case
      when stu.status = 'paused' then 'paused'
      when stu.status = 'withdrawn' then 'withdrawn'
      else 'other_group' end;
    return app.res('yellow', 'needs_confirm',
      case v_reason
        when 'paused' then 'الطالب موقوف مؤقتًا. هل تسجّل حضوره؟'
        when 'withdrawn' then 'الطالب منسحب. هل تسجّل حضوره؟'
        else 'الطالب من مجموعة أخرى' || coalesce(' (' || v_groups || ')', '') || '. تسجيله كضيف؟' end,
      app.student_card(stu, ses, null) || jsonb_build_object('reason', v_reason, 'groups', v_groups));
  end if;

  -- التأخر التلقائي
  if v_late > 0 then
    select timezone into v_tz from public.orgs where id = s.org_id;
    v_local := v_now at time zone coalesce(v_tz, 'Africa/Cairo');
    if v_local::date = ses.session_date and v_local::time > ses.start_time + make_interval(mins => v_late) then
      v_status := 'late';
    end if;
  end if;

  if att.id is not null then
    update public.attendance
       set status = v_status, scanned_at = v_now, method = v_method, is_guest = v_guest, created_by = s.id, updated_at = now()
     where id = att.id
     returning * into att;
  else
    insert into public.attendance (org_id, session_id, student_id, group_id, center_id, status, scanned_at, method, is_guest, created_by)
    values (s.org_id, ses.id, stu.id, ses.group_id, ses.center_id, v_status, v_now, v_method, v_guest, s.id)
    returning * into att;
  end if;

  v_billed := app.bill_attendance(att.id, s.id);
  select * into att from public.attendance where id = att.id;

  if v_guest then
    v_warn := v_warn || to_jsonb('ضيف: ليس من هذه المجموعة'::text);
  end if;
  if v_status = 'late' then
    v_warn := v_warn || to_jsonb('حضر متأخرًا'::text);
  end if;
  if stu.status <> 'active' then
    v_warn := v_warn || to_jsonb(case stu.status when 'paused' then 'الطالب موقوف مؤقتًا' else 'الطالب منسحب' end);
  end if;

  return app.res(case when jsonb_array_length(v_warn) > 0 then 'yellow' else 'green' end,
                 'ok', 'تم تسجيل الحضور',
                 app.student_card(stu, ses, att) || jsonb_build_object('billed', v_billed, 'warnings', v_warn, 'late', v_status = 'late'));
end $$;

-- ---------------------------------------------------------------------------
-- حالة الواجب: كامل / ناقص / مش معمول
-- ---------------------------------------------------------------------------
create or replace function public.set_homework(p_attendance_id uuid, p_status text) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.attendance;
begin
  if p_status is not null and p_status not in ('complete', 'partial', 'none') then
    perform app.fail('حالة الواجب غير صالحة.', 'invalid_homework');
  end if;
  select * into a from public.attendance where id = p_attendance_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('سجل الحضور غير موجود.', 'attendance_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  update public.attendance set homework = p_status, homework_at = case when p_status is null then null else now() end
   where id = a.id;
  return jsonb_build_object('ok', true, 'attendance_id', a.id, 'homework', p_status, 'previous', a.homework);
end $$;

-- ---------------------------------------------------------------------------
-- التراجع عن تسجيل حضور (حذف ناعم) — المساعد لما سجّله هو خلال 15 دقيقة، والمالك دائمًا
-- ---------------------------------------------------------------------------
create or replace function public.uncheckin(p_attendance_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.attendance;
begin
  select * into a from public.attendance where id = p_attendance_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('سجل الحضور غير موجود.', 'attendance_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  if s.role <> 'owner' and (a.created_by is distinct from s.id or a.created_at < now() - interval '15 minutes') then
    perform app.fail('لا يمكنك التراجع بعد انتهاء المهلة. اطلب من المعلم.', 'undo_window');
  end if;
  perform app.unbill_attendance(a.id, s.id, 'تراجع عن الحضور');
  update public.attendance set deleted_at = now() where id = a.id;
  return jsonb_build_object('ok', true);
end $$;

-- تغيير حالة الحضور: حاضر / غائب / بعذر
create or replace function public.set_attendance_status(p_attendance_id uuid, p_status text) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  a public.attendance;
  v_billed numeric := 0;
begin
  if p_status not in ('present', 'late', 'absent', 'excused') then
    perform app.fail('حالة الحضور غير صالحة.', 'invalid_status');
  end if;
  select * into a from public.attendance where id = p_attendance_id and org_id = s.org_id and deleted_at is null;
  if a.id is null then perform app.fail('سجل الحضور غير موجود.', 'attendance_not_found'); end if;
  perform app.assert_center(s, a.center_id);
  if a.status in ('present', 'late') and p_status in ('absent', 'excused')
     and s.role <> 'owner' and (a.created_by is distinct from s.id or a.created_at < now() - interval '15 minutes') then
    perform app.fail('لا يمكنك تحويل الحاضر إلى غائب بعد انتهاء المهلة. اطلب من المعلم.', 'undo_window');
  end if;
  if a.status in ('present', 'late') and p_status in ('absent', 'excused') then
    perform app.unbill_attendance(a.id, s.id, 'تحويل إلى ' || p_status);
  end if;
  update public.attendance
     set status = p_status, scanned_at = case when p_status in ('present', 'late') then coalesce(scanned_at, now()) else scanned_at end,
         method = case when a.method = 'auto' and p_status in ('present', 'late') then 'manual' else method end
   where id = a.id;
  if p_status in ('present', 'late') and a.status not in ('present', 'late') then
    v_billed := app.bill_attendance(a.id, s.id);
  end if;
  return jsonb_build_object('ok', true, 'status', p_status, 'billed', v_billed);
end $$;

-- ---------------------------------------------------------------------------
-- إغلاق الحصة (الغياب التلقائي) وإعادة فتحها
-- ---------------------------------------------------------------------------
create or replace function public.close_session(p_session_id uuid) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  ses public.sessions;
  v_abs int;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then perform app.fail('الحصة غير موجودة.', 'session_not_found'); end if;
  perform app.assert_center(s, ses.center_id);
  if ses.status = 'cancelled' then perform app.fail('الحصة ملغاة.', 'session_cancelled'); end if;

  insert into public.attendance (org_id, session_id, student_id, group_id, center_id, status, method, created_by)
  select s.org_id, ses.id, e.student_id, ses.group_id, ses.center_id, 'absent', 'auto', s.id
    from public.enrollments e
    join public.students st on st.id = e.student_id and st.deleted_at is null and st.status = 'active'
   where e.group_id = ses.group_id and e.status = 'active' and e.starts_on <= ses.session_date
     and not exists (select 1 from public.attendance a
                      where a.session_id = ses.id and a.student_id = e.student_id and a.deleted_at is null);
  get diagnostics v_abs = row_count;

  update public.sessions set status = 'closed', closed_at = now(), closed_by = s.id where id = ses.id;
  return jsonb_build_object('ok', true, 'auto_absent', v_abs,
    'present', (select count(*) from public.attendance where session_id = ses.id and deleted_at is null and status in ('present', 'late')),
    'absent',  (select count(*) from public.attendance where session_id = ses.id and deleted_at is null and status = 'absent'));
end $$;

create or replace function public.reopen_session(p_session_id uuid) returns void
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare s public.staff := app.staff_or_fail(); ses public.sessions;
begin
  select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
  if ses.id is null then perform app.fail('الحصة غير موجودة.', 'session_not_found'); end if;
  perform app.assert_center(s, ses.center_id);
  if ses.status = 'closed' then
    update public.sessions set status = 'open', closed_at = null, closed_by = null where id = ses.id;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- التحصيل والمستحقات
-- ---------------------------------------------------------------------------
create or replace function public.collect_payment(
  p_student_id uuid,
  p_amount numeric,
  p_session_id uuid default null,
  p_client_id uuid default null,
  p_note text default null,
  p_method text default 'cash'
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  ses public.sessions;
  v_center uuid;
  v_pay public.payments;
  v_no int;
  v_amount numeric := round(coalesce(p_amount, 0), 2);
begin
  if s.role <> 'owner' and not s.can_collect then
    perform app.fail('ليست لديك صلاحية التحصيل.', 'no_collect');
  end if;
  if v_amount <= 0 or v_amount > 1000000 then
    perform app.fail('المبلغ غير صالح.', 'invalid_amount');
  end if;
  if p_method not in ('cash', 'transfer', 'other') then
    perform app.fail('طريقة الدفع غير صالحة.', 'invalid_method');
  end if;
  -- تكرار الإرسال (اتصال ضعيف): نفس المعرّف يعيد نفس الإيصال
  if p_client_id is not null then
    select * into v_pay from public.payments where org_id = s.org_id and client_id = p_client_id;
    if v_pay.id is not null then
      return jsonb_build_object('ok', true, 'duplicate', true, 'payment_id', v_pay.id, 'receipt_no', v_pay.receipt_no,
                                'amount', v_pay.amount, 'balance_after', app.balance_of(v_pay.student_id));
    end if;
  end if;
  select * into stu from public.students where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  if p_session_id is not null then
    select * into ses from public.sessions where id = p_session_id and org_id = s.org_id;
    if ses.id is null then perform app.fail('الحصة غير موجودة.', 'session_not_found'); end if;
    v_center := ses.center_id;
  else
    v_center := stu.center_id;
  end if;
  perform app.assert_center(s, v_center);
  v_no := app.next_counter(s.org_id, 'receipt');
  insert into public.payments (org_id, student_id, center_id, session_id, amount, method, note, receipt_no, paid_on, collected_by, client_id)
  values (s.org_id, stu.id, v_center, ses.id, v_amount, p_method, nullif(btrim(coalesce(p_note, '')), ''), v_no,
          app.org_today(s.org_id), s.id, p_client_id)
  returning * into v_pay;
  return jsonb_build_object('ok', true, 'duplicate', false, 'payment_id', v_pay.id, 'receipt_no', v_no, 'amount', v_amount,
                            'balance_after', app.balance_of(stu.id), 'student_name', stu.name);
end $$;

create or replace function public.void_payment(p_payment_id uuid, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  p public.payments;
begin
  perform app.money_or_fail();
  select * into p from public.payments where id = p_payment_id and org_id = s.org_id and voided_at is null;
  if p.id is null then perform app.fail('الدفعة غير موجودة.', 'payment_not_found'); end if;
  perform app.assert_center(s, p.center_id);
  if s.role <> 'owner' and (p.collected_by is distinct from s.id or p.created_at < now() - interval '15 minutes') then
    perform app.fail('لا يمكنك إلغاء الدفعة بعد انتهاء المهلة. اطلب من المعلم.', 'undo_window');
  end if;
  -- بعد أن يرسل المساعد إقفال يومه لا يُلغى إيصال من ذلك اليوم إلا بيد المعلم، حتى لا تختلف العهدة عمّا أُرسل
  if s.role <> 'owner' and exists (select 1 from public.day_closings dc
                                    where dc.staff_id = s.id and dc.closing_date = p.paid_on and dc.status in ('submitted', 'confirmed')) then
    perform app.fail('أرسلتَ إقفال هذا اليوم فلا يمكن إلغاء إيصاله. اطلب من المعلم إلغاءه أو إعادة فتح الإقفال.', 'day_closed');
  end if;
  update public.payments set voided_at = now(), voided_by = s.id, void_reason = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'إلغاء')
   where id = p.id;
  return jsonb_build_object('ok', true, 'balance_after', app.balance_of(p.student_id));
end $$;

-- إضافة مصروف على الطالب (ملزمة، كتاب...) أو تسوية بالسالب (خصم) للمالك
create or replace function public.add_charge(
  p_student_id uuid, p_amount numeric, p_description text, p_kind text default 'extra', p_group_id uuid default null
) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.staff_or_fail();
  stu public.students;
  v_amount numeric := round(coalesce(p_amount, 0), 2);
  v_id uuid;
begin
  if p_kind not in ('extra', 'adjustment') then
    perform app.fail('نوع المستحق غير صالح.', 'invalid_kind');
  end if;
  if p_kind = 'adjustment' and s.role <> 'owner' then
    perform app.fail('التسويات والخصومات للمعلم فقط.', 'owner_only');
  end if;
  if p_kind = 'extra' and s.role <> 'owner' and not s.can_collect then
    perform app.fail('ليست لديك صلاحية التحصيل.', 'no_collect');
  end if;
  if v_amount = 0 or abs(v_amount) > 1000000 or (p_kind = 'extra' and v_amount < 0) then
    perform app.fail('المبلغ غير صالح.', 'invalid_amount');
  end if;
  if p_description is null or btrim(p_description) = '' then
    perform app.fail('اكتب بيانًا للمبلغ (مثل: ملزمة الفصل الأول).', 'invalid_description');
  end if;
  select * into stu from public.students where id = p_student_id and org_id = s.org_id and deleted_at is null;
  if stu.id is null then perform app.fail('الطالب غير موجود.', 'student_not_found'); end if;
  perform app.assert_center(s, stu.center_id);
  insert into public.charges (org_id, student_id, center_id, group_id, kind, description, amount, due_on, created_by)
  values (s.org_id, stu.id, stu.center_id, p_group_id, p_kind, btrim(p_description), v_amount, app.org_today(s.org_id), s.id)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'charge_id', v_id, 'balance_after', app.balance_of(stu.id));
end $$;

create or replace function public.void_charge(p_charge_id uuid, p_reason text default null) returns jsonb
language plpgsql volatile security definer set search_path = public, pg_temp as $$
declare
  s public.staff := app.owner_or_fail();
  c public.charges;
begin
  select * into c from public.charges where id = p_charge_id and org_id = s.org_id and voided_at is null;
  if c.id is null then perform app.fail('المستحق غير موجود.', 'charge_not_found'); end if;
  update public.charges set voided_at = now(), voided_by = s.id, void_reason = coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'إلغاء')
   where id = c.id;
  return jsonb_build_object('ok', true, 'balance_after', app.balance_of(c.student_id));
end $$;
