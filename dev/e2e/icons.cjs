const { chromium } = require('playwright');
const fs = require('fs');
(async () => {
  const svg = fs.readFileSync('/home/claude/platform/icons/icon.svg', 'utf8');
  const maskable = svg.replace('rx="112"', 'rx="0"');
  const b = await chromium.launch();
  for (const [name, size, s] of [['icon-192.png', 192, svg], ['icon-512.png', 512, svg], ['icon-maskable-512.png', 512, maskable]]) {
    const p = await b.newPage({ viewport: { width: size, height: size } });
    await p.setContent(`<style>html,body{margin:0;background:transparent}svg{display:block;width:${size}px;height:${size}px}</style>${s}`);
    await p.screenshot({ path: `/home/claude/platform/icons/${name}`, omitBackground: true });
    await p.close();
  }
  await b.close();
  console.log('icons ok');
})();
