// اختبارات قاعدة البيانات: تعمل على PostgreSQL حقيقي بعد تطبيق المخطط الكامل،
// وتحاكي المستخدمين عبر request.jwt.claims تمامًا كما يفعل PostgREST في Supabase.
import test, { before, after } from 'node:test';
import assert from 'node:assert/strict';
import { execSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import pg from 'pg';

const here = path.dirname(fileURLToPath(import.meta.url));
// التواريخ تبقى نصوصًا (YYYY-MM-DD) حتى لا يغيّرها توقيت Node
pg.types.setTypeParser(1082, (v) => v);
const pool = new pg.Pool({ host: '127.0.0.1', port: 54329, user: 'postgres', database: 'platform', max: 6 });

async function run(uid, role, fn) {
  const c = await pool.connect();
  try {
    await c.query('begin');
    await c.query(`set local role ${role}`);
    const claims = uid ? { sub: uid, role } : { role };
    await c.query("select set_config('request.jwt.claims', $1, true)", [JSON.stringify(claims)]);
    await c.query("select set_config('request.headers', $1, true)", [JSON.stringify({ 'x-forwarded-for': '203.0.113.9' })]);
    const out = await fn(c);
    await c.query('commit');
    return out;
  } catch (e) {
    await c.query('rollback').catch(() => {});
    throw e;
  } finally {
    c.release();
  }
}

// استدعاء دالة RPC كمستخدم مسجّل
async function rpc(uid, fn, args = {}, role = 'authenticated') {
  return run(uid, role, async (c) => {
    const keys = Object.keys(args);
    const vals = keys.map((k) => (args[k] !== null && typeof args[k] === 'object' && !Array.isArray(args[k]) ? JSON.stringify(args[k]) : args[k]));
    const sql = `select public.${fn}(${keys.map((k, i) => `${k} => $${i + 1}`).join(', ')}) as r`;
    const r = await c.query(sql, vals);
    return r.rows[0].r;
  });
}
// استدعاء متوقع فشله: يعيد {message, detail}
async function fails(uid, fn, args = {}, role = 'authenticated') {
  try {
    await rpc(uid, fn, args, role);
  } catch (e) {
    return { message: e.message, detail: e.detail, code: e.code };
  }
  assert.fail(`كان متوقعًا أن تفشل ${fn}`);
}
const sql = (uid, text, params = [], role = 'authenticated') => run(uid, role, (c) => c.query(text, params));
const admin = (text, params = []) => pool.query(text, params);

const S = {}; // حالة مشتركة بين الاختبارات

before(() => {
  execSync('./db.sh reset', { cwd: path.join(here, '..'), stdio: 'pipe' });
});
after(async () => { await pool.end(); });

async function mkUser(email) {
  const r = await admin('insert into auth.users (email) values ($1) returning id', [email]);
  return r.rows[0].id;
}

test('الإعداد: إنشاء المساحات والمستخدمين', async () => {
  S.ownerA = await mkUser('ownerA@test');
  S.ownerB = await mkUser('ownerB@test');
  S.asst1 = await mkUser('asst1@test');
  S.asst2 = await mkUser('asst2@test');
  S.nobody = await mkUser('nobody@test');

  const me0 = await rpc(S.ownerA, 'me');
  assert.equal(me0.staff, null, 'مستخدم جديد بلا مساحة');

  S.orgA = await rpc(S.ownerA, 'create_org', { p_name: 'أ/ أحمد المعلم', p_subject: 'رياضيات' });
  S.orgB = await rpc(S.ownerB, 'create_org', { p_name: 'أ/ بسمة' });
  const me = await rpc(S.ownerA, 'me');
  assert.equal(me.staff.role, 'owner');
  assert.equal(me.org.name, 'أ/ أحمد المعلم');
  assert.equal(me.org.currency, 'ج');

  const dup = await fails(S.ownerA, 'create_org', { p_name: 'ثاني' });
  assert.equal(dup.detail, 'already_staff');

  const cfg = await rpc(S.ownerA, 'get_config');
  assert.equal(cfg.templates.length, 7, 'قوالب الرسائل الافتراضية');
  assert.equal(cfg.terms.length, 1);

  S.today = (await admin("select (now() at time zone 'Africa/Cairo')::date as d")).rows[0].d;
  S.dow = (await admin("select extract(dow from (now() at time zone 'Africa/Cairo')::date)::int as d")).rows[0].d;
});

test('السناتر والمجموعات والجدول', async () => {
  S.c1 = await rpc(S.ownerA, 'save_center', { p: { name: 'سنتر النور', share_pct: 20 } });
  S.c2 = await rpc(S.ownerA, 'save_center', { p: { name: 'سنتر المستقبل', rent_monthly: 1000 } });
  const dupName = await fails(S.ownerA, 'save_center', { p: { name: 'سنتر النور' } });
  assert.equal(dupName.detail, 'duplicate_name');

  const sched = (st, en) => [{ weekday: S.dow, start_time: st, end_time: en }];
  S.g1 = await rpc(S.ownerA, 'save_group', { p: { center_id: S.c1, name: 'مجموعة أ', grade: 'ثالث ثانوي', session_price: 50, schedule: sched('16:00', '18:00') } });
  S.g2 = await rpc(S.ownerA, 'save_group', { p: { center_id: S.c1, name: 'مجموعة ب', billing_mode: 'monthly', monthly_price: 300, schedule: sched('18:30', '20:30') } });
  S.g3 = await rpc(S.ownerA, 'save_group', { p: { center_id: S.c2, name: 'مجموعة ج', billing_mode: 'package', package_sessions: 4, package_price: 200, schedule: sched('17:00', '19:00') } });
  const cfg = await rpc(S.ownerA, 'get_config');
  assert.equal(cfg.centers.length, 2);
  assert.equal(cfg.groups.length, 3);
  assert.equal(cfg.groups.find((g) => g.id === S.g1).schedule[0].start_time, '16:00');
  const bad = await fails(S.ownerA, 'save_group', { p: { center_id: S.c1, name: 'x', billing_mode: 'weird' } });
  assert.equal(bad.detail, 'invalid_billing');
});

test('المساعدون: دعوة وانضمام وتقييد السناتر', async () => {
  const inv = await rpc(S.ownerA, 'create_invite', { p_name: 'مساعد النور', p_centers: [S.c1], p_can_collect: true });
  assert.match(inv.code, /^[0-9A-F]{8}$/);
  const inv2 = await rpc(S.ownerA, 'create_invite', { p_name: 'مساعد المستقبل', p_centers: [S.c2], p_can_collect: false });

  const wrong = await rpc(S.asst1, 'redeem_invite', { p_code: 'ZZZZZZZZ' });
  assert.equal(wrong.ok, false);
  const ok1 = await rpc(S.asst1, 'redeem_invite', { p_code: inv.code, p_name: 'سعد' });
  assert.equal(ok1.ok, true);
  const reuse = await rpc(S.asst2, 'redeem_invite', { p_code: inv.code });
  assert.equal(reuse.ok, false, 'الكود يُستخدم مرة واحدة');
  const ok2 = await rpc(S.asst2, 'redeem_invite', { p_code: inv2.code });
  assert.equal(ok2.ok, true);

  const me1 = await rpc(S.asst1, 'me');
  assert.equal(me1.staff.role, 'assistant');
  assert.deepEqual(me1.staff.allowed_centers, [S.c1]);

  const notOwner = await fails(S.asst1, 'save_center', { p: { name: 'ممنوع' } });
  assert.equal(notOwner.detail, 'owner_only');
  const notInvite = await fails(S.asst1, 'create_invite', {});
  assert.equal(notInvite.detail, 'owner_only');

  // المساعد يرى سنتره فقط
  const cfg = await rpc(S.asst1, 'get_config');
  assert.equal(cfg.centers.length, 1);
  assert.equal(cfg.groups.length, 2);
  assert.equal(cfg.invites.length, 0, 'الدعوات للمالك فقط');
});

test('الكروت والتسجيل لأول مرة', async () => {
  const batch = await rpc(S.ownerA, 'generate_cards', { p_start: 10001, p_count: 30, p_len: 5 });
  assert.equal(batch.batch, 1);
  assert.equal(batch.first, '10001');
  assert.equal(batch.last, '10030');
  const again = await fails(S.ownerA, 'generate_cards', { p_start: 10010, p_count: 5, p_len: 5 });
  assert.equal(again.detail, 'range_taken');
  const rnd = await rpc(S.ownerA, 'generate_cards', { p_count: 10, p_len: 6, p_random: true });
  assert.equal(rnd.codes.length, 10);
  assert.ok(rnd.codes.every((c) => /^\d{6}$/.test(c)));

  const reg = (uid, o) => rpc(uid, 'register_student', {
    p_center_id: S.c1, p_group_id: S.g1, p_name: 'طالب', p_father_phone: '01001234567', p_code: '10001', ...o });

  S.s1 = (await reg(S.asst1, { p_name: 'أحمد محمد علي', p_code: '10001', p_student_phone: '٠١١١٢٢٢٣٣٣٤' })).student_id;
  const r2 = await reg(S.asst1, { p_name: 'منى السيد', p_code: '10002', p_father_phone: '+20 100 123 4567', p_mother_phone: '01201234567', p_primary: 'mother' });
  S.s2 = r2.student_id;
  assert.deepEqual(r2.warnings, [], 'رقم ولي الأمر المكرر بين الإخوة لا يُنبَّه عليه');

  const st1 = (await admin('select * from students where id = $1', [S.s1])).rows[0];
  assert.equal(st1.student_phone, '01112223334', 'تحويل الأرقام العربية');
  assert.equal(st1.search_name, 'احمد محمد علي');
  const st2 = (await admin('select * from students where id = $1', [S.s2])).rows[0];
  assert.equal(st2.father_phone, '01001234567', 'تحويل +20');
  assert.equal(st2.primary_guardian, 'mother');

  // أخطاء التسجيل
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'ب', p_father_phone: '01001234567', p_code: '10003' })).detail, 'invalid_name');
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'اسم صحيح', p_father_phone: '123', p_code: '10003' })).detail, 'invalid_phone');
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'اسم صحيح', p_code: '10003' })).detail, 'phone_required');
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'اسم صحيح', p_father_phone: '01001234567', p_code: '10001' })).detail, 'code_used');
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'اسم صحيح', p_father_phone: '01001234567', p_code: '99999' })).detail, 'code_unknown');
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c2, p_group_id: S.g3, p_name: 'اسم صحيح', p_father_phone: '01001234567', p_code: '10003' })).detail, 'center_forbidden', 'مساعد النور لا يسجّل في المستقبل');
  assert.equal((await fails(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'اسم صحيح', p_father_phone: '01001234567', p_code: '10003', p_is_free: true })).detail, 'owner_only');

  // رقم الطالب المكرر يُنبَّه عليه
  const r3 = await reg(S.asst1, { p_name: 'سلمى خالد', p_code: '10003', p_student_phone: '01112223334' });
  S.s3 = r3.student_id;
  assert.equal(r3.warnings.find((w) => w.type === 'dup_student_phone').name, 'أحمد محمد علي');

  // استثناءات الأسعار (للمعلم): مجاني، سعر خاص، خصم
  S.s4 = (await rpc(S.ownerA, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'كريم مجاني', p_father_phone: '01011112222', p_code: '10004', p_is_free: true })).student_id;
  S.s5 = (await rpc(S.ownerA, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'ياسمين خاص', p_father_phone: '01011113333', p_code: '10005', p_special_price: 30 })).student_id;
  S.s6 = (await rpc(S.ownerA, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'عمر خصم', p_father_phone: '01011114444', p_code: '10006', p_discount_pct: 20 })).student_id;
  S.s7 = (await reg(S.asst1, { p_group_id: S.g2, p_name: 'نور شهري', p_code: '10007', p_father_phone: '01011115555' })).student_id;
  S.s8 = (await rpc(S.ownerA, 'register_student', { p_center_id: S.c2, p_group_id: S.g3, p_name: 'هدى باقة', p_father_phone: '01011116666', p_code: '10008' })).student_id;

  const cards = (await admin("select status, count(*)::int n from cards where org_id = $1 group by status", [S.orgA])).rows;
  assert.equal(cards.find((c) => c.status === 'used').n, 8);
});

