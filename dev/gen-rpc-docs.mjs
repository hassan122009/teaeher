// يولّد docs/rpc-samples.json: أمثلة حقيقية لمخرجات دوال القراءة على بيانات تجريبية (لتُستخدم كمرجع عند بناء الشاشات).
import pg from 'pg';
import fs from 'node:fs';
pg.types.setTypeParser(1082, (v) => v);
const pool = new pg.Pool({ host: '127.0.0.1', port: 54329, user: 'postgres', database: process.env.PLATFORM_DB || 'platform', max: 2 });
const run = async (uid, fn, args = {}) => {
  const c = await pool.connect();
  try {
    await c.query('begin'); await c.query('set local role authenticated');
    await c.query("select set_config('request.jwt.claims', $1, true)", [JSON.stringify({ sub: uid, role: 'authenticated' })]);
    const keys = Object.keys(args);
    const r = await c.query(`select public.${fn}(${keys.map((k, i) => `${k} => $${i + 1}`).join(', ')}) as r`, keys.map((k) => (args[k] && typeof args[k] === 'object' && !Array.isArray(args[k]) ? JSON.stringify(args[k]) : args[k])));
    await c.query('commit'); return r.rows[0].r;
  } catch (e) { await c.query('rollback').catch(() => {}); return { __error: e.message, __detail: e.detail }; } finally { c.release(); }
};
const trim = (v, depth = 0) => {
  if (Array.isArray(v)) { const a = v.slice(0, 2).map((x) => trim(x, depth + 1)); if (v.length > 2) a.push(`… (+${v.length - 2} عناصر أخرى، الإجمالي ${v.length})`); return a; }
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, trim(x, depth + 1)]));
  return v;
};
const u = (await pool.query("insert into auth.users (email) values ($1) returning id", [`docs${Date.now()}@test`])).rows[0].id;
await run(u, 'create_org', { p_name: 'أ/ سامي — رياضيات', p_subject: 'رياضيات' });
await run(u, 'load_demo_data');
const today = (await pool.query("select (now() at time zone 'Africa/Cairo')::date d")).rows[0].d;
const out = {};
const put = async (key, fn, args) => { out[key] = trim(await run(u, fn, args)); };
await put('me', 'me');
const cfg = await run(u, 'get_config');
out.get_config = trim(cfg);
await run(u, 'ensure_sessions', { p_date: today });
const t = await run(u, 'get_today', { p_date: today });
out.get_today = trim(t);
const ses = t.sessions[0];
const roster = await run(u, 'session_roster', { p_session_id: ses.id });
out.session_roster = trim(roster);
const stuId = roster.rows[0].student_id;
const stuCode = roster.rows[0].code;
await put('search_students', 'search_students', { p_q: '1000', p_limit: 3 });
await put('student_profile', 'student_profile', { p_student_id: stuId });
const att = await run(u, 'checkin', { p_session_id: ses.id, p_code: stuCode });
out['checkin (ok)'] = trim(att);
out['checkin (unknown_code)'] = trim(await run(u, 'checkin', { p_session_id: ses.id, p_code: '99999' }));
out['checkin (duplicate)'] = trim(await run(u, 'checkin', { p_session_id: ses.id, p_code: stuCode }));
if (att.attendance) {
  await put('set_homework', 'set_homework', { p_attendance_id: att.attendance.id, p_status: 'complete' });
  await put('uncheckin', 'uncheckin', { p_attendance_id: att.attendance.id });
}
await put('collect_payment', 'collect_payment', { p_student_id: stuId, p_amount: 10, p_client_id: '00000000-0000-4000-8000-000000000001' });
const pay = out.collect_payment;
const pl = await run(u, 'payments_log', {});
out.payments_log = trim(pl);
const pid = (Array.isArray(pl) ? pl[0] : pl.rows?.[0])?.id;
if (pid) await put('receipt_data', 'receipt_data', { p_payment_id: pid });
await put('overdue_list', 'overdue_list', {});
await put('daily_summary', 'daily_summary', { p_date: today });
await put('closing_preview', 'closing_preview', { p_date: today });
await put('list_closings', 'list_closings', {});
await put('list_expenses', 'list_expenses', {});
const asg = await run(u, 'list_assessments', {});
out.list_assessments = trim(asg);
const aid = (Array.isArray(asg) ? asg : asg.rows || [])[0]?.id;
if (aid) { await put('assessment_sheet', 'assessment_sheet', { p_assessment_id: aid }); await put('assessment_results', 'assessment_results', { p_assessment_id: aid }); await put('save_score', 'save_score', { p_assessment_id: aid, p_student_id: stuId, p_score: 5 }); }
await put('build_queue', 'build_queue', { p_kind: 'absent', p_ref: ses.id, p_student_ids: [stuId] });
await put('analytics_today', 'analytics_today', { p_date: today });
await put('analytics_group', 'analytics_group', { p_group_id: cfg.groups[0].id });
await put('analytics_student', 'analytics_student', { p_student_id: stuId });
await put('analytics_finance', 'analytics_finance', {});
for (const k of ['absent2', 'owes', 'homework', 'low_scores']) await put(`alert_list (${k})`, 'alert_list', { p_kind: k });
await put('message_history', 'message_history', {});
await put('list_card_batches', 'list_card_batches');
await put('generate_cards', 'generate_cards', { p_start: 20001, p_count: 3, p_len: 5 });
await put('batch_codes', 'batch_codes', { p_batch: out.generate_cards?.batch ?? 1 });
await put('export_page (students)', 'export_page', { p_kind: 'students', p_limit: 3 });
await put('audit_recent', 'audit_recent', { p_limit: 3 });
await put('list_trash', 'list_trash');
await put('register_student', 'register_student', { p_center_id: cfg.centers[0].id, p_group_id: cfg.groups[0].id, p_name: 'طالب جديد للتجربة', p_father_phone: '01012345678', p_code: '20001' });
await put('create_invite', 'create_invite', { p_name: 'مساعد', p_centers: [cfg.centers[0].id] });
await put('add_exception (extra)', 'add_exception', { p: { kind: 'extra', group_id: cfg.groups[0].id, date: today, start_time: '12:00', end_time: '14:00', note: 'مراجعة' } });
await put('list_students', 'list_students', { p_group_id: cfg.groups[0].id, p_limit: 3 });
await put('list_students (owes, by balance)', 'list_students', { p_owes: true, p_order: 'balance', p_limit: 2 });
await put('check_card (used)', 'check_card', { p_code: stuCode });
await put('check_card (new)', 'check_card', { p_code: '20002' });
await put('check_card (unknown)', 'check_card', { p_code: '99999' });
await put('add_group_charge', 'add_group_charge', { p_group_id: cfg.groups[0].id, p_amount: 20, p_description: 'ملزمة الفصل الأول' });
{
  const r = (await pool.query("select father_phone, code from students where org_id = (select org_id from staff where user_id = $1) and father_phone is not null limit 1", [u])).rows[0];
  if (r) await put('portal_data', 'portal_data', { p_phone: r.father_phone, p_code: r.code });
}
fs.mkdirSync(new URL('../docs/', import.meta.url), { recursive: true });
fs.writeFileSync(new URL('../docs/rpc-samples.json', import.meta.url), JSON.stringify(out, null, 1));
console.log('written', Object.keys(out).length, 'samples');
await pool.end();
