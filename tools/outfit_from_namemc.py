"""从 NameMC 真人皮肤里统计「外层装备」的真实分布：头饰 / 外套 / 下装 / 鞋 / 饰品。

为什么做：头脸那一轮的经验是「凭想象写的档位全落在真人最薄的 10% 区间」。
外层同样是拍的——hat 默认 auto、garmentStyle 默认 outline、腰带/肩甲 8% 都是
拍的，从没和真人对过。这里就在 588 张真人皮肤的原生 UV 上直接量。

为什么用 alpha 而不是「颜色差异」：外层是 overlay 区（layer），真人作者把
衣服画在 overlay 上、把「有没有」表达成 alpha。alpha 是作者的明确意图，
比用色差推断准。没有 overlay 区的老皮肤（64×32 或 ch==3）单独计数、不混进
比例里，否则「老皮肤没 layer」会被误读成「真人不穿衣服」。

度量口径（全部在 64×64 原生 UV 上，1 像素 = 1 格）：
  头饰 hatL      head overlay 非透明覆盖率；帽型由「正面覆盖行数 + 顶面 + 后脑」判
  外套 bodyL     body overlay 覆盖率 + 覆盖行数 + 正面中心是否敞开
  袖子 sleeveL   right arm overlay 覆盖率
  下装 pantsL    leg overlay 覆盖率 + 覆盖行数（长裤/短裤/无）
  鞋   shoe      腿「可见色」底部 2 行 vs 中段众数色差 > 0.12
  腰带 belt      body overlay 第 5..7 行整圈覆盖且颜色与主体不同
  肩甲 shoulder  arm overlay 顶部 2 行覆盖且颜色与主体不同
  袖口 cuff      arm overlay 底部 2 行颜色与主体不同
  领口 collar    body overlay 顶部 1 行中段覆盖

用法：
    python tools/outfit_from_namemc.py --dir D:\\MCWorkshop\\namemc_raw --json Output\\outfit.json
"""
import argparse
import io
import json
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
_src = open(str(Path(__file__).resolve().parent / 'probe_png.py'), encoding='utf-8').read()
_src = _src[:_src.rfind('\nmain()')]
_ns = {}
exec(_src, _ns)
decode_png = _ns['decode_png']

# 标准 64×64 布局：(x, y, w, h)
REG = {
    'head':  (0, 0, 32, 16),
    'body':  (16, 16, 24, 16),
    'rArm':  (40, 16, 16, 16),
    'rLeg':  (0, 16, 16, 16),
    'lLeg':  (16, 48, 16, 16),
    'lArm':  (32, 48, 16, 16),
    'headL': (32, 0, 32, 16),
    'bodyL': (16, 32, 24, 16),
    'rArmL': (40, 32, 16, 16),
    'rLegL': (0, 32, 16, 16),
    'lLegL': (0, 48, 16, 16),
    'lArmL': (48, 48, 16, 16),
}
# 正面 UV（每面 8 宽）：头正面 x=8、躯干正面 x=24、腿正面 x=8（base 区内）
FACE = {'head': (8, 8, 8, 8), 'body': (24, 20, 8, 12), 'leg': (4, 20, 4, 12)}


def px(rows, ch, x, y):
    o = x * ch
    return rows[y][o], rows[y][o + 1], rows[y][o + 2]


def alpha(rows, ch, x, y):
    if ch < 4:
        return 255
    return rows[y][x * ch + 3]


