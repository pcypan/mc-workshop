"""从 NameMC 真人皮肤里统计「头部覆盖结构」，给出可以照抄的发型原型。

为什么要做这件事：自己拍的 8 档发型（short/spiky/slick/bowl/long/mohawk/
bun/twintail）全是凭想象写的，没有和真人对过。真人的发际线到底压几行、
两鬓垂到第几行、后脑留多长、顶面是不是一定铺满，这些是可以在 588 张
真人皮肤上直接量出来的。

度量的四个量（都在 64×64 的原生 UV 上量，不缩放）：
  front  正面 (8,8,8,8) 从 row 8 起、整行 8 格都被覆盖的连续行数（0..4）
  side   x=8 / x=15 两列从 row 8 起连续被覆盖的行数（取较大者，0..8）
  back   后脑 (24,8,8,8) 中心 4 列从 row 8 起连续被覆盖的行数（0..8）
  top    顶面 (8,0,8,8) 被覆盖的比例（0..1）

「覆盖」= 与本人肤色差异足够大。肤色取正面下半部 (x8..15, y13..15) 的众数，
避开眼睛和嘴。帽子/兜帽在这套度量里和头发等价——对剪影来说本来就是一件事。

用法：
    python tools/hair_from_namemc.py --dir D:\\MCWorkshop\\namemc_raw --k 6
"""
import argparse
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
_src = open(str(Path(__file__).resolve().parent / 'probe_png.py'), encoding='utf-8').read()
_src = _src[:_src.rfind('\nmain()')]
_ns = {}
exec(_src, _ns)
decode_png = _ns['decode_png']


def px(rows, ch, x, y):
    o = x * ch
    return rows[y][o], rows[y][o + 1], rows[y][o + 2]


def lum(c):
    return (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / 255.0


def hue(c):
    r, g, b = [v / 255.0 for v in c]
    mx, mn = max(r, g, b), min(r, g, b)
    d = mx - mn
    if d < 1e-6:
        return -1.0
    if mx == r:
        h = ((g - b) / d) % 6
    elif mx == g:
        h = (b - r) / d + 2
    else:
        h = (r - g) / d + 4
    return h * 60.0


def differs(c, skin):
    """与肤色差异够大：明度差 > 0.10，或色相差 > 35° 且不是灰。"""
    dl = abs(lum(c) - lum(skin))
    if dl > 0.10:
        return True
    hc, hs = hue(c), hue(skin)
    if hc >= 0 and hs >= 0:
        dh = abs(hc - hs)
        dh = min(dh, 360 - dh)
        if dh > 35:
            return True
    return False


def skin_of(rows, ch):
    """肤色 = 正面下半部众数，避开眼睛/嘴所在的中轴。"""
    cnt = Counter()
    for y in range(13, 16):
        for x in range(8, 16):
            cnt[px(rows, ch, x, y)] += 1
    return cnt.most_common(1)[0][0]


def measure(path):
    w, h, ch, rows = decode_png(str(path))
    if w != 64 or h != 64:
        return None
    skin = skin_of(rows, ch)

    front = 0
    for y in range(8, 12):
        n = sum(1 for x in range(8, 16) if differs(px(rows, ch, x, y), skin))
        if n >= 7:
            front += 1
        else:
            break

    def col_run(x):
        r = 0
        for y in range(8, 16):
            if differs(px(rows, ch, x, y), skin):
                r += 1
            else:
                break
        return r

    side = max(col_run(8), col_run(15))

    back = 0
    for y in range(8, 16):
        n = sum(1 for x in range(26, 30) if differs(px(rows, ch, x, y), skin))
        if n >= 3:
            back += 1
        else:
            break

    top_hits = sum(1 for yy in range(8) for xx in range(8)
                   if differs(px(rows, ch, 8 + xx, yy), skin))
    top = top_hits / 64.0

    # 发色 = 顶面众数（顶面几乎一定是头发/帽子）
    cnt = Counter()
    for yy in range(8):
        for xx in range(8):
            cnt[px(rows, ch, 8 + xx, yy)] += 1
    hair = cnt.most_common(1)[0][0]

    return dict(front=front, side=side, back=back, top=round(top, 3),
                hair='#%02X%02X%02X' % hair, file=path.name)


def kmeans(points, k, iters=40, seed=12345):
    """极简 KMeans：固定种子、10 次随机初始化取 inertia 最小的那次。"""
    import random
    best = None
    for _ in range(10):
        rnd = random.Random(seed + _)
        centers = [list(points[rnd.randrange(len(points))]) for _ in range(k)]
        assign = [0] * len(points)
        for _it in range(iters):
            for i, p in enumerate(points):
                ds = [sum((p[d] - c[d]) ** 2 for d in range(len(p))) for c in centers]
                assign[i] = ds.index(min(ds))
            for ci in range(k):
                grp = [points[i] for i in range(len(points)) if assign[i] == ci]
                if grp:
                    centers[ci] = [sum(g[d] for g in grp) / len(grp) for d in range(len(grp[0]))]
        inertia = 0.0
        for i, p in enumerate(points):
            inertia += sum((p[d] - centers[assign[i]][d]) ** 2 for d in range(len(p)))
        if best is None or inertia < best[0]:
            best = (inertia, centers, list(assign))
    return best[1], best[2]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', default=r'D:\MCWorkshop\namemc_raw')
    ap.add_argument('--k', type=int, default=6)
    ap.add_argument('--samples', type=int, default=6)
    args = ap.parse_args()

    files = sorted(Path(args.dir).glob('*.png'))
    recs = []
    for f in files:
        try:
            r = measure(f)
        except Exception:
            continue
        if r and (r['front'] + r['side'] + r['back'] > 0):
            recs.append(r)
    print('可用样本', len(recs), '/', len(files))

    pts = [[r['front'] / 4.0, r['side'] / 8.0, r['back'] / 8.0, r['top']]
           for r in recs]
    centers, assign = kmeans(pts, args.k)

    order = sorted(range(args.k), key=lambda c: -assign.count(c))
    for ci in order:
        grp = [recs[i] for i in range(len(recs)) if assign[i] == ci]
        if not grp:
            continue
        med = lambda key: sorted(g[key] for g in grp)[len(grp) // 2]
        hairs = Counter(g['hair'] for g in grp).most_common(3)
        print('\n簇 %d  占 %.0f%%（%d 张）' % (ci, 100.0 * len(grp) / len(recs), len(grp)))
        print('   front(0-4) %s  side(0-8) %s  back(0-8) %s  top(0-1) %.2f'
              % (med('front'), med('side'), med('back'), med('top')))
        print('   发色前三', hairs)
        print('   例', [g['file'] for g in grp[:args.samples]])

    # 四元组的整体分布，方便判断自己的 8 档落在哪
    print('\n整体分位（front/side/back/top）')
    for key in ('front', 'side', 'back', 'top'):
        vals = sorted(r[key] for r in recs)
        q = lambda p: vals[min(len(vals) - 1, int(len(vals) * p))]
        print('  %-6s 10%%=%s 25%%=%s 50%%=%s 75%%=%s 90%%=%s'
              % (key, q(.1), q(.25), q(.5), q(.75), q(.9)))


if __name__ == '__main__':
    main()
