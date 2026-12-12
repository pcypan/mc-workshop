// 批量渲染内置皮肤 3D 预览，用于人工复核。用法：
//   node tools/review_3d_batch.js name1.png name2.png ...
//   node tools/review_3d_batch.js --list  (从 assets/builtin_skins 取前 N)
const fs = require('fs');
const os = require('os');
const path = require('path');
const puppeteer = require('puppeteer-core');

const ROOT = path.resolve(__dirname, '..');
const EDGE = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const OUT = path.join(ROOT, process.env.OUTDIR || 'build/review3d');
const VIEW = { width: 460, height: 620 };

(async () => {
  let names = process.argv.slice(2);
  if (names.length === 0) {
    names = fs.readdirSync(path.join(ROOT, 'assets/builtin_skins'))
      .filter(f => f.endsWith('.png')).slice(0, 24);
  }
  fs.mkdirSync(OUT, { recursive: true });

  const html = fs.readFileSync(path.join(ROOT, 'assets/skinview3d/preview.html'), 'utf8');
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'rv3d_'));
  const tmpHtml = path.join(tmpDir, 'index.html');
  fs.writeFileSync(tmpHtml, html, 'utf8');
  fs.copyFileSync(path.join(ROOT, 'assets/skinview3d/skinview3d.bundle.js'),
    path.join(tmpDir, 'skinview3d.bundle.js'));

  const browser = await puppeteer.launch({
    executablePath: EDGE,
    headless: 'new',
    args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader',
      '--disable-gpu-sandbox', '--no-sandbox', '--allow-file-access-from-files'],
  });
  const page = await browser.newPage();
  await page.setViewport(VIEW);
  await page.goto('file:///' + tmpHtml.replace(/\\/g, '/'), { waitUntil: 'load' });
  await page.waitForFunction('typeof window.loadSkin === "function"', { timeout: 20000 });

  await page.evaluate(() => {
    const hide = (id) => { const e = document.getElementById(id); if (e) e.style.visibility = 'hidden'; };
    hide('topbar'); hide('toolbar');
  });

  for (const n of names) {
    const p = path.join(process.env.SRCDIR ? path.resolve(process.env.SRCDIR) : path.join(ROOT, 'assets/builtin_skins'), n);
    if (!fs.existsSync(p)) { console.log('skip', n); continue; }
    const dataUrl = 'data:image/png;base64,' + fs.readFileSync(p).toString('base64');
    await page.evaluate((u) => window.loadSkin({
      dataUrl: u, capeUrl: '', name: 'review', model: 'classic', outer: true, spin: false,
    }), dataUrl);
    await new Promise(r => setTimeout(r, 1800));
    if (process.env.LIGHTMUL) {
      await page.evaluate((m) => { window.__previewViewer().globalLight.intensity = 1.05 * m; }, parseFloat(process.env.LIGHTMUL));
    }
    // 轻微侧转，便于看侧影
    await page.evaluate((norot) => {
      const v = window.__previewViewer && window.__previewViewer();
      if (v && v.playerWrapper && !norot) v.playerWrapper.rotation.y = -0.35;
    }, !!process.env.NOROT);
    await new Promise(r => setTimeout(r, 400));
    const out = path.join(OUT, n);
    await page.screenshot({ path: out });
    console.log('ok', n);
  }
  await browser.close();
})();