def lum(c):
    return (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / 255.0


def dist(a, b):
    return max(abs(a[0] - b[0]), abs(a[1] - b[1]), abs(a[2] - b[2])) / 255.0


def cover(rows, ch, x0, y0, w, h, sub=None):
    """区域内非透明比例；sub 可再限定矩形内的小块 (dx,dy,w,h)。"""
    hits = 0
    tot = 0
    if sub:
        dx, dy, sw, sh = sub
    else:
        dx, dy, sw, sh = 0, 0, w, h
    for y in range(y0 + dy, y0 + dy + sh):
        for x in range(x0 + dx, x0 + dx + sw):
            tot += 1
            if alpha(rows, ch, x, y) > 0:
                hits += 1
    return hits / float(tot) if tot else 0.0


def rows_cover(rows, ch, x0, y0, w, h, need=0.6):
    """自上而下连续「整行覆盖 ≥ need」的行数。"""
    n = 0
    for y in range(y0, y0 + h):
        c = sum(1 for x in range(x0, x0 + w) if alpha(rows, ch, x, y) > 0) / float(w)
        if c >= need:
            n += 1
        else:
            break
    return n


def dom(rows, ch, x0, y0, w, h, want_alpha=False):
    cnt = Counter()
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            a = alpha(rows, ch, x, y)
            if want_alpha and a == 0:
                continue
            if a == 0:
                continue
            cnt[px(rows, ch, x, y)] += 1
    return cnt.most_common(1)[0][0] if cnt else None


def visible(rows, ch, x, y, base):
    """layer 优先、否则 base 的可见色。"""
    bx, by, bw, bh = REG[base]
    lx, ly, lw, lh = REG[base + 'L']
    if ly + (y - by) < 64 and lx + (x - bx) < 64:
        if alpha(rows, ch, lx + (x - bx), ly + (y - by)) > 0:
            return px(rows, ch, lx + (x - bx), ly + (y - by))
    return px(rows, ch, x, y)


def measure(path):
    w, h, ch, rows = decode_png(str(path))
    if w != 64 or h != 64 or ch < 4:
        return None
    # 是否真有 overlay：头部 layer 区有任何非透明像素
    has_layer = cover(rows, ch, *REG['headL']) > 0.02 or cover(rows, ch, *REG['bodyL']) > 0.02

    r = {'file': path.name, 'has_layer': has_layer}

    # —— 头饰 ——
    hat = cover(rows, ch, *REG['headL'])
    r['hat_cover'] = round(hat, 3)
    hx, hy, hw, hh = REG['headL']
    front_rows = rows_cover(rows, ch, hx + 8, hy + 8, 8, 8, need=0.55)
    top = cover(rows, ch, hx + 8, hy + 0, 8, 8)
    back = cover(rows, ch, hx + 24, hy + 8, 8, 8)
    style = 'none'
    if hat >= 0.06:
        if front_rows >= 7 and top > 0.85:
            style = 'helmet'
        elif front_rows >= 5 and top > 0.7:
            style = 'bigcap'
        elif front_rows <= 4 and back > 0.55 and top > 0.7:
            style = 'hood'
        elif front_rows <= 1:
            # 只有顶面/后脑有 overlay、正面一格都不盖 —— 这是「把头发画在
            # overlay 上」，不是帽子。真人 74% 落在这里，也是 hat 默认 auto
            # 一直读起来「人人戴帽」的原因。
            style = 'hairlayer'
        else:
            style = 'partial'
    r['hat_style'] = style
    r['hat_front_rows'] = front_rows
    r['hat_top'] = round(top, 3)
    r['hat_back'] = round(back, 3)
    hatc = dom(rows, ch, hx + 8, hy + 0, 8, 4, want_alpha=True)
    r['hat_hex'] = '#%02X%02X%02X' % hatc if hatc else 'none'

    # —— 外套 ——
    bx, by, bw, bh = REG['bodyL']
    body = cover(rows, ch, bx, by, bw, bh)
    r['jacket_cover'] = round(body, 3)
    jh = rows_cover(rows, ch, bx + 4, by, 8, 12, need=0.5)
    r['jacket_h'] = jh
    # 正面敞开：躯干正面中心 4 列覆盖比例低
    open_ratio = cover(rows, ch, bx + 4, by, 16, 12, sub=(6, 0, 4, 12))
    r['jacket_open'] = round(open_ratio, 3)
    jc = dom(rows, ch, bx + 4, by, 16, 12, want_alpha=True)
    r['jacket_hex'] = '#%02X%02X%02X' % jc if jc else 'none'

    # —— 袖子 ——
    ax, ay, aw, ah = REG['rArmL']
    sleeve = max(cover(rows, ch, ax, ay, aw, ah), cover(rows, ch, *REG['lArmL']))
    r['sleeve_cover'] = round(sleeve, 3)

    # —— 下装 ——
    lx, ly, lw, lh = REG['rLegL']
    leg = max(cover(rows, ch, lx, ly, lw, lh), cover(rows, ch, *REG['lLegL']))
    r['pants_cover'] = round(leg, 3)
    ph = rows_cover(rows, ch, lx + 4, ly, 4, 12, need=0.5)
    r['pants_h'] = ph
    pc = dom(rows, ch, lx + 4, ly, 8, 8, want_alpha=True)
    r['pants_hex'] = '#%02X%02X%02X' % pc if pc else 'none'

    # —— 鞋：腿可见色底部 2 行 vs 中段 ——
    # 腿正面 UV 是 base 区 x=4..7, y=20..31（4 宽 12 高）
    boot = None
    mid = None
    cb = Counter()
    cm = Counter()
    for y in range(28, 32):
        for x in range(4, 8):
            cb[visible(rows, ch, x, y, 'rLeg')] += 1
    for y in range(21, 27):
        for x in range(4, 8):
            cm[visible(rows, ch, x, y, 'rLeg')] += 1
    if cb:
        boot = cb.most_common(1)[0][0]
    if cm:
        mid = cm.most_common(1)[0][0]
    r['boot'] = 1 if (boot and mid and dist(boot, mid) > 0.12) else 0
    r['boot_hex'] = '#%02X%02X%02X' % boot if boot else 'none'

    # —— 饰品 ——
    # 腰带：body overlay 第 5..7 行（腰线）整圈覆盖，且颜色与外套主体差 >0.12
    belt_on = 0
    belth = None
    if body >= 0.10:
        band = [dom(rows, ch, bx + 1, by + 5 + i, 22, 1, want_alpha=True) for i in range(3)]
        band = [b for b in band if b]
        if band and jc:
            belth = Counter(band).most_common(1)[0][0]
            if dist(belth, jc) > 0.12:
                belt_on = 1
    r['belt'] = belt_on
    r['belt_hex'] = '#%02X%02X%02X' % belth if belt_on and belth else 'none'

    # 肩甲：手臂 overlay 顶部 2 行覆盖且颜色与袖不同
    sh_on = 0
    if sleeve >= 0.10:
        topc = dom(rows, ch, ax + 4, ay, 8, 2, want_alpha=True)
        bodyc = dom(rows, ch, ax + 4, ay + 5, 8, 4, want_alpha=True)
        if topc and bodyc and dist(topc, bodyc) > 0.12:
            sh_on = 1
    r['shoulder'] = sh_on

    # 袖口：手臂 overlay 底部 2 行与中段色差
    cf_on = 0
    if sleeve >= 0.10:
        bc = dom(rows, ch, ax + 4, ay + 10, 8, 2, want_alpha=True)
        mc = dom(rows, ch, ax + 4, ay + 4, 8, 4, want_alpha=True)
        if bc and mc and dist(bc, mc) > 0.12:
            cf_on = 1
    r['cuff'] = cf_on

    # 领口：body overlay 顶部 1 行中段覆盖
    r['collar'] = 1 if cover(rows, ch, bx + 8, by, 8, 1) > 0.5 else 0
    return r


def stats(vals):
    vals = sorted(vals)
    if not vals:
        return {}
    q = lambda p: vals[min(len(vals) - 1, int(len(vals) * p))]
    return dict(n=len(vals), p10=q(.1), p25=q(.25), p50=q(.5), p75=q(.75), p90=q(.9))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', default=r'D:\MCWorkshop\namemc_raw')
    ap.add_argument('--json', default='')
    args = ap.parse_args()

    files = sorted(Path(args.dir).glob('*.png'))
    recs = []
    skip = Counter()
    for f in files:
        try:
            r = measure(f)
        except Exception as e:
            skip['decode'] += 1
            continue
        if not r:
            skip['not64rgba'] += 1
            continue
        recs.append(r)
    lay = [r for r in recs if r['has_layer']]
    print('样本 %d / %d（64×64 RGBA），其中带 overlay 区 %d 张；跳过 %s'
          % (len(recs), len(files), len(lay), dict(skip)))
    if not lay:
        return

    def rate(rs, pred):
        on = sum(1 for r in rs if pred(r))
        return 100.0 * on / len(rs)

    print('\n== 覆盖率对外层的「出现率」（分母=带 overlay 的 %d 张）==' % len(lay))
    print('  帽子/头饰 hat_cover≥0.06 : %5.1f%%' % rate(
        lay, lambda r: r['hat_cover'] >= 0.06))
    print('  外套   jacket_cover≥0.10 : %5.1f%%' % rate(
        lay, lambda r: r['jacket_cover'] >= 0.10))
    print('  袖子   sleeve_cover≥0.10 : %5.1f%%' % rate(
        lay, lambda r: r['sleeve_cover'] >= 0.10))
    print('  下装   pants_cover ≥0.10 : %5.1f%%' % rate(
        lay, lambda r: r['pants_cover'] >= 0.10))
    print('  独立的鞋               : %5.1f%%' % (100.0 * sum(r['boot'] for r in lay) / len(lay)))
    print('  腰带                   : %5.1f%%' % (100.0 * sum(r['belt'] for r in lay) / len(lay)))
    print('  肩甲                   : %5.1f%%' % (100.0 * sum(r['shoulder'] for r in lay) / len(lay)))
    print('  袖口                   : %5.1f%%' % (100.0 * sum(r['cuff'] for r in lay) / len(lay)))
    print('  领口                   : %5.1f%%' % (100.0 * sum(r['collar'] for r in lay) / len(lay)))

    print('\n== 帽型（在有头饰的样本里）==')
    hats = [r for r in lay if r['hat_cover'] >= 0.06]
    if hats:
        cnt = Counter(r['hat_style'] for r in hats)
        for k, v in cnt.most_common():
            print('  %-8s %5.1f%%  (%d)' % (k, 100.0 * v / len(hats), v))

    print('\n== 覆盖高度分位（行数，自变量）==')
    print('  hat_front_rows', stats([r['hat_front_rows'] for r in hats]))
    print('  jacket_h      ', stats([r['jacket_h'] for r in lay if r['jacket_cover'] >= 0.10]))
    print('  pants_h       ', stats([r['pants_h'] for r in lay if r['pants_cover'] >= 0.10]))

    print('\n== 外套开合（jacket_open = 正面中心透明比例）==')
    js = [r for r in lay if r['jacket_cover'] >= 0.10]
    if js:
        print('  jacket_open', stats([r['jacket_open'] for r in js]))
        closed = sum(1 for r in js if r['jacket_open'] < 0.25)
        print('  全封闭 <0.25 : %.1f%%   敞怀 >0.60 : %.1f%%'
              % (100.0 * closed / len(js),
                 100.0 * sum(1 for r in js if r['jacket_open'] > 0.60) / len(js)))

    print('\n== 颜色族（众数前三）==')
    for key, name in (('hat_hex', '头饰'), ('jacket_hex', '外套'),
                      ('pants_hex', '下装'), ('boot_hex', '鞋')):
        cnt = Counter(r[key] for r in lay
                      if r[key] != 'none' and r[key] not in ('#FFFFFF', '#000000'))
        print('  %s' % name, cnt.most_common(3))

    if args.json:
        io.open(args.json, 'w', encoding='utf-8').write(
            json.dumps({'recs': recs}, ensure_ascii=False, indent=1))
        print('\n已写入', args.json)


if __name__ == '__main__':
    main()