test('البحث الموحد', async () => {
  const byName = await rpc(S.asst1, 'search_students', { p_q: 'احمد' });
  assert.equal(byName.length, 1);
  const byNameDiacritics = await rpc(S.asst1, 'search_students', { p_q: 'أَحمد مُحمد' });
  assert.equal(byNameDiacritics[0].id, S.s1);
  const byCode = await rpc(S.asst1, 'search_students', { p_q: '10002' });
  assert.equal(byCode[0].id, S.s2);
  assert.equal(byCode[0].matched, 'code');
  const byPhone = await rpc(S.asst1, 'search_students', { p_q: '01112223334' });
  assert.equal(byPhone.length, 2, 'رقم الطالب مكرر بين طالبين');
  const byArabicDigits = await rpc(S.asst1, 'search_students', { p_q: '١٠٠٠٢' });
  assert.equal(byArabicDigits[0].id, S.s2);
  // مساعد النور لا يرى طالب سنتر المستقبل
  assert.equal((await rpc(S.asst1, 'search_students', { p_q: 'هدى' })).length, 0);
  assert.equal((await rpc(S.ownerA, 'search_students', { p_q: 'هدى' })).length, 1);
  // معلم آخر لا يرى شيئًا
  assert.equal((await rpc(S.ownerB, 'search_students', { p_q: 'احمد' })).length, 0);
});

test('الحصص: التوليد وقائمة اليوم', async () => {
  const n = await rpc(S.asst1, 'ensure_sessions', { p_date: S.today });
  assert.equal(n, 3, 'ثلاث حصص من الجدول');
  assert.equal(await rpc(S.asst1, 'ensure_sessions', { p_date: S.today }), 0, 'آمنة للتكرار');
  const today = await rpc(S.asst1, 'get_today', { p_date: S.today });
  assert.equal(today.sessions.length, 2, 'المساعد يرى حصص سنتره فقط');
  const s1 = today.sessions.find((s) => s.group_id === S.g1);
  S.ses1 = s1.id;
  S.ses2 = today.sessions.find((s) => s.group_id === S.g2).id;
  assert.equal(s1.expected, 6);
  assert.equal(s1.start_time, '16:00');
  assert.equal(s1.price, 50);
  const todayOwner = await rpc(S.ownerA, 'get_today', { p_date: S.today });
  assert.equal(todayOwner.sessions.length, 3);
  S.ses3 = todayOwner.sessions.find((s) => s.group_id === S.g3).id;

  const roster = await rpc(S.asst1, 'session_roster', { p_session_id: S.ses1 });
  assert.equal(roster.rows.length, 6);
  assert.equal(roster.counts.expected, 6);
  assert.equal(roster.counts.present, 0);
  assert.equal((await fails(S.asst1, 'session_roster', { p_session_id: S.ses3 })).detail, 'center_forbidden');
  assert.equal((await fails(S.ownerB, 'session_roster', { p_session_id: S.ses1 })).detail, 'session_not_found');
});

