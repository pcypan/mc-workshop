// 3D 拾取桥探针（一期 3D 落点的回归手段）
//
// 为什么要有它：preview.html 里的「屏幕 → 纹理格」反解是手写矩阵 + Möller–Trumbore
// 求交，`flutter analyze` 和 `flutter test` 都覆盖不到；V 轴翻反、部件串线、
// 内外层表写错这类 bug 只有真的把射线打进去才看得见。
//
// 做法：起一个只读静态服务喂 assets/skinview3d/*，用无头 Edge 打开 preview.html#edit，
// 通过 CDP 注入一张 64×64 皮肤，调页面自带的 __pickSelfTest()，再把结果打出来。
// 自检（外层一遍 + 关掉外层再一遍内层）全过就是 ok:true。
//
// 用法（在仓库根目录）：
//   node tools/pick_probe.mjs
//   node tools/pick_probe.mjs assets/builtin_skins/amber-champion.png
// 换皮肤只看相对路径；静态目录固定为 assets/skinview3d。
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, extname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const DIR = join(ROOT, 'assets', 'skinview3d');
const SKIN = resolve(process.argv[2] || join(ROOT, 'assets', 'builtin_skins', 'amber-champion.png'));
const WEB_PORT = Number(process.env.PICK_WEB_PORT || 18731);
const CDP_PORT = Number(process.env.PICK_CDP_PORT || 19333);

const CANDIDATES = [
  process.env.EDGE_PATH,
  'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
  'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
].filter(Boolean);
const EDGE = CANDIDATES.find((p) => existsSync(p));
if (!EDGE) {
  console.log(JSON.stringify({ ok: false, reason: '找不到 Edge' }));
  process.exit(1);
}
if (!existsSync(SKIN)) {
  console.log(JSON.stringify({ ok: false, reason: `皮肤不存在：${SKIN}` }));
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
    `--user-data-dir=${join(process.env.TEMP || '.', 'pickprobe', 'profile')}`,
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
  } catch (e) {
    // 浏览器还没起来
  }
}
if (!wsUrl) {
  console.log(JSON.stringify({ ok: false, reason: '连不上 CDP' }));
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
  const out = { bodyClass: document.body.className };
  for (let i = 0; i < 120; i++) {
    if (typeof window.loadSkin === 'function' && window.__previewReady) break;
    await sleep(100);
  }
  out.api = {
    loadSkin: typeof window.loadSkin,
    pickTexel: typeof window.pickTexel,
    selfTest: typeof window.__pickSelfTest,
    update: typeof window.updateSkinTexture,
  };
  out.loadSkin = window.loadSkin({ dataUrl: ${JSON.stringify(dataUrl)}, name: 'probe', model: 'classic' });
  await sleep(1500);
  // 外层一遍
  try { out.outer = window.__pickSelfTest(); } catch (e) { out.outer = { ok: false, error: String(e) }; }
  // 关掉外层再一遍：外网格在时射线永远先撞外层，内层表只能这样验
  window.setOption('outer', false);
  await sleep(400);
  try { out.inner = window.__pickSelfTest(); } catch (e) { out.inner = { ok: false, error: String(e) }; }
  window.setOption('outer', true);
  await sleep(300);
  // 未命中：打到画布左上角，模型不在那儿
  const pc = window.__previewViewer().canvas.getBoundingClientRect();
  out.miss = window.pickTexel(pc.left + 4, pc.top + 4);
  out.ghost = (() => {
    try { window.showGhost(8, 8, 3, 3); window.hideGhost(); return true; } catch (e) { return String(e); }
  })();
  // 换纹理不换相机：版本号 +1，相机矩阵不动
  out.texBefore = window.__skinTexVersion || 0;
  out.updateOk = window.updateSkinTexture(${JSON.stringify(dataUrl)});
  const camBefore = JSON.stringify(Array.from(window.__previewViewer().camera.matrixWorld.elements));
  await sleep(700);
  out.texAfter = window.__skinTexVersion || 0;
  out.cameraStable = camBefore === JSON.stringify(Array.from(window.__previewViewer().camera.matrixWorld.elements));
  out.ok = !!(out.outer && out.outer.ok && out.inner && out.inner.ok &&
              out.miss && out.miss.hit === false && out.ghost === true && out.cameraStable);
  return JSON.stringify(out);
})()`;

const res = await send('Runtime.evaluate', {
  expression: script,
  awaitPromise: true,
  returnByValue: true,
});
const raw = res.result?.result?.value ?? JSON.stringify(res);
console.log(raw);
try {
  const parsed = JSON.parse(raw);
  console.log(
    `\n外层 ${parsed.outer?.partPass}/${parsed.outer?.partTotal}` +
      ` · 内层 ${parsed.inner?.partPass}/${parsed.inner?.partTotal}` +
      ` · 未命中 ${parsed.miss?.hit === false ? 'ok' : 'bad'}` +
      ` · 换纹理 ${parsed.texBefore}→${parsed.texAfter}` +
      ` · 相机${parsed.cameraStable ? '稳定' : '动了'}` +
      `\n结论：${parsed.ok ? '通过' : '不通过'}`,
  );
} catch (e) {
  // 原样打出来就够了
}

ws.close();
edge.kill();
server.close();
process.exit(0);