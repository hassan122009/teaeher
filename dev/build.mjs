// التعبئة: يولّد حزمة جاهزة للنشر في dist/ ثم يضغطها.
//   node dev/build.mjs            ← dist/site (الملفات) + dist/schema.sql + dist/teacher-platform.zip
// 1) supabase/schema.sql = دمج supabase/src/*.sql بالترتيب (نفس ما يُختبر محليًا)
// 2) sw.js = نفس الملف مع قائمة PRECACHE الحقيقية ورقم إصدار يتغيّر بتغيّر أي ملف (كي تتحدّث النسخ المخزّنة)
// 3) ضغط الحزمة بدون node_modules ولا مخرجات الاختبار
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const DIST = path.join(ROOT, 'dist');
const SITE = path.join(DIST, 'site');

const rm = (p) => fs.rmSync(p, { recursive: true, force: true });
const read = (p) => fs.readFileSync(path.join(ROOT, p));
const walk = (dir, out = []) => {
  for (const e of fs.readdirSync(path.join(ROOT, dir), { withFileTypes: true })) {
    const rel = path.posix.join(dir, e.name);
    if (e.isDirectory()) walk(rel, out); else out.push(rel);
  }
  return out;
};

rm(DIST);
fs.mkdirSync(SITE, { recursive: true });

// ---- 1) المخطط الكامل
const srcFiles = fs.readdirSync(path.join(ROOT, 'supabase/src')).filter((f) => f.endsWith('.sql')).sort();
const header = `-- ============================================================================
-- منصة المعلم — المخطط الكامل لقاعدة بيانات Supabase (مولَّد: لا تعدّله يدويًا؛ المصدر في supabase/src)
-- التشغيل: Supabase → SQL Editor → الصق هذا الملف كله → Run.   آمن للتكرار على قاعدة جديدة فقط.
-- يحتوي: ${srcFiles.join(' · ')}
-- ============================================================================
`;
const schema = header + srcFiles.map((f) => `\n-- >>>>>>>>>> ${f}\n${read(`supabase/src/${f}`).toString('utf8')}`).join('\n');
fs.mkdirSync(path.join(ROOT, 'supabase'), { recursive: true });
fs.writeFileSync(path.join(ROOT, 'supabase/schema.sql'), schema);

// ---- 2) نسخ الموقع
const COPY_DIRS = ['css', 'js', 'vendor', 'icons'];
const COPY_FILES = ['index.html', 'portal.html', 'config.js', 'manifest.webmanifest'];
const siteFiles = [...COPY_FILES, ...COPY_DIRS.flatMap((d) => walk(d))].filter((f) => !f.endsWith('.map'));
for (const f of siteFiles) {
  fs.mkdirSync(path.dirname(path.join(SITE, f)), { recursive: true });
  fs.copyFileSync(path.join(ROOT, f), path.join(SITE, f));
}

// ---- 3) عامل الخدمة بقائمة التخزين الحقيقية
const hash = crypto.createHash('sha1');
for (const f of [...siteFiles].sort()) hash.update(f).update(read(f));
const version = `tp-${hash.digest('hex').slice(0, 10)}`;
const precache = ['./', ...siteFiles.filter((f) => f !== 'config.js').sort(), 'config.js'];
let sw = read('sw.js').toString('utf8');
if (!sw.includes('self.__PRECACHE__ || []') || !sw.includes("const VERSION = 'tp-dev';")) throw new Error('صيغة sw.js تغيّرت: حدّث build.mjs');
sw = sw.replace("const VERSION = 'tp-dev';", `const VERSION = '${version}';`).replace('self.__PRECACHE__ || []', JSON.stringify(precache));
fs.writeFileSync(path.join(SITE, 'sw.js'), sw);

// ---- 4) فحوص سلامة قبل الضغط
const problems = [];
for (const u of precache) if (u !== './' && !fs.existsSync(path.join(SITE, u))) problems.push(`ملف في قائمة التخزين غير موجود: ${u}`);
for (const html of ['index.html', 'portal.html']) {
  const text = read(html).toString('utf8');
  for (const m of text.matchAll(/(?:href|src)="([^"#?]+)"/g)) {
    if (/^(https?:|data:|mailto:)/.test(m[1])) continue;
    if (!fs.existsSync(path.join(SITE, m[1]))) problems.push(`${html} يشير إلى ملف غير موجود: ${m[1]}`);
  }
}
const cfg = read('config.js').toString('utf8');
if (/service_role/i.test(cfg.replace(/لا تضع مفتاح service_role هنا أبدًا\./, ''))) problems.push('config.js يحتوي service_role!');
// لا أسرار في الموقع: أي نص يشبه مفتاح JWT أو مفتاح خدمة
for (const f of siteFiles.filter((x) => /\.(js|html|mjs)$/.test(x) && !x.startsWith('vendor/'))) {
  if (/eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\./.test(read(f).toString('utf8'))) problems.push(`${f}: يبدو أنه يحتوي مفتاح JWT`);
}
if (problems.length) { console.error('✗ فشلت فحوص التعبئة:\n - ' + problems.join('\n - ')); process.exit(1); }

// ---- 5) الحزمة النهائية: الموقع + المخطط + المستندات + أدوات الاختبار (بدون node_modules)
const PKG = path.join(DIST, 'pkg');
const pkgCopy = (rel) => { const to = path.join(PKG, rel); fs.mkdirSync(path.dirname(to), { recursive: true }); fs.copyFileSync(path.join(ROOT, rel), to); };
fs.cpSync(SITE, PKG, { recursive: true });
for (const f of ['README.md', 'supabase/schema.sql', ...walk('supabase/src'), ...walk('docs')]) if (fs.existsSync(path.join(ROOT, f))) pkgCopy(f);
const devKeep = (f) => !/(^|\/)(node_modules|out|shots|briefs)\//.test(f) && !f.endsWith('.log');
for (const f of walk('dev').filter(devKeep)) pkgCopy(f);
fs.copyFileSync(path.join(ROOT, 'supabase/schema.sql'), path.join(DIST, 'schema.sql'));
const zip = path.join(DIST, 'teacher-platform.zip');
execFileSync('zip', ['-q', '-r', '-X', zip, '.'], { cwd: PKG });
const kb = (p) => `${Math.round(fs.statSync(p).size / 1024)} KB`;
console.log(`✓ الإصدار ${version}`);
console.log(`  الموقع: ${siteFiles.length + 1} ملف في dist/site (التخزين المسبق ${precache.length} مدخلًا)`);
console.log(`  المخطط: dist/schema.sql (${kb(path.join(DIST, 'schema.sql'))}, ${srcFiles.length} ملفات مدموجة)`);
console.log(`  الحزمة: dist/teacher-platform.zip (${kb(zip)})`);
