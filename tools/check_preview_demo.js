// 验证「单文件预览演示页」能离线双击打开并正常交互。
//
// 检查三件事：
//   ① 页面在 file:// 下能起来（bundle 从同目录加载、皮肤走 data: URL 内联）
//   ② 手感参数确实生效（阻尼 / 灵敏度 / 极角限制）
//   ③ 底部皮肤切换按钮可用
//
// 用法：NODE_PATH=<puppeteer-core 目录> node tools/check_preview_demo.js
const path = require('path');
const puppeteer = require('puppeteer-core');

const ROOT = path.resolve(__dirname, '..');
const EDGE = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const PAGE = 'file:///' + ROOT.replace(/\\/g, '/') + '/Output/preview_demo/index.html';

(async () => {
  const browser = await puppeteer.launch({
    executablePath: EDGE,
    headless: 'new',
    args: ['--allow-file-access-from-files', '--use-gl=angle',
           '--enable-unsafe-swiftshader', '--window-size=900,900'],
  });
  const page = await browser.newPage();
  await page.setViewport({ width: 900, height: 860 });

  const errs = [];
  page.on('console', (m) => {
    if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) {
      errs.push(m.text());
    }
  });
  page.on('pageerror', (e) => errs.push('pageerror: ' + e.message));

  await page.goto(PAGE, { waitUntil: 'load' });
  await new Promise((r) => setTimeout(r, 2600));

  const st = await page.evaluate(() => {
    const v = window.__previewViewer && window.__previewViewer();
    if (!v) return { ok: false, reason: 'viewer 未创建' };
    const c = v.controls;
    const d = (r) => +(r * 180 / Math.PI).toFixed(1);
    return {
      ok: true,
      fov: v.camera.fov,
      damping: !!c.enableDamping,
      dampingFactor: c.dampingFactor,
      rotateSpeed: c.rotateSpeed,
      zoomSpeed: c.zoomSpeed,
      enablePan: c.enablePan,
      minPolar: d(c.minPolarAngle),
      maxPolar: d(c.maxPolarAngle),
      buttons: document.querySelectorAll('#demo-pick button').length,
      barVisible: !!document.getElementById('demo-bar'),
    };
  });

  // 拖一下，确认视角真的会动
  const before = await page.evaluate(READ);
  await page.mouse.move(450, 400);
  await page.mouse.down();
  for (let i = 1; i <= 15; i++) {
    await page.mouse.move(450 + i * 10, 400);
    await new Promise((r) => setTimeout(r, 10));
  }
  await page.mouse.up();
  await new Promise((r) => setTimeout(r, 700));
  const after = await page.evaluate(READ);

  // 切第二张皮肤
  const btns = await page.$$('#demo-pick button');
  await btns[1].click();
  await new Promise((r) => setTimeout(r, 1400));
  await page.screenshot({ path: path.join(ROOT, 'Output/preview_demo/_demo_shot.png') });

  const moved = Math.abs(after.az - before.az);

  console.log('=== 单文件演示页验证 ===');
  console.log('  页面路径      :', PAGE);
  console.log('  viewer        :', st.ok ? '已创建' : st.reason);
  if (st.ok) {
    console.log('  fov           :', st.fov);
    console.log('  阻尼          :', st.damping, '/ 系数', st.dampingFactor);
    console.log('  旋转灵敏度    :', st.rotateSpeed, ' 缩放', st.zoomSpeed);
    console.log('  禁止平移      :', st.enablePan);
    console.log('  极角范围      :', st.minPolar + '° ~ ' + st.maxPolar + '°');
    console.log('  皮肤按钮      :', st.buttons, '个');
    console.log('  底部操作条    :', st.barVisible ? '在' : '缺失');
  }
  console.log('  拖 150px 转过 :', moved.toFixed(2) + '°');
  console.log('  错误          :', errs.length === 0 ? '无' : errs.slice(0, 3));

  const pass = [];
  const fail = [];
  const chk = (c, s) => (c ? pass : fail).push(s);
  chk(st.ok, 'viewer 在 file:// 下成功创建');
  chk(st.ok && st.damping === true, '阻尼已开启');
  chk(st.ok && Math.abs(st.dampingFactor - 0.085) < 0.001, '阻尼系数 0.085');
  chk(st.ok && Math.abs(st.rotateSpeed - 0.62) < 0.001, '旋转灵敏度 0.62');
  chk(st.ok && st.enablePan === false, '禁止平移');
  chk(st.ok && Math.abs(st.minPolar - 15) < 0.5, '极角下限 15°');
  chk(st.ok && Math.abs(st.maxPolar - 165) < 0.5, '极角上限 165°');
  chk(st.ok && st.buttons === 4, '4 个皮肤切换按钮');
  chk(moved > 20, '拖动确有视角响应（' + moved.toFixed(1) + '°）');
  chk(errs.length === 0, '无 JS 报错');

  console.log('\n=== 判定 ===');
  pass.forEach((s) => console.log('  ✓ ' + s));
  fail.forEach((s) => console.log('  × ' + s));
  console.log('\n' + (fail.length === 0 ? '全部通过' : fail.length + ' 项不达标'));

  await browser.close();
  process.exit(fail.length === 0 ? 0 : 1);
})();

const READ = `(() => {
  const v = window.__previewViewer();
  if (!v) return null;
  const c = v.camera, t = v.controls.target;
  const dx = c.position.x - t.x, dz = c.position.z - t.z;
  return { az: Math.atan2(dx, dz) * 180 / Math.PI };
})()`;
