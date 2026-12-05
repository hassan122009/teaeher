// يتحقق أن كل اسم مستورد من وحدات المشروع مُصدَّر فعلًا: node dev/check-imports.mjs js/views/a.js ...
import fs from 'node:fs'; import path from 'node:path';
let bad = 0;
for (const f of process.argv.slice(2)) {
  const src = fs.readFileSync(f, 'utf8');
  for (const m of src.matchAll(/import\s*\{([^}]*)\}\s*from\s*'(\.[^']+)'/g)) {
    const target = path.resolve(path.dirname(f), m[2]);
    if (!fs.existsSync(target)) { console.log(`✗ ${f}: الملف ${m[2]} غير موجود`); bad++; continue; }
    const t = fs.readFileSync(target, 'utf8');
    const names = new Set();
    for (const e of t.matchAll(/export\s+(?:async\s+)?(?:function\*?|const|let|class)\s+([A-Za-z0-9_$]+)/g)) names.add(e[1]);
    for (const e of t.matchAll(/export\s*\{([^}]*)\}/g)) for (const n of e[1].split(',')) { const p = n.trim().split(/\s+as\s+/); names.add((p[1] || p[0]).trim()); }
    if (/export\s+default/.test(t)) names.add('default');
    for (const raw of m[1].split(',')) {
      const n = raw.trim().split(/\s+as\s+/)[0].trim();
      if (n && !names.has(n)) { console.log(`✗ ${f}: «${n}» غير مُصدَّر من ${m[2]}`); bad++; }
    }
  }
}
console.log(bad ? `أخطاء استيراد: ${bad}` : 'الاستيراد سليم');
process.exit(bad ? 1 : 0);