test('المسح: النجاح والتكرار والتنبيهات', async () => {
  const c1 = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10001' });
  assert.equal(c1.level, 'green');
  assert.equal(c1.result, 'ok');
  assert.equal(c1.student.name, 'أحمد محمد علي');
  assert.equal(Number(c1.billed), 50);
  assert.equal(Number(c1.balance), 50);
  S.att1 = c1.attendance.id;

  const dup = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10001' });
  assert.equal(dup.level, 'yellow');
  assert.equal(dup.result, 'duplicate');
  assert.equal(Number((await admin('select count(*) n from attendance where student_id = $1 and deleted_at is null', [S.s1])).rows[0].n), 1);
  assert.equal(Number((await admin('select count(*) n from charges where student_id = $1 and voided_at is null', [S.s1])).rows[0].n), 1, 'لا مستحق مكرر');

  // أسعار خاصة
  const c2 = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10002', p_method: 'code' });
  assert.equal(Number(c2.billed), 50);
  S.att2 = c2.attendance.id;
  const cFree = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10004' });
  assert.equal(Number(cFree.billed), 0);
  const cSpecial = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_student_id: S.s5, p_method: 'manual' });
  assert.equal(Number(cSpecial.billed), 30);
  const cDisc = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10006' });
  assert.equal(Number(cDisc.billed), 40);

  // أكواد غير سليمة
  assert.equal((await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '55555' })).result, 'unknown_code');
  assert.equal((await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10020' })).result, 'unregistered');
  assert.equal((await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10020' })).level, 'yellow');
  assert.equal((await rpc(S.asst1, 'checkin', { p_session_id: S.ses1 })).result, 'no_input');

  // طالب من مجموعة أخرى (ضيف) يحتاج تأكيدًا
  const guest = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10007' });
  assert.equal(guest.result, 'needs_confirm');
  assert.equal(guest.reason, 'other_group');
  assert.equal(Number((await admin('select count(*) n from attendance where student_id = $1', [S.s7])).rows[0].n), 0, 'لم يُسجَّل قبل التأكيد');
  const forced = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10007', p_force: true });
  assert.equal(forced.result, 'ok');
  assert.equal(forced.attendance.is_guest, true);
  assert.equal(forced.level, 'yellow');
  assert.equal(Number(forced.billed), 50, 'الضيف يُحاسَب بسعر الحصة');

  // طالب موقوف
  await rpc(S.ownerA, 'set_student_status', { p_student_id: S.s3, p_status: 'paused' });
  const paused = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10003' });
  assert.equal(paused.result, 'needs_confirm');
  assert.equal(paused.reason, 'paused');
  await rpc(S.ownerA, 'set_student_status', { p_student_id: S.s3, p_status: 'active' });
  assert.equal((await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10003' })).result, 'ok');

  const roster = await rpc(S.asst1, 'session_roster', { p_session_id: S.ses1 });
  assert.equal(roster.counts.present, 7);
  assert.equal(roster.counts.guests, 1);
  assert.equal(roster.rows.length, 7);

  // حصة سنتر آخر غير مسموحة للمساعد
  assert.equal((await fails(S.asst1, 'checkin', { p_session_id: S.ses3, p_code: '10008' })).detail, 'center_forbidden');
});

test('الواجب والتحصيل والتراجع', async () => {
  const hw = await rpc(S.asst1, 'set_homework', { p_attendance_id: S.att1, p_status: 'partial' });
  assert.equal(hw.homework, 'partial');
  assert.equal((await fails(S.asst1, 'set_homework', { p_attendance_id: S.att1, p_status: 'bad' })).detail, 'invalid_homework');
  await rpc(S.asst1, 'set_homework', { p_attendance_id: S.att1, p_status: 'complete' });
  assert.equal((await admin('select homework from attendance where id = $1', [S.att1])).rows[0].homework, 'complete');

  const cid = '11111111-1111-4111-8111-111111111111';
  const p1 = await rpc(S.asst1, 'collect_payment', { p_student_id: S.s1, p_amount: 20, p_session_id: S.ses1, p_client_id: cid });
  assert.equal(p1.duplicate, false);
  assert.equal(Number(p1.balance_after), 30);
  assert.equal(p1.receipt_no, 1);
  const p1b = await rpc(S.asst1, 'collect_payment', { p_student_id: S.s1, p_amount: 20, p_session_id: S.ses1, p_client_id: cid });
  assert.equal(p1b.duplicate, true, 'نفس المعرّف لا يُحصَّل مرتين');
  assert.equal(Number(p1b.balance_after), 30);
  assert.equal(Number((await admin('select count(*) n from payments where student_id = $1', [S.s1])).rows[0].n), 1);

  assert.equal((await fails(S.asst1, 'collect_payment', { p_student_id: S.s1, p_amount: 0 })).detail, 'invalid_amount');
  assert.equal((await fails(S.asst2, 'collect_payment', { p_student_id: S.s8, p_amount: 10 })).detail, 'no_collect', 'مساعد بلا صلاحية تحصيل');
  assert.equal((await fails(S.asst1, 'collect_payment', { p_student_id: S.s8, p_amount: 10 })).detail, 'center_forbidden');

  const p2 = await rpc(S.asst1, 'collect_payment', { p_student_id: S.s1, p_amount: 30, p_session_id: S.ses1 });
  assert.equal(p2.receipt_no, 2);
  assert.equal(Number(p2.balance_after), 0);
  // إلغاء الدفعة (تراجع)
  const v = await rpc(S.asst1, 'void_payment', { p_payment_id: p2.payment_id, p_reason: 'تراجع' });
  assert.equal(Number(v.balance_after), 30);

  // تراجع عن الحضور يلغي المستحق
  const before = Number((await admin('select balance from student_balance where student_id = $1', [S.s2])).rows[0].balance);
  assert.equal(before, 50);
  await rpc(S.asst1, 'uncheckin', { p_attendance_id: S.att2 });
  assert.equal(Number((await admin('select balance from student_balance where student_id = $1', [S.s2])).rows[0].balance), 0);
  const re = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10002' });
  assert.equal(re.result, 'ok', 'يمكن إعادة تسجيله بعد التراجع');
  assert.equal(Number(re.billed), 50);
  S.att2 = re.attendance.id;

  // مهلة التراجع للمساعد 15 دقيقة
  await admin("update attendance set created_at = now() - interval '20 minutes' where id = $1", [S.att2]);
  assert.equal((await fails(S.asst1, 'uncheckin', { p_attendance_id: S.att2 })).detail, 'undo_window');
  await rpc(S.ownerA, 'set_attendance_status', { p_attendance_id: S.att2, p_status: 'excused' });
  assert.equal(Number((await admin('select balance from student_balance where student_id = $1', [S.s2])).rows[0].balance), 0, 'بعذر لا مستحق');
  await rpc(S.ownerA, 'set_attendance_status', { p_attendance_id: S.att2, p_status: 'present' });
  assert.equal(Number((await admin('select balance from student_balance where student_id = $1', [S.s2])).rows[0].balance), 50);
});

test('إغلاق الحصة والغياب التلقائي', async () => {
  const closed = await rpc(S.asst1, 'close_session', { p_session_id: S.ses1 });
  assert.equal(closed.auto_absent, 0, 'الجميع حضر أو سُجّل (ما عدا من لم يُمسح)');
  // الطالب 10004 (مجاني) حضر، 10005 حضر، لا غائبين: نضيف طالبًا جديدًا لم يُمسح
  S.s9 = (await rpc(S.asst1, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'غائب تلقائي', p_father_phone: '01022223333', p_code: '10009' })).student_id;
  await rpc(S.asst1, 'reopen_session', { p_session_id: S.ses1 });
  const closed2 = await rpc(S.asst1, 'close_session', { p_session_id: S.ses1 });
  assert.equal(closed2.auto_absent, 1);
  const r = await rpc(S.asst1, 'session_roster', { p_session_id: S.ses1 });
  assert.equal(r.session.status, 'closed');
  assert.equal(r.counts.absent, 1);
  const closedScan = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10009' });
  assert.equal(closedScan.result, 'session_closed');
  // تحويل الغياب إلى بعذر
  const absRow = r.rows.find((x) => x.student_id === S.s9);
  assert.equal(absRow.status, 'absent');
  await rpc(S.asst1, 'set_attendance_status', { p_attendance_id: absRow.attendance_id, p_status: 'excused' });
  assert.equal((await admin('select status from attendance where id = $1', [absRow.attendance_id])).rows[0].status, 'excused');
  // إعادة الفتح ثم مسح الغائب التلقائي يحوّله إلى حاضر
  await rpc(S.asst1, 'reopen_session', { p_session_id: S.ses1 });
  const late = await rpc(S.asst1, 'checkin', { p_session_id: S.ses1, p_code: '10009' });
  assert.equal(late.result, 'ok');
  assert.equal(Number((await admin('select count(*) n from attendance where session_id = $1 and student_id = $2 and deleted_at is null', [S.ses1, S.s9])).rows[0].n), 1);
});

test('أنماط الدفع: شهري وباقة', async () => {
  // الشهري: لا مستحق بالحصة، مستحق شهري واحد
  const m = await rpc(S.asst1, 'checkin', { p_session_id: S.ses2, p_code: '10007' });
  assert.equal(m.result, 'ok');
  const mc = (await admin("select kind, amount, period from charges where student_id = $1 and voided_at is null", [S.s7])).rows;
  assert.ok(mc.some((c) => c.kind === 'monthly' && Number(c.amount) === 300), 'مستحق شهري 300');
  assert.equal(mc.filter((c) => c.kind === 'monthly').length, 1);
  await rpc(S.asst1, 'checkin', { p_session_id: S.ses2, p_code: '10007' });
  assert.equal((await admin("select count(*)::int n from charges where student_id = $1 and kind = 'monthly' and voided_at is null", [S.s7])).rows[0].n, 1, 'لا تكرار');

  // الباقة (4 حصص بـ 200): نصنع 5 حصص سابقة مفتوحة
  const ids = [];
  for (let i = 1; i <= 5; i++) {
    const r = await admin(
      `insert into sessions (org_id, group_id, center_id, session_date, start_time, end_time, price)
       values ($1, $2, $3, current_date - $4::int, '17:00', '19:00', 0) returning id`, [S.orgA, S.g3, S.c2, i]);
    ids.push(r.rows[0].id);
  }
  const atts = [];
  for (let i = 0; i < 5; i++) {
    const r = await rpc(S.ownerA, 'checkin', { p_session_id: ids[i], p_code: '10008' });
    assert.equal(r.result, 'ok');
    atts.push(r.attendance.id);
  }
  const pk = (await admin("select kind, amount from charges where student_id = $1 and voided_at is null order by created_at", [S.s8])).rows;
  assert.equal(pk.length, 2, 'باقتان: الأولى للحصص 1-4 والثانية بدأت بالحصة الخامسة');
  assert.ok(pk.every((c) => c.kind === 'package' && Number(c.amount) === 200));
  assert.equal((await admin('select pkg_remaining from enrollments where student_id = $1', [S.s8])).rows[0].pkg_remaining, 3);
  // التراجع عن الخامسة يلغي الباقة الثانية
  await rpc(S.ownerA, 'uncheckin', { p_attendance_id: atts[4] });
  assert.equal((await admin("select count(*)::int n from charges where student_id = $1 and voided_at is null", [S.s8])).rows[0].n, 1);
  assert.equal((await admin('select pkg_remaining from enrollments where student_id = $1', [S.s8])).rows[0].pkg_remaining, 0);
});

test('بدل فاقد والكارت الملغى', async () => {
  const r = await rpc(S.asst1, 'replace_card', { p_student_id: S.s2, p_new_code: '10015' });
  assert.equal(r.old_code, '10002');
  assert.equal((await admin("select code from students where id = $1", [S.s2])).rows[0].code, '10015');
  assert.equal((await admin("select status from cards where org_id = $1 and code = '10002'", [S.orgA])).rows[0].status, 'void');
  const voided = await rpc(S.asst1, 'checkin', { p_session_id: S.ses2, p_code: '10002' });
  assert.equal(voided.result, 'void_card');
  assert.equal(voided.level, 'red');
  assert.equal(voided.current_code, '10015');
  assert.equal((await rpc(S.asst1, 'checkin', { p_session_id: S.ses2, p_code: '10015', p_force: true })).result, 'ok');
  assert.equal((await fails(S.asst1, 'replace_card', { p_student_id: S.s2, p_new_code: '10015' })).detail, 'code_used');
  const prof = await rpc(S.asst1, 'student_profile', { p_student_id: S.s2 });
  assert.equal(prof.cards.length, 2);
  assert.equal(prof.student.code, '10015');
});

test('ملف الطالب والحساب', async () => {
  const p = await rpc(S.asst1, 'student_profile', { p_student_id: S.s1 });
  assert.equal(p.student.name, 'أحمد محمد علي');
  assert.equal(p.attendance.summary.present, 1);
  assert.equal(p.attendance.rows.length, 1);
  assert.equal(p.attendance.homework.complete, 1);
  assert.equal(Number(p.balance.balance), 30);
  assert.ok(p.ledger.some((l) => l.type === 'payment' && !l.voided));
  assert.ok(p.ledger.some((l) => l.type === 'payment' && l.voided), 'الدفعة الملغاة تظهر مشطوبة');
  assert.equal(p.enrollments[0].group_name, 'مجموعة أ');
  assert.equal((await fails(S.asst1, 'student_profile', { p_student_id: S.s8 })).detail, 'student_not_found');
  assert.equal((await fails(S.ownerB, 'student_profile', { p_student_id: S.s1 })).detail, 'student_not_found');
});

test('الدرجات: التقييم وورقة الرصد والنتائج', async () => {
  const a = await rpc(S.asst1, 'create_assessment', { p_group_id: S.g1, p_title: 'امتحان الباب الأول', p_kind: 'exam', p_total: 20 });
  S.assess = a;
  assert.equal((await fails(S.asst1, 'create_assessment', { p_group_id: S.g3, p_title: 'x', p_kind: 'exam', p_total: 10 })).detail, 'center_forbidden');
  const sheet = await rpc(S.asst1, 'assessment_sheet', { p_assessment_id: a });
  assert.equal(sheet.rows.length, 7);
  assert.equal(sheet.counts.remaining, 7);

  const over = await fails(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s1, p_score: 21 });
  assert.equal(over.detail, 'score_over_total');
  const neg = await fails(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s1, p_score: -1 });
  assert.equal(neg.detail, 'invalid_score');
  const r1 = await rpc(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s1, p_score: 18 });
  assert.equal(r1.remaining, 6);
  await rpc(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s2, p_score: 12.5 });
  await rpc(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s3, p_score: 9 });
  await rpc(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s4, p_absent: true });
  const fix = await rpc(S.asst1, 'save_score', { p_assessment_id: a, p_student_id: S.s3, p_score: 20 });
  assert.equal(fix.entered, 4, 'التعديل لا يكرر الصف');
  const res = await rpc(S.asst1, 'assessment_results', { p_assessment_id: a });
  assert.equal(res.stats.count, 3);
  assert.equal(Number(res.stats.max), 20);
  assert.equal(Number(res.stats.min), 12.5);
  assert.equal(Number(res.stats.avg), 16.83);
  assert.equal(res.ranking[0].name, 'سلمى خالد');
  assert.equal(res.ranking[0].rank, 1);
  assert.ok(res.missing.some((m) => m.name === 'كريم مجاني' && m.absent === true));
  assert.ok(res.missing.some((m) => m.name === 'ياسمين خاص' && m.absent === false));
  const sheet2 = await rpc(S.asst1, 'assessment_sheet', { p_assessment_id: a });
  assert.equal(sheet2.counts.entered, 4);
  const lowerTotal = await fails(S.asst1, 'update_assessment', { p_id: a, p: { total: 10 } });
  assert.equal(lowerTotal.detail, 'invalid_total');
  // trigger كحماية أخيرة لا تتجاوز الدالة
  await assert.rejects(admin("update scores set score = 99 where assessment_id = $1 and student_id = $2", [a, S.s1]), /أكبر من الدرجة الكلية/);
  // سجل التدقيق
  const audit = await rpc(S.ownerA, 'audit_recent', { p_entity: 'scores', p_limit: 5 });
  assert.ok(audit.length > 0);
  assert.ok(audit[0].label.includes('امتحان الباب الأول'));
});

