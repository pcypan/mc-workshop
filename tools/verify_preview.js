// 无头验证 skinview3d 离线预览页（等价于 App 内 WebView 的加载方式）。
//
// 加载路径与 App 一致：preview.html 与 skinview3d.bundle.js **落盘为两个
// 独立文件**，用 file:// 打开 —— 而不是把 bundle 内联进 <script>
// （466KB UMD 内联后必然报 SyntaxError: Unexpected token '<'）。
//
// 像素判定走 page.screenshot + 本地 PNG 解码（tools/probe_png.py），
// 不走 canvas.drawImage —— WebGL canvas 默认 preserveDrawingBuffer=false，
// drawImage 读到的是已被清空的缓冲，会把画出来的模型误判成空白。
//
// 检查项：
//   ① 引擎初始化成功
//   ② WebGL 后备缓冲尺寸 == 视口尺寸（不是默认 300×150）
//   ③ 3D 舞台区域画出人形：前景占比 / 颜色种类 / 包围盒宽高比
//   ④ 外层壳关掉后前景像素明显减少（开关真的生效）
//   ⑤ 页面不引用任何外部 URL
//
// 用法：NODE_PATH=<有 puppeteer-core 的目录> node tools/verify_preview.js
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const puppeteer = require('puppeteer-core');

const ROOT = path.resolve(__dirname, '..');
const EDGE = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const PY = 'C:/Users/asus/.workbuddy/binaries/python/versions/3.13.12/python.exe';
const SKIN = process.env.SKIN || 'sunfire-voyager.png';
const VIEW = { width: 900, height: 760 };

// 工具栏高约 40px + 16px 底距；顶栏 52px。统计 3D 模型时裁掉这两块，
// 否则按钮和文字会被算进包围盒，把宽高比拉歪。
const CROP = { top: 60, bottom: 70 };

const failures = [];
function ok(cond, msg) { if (!cond) failures.push(msg); return cond; }

function probe(pngPath) {
  const out = execFileSync(PY, [path.join(__dirname, 'probe_png.py'), pngPath, '1b1d24'], {
    encoding: 'utf8',
  });
  return JSON.parse(out);
}

