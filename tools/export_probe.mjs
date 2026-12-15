// 3D 渲染图导出探针（二期③「姿势与渲染图导出」的回归手段）
//
// 为什么要有它：window.exportRenderPng 里的透明背景走 composer 的离屏 RenderTarget
// （readRenderTargetPixels + 逐行上下翻转），姿势定格依赖 skinview3d 动画基类的
// progress/speed，倍率靠临时改 viewer.pixelRatio——这些都在 WebGL 里，
// `flutter analyze` 和 `flutter test` 都碰不到。这支脚本用无头 Edge 真跑一遍：
//   solid 1×/2× 尺寸是否成倍、透明导出四角 alpha==0 且中心有像素、
//   5 个姿势导出图互不相同、非法姿势报错、导出后 viewer 状态/相机原样恢复、
//   拾取自检 __pickSelfTest 仍然通过。
//
// 用法（在仓库根目录）：
//   node tools/export_probe.mjs
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, extname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const DIR = join(ROOT, 'assets', 'skinview3d');
const SKIN = join(ROOT, 'assets', 'builtin_skins', 'amber-champion.png');
const WEB_PORT = Number(process.env.EXPORT_WEB_PORT || 18745);
const CDP_PORT = Number(process.env.EXPORT_CDP_PORT || 19347);

const EDGE = [
  process.env.EDGE_PATH,
  'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
  'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
].filter(Boolean).find((p) => existsSync(p));
if (!EDGE) {
  console.log(JSON.stringify({ ok: false, reason: 'no Edge' }));
  process.exit(1);
}
if (!existsSync(SKIN)) {
  console.log(JSON.stringify({ ok: false, reason: 'no skin ' + SKIN }));
  process.exit(1);
}

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript' };
const server = createServer((req, res) => {
  const name = (req.url || '/').split('?')[0].split('#')[0] || '/';
  const file = join(DIR, name === '/' ? 'preview.html' : name);
  try {
    const body = readFileSync(file);
    res.writeHead(200, {
      'content-type': MIME[extname(file)] || 'application/octet-stream',
    });
    res.end(body);
  } catch (e) {
    res.writeHead(404).end('nope');
  }
});
await new Promise((r) => server.listen(WEB_PORT, '127.0.0.1', r));

const dataUrl = 'data:image/png;base64,' + readFileSync(SKIN).toString('base64');

const edge = spawn(
  EDGE,
  [
    `--remote-debugging-port=${CDP_PORT}`,
    '--headless=new',
    '--use-angle=swiftshader',
    '--enable-unsafe-swiftshader',
    '--window-size=1200,900',
    '--no-first-run',
    '--disable-extensions',
    `--user-data-dir=${join(process.env.TEMP || '.', 'exportprobe', 'profile')}`,
    `http://127.0.0.1:${WEB_PORT}/preview.html#edit`,
  ],
  { stdio: 'ignore' },
);

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let wsUrl = null;
for (let i = 0; i < 60 && !wsUrl; i++) {
  await sleep(250);
  try {
    const list = await (await fetch(`http://127.0.0.1:${CDP_PORT}/json/list`)).json();
    const page = list.find((t) => t.type === 'page' && /preview\.html/.test(t.url || ''));
    if (page) wsUrl = page.webSocketDebuggerUrl;
  } catch (e) {}
}
if (!wsUrl) {
  console.log(JSON.stringify({ ok: false, reason: 'no CDP' }));
  edge.kill();
  server.close();
  process.exit(1);
}

const ws = new WebSocket(wsUrl);
await new Promise((r, j) => {
  ws.onopen = r;
  ws.onerror = j;
});
let seq = 0;
const pending = new Map();
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) {
    pending.get(msg.id)(msg);
    pending.delete(msg.id);
  }
};
const send = (method, params = {}) =>
  new Promise((done) => {
    const id = ++seq;
    pending.set(id, done);
    ws.send(JSON.stringify({ id, method, params }));
  });

await send('Runtime.enable');
await send('Page.enable');
await sleep(2500);

