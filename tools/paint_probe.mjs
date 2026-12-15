// 3D 涂画探针（三期「3D 自由涂画」的回归手段）
//
// 为什么要有它：3D 涂画的指针分流全在 preview.html 里——window 捕获阶段截住
// 左键命中模型的 pointerdown / pointermove / pointerup，用 pickTexel 取格后
// 通过 chrome.webview.postMessage 推给 Dart；同时把 OrbitControls 的右键改成
// 旋转。这些只有真实鼠标事件（CDP Input.dispatchMouseEvent）才看得出来：
//   1. 涂画模式：悬停 -> 幽灵格 + 笔刷光圈真的画出来了（ghost canvas 非空）；
//   2. 左键在模型上拖一笔 -> 收到 down（首格与悬停一致）/ move（格子有变化）/ up，
//      且相机矩阵一动不动（不会边画边转模型）；
//   3. 右键拖动 -> 相机旋转、不产生涂画消息；
//   4. 左键在空白处拖动 -> 照旧旋转相机、不落笔；
//   5. 退出涂画模式 -> 右键映射恢复、光标恢复、再左键拖模型是旋转而不是涂画；
//   6. 拾取自检 __pickSelfTest 仍然通过。
//
// 用法（在仓库根目录）：
//   node tools/paint_probe.mjs
import { spawn } from 'node:child_process';
import { createServer } from 'node:http';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, extname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const DIR = join(ROOT, 'assets', 'skinview3d');
const SKIN = join(ROOT, 'assets', 'builtin_skins', 'amber-champion.png');
const WEB_PORT = Number(process.env.PAINT_WEB_PORT || 18746);
const CDP_PORT = Number(process.env.PAINT_CDP_PORT || 19348);

const EDGE = [
  process.env.EDGE_PATH,
  'C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe',
  'C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe',
].filter(Boolean).find((p) => existsSync(p));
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
    `--user-data-dir=${join(process.env.TEMP || '.', 'paintprobe', 'profile')}`,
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

const evalJs = async (expression, awaitPromise = false) => {
  const res = await send('Runtime.evaluate', {
    expression,
    awaitPromise,
    returnByValue: true,
  });
  return res.result?.result?.value;
};
const mouse = (type, x, y, opts = {}) =>
  send('Input.dispatchMouseEvent', {
    type,
    x,
    y,
    button: opts.button || 'none',
    buttons: opts.buttons || 0,
    clickCount: opts.clickCount || 0,
  });

await send('Runtime.enable');
await send('Page.enable');
await sleep(2500);

const out = { steps: [] };
const step = (name, ok, detail) => {
  out.steps.push({ name, ok: !!ok, detail });
};

// 1. 等页面就绪 + 推皮肤
await evalJs(
  `(async () => {
     const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
     for (let i = 0; i < 120; i++) {
       if (typeof window.loadSkin === 'function' && window.__previewReady) break;
       await sleep(100);
     }
     return true;
   })()`,
  true,
);
out.api = await evalJs(`({ loadSkin: typeof window.loadSkin, pickTexel: typeof window.pickTexel,
  setPaintMode: typeof window.setPaintMode, setPaintBrushSize: typeof window.setPaintBrushSize,
  paintState: typeof window.__paintState })`);
await evalJs(
  `window.loadSkin({ dataUrl: ${JSON.stringify(dataUrl)}, name: 'probe', model: 'classic' })`,
);
await sleep(1500);

// 2. 在画布上扫描头部命中点（A 起笔、B 终点：格不同且尽量远）
const scan = await evalJs(`(() => {
  const v = window.__previewViewer();
  const r = v.canvas.getBoundingClientRect();
  const pts = [];
  for (let y = r.top + 4; y < r.bottom; y += 6) {
    for (let x = r.left + 4; x < r.right; x += 6) {
      const h = window.pickTexel(x, y);
      if (h.hit && h.part === 'head') pts.push({ x, y, gx: h.gx, gy: h.gy, layer: h.layer });
    }
  }
  // 空白点：画布左上角，必须未命中
  let empty = null;
  for (let y = r.top + 4; y < r.bottom && !empty; y += 10) {
    for (let x = r.left + 4; x < r.right; x += 10) {
      if (!window.pickTexel(x, y).hit) { empty = { x, y }; break; }
    }
  }
  return { pts, empty, rect: { left: r.left, top: r.top, width: r.width, height: r.height } };
})()`);
const pts = scan.pts || [];
const A = pts[0];
let B = null;
let bestD = -1;
if (A) {
  for (const p of pts) {
    if (p.gx === A.gx && p.gy === A.gy) continue;
    const d = Math.hypot(p.x - A.x, p.y - A.y);
    if (d > bestD) { bestD = d; B = p; }
  }
}
step('扫描到头部落点', !!A && !!B && !!scan.empty, { a: A, b: B, empty: scan.empty, n: pts.length });
if (!A || !B || !scan.empty) {
  console.log(JSON.stringify(out));
  ws.close(); edge.kill(); server.close();
  process.exit(1);
}

