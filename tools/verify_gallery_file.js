// 验证 file:// 直接打开（不经过 HTTP 服务）时页面是否正常渲染。
//
// 为什么要单独验：用户最可能的打开方式就是双击 HTML。而 file:// 下 fetch
// 会被 CORS 拦，若数据没内联，页面会是空的——但 HTTP 下测试却完全正常，
// 这种「本地能跑、双击就白」的坑必须堵。
//
// 用法：NODE_PATH=<puppeteer-core 所在目录> node tools/verify_gallery_file.js <html路径>
const puppeteer = require('puppeteer-core');
const path = require('path');
const fs = require('fs');

const target = process.argv[2] || 'Output/skins_gallery/index.html';
const fileUrl = 'file:///' + path.resolve(target).replace(/\\/g, '/');

function ok(cond, msg) {
  if (!cond) throw new Error(msg);
  console.log(`  ✓ ${msg}`);
}

(async () => {
  ok(fs.existsSync(target), `目标文件存在：${path.basename(target)}`);

  const browser = await puppeteer.launch({
    executablePath: 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
    headless: 'new',
    args: ['--no-sandbox', '--disable-gpu', '--allow-file-access-from-files'],
  });
  const page = await browser.newPage();
  await page.setViewport({ width: 1500, height: 1000 });

  const errs = [];
  page.on('pageerror', (e) => errs.push('JS: ' + e.message));
  page.on('response', (r) => {
    if (r.status() >= 400) errs.push(`HTTP ${r.status()}: ${r.url()}`);
  });

  await page.goto(fileUrl, { waitUntil: 'load', timeout: 60000 });
  // 等脚本把 DOM 渲染出来（内联数据是同步的，这里主要等图片解码）
  await page.waitForSelector('.card', { timeout: 20000 });

  const cards = await page.$$eval('.card .nm', (els) => els.map((e) => e.textContent));
  ok(cards.length === 12, `file:// 下渲染出 ${cards.length} 张四视角卡片`);

  const btns = await page.$$eval('#sheetbar button', (els) => els.length);
  ok(btns === 10, `file:// 下分页按钮 ${btns} 个`);

  const caps = await page.$$eval('#grid .cell .cap', (els) => els.map((e) => e.textContent));
  ok(caps.length === 20 && caps.every(Boolean), `file:// 下 20 格全部有名字`);

  // 图片真的解码成功（naturalWidth > 0 才算加载成功，不是占位符）
  // 注意排除 src 为空的 <img>：#lbimg 是弹层容器，未打开弹层时本来就没有 src，
  // 把它算进去会误报「1 张失败」，白白浪费一轮排查。
  const imgs = await page.$$eval('img', (els) =>
    els
      .map((e) => ({ src: e.getAttribute('src'), w: e.naturalWidth }))
      .filter((i) => i.src)
  );
  const broken = imgs.filter((i) => i.w === 0);
  if (broken.length) broken.slice(0, 6).forEach((b) => console.log('    × 解码失败: ' + b.src));
  ok(broken.length === 0, `${imgs.length} 张图片全部解码成功，失败 ${broken.length} 张`);

  const realErrs = errs.filter((e) => !/favicon/.test(e));
  realErrs.slice(0, 6).forEach((e) => console.log('    ! ' + e));
  ok(realErrs.length === 0, `无 JS 报错 / 无资源 404（${realErrs.length} 条）`);

  await browser.close();
  console.log('\n=== file:// 直接打开验证通过 ===');
})().catch((e) => {
  console.error('\n× 失败：' + e.message);
  process.exit(1);
});