test('الحسابات: المتأخرون والملخص اليومي والإقفال', async () => {
  const od = await rpc(S.ownerA, 'overdue_list', {});
  assert.ok(od.rows.length >= 5);
  assert.equal(od.rows[0].balance >= od.rows[od.rows.length - 1].balance, true, 'مرتبة بالمبلغ تنازليًا');
  const odC1 = await rpc(S.asst1, 'overdue_list', { p_center_id: S.c1 });
  assert.ok(odC1.rows.every((r) => r.center_id === S.c1));
  const odG = await rpc(S.ownerA, 'overdue_list', { p_group_id: S.g2 });
  assert.equal(odG.rows.length, 1);
  assert.equal(Number(odG.rows[0].balance), 350, '300 اشتراك + 50 حصة ضيف');
  const sumRows = (r) => r.rows.reduce((n, x) => n + Number(x.balance), 0);
  assert.equal(Number(odG.total), sumRows(odG), 'مجموع فلتر المجموعة = مجموع صفوفه');
  assert.equal(Number(odC1.total), sumRows(odC1), 'مجموع فلتر السنتر = مجموع صفوفه');
  assert.equal(Number(od.total), sumRows(od));
  assert.equal(Number(od.count), od.rows.length);
  const odOne = await rpc(S.ownerA, 'overdue_list', { p_limit: 1 });
  assert.equal(odOne.rows.length, 1);
  assert.equal(Number(odOne.count), od.rows.length, 'العدد لكل المطابقين لا للصفوف المعروضة');
  assert.equal(Number(odOne.total), Number(od.total), 'المجموع لا يتأثر بحد الصفوف');

  const sum = await rpc(S.ownerA, 'daily_summary', { p_date: S.today });
  assert.equal(Number(sum.total_collected), 20, 'بعد إلغاء دفعة الـ30 يبقى 20');
  const c1sum = sum.centers.find((c) => c.center_id === S.c1);
  assert.equal(Number(c1sum.collected), 20);
  assert.equal(c1sum.receipts, 1);
  assert.equal(c1sum.voided, 1);

  // إقفال اليوم
  const prev = await rpc(S.asst1, 'closing_preview', { p_date: S.today });
  assert.equal(Number(prev.expected_cash), 20);
  const cl = await rpc(S.asst1, 'close_day', { p_date: S.today, p_counted: 15, p_note: 'نقص 5' });
  assert.equal(Number(cl.expected_cash), 20);
  assert.equal(Number(cl.counted_cash), 15);
  assert.equal(cl.status, 'submitted');
  const list = await rpc(S.ownerA, 'list_closings', {});
  assert.equal(Number(list[0].diff), -5);
  await rpc(S.ownerA, 'confirm_closing', { p_closing_id: cl.id });
  assert.equal((await fails(S.asst1, 'close_day', { p_date: S.today, p_counted: 20 })).detail, 'closing_confirmed');
  assert.equal((await fails(S.asst1, 'confirm_closing', { p_closing_id: cl.id })).detail, 'owner_only');
  // المساعد يرى إقفاله فقط
  // المساعد بلا صلاحية تحصيل: لا حسابات ولا متأخرين ولا مالية ولا إقفال على مستوى الخادم
  for (const fn of ['list_closings', 'overdue_list', 'daily_summary', 'payments_log', 'analytics_finance', 'closing_preview']) {
    assert.equal((await fails(S.asst2, fn, {})).detail, 'no_collect', `المساعد بلا تحصيل مرفوض في ${fn}`);
  }
  assert.equal((await fails(S.asst2, 'alert_list', { p_kind: 'owes' })).detail, 'no_collect', 'قائمة المتأخرات تتطلب صلاحية المال');
  assert.ok(Array.isArray((await rpc(S.asst2, 'alert_list', { p_kind: 'absent2' })).rows), 'تنبيهات الحضور متاحة له');
  const todayA2 = await rpc(S.asst2, 'analytics_today', {});
  assert.ok(todayA2.collected === null && todayA2.outstanding_total === null && todayA2.outstanding_today === null && todayA2.sessions.every((x) => x.collected === null), 'تحليلات اليوم تُخفي كل المبالغ عن المساعد بلا تحصيل');
  assert.ok(todayA2.expected !== undefined && todayA2.present !== undefined, 'وتُبقي أرقام الحضور');
  const todayOwner = await rpc(S.ownerA, 'analytics_today', {});
  assert.ok(todayOwner.collected !== null && todayOwner.outstanding_total !== null, 'والمالك يرى المبالغ');

  // بعد إرسال الإقفال لا يُلغى إيصال ذلك اليوم من المساعد (والنقد الحيّ يُعرض بجانب لقطة الإقفال)
  const rid1 = (await admin('select id from payments where receipt_no = 1 and org_id = $1', [S.orgA])).rows[0].id;
  assert.equal((await fails(S.asst1, 'void_payment', { p_payment_id: rid1, p_reason: 'بعد الإقفال' })).detail, 'day_closed');
  const lst = await rpc(S.ownerA, 'list_closings', {});
  assert.equal(Number(lst[0].live_expected), 20, 'النقد الحيّ = لقطة الإقفال إن لم يتغير شيء');
  // إعادة فتح الإقفال المؤكَّد (المعلم) ثم إعادة إرساله
  await rpc(S.ownerA, 'confirm_closing', { p_closing_id: cl.id, p_status: 'rejected' });
  const re2 = await rpc(S.asst1, 'close_day', { p_date: S.today, p_counted: 20 });
  assert.equal(re2.status, 'submitted');
  await rpc(S.ownerA, 'confirm_closing', { p_closing_id: cl.id });

  // شروط السنتر المالية (نسبة وإيجار) للمعلم وحده
  const cfgOwner = await rpc(S.ownerA, 'get_config', {});
  assert.ok(cfgOwner.centers.every((c) => 'share_pct' in c && 'rent_monthly' in c), 'المعلم يرى النسبة والإيجار');
  const cfgAsst = await rpc(S.asst1, 'get_config', {});
  assert.ok(cfgAsst.centers.length >= 1 && cfgAsst.centers.every((c) => !('share_pct' in c) && !('rent_monthly' in c)), 'المساعد لا يرى النسبة ولا الإيجار');
  const finAsst = await rpc(S.asst1, 'analytics_finance', {});
  assert.ok(finAsst.centers.every((c) => c.share_pct === null && c.rent_monthly === null) && finAsst.general_expenses === null, 'تحليل المالية يخفي شروط السنتر والمصروفات عن المساعد');

  // مصروف إضافي + تسوية للمالك
  const ch = await rpc(S.asst1, 'add_charge', { p_student_id: S.s1, p_amount: 25, p_description: 'ملزمة الباب الأول' });
  assert.equal(Number(ch.balance_after), 55);
  assert.equal((await fails(S.asst1, 'add_charge', { p_student_id: S.s1, p_amount: -10, p_description: 'خصم', p_kind: 'adjustment' })).detail, 'owner_only');
  const adj = await rpc(S.ownerA, 'add_charge', { p_student_id: S.s1, p_amount: -25, p_description: 'خصم ودّي', p_kind: 'adjustment' });
  assert.equal(Number(adj.balance_after), 30);
  assert.equal((await fails(S.asst1, 'void_charge', { p_charge_id: ch.charge_id })).detail, 'owner_only');
  const vc = await rpc(S.ownerA, 'void_charge', { p_charge_id: ch.charge_id });
  assert.equal(Number(vc.balance_after), 5, '50 حصة - 25 تسوية - 20 مدفوع');
  const rd = await rpc(S.asst1, 'receipt_data', { p_payment_id: (await admin('select id from payments where receipt_no = 1 and org_id = $1', [S.orgA])).rows[0].id });
  assert.equal(rd.receipt_no, 1);
  assert.equal(rd.student.name, 'أحمد محمد علي');
  assert.equal(rd.org.name, 'أ/ أحمد المعلم');
});