(async () => {
  const srcHtml = path.join(ROOT, 'assets/skinview3d/preview.html');
  const srcBundle = path.join(ROOT, 'assets/skinview3d/skinview3d.bundle.js');
  const html = fs.readFileSync(srcHtml, 'utf8');

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sv3d_'));
  const tmpHtml = path.join(tmpDir, 'index.html');
  fs.writeFileSync(tmpHtml, html, 'utf8');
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

  const logs = [];
  page.on('console', (m) => logs.push('[console] ' + m.text()));
  page.on('pageerror', (e) => logs.push('[pageerror] ' + e.message));

  await page.goto('file:///' + tmpHtml.replace(/\\/g, '/'), { waitUntil: 'load' });
  await page.waitForFunction('typeof window.loadSkin === "function"', { timeout: 20000 });

  await page.evaluate((u) => window.loadSkin({
    dataUrl: u, capeUrl: '', name: 'Sunfire Voyager',
    model: 'slim', outer: true, spin: false,
  }), dataUrl);
  await new Promise((r) => setTimeout(r, 2500));

  const diag = await page.evaluate(() => window.__previewDiag());

  // MC 风格渲染的实测参数：fov 压到小值（近正交）、材质去高光、光源归位
  const mc = await page.evaluate(() => {
    const v = window.__previewViewer();
    if (!v) return { ok: false };
    const out = {
      ok: true,
      fov: v.fov,
      camType: v.camera && v.camera.type,
      camDist: v.camera ? v.camera.position.length() : null,
      targetY: v.controls ? v.controls.target.y : null,
      ambient: v.globalLight
        ? { intensity: v.globalLight.intensity, color: v.globalLight.color.getHexString() }
        : null,
      point: v.cameraLight
        ? { intensity: v.cameraLight.intensity, color: v.cameraLight.color.getHexString() }
        : null,
      toneMapping: v.renderer ? v.renderer.toneMapping : null,
      mats: [],
    };
    let n = 0;
    v.scene.traverse((o) => {
      if (!o.isMesh || !o.material) return;
      const m = o.material;
      if (n++ < 1) {
        out.mats.push({
          type: m.type,
          metalness: m.metalness,
          roughness: m.roughness,
          flatShading: m.flatShading,
          magFilter: m.map ? m.map.magFilter : null,
        });
      }
    });
    return out;
  });

  // 隐藏顶栏与工具栏，只截 3D 舞台，便于机械判定人形包围盒
  await page.evaluate(() => {
    document.getElementById('topbar').style.visibility = 'hidden';
    document.getElementById('toolbar').style.visibility = 'hidden';
  });
  await new Promise((r) => setTimeout(r, 300));

  const stagePng = path.join(ROOT, 'build/preview_3d_webview.png');
  await page.screenshot({ path: stagePng });
  const p1 = probe(stagePng);

  // 外层壳关闭
  await page.evaluate(() => window.setOption('outer', false));
  await new Promise((r) => setTimeout(r, 800));
  const outerOffPng = path.join(os.tmpdir(), 'sv3d_outer_off.png');
  await page.screenshot({ path: outerOffPng });
  const p2 = probe(outerOffPng);

  // 恢复界面，另存一张带 UI 的成品图给人工复核
  await page.evaluate(() => {
    document.getElementById('topbar').style.visibility = '';
    document.getElementById('toolbar').style.visibility = '';
    window.setOption('outer', true);
  });
  await new Promise((r) => setTimeout(r, 500));
  await page.screenshot({ path: path.join(ROOT, 'build/preview_3d_webview_ui.png') });

  await browser.close();

  // ------------------------------- 汇总
  console.log('=== 3D 预览端到端验证 ===');
  console.log('引擎 skinview3d :', diag.hasSkinview3d ? '✓ object' : '✗ 未加载');
  console.log('视口            :', diag.viewport.join(' × '));
  console.log('viewer.width/h  :', (diag.viewerWH || []).join(' × '));
  console.log('后备缓冲        :', (diag.bufferWH || []).join(' × '), '（300×150 即为 bug）');
  console.log('CSS 尺寸        :', (diag.cssWH || []).join(' × '));
  console.log('pixelRatio      :', diag.pixelRatio, '/ camera.aspect:', Number(diag.cameraAspect).toFixed(3));
  console.log('--- MC 风格参数 ---');
  console.log('fov             :', mc.fov, '（45=默认强透视，≤15=近正交）');
  console.log('相机距离        :', mc.camDist && mc.camDist.toFixed(1), '/ target.y:', mc.targetY);
  console.log('环境光          :', mc.ambient && `${mc.ambient.intensity} #${mc.ambient.color}`);
  console.log('相机点光        :', mc.point && `${mc.point.intensity} #${mc.point.color}`);
  console.log('材质            :', mc.mats[0] && JSON.stringify(mc.mats[0]));
  console.log('toneMapping     :', mc.toneMapping, '（0 = NoToneMapping，贴图原色）');

  ok(mc.ok, '取不到 viewer');
  ok(mc.fov <= 15, `fov 仍为 ${mc.fov}，未压成近正交`);
  ok(mc.fov > 5, `fov ${mc.fov} 过小，视野过窄`);
  ok(mc.ambient && Math.abs(mc.ambient.intensity - 1.05) < 0.02,
    `环境光强度 ${mc.ambient && mc.ambient.intensity}，应为 1.05（默认 3 会把面拉平）`);
  ok(mc.point && mc.point.intensity < 1, `相机点光强度 ${mc.point && mc.point.intensity} 过高`);
  const m0 = mc.mats[0];
  ok(m0 && m0.metalness === 0, `材质 metalness=${m0 && m0.metalness}，应为 0`);
  ok(m0 && m0.roughness === 1, `材质 roughness=${m0 && m0.roughness}，应为 1`);
  ok(m0 && m0.flatShading === true, `flatShading=${m0 && m0.flatShading}，应为 true`);
  ok(m0 && m0.magFilter === 1003, `贴图 magFilter=${m0 && m0.magFilter}，应为 1003 (Nearest)`);
  ok(mc.toneMapping === 0, `toneMapping=${mc.toneMapping}，应为 0`);
  console.log('---');
  console.log('舞台截图        :', p1.w + '×' + p1.h,
    '前景', p1.fg, `(${(p1.fgRatio * 100).toFixed(1)}%)`,
    '颜色', p1.uniq, '种');
  console.log('人形包围盒      :', `x[${p1.bbox[0]},${p1.bbox[2]}] y[${p1.bbox[1]},${p1.bbox[3]}]`,
    '宽高', p1.bboxWH.join(' × '), '宽高比', p1.aspect);

  ok(diag.hasSkinview3d, 'skinview3d 未加载');
  ok(p1.w >= VIEW.width * 0.9 && p1.h >= VIEW.height * 0.9,
    `后备缓冲 ${p1.w}×${p1.h} 未跟随视口 ${VIEW.width}×${VIEW.height}`);
  ok(p1.fgRatio >= 0.04 && p1.fgRatio <= 0.62, `前景占比 ${(p1.fgRatio * 100).toFixed(1)}% 超出 4%~62%`);
  ok(p1.uniq >= 20, `颜色种类仅 ${p1.uniq}，皮肤贴图没渲染出来`);
  ok(p1.aspect >= 1.05 && p1.aspect <= 2.4, `包围盒宽高比 ${p1.aspect} 不像站立人形（应在 1.05~2.4）`);
  ok(p1.bboxWH[1] >= p1.h * 0.40, `人物高度仅 ${p1.bboxWH[1]}px，占屏不足 40%（相机太远）`);
  ok(p1.bboxWH[0] >= 80, `人物宽度仅 ${p1.bboxWH[0]}px，太瘦（不像人形）`);
  // 上下都不能贴边：贴边说明头或脚被裁掉了
  ok(p1.bbox[1] >= 8, `人物顶部贴边（y=${p1.bbox[1]}），头部被裁`);
  ok(p1.bbox[3] <= p1.h - 9, `人物底部贴边（y=${p1.bbox[3]} / 画布 ${p1.h}），脚部被裁`);

  const drop = p1.fg - p2.fg;
  ok(drop > p1.fg * 0.03,
    `外层壳开关无效果：开 ${p1.fg} / 关 ${p2.fg}（差 ${drop}，需 >3%）`);
  console.log('外层壳          :', drop > 0 ? '✓' : '✗',
    `开 ${p1.fg} → 关 ${p2.fg}`, `(${((p2.fg / p1.fg - 1) * 100).toFixed(1)}%)`);

  console.log('---');
  const ext = /https?:\/\//.test(html);
  console.log('外部 URL 引用   :', ext ? '✗ 有外链（离线要求被破坏）' : '✓ 无');
  ok(!ext, 'preview.html 含外部 URL');

  const errs = logs.filter((l) => /pageerror|Error|error/i.test(l));
  if (logs.length) logs.forEach((l) => console.log('  ' + l));
  else console.log('日志            : （无 console 输出，无异常）');
  ok(errs.length === 0, `页面报错 ${errs.length} 条`);

  console.log('---');
  if (failures.length) {
    console.log('=== 失败项 ===');
    failures.forEach((f) => console.log('  ✗ ' + f));
    process.exitCode = 1;
  } else {
    console.log('=== 全部通过 ===');
  }
})().catch((e) => {
  console.error('FAILED:', e.stack || e.message);
  process.exit(1);
});
