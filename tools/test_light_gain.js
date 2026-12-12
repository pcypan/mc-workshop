// 验证「环境光 1/π 系数」假设：只把 globalLight.intensity 调到 π 倍，看渲染亮度是否回到贴图原色。
const fs = require('fs'); const os = require('os'); const path = require('path');
const puppeteer = require('puppeteer-core');
const ROOT = path.resolve(__dirname, '..');
const EDGE = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
(async () => {
  const html = fs.readFileSync(path.join(ROOT, 'assets/skinview3d/preview.html'), 'utf8');
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'lv_'));
  fs.writeFileSync(path.join(tmp, 'index.html'), html);
  fs.copyFileSync(path.join(ROOT, 'assets/skinview3d/skinview3d.bundle.js'), path.join(tmp, 'skinview3d.bundle.js'));
  const browser = await puppeteer.launch({
    executablePath: EDGE, headless: 'new',
    args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader',
      '--disable-gpu-sandbox', '--no-sandbox', '--allow-file-access-from-files'],
  });
  const page = await browser.newPage();
  await page.setViewport({ width: 460, height: 620 });
  await page.goto('file:///' + path.join(tmp, 'index.html').replace(/\\/g, '/'), { waitUntil: 'load' });
  await page.waitForFunction('typeof window.loadSkin === "function"');
  const name = process.argv[2] || 'magnetar-judge.png';
  const dataUrl = 'data:image/png;base64,' + fs.readFileSync(path.join(ROOT, 'assets/builtin_skins', name)).toString('base64');
  await page.evaluate((u) => window.loadSkin({ dataUrl: u, capeUrl: '', name: 'x', model: 'classic', outer: true, spin: false }), dataUrl);
  await new Promise(r => setTimeout(r, 1800));
  await page.evaluate(() => { for (const id of ['topbar', 'toolbar']) { const e = document.getElementById(id); if (e) e.style.visibility = 'hidden'; } });

  for (const [tag, mul] of [['orig', 1], ['pi', Math.PI], ['pi2', Math.PI * 2]]) {
    await page.evaluate((m) => {
      const v = window.__previewViewer();
      v.globalLight.intensity = 1.05 * m;
    }, mul);
    await new Promise(r => setTimeout(r, 500));
    await page.screenshot({ path: path.join(ROOT, 'build/review3d_front', `${name.replace('.png','')}_light_${tag}.png`) });
    console.log('ok', tag);
  }
  await browser.close();
})();