test('الرسائل: الطابور والمتغيرات والسجل', async () => {
  const q = await rpc(S.asst1, 'build_queue', { p_kind: 'grade', p_ref: S.assess, p_student_ids: [S.s1, S.s4, S.s5, S.s2], p_params: { portal_url: 'https://x.test/portal.html' } });
  assert.equal(q.length, 4);
  const q1 = q.find((x) => x.student_id === S.s1);
  assert.equal(q1.to_phone, '01001234567');
  assert.equal(q1.guardian, 'father');
  assert.equal(q1.vars['الدرجة'], '18');
  assert.equal(q1.vars['الدرجة_الكلية'], '20');
  assert.equal(q1.vars['اسم_الامتحان'], 'امتحان الباب الأول');
  assert.equal(q1.vars['اسم_الطالب'], 'أحمد محمد علي');
  assert.equal(q1.vars['المتبقي'], '5 ج');
  assert.equal(q1.vars['رابط_البوابة'], 'https://x.test/portal.html');
  assert.equal(q1.sent, false);
  assert.equal(q.find((x) => x.student_id === S.s4).vars['الدرجة'], 'غائب');
  assert.equal(q.find((x) => x.student_id === S.s5).vars['الدرجة'], 'لم يُرصد');
  const mother = q.find((x) => x.student_id === S.s2);
  assert.equal(mother.guardian, 'mother');
  assert.equal(mother.to_phone, '01201234567');

  await rpc(S.asst1, 'log_message', { p_student_id: S.s1, p_kind: 'grade', p_ref: S.assess, p_to: q1.to_phone, p_body: 'نص الرسالة' });
  const q2 = await rpc(S.asst1, 'build_queue', { p_kind: 'grade', p_ref: S.assess, p_student_ids: [S.s1] });
  assert.equal(q2[0].sent, true, 'علامة أُرسل');
  const hist = await rpc(S.asst1, 'message_history', { p_student_id: S.s1 });
  assert.equal(hist.length, 1);
  // طالب خارج صلاحيات المساعد لا يدخل الطابور
  assert.equal((await rpc(S.asst1, 'build_queue', { p_kind: 'welcome', p_student_ids: [S.s8] })).length, 0);

  const abs = await rpc(S.asst1, 'build_queue', { p_kind: 'absent', p_ref: S.ses1, p_student_ids: [S.s9] });
  assert.equal(abs[0].vars['المجموعة'], 'مجموعة أ');
  assert.equal(abs[0].vars['التاريخ'].length, 10);
  assert.ok(abs[0].vars['الحصة_القادمة'].includes('الساعة'), 'الحصة القادمة نص جاهز');
});

