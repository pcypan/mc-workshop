// 无头验证皮肤总览页：确认 fetch 的数据真的渲染进 DOM，且交互可用。
//
// 为什么需要它：这个页面靠 fetch('views/meta.json') 和 cells.json 动态生成内容，
// 「HTTP 200」只证明文件能下载，证明不了 JS 跑通、更证明不了格子对得上人。
// 这里直接读渲染后的 DOM 做硬断言。
//
// 用法：NODE_PATH=<puppeteer-core 所在目录> node tools/verify_gallery.js [端口]
const puppeteer = require('puppeteer-core');

const PORT = process.argv[2] || '8792';
const URL = `http://127.0.0.1:${PORT}/index.html`;

function ok(cond, msg) {
  if (!cond) throw new Error(msg);
  console.log(`  ✓ ${msg}`);
}

(async () => {
  const browser = await puppeteer.launch({
    executablePath: 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
    headless: 'new',
    args: ['--no-sandbox', '--disable-gpu', '--force-device-scale-factor=1'],
  });
  const page = await browser.newPage();
  await page.setViewport({ width: 1500, height: 1000 });

  const failed = [];
  page.on('requestfailed', (r) => failed.push(r.url()));
  page.on('response', (r) => {
    // 只记 4xx/5xx，并把 URL 带上——否则只能看到一句
    // 「Failed to load resource: 404」，不知道到底缺哪个文件。
    if (r.status() >= 400) failed.push(`HTTP ${r.status()}: ${r.url()}`);
  });
  page.on('pageerror', (e) => failed.push('JS: ' + e.message));
  page.on('console', (m) => {
    // 资源类错误已由 response 事件记录（带 URL），这里只收 JS 异常信息，
    // 避免同一件事被记两遍、把条数搅乱。
    if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) {
      failed.push('console: ' + m.text());
    }
  });

  await page.goto(URL, { waitUntil: 'networkidle0', timeout: 60000 });

  console.log('加载完成，检查 DOM…');

  // 1) 四视角卡片
  const cards = await page.$$eval('.card', (els) =>
    els.map((e) => ({
      name: (e.querySelector('.nm') || {}).textContent || '',
      tags: [...e.querySelectorAll('.tag')].map((t) => t.textContent.trim()),
      img: (e.querySelector('img') || {}).src || '',
      w: (e.querySelector('img') || {}).naturalWidth || 0,
      h: (e.querySelector('img') || {}).naturalHeight || 0,
    }))
  );
  ok(cards.length === 12, `四视角卡片渲染 ${cards.length} 张（应为 12）`);
  ok(
    cards.every((c) => c.name.length > 0),
    '每张卡片都有角色名'
  );
  ok(
    cards.every((c) => c.w === 1440 && c.h === 360),
    '每张单图都是 1440×360（4 视角 × 360px）'
  );
  ok(
    cards.every((c) => c.tags.length >= 4),
    '每张卡片至少 4 个标签（画法/下摆/帽子/色阶）'
  );
  const gsSeen = new Set();
  cards.forEach((c) => {
    const t = c.tags.find((x) => /^(full|open|outline|sleeve)/.test(x));
    if (t) gsSeen.add(t.split(' ')[0]);
  });
  ok(gsSeen.size >= 3, `覆盖 ${gsSeen.size} 种外层画法：${[...gsSeen].join('/')}`);
  const hatSeen = cards.some((c) => c.tags.some((x) => x.startsWith('hood')));
  ok(hatSeen, '至少一张卡片是 hood 兜帽');

  // 2) 图集分页按钮
  const btns = await page.$$eval('#sheetbar button', (els) =>
    els.map((e) => e.textContent.trim())
  );
  ok(btns.length === 10, `图集分页按钮 ${btns.length} 个（应为 10）`);
  ok(
    btns.every((b) => /张/.test(b)),
    `按钮带张数标注，例：${btns[0]}`
  );

  // 3) 当前页格子与命名
  const grid = await page.$$eval('#grid .cell', (els) =>
    els.map((e) => {
      const cap = e.querySelector('.cap');
      return cap ? cap.textContent : null;
    })
  );
  ok(grid.length === 20, `当前页格子 ${grid.length} 个（5×4）`);
  ok(
    grid.filter(Boolean).length === 20,
    '20 个格子全部有名字（与 cells.json 对齐）'
  );
  console.log(`    第 1 页前 3 格：${grid.slice(0, 3).join(' / ')}`);

  // 4) 翻到第 10 页，确认仍是 20 格且有名字
  await page.click('#sheetbar button:nth-child(10)');
  await new Promise((r) => setTimeout(r, 600));
  const last = await page.$$eval('#grid .cell .cap', (els) =>
    els.map((e) => e.textContent)
  );
  ok(last.length === 20, `第 10 页格子 ${last.length} 个`);
  ok(last.every((s) => s && s.length > 0), '第 10 页 20 格全部有名字');
  const lastImg = await page.$eval('#sheetimg', (e) => ({
    src: e.getAttribute('src'),
    w: e.naturalWidth,
    h: e.naturalHeight,
  }));
  ok(lastImg.src.includes('10.png'), `翻页后图片切到 ${lastImg.src}`);
  ok(
    lastImg.w === 2640 && lastImg.h === 2144,
    `图集尺寸 ${lastImg.w}×${lastImg.h}（应为 2640×2144）`
  );
  console.log(`    第 10 页前 3 格：${last.slice(0, 3).join(' / ')}`);

  // 5) 点图放大
  await page.click('.card img');
  await new Promise((r) => setTimeout(r, 400));
  const lbOn = await page.$eval('#lb', (e) => e.classList.contains('on'));
  ok(lbOn, '点击单图后弹层打开');
  const lbSrc = await page.$eval('#lbimg', (e) => e.src);
  ok(/preview_3d_/.test(lbSrc), '弹层显示的是 3D 单图');

  // 6) 资源与脚本无失败
  const realFails = failed.filter((f) => !/favicon/.test(f));
  if (realFails.length) {
    // 先把明细打出来再断言，否则 ok() 抛异常会把这些行吞掉，只能看到「1 条」
    // 却不知道是哪一条，等于白失败一次。
    realFails.slice(0, 8).forEach((f) => console.log('    ! ' + f));
  }
  ok(realFails.length === 0, `无请求失败 / 无 JS 报错（${realFails.length} 条）`);

  await browser.close();
  console.log('\n=== 全部通过 ===');
})().catch(async (e) => {
  console.error('\n× 验证失败：' + e.message);
  process.exit(1);
});
