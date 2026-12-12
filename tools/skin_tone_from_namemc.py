"""从 NameMC 真人皮肤里统计「脸的肤色」，给出档位与占比。

背景：`assign_head_features.py` 里的 FLESH 六档（#F2C89E … #8C5A3C）是当初
拍的，不是量出来的。之前做过的肤色分析（profile_after.json 那套）量的是
整图明度/密度/色数分布，用来做评价指标，**没有**回答「真人脸的肤色到底
分几档、各占多少」这个问题。

这个脚本补这一块：在每张可用真人皮肤的正面脸区量出肤色，过滤掉明显不是
皮肤的（金属、兽人、涂装脸），再聚类，输出 (中心色 hex, 占比)。

用法：
    python tools/skin_tone_from_namemc.py --dir D:\\MCWorkshop\\namemc_raw --k 8
"""
import argparse
import math
import random
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
_src = open(str(Path(__file__).resolve().parent / 'probe_png.py'), encoding='utf-8').read()
_src = _src[:_src.rfind('\nmain()')]
_ns = {}
exec(_src, _ns)
decode_png = _ns['decode_png']


def rgb2hsl(c):
    r, g, b = [v / 255.0 for v in c]
    mx, mn = max(r, g, b), min(r, g, b)
    l = (mx + mn) / 2
    if mx == mn:
        return 0.0, 0.0, l
    d = mx - mn
    s = d / (2 - mx - mn) if l > 0.5 else d / (mx + mn)
    if mx == r:
        h = ((g - b) / d) % 6
    elif mx == g:
        h = (b - r) / d + 2
    else:
        h = (r - g) / d + 4
    return h / 6.0, s, l


def hsl2hex(h, s, l):
    def ch(p, q, t):
        t %= 1.0
        if t < 1 / 6:
            return p + (q - p) * 6 * t
        if t < 0.5:
            return q
        if t < 2 / 3:
            return p + (q - p) * (2 / 3 - t) * 6
        return p

    if s <= 0:
        v = int(round(l * 255))
        return '#%02X%02X%02X' % (v, v, v)
    q = l * (1 + s) if l < 0.5 else l + s - l * s
    p = 2 * l - q
    return '#%02X%02X%02X' % tuple(
        int(round(max(0.0, min(1.0, ch(p, q, x))) * 255))
        for x in (h + 1 / 3, h, h - 1 / 3))


def face_skin(path):
    """脸区取「出现次数够多且最亮」的颜色当肤色；不像皮肤就返回 None。"""
    w, h, ch, rows = decode_png(str(path))
    if w != 64 or h != 64:
        return None
    def p(x, y):
        o = x * ch
        return (rows[y][o], rows[y][o + 1], rows[y][o + 2])

    cnt = Counter()
    # 只取下半脸（row 12–15）：上半脸常被刘海盖住，取到的「肤色」其实是
    # 头发；这是第一版 32% 结果落在 #E6E6E5（近白灰）的原因——那批是白面具/
    # 白脸衣，被当成皮肤了。
    for y in range(12, 16):
        for x in range(8, 16):
            cnt[p(x, y)] += 1

    total = 32
    cand = [c for c, n in cnt.items() if n >= total * 0.22]
    if not cand:
        return None
    for c in sorted(cand, key=lambda c: -cnt[c]):
        hh, s, l = rgb2hsl(c)
        deg = hh * 360.0
        # 纯白 / 近黑 / 高饱和鲜艳色都不是皮肤
        if l > 0.93 or l < 0.12:
            continue
        if s < 0.06 and 0.55 <= l <= 0.93:
            continue
        if s > 0.72:
            continue
        if 6.0 <= deg <= 60.0 or (s < 0.16 and 0.16 <= l <= 0.93):
            return c
    return None


def kmeans(pts, k, iters=50, restarts=12, seed=2026):
    best = None
    for rr in range(restarts):
        rnd = random.Random(seed + rr)
        centers = [list(pts[rnd.randrange(len(pts))]) for _ in range(k)]
        assign = [0] * len(pts)
        for _ in range(iters):
            for i, p in enumerate(pts):
                ds = [sum((p[d] - c[d]) ** 2 for d in range(3)) for c in centers]
                assign[i] = ds.index(min(ds))
            for ci in range(k):
                grp = [pts[i] for i in range(len(pts)) if assign[i] == ci]
                if grp:
                    centers[ci] = [sum(g[d] for g in grp) / len(grp) for d in range(3)]
        inertia = sum(sum((pts[i][d] - centers[assign[i]][d]) ** 2 for d in range(3))
                      for i in range(len(pts)))
        if best is None or inertia < best[0]:
            best = (inertia, centers, list(assign))
    return best[1], best[2]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', default=r'D:\MCWorkshop\namemc_raw')
    ap.add_argument('--k', type=int, default=8)
    args = ap.parse_args()

    pts, cols, names = [], [], []
    skipped = 0
    for f in sorted(Path(args.dir).glob('*.png')):
        try:
            c = face_skin(f)
        except Exception:
            c = None
        if c is None:
            skipped += 1
            continue
        hh, s, l = rgb2hsl(c)
        # 色相当成圆上两点，避免 350° 与 10° 被拉远
        pts.append([l, s, math.cos(hh * 2 * math.pi) * s, math.sin(hh * 2 * math.pi) * s])
        cols.append((hh, s, l))
        names.append(f.name)
    print('可用肤色样本 %d，跳过（非肤色/异常）%d' % (len(pts), skipped))

    centers, assign = kmeans(pts, args.k)
    order = sorted(range(args.k), key=lambda c: -assign.count(c))
    print('\n档位（按占比降序）')
    out = []
    for ci in order:
        grp = [cols[i] for i in range(len(cols)) if assign[i] == ci]
        if not grp:
            continue
        n = len(grp)
        pct = 100.0 * n / len(cols)
        hh = sum(g[0] for g in grp) / n
        s = sum(g[1] for g in grp) / n
        l = sum(g[2] for g in grp) / n
        hx = hsl2hex(hh, s, l)
        out.append((hx, round(pct)))
        print('  %s  占比 %5.1f%%  明度 %.2f  饱和 %.2f  (%d 张)'
              % (hx, pct, l, s, n))
    print('\nFLESH =', [x[0] for x in out])
    print('WEIGHT =', [x[1] for x in out])

    ls = sorted(c[2] for c in cols)
    q = lambda p: ls[min(len(ls) - 1, int(len(ls) * p))]
    print('\n肤色明度分位 10%%=%.2f 25%%=%.2f 50%%=%.2f 75%%=%.2f 90%%=%.2f'
          % (q(.1), q(.25), q(.5), q(.75), q(.9)))


if __name__ == '__main__':
    main()