// 3. 打开涂画模式
const st0 = await evalJs(`(() => {
  window.__paintMsgs = [];
  const r = window.setPaintMode(true, 2);
  const v = window.__previewViewer();
  return {
    set: r,
    state: window.__paintState(),
    cursor: v.canvas.style.cursor,
    cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
  };
})()`);
step('setPaintMode(true,2) 生效', st0.set && st0.set.ok && st0.state.paintMode === true &&
  st0.state.size === 2 && st0.state.mouseButtons.RIGHT === 0 &&
  st0.state.mouseButtons.LEFT === 0 && st0.cursor === 'crosshair',
  { set: st0.set, mouseButtons: st0.state.mouseButtons, cursor: st0.cursor });

// 4. 悬停：幽灵格 + 笔刷光圈
await mouse('mouseMoved', A.x, A.y);
await sleep(150);
const hover = await evalJs(`(() => {
  const g = document.getElementById('ghost');
  const d = g.getContext('2d').getImageData(0, 0, g.width, g.height).data;
  let n = 0;
  for (let i = 3; i < d.length; i += 4) if (d[i] > 0) n++;
  return { ghostPixels: n, st: window.__paintState() };
})()`);
step('悬停画光标圈与幽灵格', hover.ghostPixels > 0 && hover.st.lastHover &&
  hover.st.lastHover.hit === true && hover.st.lastHover.gx === A.gx && hover.st.lastHover.gy === A.gy,
  { ghostPixels: hover.ghostPixels, lastHover: hover.st.lastHover });

// 5. 左键在模型上拖一笔 A → B（4 段）
await evalJs(`window.__paintMsgs = []; true`);
await mouse('mousePressed', A.x, A.y, { button: 'left', buttons: 1, clickCount: 1 });
await sleep(60);
for (let i = 1; i <= 4; i++) {
  const x = Math.round(A.x + ((B.x - A.x) * i) / 4);
  const y = Math.round(A.y + ((B.y - A.y) * i) / 4);
  await mouse('mouseMoved', x, y, { button: 'none', buttons: 1 });
  await sleep(50);
}
await mouse('mouseReleased', B.x, B.y, { button: 'left', buttons: 0, clickCount: 1 });
await sleep(150);
const afterPaint = await evalJs(`(() => {
  const v = window.__previewViewer();
  return {
    msgs: (window.__paintMsgs || []).slice(),
    st: window.__paintState(),
    cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
  };
})()`);
const msgs = afterPaint.msgs || [];
const down = msgs.find((m) => m.phase === 'down');
const ups = msgs.filter((m) => m.phase === 'up');
const moves = msgs.filter((m) => m.phase === 'move');
const movedTexel = moves.some((m) => m.hit && (m.gx !== A.gx || m.gy !== A.gy));
const lastMsg = msgs[msgs.length - 1];
step('左键涂画：down 首格与悬停一致', !!down && down.hit === true &&
  down.gx === A.gx && down.gy === A.gy && down.part === 'head' &&
  typeof down.layer === 'string', { down });
step('左键涂画：move 跨到新格', moves.length > 0 && movedTexel,
  { moves: moves.length, movedTexel, sample: moves.slice(0, 3) });
step('左键涂画：up 收尾且只一次', ups.length === 1 && lastMsg && lastMsg.phase === 'up',
  { ups: ups.length, lastMsg });
step('左键涂画：相机不动（不误转模型）', afterPaint.cam === st0.cam,
  { changed: afterPaint.cam !== st0.cam });
step('涂画后 painting 复位', afterPaint.st.painting === false, { st: afterPaint.st.painting });

// 6. 右键拖动：旋转，不产生涂画消息
await evalJs(`window.__paintMsgs = []; true`);
await mouse('mousePressed', B.x, B.y, { button: 'right', buttons: 2, clickCount: 1 });
await sleep(40);
for (let i = 1; i <= 6; i++) {
  await mouse('mouseMoved', B.x + i * 8, B.y, { button: 'none', buttons: 2 });
  await sleep(30);
}
await mouse('mouseReleased', B.x + 48, B.y, { button: 'right', buttons: 0, clickCount: 1 });
await sleep(350);
const afterRight = await evalJs(`(() => {
  const v = window.__previewViewer();
  return {
    msgCount: (window.__paintMsgs || []).length,
    cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
  };
})()`);
step('右键拖动旋转、不落笔', afterRight.msgCount === 0 && afterRight.cam !== afterPaint.cam,
  { msgCount: afterRight.msgCount, rotated: afterRight.cam !== afterPaint.cam });