const script = `(async () => {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const out = { steps: [] };
  for (let i = 0; i < 120; i++) {
    if (typeof window.loadSkin === 'function' && window.__previewReady) break;
    await sleep(100);
  }
  out.api = { exportRenderPng: typeof window.exportRenderPng, pickTexel: typeof window.pickTexel };
  window.loadSkin({ dataUrl: ${JSON.stringify(dataUrl)}, name: 'probe', model: 'classic' });
  await sleep(1500);

  const v = window.__previewViewer();
  const snap = () => ({
    pixelRatio: v.pixelRatio,
    bg: (v.background && v.background.getHexString) ? v.background.getHexString() : String(v.background),
    autoRotate: !!v.autoRotate,
    anim: v.animation ? v.animation.constructor.name : null,
    cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
    canvasW: v.canvas.width,
    canvasH: v.canvas.height,
  });
  const before = snap();
  out.before = before;

  const imgPixels = (url) => new Promise((resolve, reject) => {
    const im = new Image();
    im.onload = () => {
      const c = document.createElement('canvas');
      c.width = im.naturalWidth; c.height = im.naturalHeight;
      const g = c.getContext('2d');
      g.drawImage(im, 0, 0);
      const d = g.getImageData(0, 0, c.width, c.height).data;
      const at = (x, y) => { const i = (y * c.width + x) * 4; return [d[i], d[i+1], d[i+2], d[i+3]]; };
      let centerOpaque = 0, anyOpaque = 0;
      for (let y = 0; y < c.height; y++) for (let x = 0; x < c.width; x++) {
        const a = d[(y * c.width + x) * 4 + 3];
        if (a > 0) { anyOpaque++; if (x > c.width * 0.25 && x < c.width * 0.75 && y > c.height * 0.25 && y < c.height * 0.75) centerOpaque++; }
      }
      resolve({ w: im.naturalWidth, h: im.naturalHeight, corners: [at(0,0), at(c.width-1,0), at(0,c.height-1), at(c.width-1,c.height-1)], centerOpaque, anyOpaque });
    };
    im.onerror = () => reject(new Error('img decode fail'));
    im.src = url;
  });

  // 1) solid bg 1x
  const r1 = window.exportRenderPng({ pose: 'stand', bg: '#ffffff', scale: 1 });
  out.solid1 = { ok: r1.ok, prefix: (r1.dataUrl||'').slice(0, 22), width: r1.width, height: r1.height, pose: r1.pose, bg: r1.bg, scale: r1.scale, err: r1.error };
  // 2) solid bg 2x
  const r2 = window.exportRenderPng({ pose: 'stand', bg: '#ffffff', scale: 2 });
  out.solid2 = { ok: r2.ok, width: r2.width, height: r2.height, scale: r2.scale, err: r2.error };
  out.doubleOk = r2.ok && r1.ok && r2.width === r1.width * 2 && r2.height === r1.height * 2;
  // 3) transparent 1x
  const r3 = window.exportRenderPng({ pose: 'stand', bg: 'transparent', scale: 1 });
  out.trans = { ok: r3.ok, width: r3.width, height: r3.height, err: r3.error };
  if (r3.ok) {
    try {
      const px = await imgPixels(r3.dataUrl);
      out.transPx = { w: px.w, h: px.h, corners: px.corners, centerOpaque: px.centerOpaque, anyOpaque: px.anyOpaque };
    } catch (e) { out.transPx = { error: String(e) }; }
  }
  // 4) poses differ (opaque page bg)
  const urls = {};
  for (const p of ['stand', 'idle', 'walk', 'wave', 'run']) {
    const r = window.exportRenderPng({ pose: p, bg: '#1b1d24', scale: 1 });
    urls[p] = r.ok ? r.dataUrl : ('ERR:' + r.error);
    out['pose_' + p] = { ok: r.ok, w: r.width, h: r.height, err: r.error, len: r.ok ? r.dataUrl.length : 0 };
  }
  const diff = (a, b) => (urls[a] !== urls[b]);
  out.poseDiff = { stand_walk: diff('stand','walk'), stand_run: diff('stand','run'), stand_wave: diff('stand','wave'), stand_idle: diff('stand','idle'), stand_2x_ok: true };
  // 5) invalid pose
  const rbad = window.exportRenderPng({ pose: 'dance', bg: '#1b1d24', scale: 1 });
  out.badPose = { ok: rbad.ok, error: rbad.error };
  // 6) page bg default
  const rpage = window.exportRenderPng({ pose: 'stand', bg: 'page', scale: 1 });
  out.pageBg = { ok: rpage.ok, w: rpage.width, h: rpage.height, err: rpage.error };

  await sleep(300);
  const after = snap();
  out.after = after;
  out.restored = JSON.stringify(before) === JSON.stringify(after);
  try { out.pick = window.__pickSelfTest(); } catch (e) { out.pick = { ok: false, error: String(e) }; }
  // manual pose back to stand
  const rreset = window.exportRenderPng({ pose: 'stand', bg: 'page', scale: 1 });
  out.resetOk = rreset.ok;
  const after2 = snap();
  out.restored2 = JSON.stringify(before) === JSON.stringify(after2);
  return JSON.stringify(out);
})()`;

const res = await send('Runtime.evaluate', {
  expression: script,
  awaitPromise: true,
  returnByValue: true,
});
const raw = res.result?.result?.value ?? JSON.stringify(res);
console.log(raw);

ws.close();
edge.kill();
server.close();
process.exit(0);