"""在 NameMC 真人皮肤上量「每个面部特征的出现率与形态」，给配额当依据。

我们的头部字段（眼型/眼形/瞳孔/眉/鼻/嘴/腮红/胡须/面罩/下颌/发冠…）此前
全是凭想象定的档位和配额。这个脚本把 163 张可用真人皮肤的正面 8×8 拆开来
量，输出每个特征的真实出现率，以及关键形态参数（眼宽、眼行数、眼间距、
嘴宽…）。有了这组数，配额就不用再猜。

度量方式（全部在正面 (8,8) 的 8×8 上，坐标转成 0..7 的局部坐标）：
  1. skin   = 脸区出现最多的颜色（皮肤通常占多数格）
  2. dark   = 与 skin 明度差 > 0.22 的格子
  3. 眼睛行 = 第一行能切出「两组暗块、各宽 1–3、间隔 1–3」的行
  4. 眼行数 = 从眼睛行起连续满足的行数（1..4）
  5. 眼宽 / 眼间距 = 上面两组的中位宽度与间隔
  6. 眉     = 眼睛行上面一行有 ≥2 格暗且不是眼睛那两组的同色块
  7. 嘴     = 第 6–7 行（row 14–15）中段 4 列里有过半暗
  8. 鼻影   = 第 4–5 行（row 12–13）中段 2 列有「中等暗」（0.08–0.22）
  9. 腮红   = 左右最外列有饱和度高、色相 330–30° 的格子
 10. 胡须   = 第 5–7 行（row 13–15）暗格占比 ≥ 0.55
 11. 面罩   = 第 2–3 行（row 10–11）整行暗 ≥ 7 格，但仍有 2 组非暗的眼槽

用法：
    python tools/face_features_from_namemc.py --dir D:\\MCWorkshop\\namemc_raw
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


def lum(c):
    return (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / 255.0


def sat_hue(c):
    r, g, b = [v / 255.0 for v in c]
    mx, mn = max(r, g, b), min(r, g, b)
    if mx < 1e-6:
        return 0.0, -1.0
    s = (mx - mn) / mx
    d = mx - mn
    if d < 1e-6:
        return s, -1.0
    if mx == r:
        h = ((g - b) / d) % 6
    elif mx == g:
        h = (b - r) / d + 2
    else:
        h = (r - g) / d + 4
    return s, h * 60.0


def groups(cols):
    """把列下标切成连续段，返回 [(start, width), ...]。"""
    out = []
    if not cols:
        return out
    s = prev = cols[0]
    for c in cols[1:]:
        if c == prev + 1:
            prev = c
            continue
        out.append((s, prev - s + 1))
        s = prev = c
    out.append((s, prev - s + 1))
    return out


def eye_row_of(grid, dl):
    """在某一行里找「两组暗块、各宽 1–3、间隔 1–3」的结构。"""
    for gi in range(1, 4):  # 跳过第 0 行（常是发际线）
        cols = [x for x in range(8) if dl[gi][x]]
        gs = [g for g in groups(cols) if 1 <= g[1] <= 3 and g[0] >= 1]
        if len(gs) >= 2:
            a, b = gs[0], gs[1]
            gap = b[0] - (a[0] + a[1])
            if 1 <= gap <= 3:
                return gi, a, b, gap
    return None


def measure(path):
    w, h, ch, rows = decode_png(str(path))
    if w != 64 or h != 64:
        return None
    def p(x, y):
        o = x * ch
        return (rows[y][o], rows[y][o + 1], rows[y][o + 2])

    grid = [[p(8 + x, 8 + y) for x in range(8)] for y in range(8)]
    cnt = Counter()
    for y in range(8):
        for x in range(8):
            cnt[grid[y][x]] += 1
    skin = cnt.most_common(1)[0][0]
    sl = lum(skin)
    dl = [[abs(lum(grid[y][x]) - sl) > 0.22 for x in range(8)] for y in range(8)]
    ml = [[0.08 < abs(lum(grid[y][x]) - sl) <= 0.22 for x in range(8)] for y in range(8)]

    er = eye_row_of(grid, dl)
    rec = dict(file=path.name, eye=False, eye_rows=0, eye_w=0, eye_gap=0,
               brow=False, mouth=False, mouth_w=0, nose=False,
               blush=False, beard=False, mask=False)

    if er:
        gi, a, b, gap = er
        rec.update(eye=True, eye_w=(a[1] + b[1]) // 2, eye_gap=gap)
        n = 0
        for y in range(gi, min(8, gi + 4)):
            cols = [x for x in range(8) if dl[y][x]]
            if len(cols) >= 3:
                n += 1
            else:
                break
        rec['eye_rows'] = n
        if gi >= 1:
            above = sum(1 for x in range(8) if dl[gi - 1][x])
            rec['brow'] = above >= 2
        # 面罩：眼睛那几行整行暗，但仍有眼槽
        if all(sum(1 for x in range(8) if dl[y][x]) >= 6
               for y in range(gi, min(8, gi + 2))):
            rec['mask'] = True

    mouth_cols = [x for x in (2, 3, 4, 5) if dl[6][x] or dl[7][x]]
    if len(mouth_cols) >= 3:
        rec['mouth'] = True
        wcount = [sum(1 for x in range(8) if dl[y][x]) for y in (6, 7)]
        rec['mouth_w'] = max(wcount)

    rec['nose'] = any(ml[y][x] for y in (4, 5) for x in (3, 4))
    for y in range(8):
        for x in (0, 7):
            s, hh = sat_hue(grid[y][x])
            if s > 0.35 and (hh >= 330 or hh <= 30) and hh >= 0:
                rec['blush'] = True

    dark_low = sum(1 for y in range(5, 8) for x in range(8) if dl[y][x])
    rec['beard'] = dark_low >= int(24 * 0.55)
    return rec


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', default=r'D:\MCWorkshop\namemc_raw')
    args = ap.parse_args()

    recs = []
    for f in sorted(Path(args.dir).glob('*.png')):
        try:
            r = measure(f)
        except Exception:
            continue
        if r:
            recs.append(r)
    n = len(recs)
    print('样本', n)

    def rate(key):
        c = sum(1 for r in recs if r[key])
        return c, 100.0 * c / n if n else 0

    for key in ('eye', 'brow', 'mouth', 'nose', 'blush', 'beard', 'mask'):
        c, p = rate(key)
        print('  %-6s %3d  %5.1f%%' % (key, c, p))

    def dist(key, vals):
        cc = Counter(r[key] for r in recs if r[key] in vals)
        tot = sum(cc.values()) or 1
        print('  %-10s' % key, ' '.join('%s:%.0f%%' % (v, 100.0 * cc[v] / tot) for v in vals))

    dist('eye_rows', [1, 2, 3, 4])
    dist('eye_w', [1, 2, 3])
    dist('eye_gap', [1, 2, 3])
    # 嘴宽只统计「有嘴」的
    mw = Counter(r['mouth_w'] for r in recs if r['mouth'])
    tot = sum(mw.values()) or 1
    print('  mouth_w   ', ' '.join('%s:%.0f%%' % (k, 100.0 * mw[k] / tot) for k in sorted(mw)))


if __name__ == '__main__':
    main()