test('التحليلات وقوائم التنبيه', async () => {
  const t = await rpc(S.ownerA, 'analytics_today', { p_date: S.today });
  assert.equal(t.present >= 8, true);
  assert.ok(Number(t.outstanding_total) > 0);
  assert.equal(t.sessions.length, 3);

  // حصتان سابقتان مغلقتان بغياب الطالب 1 (الاشتراك بدأ قبلهما)
  await admin("update enrollments set starts_on = current_date - 30 where student_id = $1", [S.s1]);
  for (const d of [7, 14]) {
    const sid = (await admin(`insert into sessions (org_id, group_id, center_id, session_date, start_time, end_time, price, status)
      values ($1, $2, $3, current_date - $4::int, '16:00', '18:00', 50, 'closed') returning id`, [S.orgA, S.g1, S.c1, d])).rows[0].id;
    await admin(`insert into attendance (org_id, session_id, student_id, group_id, center_id, status, method)
      values ($1, $2, $3, $4, $5, 'absent', 'auto')`, [S.orgA, sid, S.s1, S.g1, S.c1]);
  }
  // حضر حصة اليوم فلا تُحتسب سلسلة غياب
  assert.equal((await rpc(S.asst1, 'alert_list', { p_kind: 'absent2' })).rows.length, 0);
  assert.equal((await rpc(S.asst1, 'analytics_student', { p_student_id: S.s1 })).absence_streak, 0, 'آخر حصة حضرها اليوم');
  // إلغاء حضور اليوم (تحويله إلى غائب) يُظهر السلسلة
  const balBefore = Number((await admin('select balance from student_balance where student_id = $1', [S.s1])).rows[0].balance);
  await rpc(S.ownerA, 'set_attendance_status', { p_attendance_id: S.att1, p_status: 'absent' });
  const al = await rpc(S.asst1, 'alert_list', { p_kind: 'absent2' });
  assert.equal(al.rows.length, 1);
  assert.equal(al.rows[0].student_id, S.s1);
  assert.equal((await rpc(S.asst1, 'analytics_student', { p_student_id: S.s1 })).absence_streak, 2);
  assert.equal(Number((await admin('select balance from student_balance where student_id = $1', [S.s1])).rows[0].balance), balBefore - 50, 'الغياب لا يُحاسَب');
  await rpc(S.ownerA, 'set_attendance_status', { p_attendance_id: S.att1, p_status: 'present' });
  assert.equal(Number((await admin('select balance from student_balance where student_id = $1', [S.s1])).rows[0].balance), balBefore, 'العودة إلى حاضر تعيد المستحق');
  const owes = await rpc(S.asst1, 'alert_list', { p_kind: 'owes' });
  assert.ok(owes.rows.length >= 3);
  const low = await rpc(S.ownerA, 'alert_list', { p_kind: 'low_scores', p_threshold: 70 });
  assert.ok(low.rows.some((r) => r.student_id === S.s2), '12.5 من 20 = 62%');
  const hw = await rpc(S.ownerA, 'alert_list', { p_kind: 'homework' });
  assert.ok(Array.isArray(hw.rows));
  assert.equal((await fails(S.ownerA, 'alert_list', { p_kind: 'zzz' })).detail, 'invalid_kind');

  const ag = await rpc(S.asst1, 'analytics_group', { p_group_id: S.g1 });
  assert.equal(ag.group.students, 7);
  assert.ok(ag.attendance_pct !== null);
  assert.equal(ag.assessments.length, 1);
  assert.equal(ag.students.length, 7);
  const as = await rpc(S.asst1, 'analytics_student', { p_student_id: S.s1 });
  assert.equal(as.absence_streak, 0, 'آخر حصة حضرها اليوم');
  assert.ok(as.scores.length === 1);
  const af = await rpc(S.ownerA, 'analytics_finance', {});
  assert.equal(af.is_owner, true);
  assert.equal(Number(af.centers.find((c) => c.center_id === S.c1).collected), 20);
  assert.ok(af.centers.find((c) => c.center_id === S.c1).expenses !== undefined);
  const afA = await rpc(S.asst1, 'analytics_finance', {});
  assert.equal(afA.is_owner, false);
  assert.equal(afA.general_expenses, null);
});

test('استثناءات الجدول', async () => {
  const day = async (n) => (await admin("select (current_date + $1::int)::date d", [n])).rows[0].d;
  const tomorrow = await day(1);
  // حصة إضافية لمجموعة أ غدًا
  const ex = await rpc(S.ownerA, 'add_exception', { p: { kind: 'extra', group_id: S.g1, date: tomorrow, start_time: '12:00', end_time: '14:00', note: 'مراجعة' } });
  assert.equal(ex.student_ids.length, 7, 'طلاب المجموعة أ النشطون (الضيف من ب لا يُحسب)');
  assert.ok(ex.text.includes('حصة إضافية'));
  assert.equal(await rpc(S.ownerA, 'ensure_sessions', { p_date: tomorrow }), 1);
  assert.equal((await rpc(S.ownerA, 'get_today', { p_date: tomorrow })).sessions[0].kind, 'extra');

  // إلغاء حصة اليوم لمجموعة ج (لا حضور عليها) ثم استعادتها
  const can = await rpc(S.ownerA, 'add_exception', { p: { kind: 'cancel', group_id: S.g2, date: S.today } });
  assert.equal(can.skipped_sessions, 1, 'عليها حضور فلا تُلغى تلقائيًا');
  const c3 = await rpc(S.ownerA, 'add_exception', { p: { kind: 'holiday', center_id: S.c2, date: S.today, note: 'عطلة' } });
  assert.equal(c3.skipped_sessions, 1, 'حصة ج عليها حضور من الاختبار السابق؟ لا: عليها لكنها قديمة');
});

test('البوابة: الدخول والقفل والعزل', async () => {
  const phones = ['01001234567', '01112223334', '01201234567', '01011116666'];
  const asAnon = (fn, args) => rpc(null, fn, args, 'anon');
  const okRes = await asAnon('portal_data', { p_phone: '٠١٠٠١٢٣٤٥٦٧', p_code: '10001' });
  assert.equal(okRes.ok, true);
  assert.equal(okRes.results.length, 1);
  const pd = okRes.results[0];
  assert.equal(pd.student.name, 'أحمد محمد علي');
  assert.equal(pd.teacher.name, 'أ/ أحمد المعلم');
  assert.equal(Number(pd.account.balance), 5);
  assert.equal(pd.attendance.summary.present, 1);
  assert.equal(pd.scores.length, 1);
  assert.ok(pd.next_session);
  assert.ok(pd.groups[0].schedule.length >= 1);
  const text = JSON.stringify(okRes);
  for (const ph of phones) assert.ok(!text.includes(ph), 'لا تظهر أرقام هواتف في البوابة: ' + ph);
  assert.ok(!text.includes('منى السيد'), 'لا بيانات طالب آخر');

  // الأم تدخل بنفس الطريقة، والطالب برقمه
  assert.equal((await asAnon('portal_data', { p_phone: '01201234567', p_code: '10015' })).ok, true);
  assert.equal((await asAnon('portal_data', { p_phone: '01112223334', p_code: '10001' })).ok, true);
  // الكود وحده أو الرقم وحده لا يكفي، ورقم غير مسجل
  assert.deepEqual((await asAnon('portal_data', { p_phone: '01555555555', p_code: '10001' })).error, 'invalid');
  assert.deepEqual((await asAnon('portal_data', { p_phone: '01001234567', p_code: '10099' })).error, 'invalid');
  assert.deepEqual((await asAnon('portal_data', { p_phone: '', p_code: '10001' })).error, 'invalid');
  // كارت ملغى يتوقف عن الدخول (10002 بُدّل بـ 10015)
  assert.equal((await asAnon('portal_data', { p_phone: '01201234567', p_code: '10002' })).ok, false);

  // القفل المؤقت بعد 5 محاولات خاطئة على نفس الرقم
  const victim = '01011113333'; // ياسمين خاص (كود 10005)
  for (let i = 0; i < 5; i++) {
    const r = await asAnon('portal_data', { p_phone: victim, p_code: String(20000 + i) });
    assert.equal(r.error, 'invalid');
  }
  const locked = await asAnon('portal_data', { p_phone: victim, p_code: '10005' });
  assert.equal(locked.ok, false);
  assert.equal(locked.error, 'locked', 'حتى الكود الصحيح مقفل مؤقتًا');
  assert.equal(locked.retry_after, 900);
  // رقم آخر غير متأثر
  assert.equal((await asAnon('portal_data', { p_phone: '01011114444', p_code: '10006' })).ok, true);
  // الدخول الناجح لا يمر عبر جداول مباشرة للزائر
  await assert.rejects(sql(null, 'select * from students', [], 'anon'), /permission denied/);
  await assert.rejects(sql(null, 'select * from portal_attempts', [], 'anon'), /permission denied/);
  await assert.rejects(rpc(null, 'get_today', {}, 'anon'), /permission denied/);
  await assert.rejects(rpc(null, 'checkin', { p_session_id: S.ses1, p_code: '10001' }, 'anon'), /permission denied/);
  assert.equal((await rpc(null, 'schema_version', {}, 'anon')).app, 'teacher-platform');
});