// 7. 空白处左键拖动：照旧旋转相机、不落笔
const E = scan.empty;
await evalJs(`window.__paintMsgs = []; true`);
await mouse('mousePressed', E.x, E.y, { button: 'left', buttons: 1, clickCount: 1 });
await sleep(40);
for (let i = 1; i <= 6; i++) {
  await mouse('mouseMoved', E.x + i * 8, E.y + i * 4, { button: 'none', buttons: 1 });
  await sleep(30);
}
await mouse('mouseReleased', E.x + 48, E.y + 24, { button: 'left', buttons: 0, clickCount: 1 });
await sleep(350);
const afterEmpty = await evalJs(`(() => {
  const v = window.__previewViewer();
  return {
    msgCount: (window.__paintMsgs || []).length,
    cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
  };
})()`);
step('空白处左键拖动 = 旋转、不落笔',
  afterEmpty.msgCount === 0 && afterEmpty.cam !== afterRight.cam,
  { msgCount: afterEmpty.msgCount, rotated: afterEmpty.cam !== afterRight.cam });

// 8. 退出涂画模式：映射/光标恢复、幽灵格清空、左键拖模型恢复旋转
const off = await evalJs(`(() => {
  window.__paintMsgs = [];
  window.setPaintMode(false, 1);
  const v = window.__previewViewer();
  const g = document.getElementById('ghost');
  const d = g.getContext('2d').getImageData(0, 0, g.width, g.height).data;
  let n = 0;
  for (let i = 3; i < d.length; i += 4) if (d[i] > 0) n++;
  return {
    state: window.__paintState(),
    cursor: v.canvas.style.cursor,
    ghostPixels: n,
    cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
  };
})()`);
step('退出涂画：右键映射恢复、光标恢复、幽灵格清空',
  off.state.paintMode === false && off.state.mouseButtons.RIGHT === 2 &&
  off.state.mouseButtons.LEFT === 0 && off.cursor === '' && off.ghostPixels === 0,
  { mouseButtons: off.state.mouseButtons, cursor: off.cursor, ghostPixels: off.ghostPixels });

// 用拾取再找一次模型上的点（相机被转过，旧坐标可能落空）
const A2 = await evalJs(`(() => {
  const v = window.__previewViewer();
  const r = v.canvas.getBoundingClientRect();
  for (let y = r.top + 4; y < r.bottom; y += 6) {
    for (let x = r.left + 4; x < r.right; x += 6) {
      const h = window.pickTexel(x, y);
      if (h.hit && h.part === 'head') return { x, y, gx: h.gx, gy: h.gy };
    }
  }
  return null;
})()`);
if (A2) {
  await mouse('mouseMoved', A2.x, A2.y);
  await sleep(60);
  await mouse('mousePressed', A2.x, A2.y, { button: 'left', buttons: 1, clickCount: 1 });
  await sleep(40);
  for (let i = 1; i <= 6; i++) {
    await mouse('mouseMoved', A2.x + i * 8, A2.y, { button: 'none', buttons: 1 });
    await sleep(30);
  }
  await mouse('mouseReleased', A2.x + 48, A2.y, { button: 'left', buttons: 0, clickCount: 1 });
  await sleep(350);
  const afterOffDrag = await evalJs(`(() => {
    const v = window.__previewViewer();
    return {
      msgCount: (window.__paintMsgs || []).length,
      cam: JSON.stringify(Array.from(v.camera.matrixWorld.elements)),
    };
  })()`);
  step('退出后左键拖模型 = 旋转不涂画',
    afterOffDrag.msgCount === 0 && afterOffDrag.cam !== off.cam,
    { msgCount: afterOffDrag.msgCount, rotated: afterOffDrag.cam !== off.cam });
} else {
  step('退出后左键拖模型 = 旋转不涂画', false, { reason: '未找到模型落点' });
}

// 9. 笔刷尺寸接口
const sizeRes = await evalJs(`(() => {
  window.setPaintMode(true, 1);
  window.setPaintBrushSize(4);
  const a = window.__paintState().size;
  window.setPaintMode(false, 1);
  return { size: a };
})()`);
step('setPaintBrushSize 生效', sizeRes.size === 4, sizeRes);

// 10. 拾取自检仍通过
const pick = await evalJs(`JSON.stringify(window.__pickSelfTest())`);
let pickOk = false;
let pickHead = null;
try {
  const p = JSON.parse(pick);
  pickOk = !!p.ok;
  pickHead = p.headFront;
} catch (e) {
  pickOk = false;
}
step('拾取自检仍然通过', pickOk, { headFront: pickHead });

out.ok = out.steps.every((s) => s.ok);
console.log(JSON.stringify(out));

ws.close();
edge.kill();
server.close();
process.exit(out.ok ? 0 : 1);