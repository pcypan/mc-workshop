// 测「鼠标拖动旋转」的实际手感，对标 namemc.com 的模型查看器。
//
// 为什么需要这个探针：渲染质量（贴图、光照、像素锐度）可以截图量化，
// 但「拖动跟不跟手」只能靠模拟真实鼠标事件来测。人眼觉得「顺滑」的背后
// 是三件可测量的事：
//   ① 拖动位移 → 视角变化量是否线性（跟手，不飘也不迟钝）
//   ② 松手后是否有惯性续航（damping），而不是一松就急停
//   ③ 拖到极角边界时是否被硬卡住（天顶/脚底翻不过去会很别扭）
//
// 用法：NODE_PATH=<puppeteer-core 目录> node tools/rotate_probe.js [皮肤名]
const fs = require('fs');
const os = require('os');
const path = require('path');
const puppeteer = require('puppeteer-core');

const ROOT = path.resolve(__dirname, '..');
const EDGE = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const SKIN = process.argv[2] || 'sunfire-voyager.png';
const VIEW = { width: 900, height: 760 };

// 读相机球坐标：方位角 az、极角 pol、距离 dist。
// 用相机位置相对 controls.target 直接算，不依赖 three.js 内部状态。
const READ_CAM = `(() => {
  const v = window.__previewViewer();
  if (!v) return null;
  const c = v.camera, t = v.controls ? v.controls.target : {x:0,y:0,z:0};
  const dx = c.position.x - t.x, dy = c.position.y - t.y, dz = c.position.z - t.z;
  const dist = Math.sqrt(dx*dx + dy*dy + dz*dz);
  const az = Math.atan2(dx, dz) * 180 / Math.PI;
  const pol = Math.acos(Math.max(-1, Math.min(1, dy / (dist || 1)))) * 180 / Math.PI;
  return { az, pol, dist, fov: c.fov,
           damping: !!(v.controls && v.controls.enableDamping),
           dampingFactor: v.controls ? v.controls.dampingFactor : null,
           rotateSpeed: v.controls ? v.controls.rotateSpeed : null,
           autoRotate: !!(v.controls && v.autoRotate),
           minPolar: v.controls ? v.controls.minPolarAngle : null,
           maxPolar: v.controls ? v.controls.maxPolarAngle : null };
})()`;