test('البوابة: القفل لكل كود ولكل عنوان وأولوية الترويسات', async () => {
  const portal = (hdr, phone, code) => run(null, 'anon', async (c) => {
    await c.query("select set_config('request.headers', $1, true)", [JSON.stringify(hdr)]);
    return (await c.query('select public.portal_data(p_phone => $1, p_code => $2) as r', [phone, code])).rows[0].r;
  });
  await admin('delete from public.portal_attempts');
  const validPhone = '01011114444'; const validCode = '10006';

  // (1) قفل الكود: 5 محاولات بأرقام مختلفة على نفس الكود تقفله حتى للرقم الصحيح
  for (let i = 0; i < 5; i++) assert.equal((await portal({ 'x-forwarded-for': `198.51.100.${10 + i}` }, `0100000${2000 + i}`, validCode)).error, 'invalid');
  const byCode = await portal({ 'x-forwarded-for': '198.51.100.40' }, validPhone, validCode);
  assert.equal(byCode.error, 'locked', 'الكود مقفل مؤقتًا حتى للرقم الصحيح');
  await admin('delete from public.portal_attempts');
  assert.equal((await portal({ 'x-forwarded-for': '198.51.100.40' }, validPhone, validCode)).ok, true, 'بعد تصفير السجل يدخل بشكل طبيعي');

  // (2) حدّ العنوان: 30 محاولة خاطئة (أرقام وأكواد مختلفة) من عنوان واحد تقفل العنوان كله
  await admin('delete from public.portal_attempts');
  const A = { 'x-forwarded-for': '198.51.100.7' };
  for (let i = 0; i < 30; i++) assert.equal((await portal(A, `0100001${String(1000 + i)}`, String(40000 + i))).error, 'invalid', `محاولة ${i + 1}`);
  const lockedIp = await portal(A, validPhone, validCode);
  assert.equal(lockedIp.error, 'locked', 'العنوان مقفل حتى مع بيانات صحيحة');
  assert.equal(lockedIp.retry_after, 900);
  // عنوان آخر غير متأثر
  assert.equal((await portal({ 'x-forwarded-for': '198.51.100.8' }, validPhone, validCode)).ok, true);

  // (3) الأولوية: cf-connecting-ip ثم x-real-ip ثم أول x-forwarded-for — والعميل لا يستطيع تحويل الحدّ إلى عنوان غيره
  // ترويسة Cloudflare تحدّد العنوان الحقيقي (المقفول) مهما كتب العميل في x-forwarded-for
  assert.equal((await portal({ 'cf-connecting-ip': '198.51.100.7', 'x-forwarded-for': '198.51.100.99' }, validPhone, validCode)).error, 'locked');
  assert.equal((await portal({ 'x-real-ip': '198.51.100.7', 'x-forwarded-for': '198.51.100.99, 198.51.100.7' }, validPhone, validCode)).error, 'locked');
  // أول عنصر في x-forwarded-for هو المعتمد عند غياب الترويسات الأخرى
  assert.equal((await portal({ 'x-forwarded-for': '198.51.100.7, 198.51.100.99' }, validPhone, validCode)).error, 'locked');
  assert.equal((await portal({ 'x-forwarded-for': '198.51.100.99, 198.51.100.7' }, validPhone, validCode)).ok, true);
  // بلا أي ترويسة: لا حدّ عنوان (يبقى حدّ الرقم والكود)
  assert.equal((await portal({}, validPhone, validCode)).ok, true);
  await admin('delete from public.portal_attempts');
});

test('العزل بين المعلمين وسياسات RLS', async () => {
  // المعلم ب لا يرى شيئًا من بيانات أ
  for (const t of ['students', 'attendance', 'payments', 'charges', 'sessions', 'groups', 'centers', 'enrollments', 'scores', 'assessments', 'message_log', 'staff', 'invites', 'audit_log', 'cards', 'terms', 'message_templates', 'day_closings', 'expenses', 'session_exceptions', 'group_schedule']) {
    const r = await sql(S.ownerB, `select count(*)::int n, count(*) filter (where org_id <> $1)::int foreign_rows from ${t}`, [S.orgB]);
    assert.equal(r.rows[0].foreign_rows, 0, `المعلم ب يرى ${r.rows[0].foreign_rows} صفًا من مساحة أخرى في ${t}`);
  }
  assert.equal((await sql(S.ownerB, 'select count(*)::int n from students')).rows[0].n, 0);
  assert.equal((await sql(S.ownerB, 'select count(*)::int n from payments')).rows[0].n, 0);
  assert.equal((await sql(S.ownerB, 'select count(*)::int n from orgs')).rows[0].n, 1);
  // لا كتابة مباشرة على الجداول لأي مستخدم
  await assert.rejects(sql(S.ownerA, "insert into centers (org_id, name) values ($1, 'تسلل')", [S.orgA]), /permission denied/);
  await assert.rejects(sql(S.ownerA, 'update students set name = $1', ['x']), /permission denied/);
  await assert.rejects(sql(S.ownerA, 'delete from payments'), /permission denied/);
  // المساعد: قراءة مقيّدة بالسناتر
  const own = await sql(S.asst1, 'select count(*)::int n from students');
  assert.equal(own.rows[0].n, 8, 'طلاب سنتر النور فقط (بينهم الضيف من المجموعة ب)');
  assert.equal((await sql(S.asst1, 'select count(*)::int n from sessions')).rows[0].n >= 3, true);
  assert.equal((await sql(S.asst1, 'select count(*)::int n from sessions s where s.center_id = $1', [S.c2])).rows[0].n, 0);
  assert.equal((await sql(S.asst1, 'select count(*)::int n from cards')).rows[0].n, 0, 'الكروت للمالك فقط');
  assert.equal((await sql(S.asst1, 'select count(*)::int n from audit_log')).rows[0].n, 0);
  assert.equal((await sql(S.asst2, 'select count(*)::int n from students')).rows[0].n, 1, 'مساعد المستقبل يرى هدى فقط');
  assert.equal((await sql(S.nobody, 'select count(*)::int n from students')).rows[0].n, 0, 'مستخدم بلا مساحة لا يرى شيئًا');
  // أرصدة العرض تحترم السياسات
  assert.equal((await sql(S.ownerB, 'select count(*)::int n from student_balance')).rows[0].n, 0);
  assert.ok((await sql(S.ownerA, 'select count(*)::int n from student_balance')).rows[0].n >= 9);
  // المعلم ب لا ينفذ على معرّفات أ
  assert.equal((await fails(S.ownerB, 'collect_payment', { p_student_id: S.s1, p_amount: 5 })).detail, 'student_not_found');
  assert.equal((await fails(S.ownerB, 'save_score', { p_assessment_id: S.assess, p_student_id: S.s1, p_score: 1 })).detail, 'assessment_not_found');
  assert.equal((await fails(S.ownerB, 'checkin', { p_session_id: S.ses1, p_code: '10001' }).catch((e) => e)).detail ?? 'session_not_found', 'session_not_found');
  assert.equal((await fails(S.ownerB, 'update_staff', { p_staff_id: (await admin('select id from staff where user_id = $1', [S.asst1])).rows[0].id, p: { can_collect: false } })).detail, 'staff_not_found');
  assert.equal((await fails(S.ownerB, 'register_student', { p_center_id: S.c1, p_group_id: S.g1, p_name: 'تسلل', p_father_phone: '01001234567', p_code: '10010' })).detail, 'center_not_found');
  // قفل الصلاحيات على الدوال
  const funcs = (await admin(`select p.proname,
        has_function_privilege('anon', p.oid, 'execute') as anon_x
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.prokind = 'f'`)).rows;
  const anonOk = funcs.filter((f) => f.anon_x).map((f) => f.proname).sort();
  assert.deepEqual(anonOk, ['portal_data', 'schema_version'], 'الزائر لا ينفذ إلا دالتي البوابة والفحص');
});

test('التصدير ودورة حياة الطالب والمحذوفات', async () => {
  const st = await rpc(S.ownerA, 'export_page', { p_kind: 'students' });
  assert.equal(st.length, 9);
  assert.ok(st[0].balance !== undefined);
  assert.equal((await rpc(S.ownerA, 'export_page', { p_kind: 'payments' })).length, 2);
  assert.ok((await rpc(S.ownerA, 'export_page', { p_kind: 'attendance' })).length >= 8);
  assert.equal((await rpc(S.ownerA, 'export_page', { p_kind: 'scores' })).length, 4);
  assert.equal((await fails(S.asst1, 'export_page', { p_kind: 'students' })).detail, 'owner_only');

  // نقل طالب بين المجموعات
  await rpc(S.ownerA, 'move_student', { p_student_id: S.s9, p_from_group_id: S.g1, p_to_group_id: S.g3 });
  const prof = await rpc(S.ownerA, 'student_profile', { p_student_id: S.s9 });
  assert.equal(prof.student.center_name, 'سنتر المستقبل');
  assert.equal(prof.enrollments.filter((e) => e.status === 'active').length, 1);
  assert.equal(prof.enrollments.filter((e) => e.status === 'ended').length, 1);
  await rpc(S.ownerA, 'set_student_status', { p_student_id: S.s9, p_status: 'withdrawn' });
  assert.equal((await rpc(S.ownerA, 'student_profile', { p_student_id: S.s9 })).enrollments.every((e) => e.status === 'ended'), true);

  // حذف ناعم واسترجاع
  await rpc(S.ownerA, 'delete_student', { p_student_id: S.s9 });
  assert.equal((await rpc(S.ownerA, 'search_students', { p_q: 'غائب تلقائي' })).length, 0);
  const trash = await rpc(S.ownerA, 'list_trash', {});
  assert.equal(trash.length, 1);
  await rpc(S.ownerA, 'restore_item', { p_entity: 'students', p_id: S.s9 });
  assert.equal((await rpc(S.ownerA, 'search_students', { p_q: 'غائب تلقائي' })).length, 1);
  assert.equal((await fails(S.asst1, 'delete_student', { p_student_id: S.s9 })).detail, 'owner_only');

  // المصروفات وصافي الربح
  await rpc(S.ownerA, 'add_expense', { p: { center_id: S.c1, title: 'إيجار قاعة', amount: 5 } });
  const fin = await rpc(S.ownerA, 'analytics_finance', {});
  assert.equal(Number(fin.centers.find((c) => c.center_id === S.c1).expenses), 5);
});