(async () => {
  const srcHtml = path.join(ROOT, 'assets/skinview3d/preview.html');
  const srcBundle = path.join(ROOT, 'assets/skinview3d/skinview3d.bundle.js');

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'rot_'));
  const tmpHtml = path.join(tmpDir, 'index.html');
  fs.writeFileSync(tmpHtml, fs.readFileSync(srcHtml, 'utf8'), 'utf8');
  fs.copyFileSync(srcBundle, path.join(tmpDir, 'skinview3d.bundle.js'));

  const skinPng = fs.readFileSync(path.join(ROOT, 'assets/builtin_skins', SKIN));
  const dataUrl = 'data:image/png;base64,' + skinPng.toString('base64');

  const browser = await puppeteer.launch({
    executablePath: EDGE,
    headless: 'new',
    args: [
      '--use-gl=angle', '--use-angle=swiftshader',
      '--enable-unsafe-swiftshader', '--disable-gpu-sandbox',
      '--no-sandbox', '--allow-file-access-from-files',
    ],
  });
  const page = await browser.newPage();
  await page.setViewport(VIEW);

  await page.goto('file:///' + tmpHtml.replace(/\\/g, '/'), { waitUntil: 'load' });
  // 页面暴露的是 loadSkin({ dataUrl })，不是 setSkin —— 见 preview.html:406
  await page.evaluate((u) => window.loadSkin({ dataUrl: u }), dataUrl);
  await new Promise((r) => setTimeout(r, 1800));

  const base = await page.evaluate(READ_CAM);
  if (!base) { console.error('× viewer 未初始化'); process.exit(1); }

  console.log('=== 初始相机状态 ===');
  console.log(`  方位角 az   ${base.az.toFixed(2)}°`);
  console.log(`  极角   pol  ${base.pol.toFixed(2)}°`);
  console.log(`  距离   dist ${base.dist.toFixed(1)}`);
  console.log(`  fov         ${base.fov}`);
  console.log(`  阻尼 enableDamping : ${base.damping}`);
  console.log(`  阻尼系数 dampingFactor : ${base.dampingFactor}`);
  console.log(`  旋转速度 rotateSpeed : ${base.rotateSpeed}`);
  console.log(`  自转 autoRotate : ${base.autoRotate}`);

  // 先关自转，避免它污染测量
  await page.evaluate(() => {
    const v = window.__previewViewer();
    if (v.controls) v.controls.autoRotate = false;
  });
  await new Promise((r) => setTimeout(r, 300));

  const CX = VIEW.width / 2, CY = VIEW.height / 2;

  // ---- 测 1：水平拖动 200px，量视角变化 ----
  const before = await page.evaluate(READ_CAM);

  await page.mouse.move(CX, CY);
  await page.mouse.down();
  // 分 20 步移动，模拟真实拖拽（一次性大跳会和阻尼/动量计算不一致）
  for (let i = 1; i <= 20; i++) {
    await page.mouse.move(CX + i * 10, CY);
    await new Promise((r) => setTimeout(r, 8));
  }
  await page.mouse.up();

  const afterDrag = await page.evaluate(READ_CAM);
  const dragDelta = ((afterDrag.az - before.az + 540) % 360) - 180;

  // ---- 测 2：松手后等 400ms，看是否还有惯性续航 ----
  await new Promise((r) => setTimeout(r, 400));
  const afterSettle = await page.evaluate(READ_CAM);
  const inertia = ((afterSettle.az - afterDrag.az + 540) % 360) - 180;

  console.log('\n=== 水平拖动 200px ===');
  console.log(`  方位角变化 ${dragDelta.toFixed(2)}°（${(Math.abs(dragDelta) / 200).toFixed(3)}°/px）`);
  console.log(`  松手后 400ms 惯性续航 ${inertia.toFixed(3)}°`);

  // ---- 测 3：垂直拖动到底，测极角边界 ----
  //
  // 极角从 +Y 轴向下量：0° = 正上方俯视（看头顶），180° = 正下方仰视（看鞋底）。
  // 但 OrbitControls 的拖拽方向是「拖动模型本身」的直觉：
  //   往上拖 → 模型的正面被往下翻 → 你看到鞋底 → 极角变大；
  //   往下拖 → 模型的正面被往上翻 → 你看到头顶 → 极角变小。
  // 第一版这里搞反了，导致把「正常」误读成「异常」，白改了一轮。
  await page.mouse.move(CX, CY);
  await page.mouse.down();
  for (let i = 1; i <= 30; i++) {
    await page.mouse.move(CX, CY - i * 12);   // 往上拖 = 看鞋底，极角变大
    await new Promise((r) => setTimeout(r, 8));
  }
  await page.mouse.up();
  await new Promise((r) => setTimeout(r, 500));
  const upDrag = await page.evaluate(READ_CAM);

  // 反向拖到另一个极端
  await page.mouse.move(CX, CY);
  await page.mouse.down();
  for (let i = 1; i <= 60; i++) {
    await page.mouse.move(CX, CY + i * 12);   // 往下拖 = 看头顶，极角变小
    await new Promise((r) => setTimeout(r, 8));
  }
  await page.mouse.up();
  await new Promise((r) => setTimeout(r, 500));
  const downDrag = await page.evaluate(READ_CAM);

  console.log('\n=== 垂直拖动到两个极端 ===');
  console.log(`  往上拖（看鞋底）：极角 ${upDrag.pol.toFixed(2)}°（上限应为 165°）`);
  console.log(`  往下拖（看头顶）：极角 ${downDrag.pol.toFixed(2)}°（下限应为 15°）`);

  // ---- 测 4：滚轮缩放 ----
  // 注意必须先把鼠标移回画布中心：前面的极角测试把鼠标拖到了 CY+480，
  // 已经落在 canvas 之外，此时 wheel 事件发给的是页面背景，controls 收不到。
  // 这一点当初害我误判成「滚轮坏了」，其实滚轮本身是好的。
  await page.mouse.move(CX, CY);
  await new Promise((r) => setTimeout(r, 120));
  const zoomBefore = await page.evaluate(READ_CAM);
  for (let i = 0; i < 6; i++) {
    await page.mouse.wheel({ deltaY: -120 });
    await new Promise((r) => setTimeout(r, 80));
  }
  await new Promise((r) => setTimeout(r, 400));
  const zoomAfter = await page.evaluate(READ_CAM);
  console.log('\n=== 滚轮缩放 ===');
  console.log(`  距离 ${zoomBefore.dist.toFixed(1)} → ${zoomAfter.dist.toFixed(1)}`);

  const results = [];
  function chk(cond, msg) { results.push({ ok: cond, msg }); }

  chk(Math.abs(dragDelta) > 5, `拖动 200px 有视角响应（${dragDelta.toFixed(1)}°）`);
  chk(Math.abs(dragDelta) < 400, `单次拖动不会转太多（${dragDelta.toFixed(1)}°，一圈 360°）`);
  chk(Math.abs(inertia) > 0.05, `松手后有惯性续航（${inertia.toFixed(2)}°）`);
  chk(Math.abs(inertia) < Math.abs(dragDelta) * 0.6, `惯性没有失控（续航 ${(Math.abs(inertia)/Math.abs(dragDelta)*100).toFixed(1)}%）`);
  // 极角判定：不是「没被卡死」，而是「卡在合理范围内」。
  // namemc 的手感来自「能看头顶和鞋底，但翻不过去」——完全放开（0~180）
  // 会让模型颠倒，看得头晕；卡得太死（比如只给 60~120）又看不到上半身。
  // 往上拖 → 极角趋近上限 165（看鞋底）；往下拖 → 趋近下限 15（看头顶）。
  chk(upDrag.pol >= 160 && upDrag.pol <= 168,
    `往上拖停在 ${upDrag.pol.toFixed(1)}°（上限 165°）`);
  chk(downDrag.pol >= 14 && downDrag.pol <= 22,
    `往下拖停在 ${downDrag.pol.toFixed(1)}°（下限 15°，允许 ±7° 容差）`);
  chk(zoomAfter.dist < zoomBefore.dist * 0.98, `滚轮能拉近（${zoomBefore.dist.toFixed(0)} → ${zoomAfter.dist.toFixed(0)}）`);
  chk(base.damping === true, '阻尼开启（enableDamping）');

  console.log('\n=== 判定 ===');
  let fail = 0;
  for (const r of results) {
    console.log(`  ${r.ok ? '✓' : '×'} ${r.msg}`);
    if (!r.ok) fail++;
  }
  console.log(fail === 0 ? '\n全部通过' : `\n${fail} 项不达标`);

  await browser.close();
  process.exit(fail === 0 ? 0 : 1);
})().catch((e) => { console.error('× 探针失败：' + e.message); process.exit(1); });