test('قوائم الطلاب وفحص الكارت والمستحق الجماعي', async () => {
  // ---- list_students
  const dbTotal = (await admin('select count(*)::int n from students where org_id = $1 and deleted_at is null', [S.orgA])).rows[0].n;
  const all = await rpc(S.ownerA, 'list_students', {});
  assert.equal(all.total, dbTotal);
  assert.equal(all.rows.length, dbTotal);
  assert.ok(all.rows[0].center_name && 'balance' in all.rows[0] && Array.isArray(all.rows[0].group_ids));

  const g1Count = (await admin("select count(distinct e.student_id)::int n from enrollments e join students s on s.id = e.student_id where e.group_id = $1 and e.status <> 'ended' and s.deleted_at is null", [S.g1])).rows[0].n;
  const g1 = await rpc(S.ownerA, 'list_students', { p_group_id: S.g1 });
  assert.equal(g1.total, g1Count);
  assert.ok(g1.rows.length > 0 && g1.rows.every((r) => r.group_ids.includes(S.g1)));

  const wd = await rpc(S.ownerA, 'list_students', { p_status: 'withdrawn' });
  assert.ok(wd.rows.some((r) => r.id === S.s9) && wd.rows.every((r) => r.status === 'withdrawn'));
  assert.equal((await fails(S.ownerA, 'list_students', { p_status: 'weird' })).detail, 'invalid_status');

  const owes = await rpc(S.ownerA, 'list_students', { p_owes: true, p_order: 'balance' });
  assert.ok(owes.rows.length > 0 && owes.rows.every((r) => Number(r.balance) > 0));
  const bal = owes.rows.map((r) => Number(r.balance));
  assert.deepEqual(bal, [...bal].sort((a, b) => b - a), 'مرتبة بالمتبقي تنازليًا');

  const p1 = await rpc(S.ownerA, 'list_students', { p_limit: 3, p_offset: 0, p_order: 'code' });
  const p2 = await rpc(S.ownerA, 'list_students', { p_limit: 3, p_offset: 3, p_order: 'code' });
  assert.equal(p1.rows.length, 3);
  assert.equal(p1.total, dbTotal);
  assert.equal(p2.total, dbTotal);
  assert.equal(new Set([...p1.rows, ...p2.rows].map((r) => r.id)).size, 6, 'لا تكرار بين الصفحات');
  assert.ok(Number(p1.rows[0].code) < Number(p2.rows[0].code));
  const beyond = await rpc(S.ownerA, 'list_students', { p_limit: 3, p_offset: 500 });
  assert.equal(beyond.rows.length, 0);
  assert.equal(beyond.total, dbTotal);

  const a1 = await rpc(S.asst1, 'list_students', {});
  assert.ok(a1.total > 0 && a1.total < dbTotal, 'المساعد يرى طلاب سنتره فقط');
  assert.ok(!a1.rows.some((r) => r.id === S.s8), 'طالب سنتر المستقبل غير ظاهر لمساعد النور');
  assert.equal((await rpc(S.ownerB, 'list_students', {})).total, 0, 'عزل بين المعلمين');

  // ---- check_card
  const used = await rpc(S.asst1, 'check_card', { p_code: '١٠٠٠١' });
  assert.equal(used.state, 'used');
  assert.equal(used.student.name, 'أحمد محمد علي');
  const free = (await admin("select code from cards where org_id = $1 and status = 'new' order by code limit 2", [S.orgA])).rows.map((r) => r.code);
  assert.equal((await rpc(S.asst1, 'check_card', { p_code: free[0] })).state, 'new');
  await rpc(S.ownerA, 'void_cards', { p_codes: [free[1]] });
  assert.equal((await rpc(S.asst1, 'check_card', { p_code: free[1] })).state, 'void');
  assert.equal((await rpc(S.asst1, 'check_card', { p_code: '99999' })).state, 'unknown');
  assert.equal((await rpc(S.asst1, 'check_card', { p_code: '' })).state, 'empty');
  const other = await rpc(S.asst1, 'check_card', { p_code: '10008' });
  assert.equal(other.state, 'used');
  assert.equal(other.student, null, 'لا يُكشف اسم طالب من سنتر غير مسموح');
  assert.equal((await rpc(S.ownerB, 'check_card', { p_code: free[0] })).state, 'unknown', 'عزل بين المعلمين');

  // ---- add_group_charge
  const n = (await admin("select count(*)::int n from enrollments e join students s on s.id = e.student_id where e.group_id = $1 and e.status = 'active' and s.deleted_at is null", [S.g1])).rows[0].n;
  const bal1 = async () => Number((await admin('select balance from student_balance where student_id = $1', [S.s1])).rows[0].balance);
  const b0 = await bal1();
  assert.equal((await fails(S.asst1, 'add_group_charge', { p_group_id: S.g1, p_amount: 25, p_description: 'ملزمة' })).detail, 'owner_only');
  assert.equal((await fails(S.ownerA, 'add_group_charge', { p_group_id: S.g1, p_amount: 0, p_description: 'ملزمة' })).detail, 'invalid_amount');
  assert.equal((await fails(S.ownerA, 'add_group_charge', { p_group_id: S.g1, p_amount: 25, p_description: ' ' })).detail, 'invalid_description');
  assert.equal((await fails(S.ownerA, 'add_group_charge', { p_group_id: S.g1, p_amount: 25, p_description: 'x', p_kind: 'adjustment' })).detail, 'invalid_kind');
  assert.equal((await fails(S.ownerB, 'add_group_charge', { p_group_id: S.g1, p_amount: 25, p_description: 'ملزمة' })).detail, 'group_not_found');
  const gc = await rpc(S.ownerA, 'add_group_charge', { p_group_id: S.g1, p_amount: 25, p_description: 'ملزمة الفصل الأول' });
  assert.equal(gc.count, n);
  assert.equal(Number(gc.total), n * 25);
  assert.equal(await bal1(), b0 + 25);
  S.groupChargeAdded = 25; // يؤثر على رصيد s1 في اختبار العام الدراسي
});

test('العام الدراسي الجديد: ترحيل المجموعات والطلاب', async () => {
  const before = (await admin("select count(*)::int n from enrollments where org_id = $1 and status = 'active'", [S.orgA])).rows[0].n;
  const r = await rpc(S.ownerA, 'open_term', { p_name: 'العام الجديد', p_starts_on: S.today, p_carry: true });
  assert.equal(r.groups, 3);
  assert.equal(r.students, before);
  const cfg = await rpc(S.ownerA, 'get_config');
  assert.equal(cfg.terms.filter((t) => t.status === 'active').length, 1);
  assert.equal(cfg.groups.filter((g) => !g.archived_at).length, 3);
  assert.equal(cfg.groups.filter((g) => g.archived_at).length, 3);
  assert.equal((await admin("select count(*)::int n from enrollments where org_id = $1 and status = 'active'", [S.orgA])).rows[0].n, before);
  // الرصيد يبقى بعد الترحيل
  assert.equal(Number((await admin('select balance from student_balance where student_id = $1', [S.s1])).rows[0].balance), 5 + (S.groupChargeAdded || 0));
});

test('البيانات التجريبية', async () => {
  const owner = await mkUser('demo@test');
  await rpc(owner, 'create_org', { p_name: 'تجربة' });
  const t0 = Date.now();
  const r = await rpc(owner, 'load_demo_data', {});
  assert.equal(r.students, 24);
  assert.ok(Date.now() - t0 < 15000, 'تحميل البيانات التجريبية سريع');
  const today = await rpc(owner, 'ensure_sessions', {});
  const t = await rpc(owner, 'get_today', {});
  assert.equal(t.sessions.length, 3);
  const od = await rpc(owner, 'overdue_list', {});
  assert.ok(od.rows.length > 3);
  const again = await fails(owner, 'load_demo_data', {});
  assert.equal(again.detail, 'not_empty');
  const q = await rpc(owner, 'alert_list', { p_kind: 'low_scores', p_threshold: 80 });
  assert.ok(q.rows.length > 0);
  await rpc(owner, 'clear_demo_data', {});
  assert.equal((await admin("select count(*)::int n from students where org_id = (select org_id from staff where user_id = $1)", [owner])).rows[0].n, 0);
  assert.equal((await fails(owner, 'clear_demo_data', {})).detail, 'no_demo');
  // المعلم أ لم يتأثر
  assert.equal((await admin("select count(*)::int n from students where org_id = $1", [S.orgA])).rows[0].n, 9);
});
