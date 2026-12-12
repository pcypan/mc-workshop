"""把边缘密度拆到「内层 / 外层」两套 UV 区域上，回答一个具体问题：
密度超标是内外层重叠造成的，还是单层就已经超了。

依据 `lib/launcher/pixel_skin_painter.dart` 的 `kBaseBlocks` / `kOuterBlocks`：

    块 (x, y, w, d, h) 的六面：
        top    (x+d,     y,   w, d)   和  (x+d+w, y, w, d)
        right  (x,       y+d, d, h)
        front  (x+d,     y+d, w, h)
        left   (x+d+w,   y+d, d, h)
        back   (x+2d+w,  y+d, w, h)

内层 = kBaseBlocks 的六个部位；外层 = kOuterBlocks 的六个部位。
两套区域在 UV 上是**不重叠**的（外层在右下侧偏移处），所谓「重叠」是
3D 里外层壳把内层包住 —— 所以要看的是：单看内层区域、单看外层区域，
各自的边缘密度是多少，再和真人皮肤的同两块比。

边缘密度口径与 `tools/skin_baseline.py` 完全一致：
    Sobel 幅值 ≥ 32 的格 / 3×3 邻域全不透明的格（中心像素必须在区域内）
亮度同样是 0.299/0.587/0.114。

用法：
    python tools/edge_density_layers.py
    python tools/edge_density_layers.py --json Output/edge_layers.json
"""

import argparse
import json
import os
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import skin_baseline as sb  # noqa: E402

BASE_BLOCKS = {
    'head': (0, 0, 8, 8, 8),
    'body': (16, 16, 8, 4, 12),
    'rightArm': (40, 16, 4, 4, 12),
    'leftArm': (32, 48, 4, 4, 12),
    'rightLeg': (0, 16, 4, 4, 12),
    'leftLeg': (16, 48, 4, 4, 12),
}
OUTER_BLOCKS = {
    'head': (32, 0, 8, 8, 8),
    'body': (16, 32, 8, 4, 12),
    'rightArm': (40, 32, 4, 4, 12),
    'leftArm': (48, 48, 4, 4, 12),
    'rightLeg': (0, 32, 4, 4, 12),
    'leftLeg': (0, 48, 4, 4, 12),
}

EDGE_CUT = 32
ALPHA_OPAQUE = 200


def faces(x, y, w, d, h):
    return [
        (x + d, y, w, d),          # top
        (x + d + w, y, w, d),      # top (second)
        (x, y + d, d, h),          # right side
        (x + d, y + d, w, h),      # front
        (x + d + w, y + d, d, h),  # left side
        (x + 2 * d + w, y + d, w, h),  # back
    ]


def layer_rects(blocks):
    out = []
    for b in blocks.values():
        out.extend(faces(*b))
    return out


BASE_RECTS = layer_rects(BASE_BLOCKS)
OUTER_RECTS = layer_rects(OUTER_BLOCKS)


def alpha_at(px, w, h, x, y):
    if x < 0 or y < 0 or x >= w or y >= h:
        return 0
    c = px[y * w + x]
    return c[3] if len(c) > 3 else 255


def lum_at(px, w, x, y):
    c = px[y * w + x]
    return 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]


def in_any(rects, x, y):
    for (rx, ry, rw, rh) in rects:
        if rx <= x < rx + rw and ry <= y < ry + rh:
            return True
    return False


def density(px, w, h, rects, require_inside=True):
    """rects 范围内的边缘密度。require_inside=True 时中心像素必须落在 rects 内。"""
    edges = 0
    valid = 0
    for y in range(1, h - 1):
        for x in range(1, w - 1):
            if require_inside and not in_any(rects, x, y):
                continue
            ok = True
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    if alpha_at(px, w, h, x + dx, y + dy) < ALPHA_OPAQUE:
                        ok = False
                        break
                if not ok:
                    break
            if not ok:
                continue
            valid += 1
            gx = (lum_at(px, w, x + 1, y - 1) + 2 * lum_at(px, w, x + 1, y)
                  + lum_at(px, w, x + 1, y + 1)
                  - lum_at(px, w, x - 1, y - 1) - 2 * lum_at(px, w, x - 1, y)
                  - lum_at(px, w, x - 1, y + 1))
            gy = (lum_at(px, w, x - 1, y + 1) + 2 * lum_at(px, w, x, y + 1)
                  + lum_at(px, w, x + 1, y + 1)
                  - lum_at(px, w, x - 1, y - 1) - 2 * lum_at(px, w, x, y - 1)
                  - lum_at(px, w, x + 1, y - 1))
            if (gx * gx + gy * gy) ** 0.5 >= EDGE_CUT:
                edges += 1
    return edges, valid


def coverage(px, w, h, rects):
    """区域内不透明像素占比 —— 铺得多满。"""
    n = 0
    tot = 0
    for (rx, ry, rw, rh) in rects:
        for y in range(ry, min(ry + rh, h)):
            for x in range(rx, min(rx + rw, w)):
                tot += 1
                if alpha_at(px, w, h, x, y) >= ALPHA_OPAQUE:
                    n += 1
    return n / tot if tot else 0.0


def analyse(path):
    w, h, px = sb.decode_rgba(path)
    if (w, h) not in ((64, 64), (64, 32)):
        return None
    if h < 64:
        return None
    be, bv = density(px, w, h, BASE_RECTS)
    oe, ov = density(px, w, h, OUTER_RECTS)
    ae, av = density(px, w, h, BASE_RECTS + OUTER_RECTS)
    # 内层一定有像素（否则不成皮肤）；外层可能整层全透明 —— 那不是脏数据，
    # 而是「这个人穿的是纯内层皮肤」，必须留着，否则真人样本会被系统性筛掉。
    if bv == 0:
        return None
    return {
        'file': os.path.basename(path),
        'baseDensity': be / bv,
        'outerDensity': (oe / ov) if ov else None,
        'allDensity': (ae / av) if av else None,
        'baseCover': coverage(px, w, h, BASE_RECTS),
        'outerCover': coverage(px, w, h, OUTER_RECTS),
        'baseValid': bv,
        'outerValid': ov,
    }


def load(d, names=None):
    out = []
    bad = 0
    if not os.path.isdir(d):
        return out, 0
    for f in sorted(os.listdir(d)):
        if not f.endswith('.png') or (names is not None and f not in names):
            continue
        try:
            r = analyse(os.path.join(d, f))
        except Exception:
            bad += 1
            continue
        if r:
            out.append(r)
        else:
            bad += 1
    return out, bad


def report(rows, label):
    if not rows:
        print('%s: 无样本' % label)
        return None
    med = statistics.median
    with_outer = [x for x in rows if x['outerDensity'] is not None]
    all_rows = [x for x in rows if x['allDensity'] is not None]
    r = {
        'label': label,
        'n': len(rows),
        'nWithOuter': len(with_outer),
        'baseDensity': med(x['baseDensity'] for x in rows),
        'outerDensity': med(x['outerDensity'] for x in with_outer) if with_outer else None,
        'allDensity': med(x['allDensity'] for x in all_rows) if all_rows else None,
        'baseCover': med(x['baseCover'] for x in rows),
        'outerCover': med(x['outerCover'] for x in rows),
        'outerEmptyPct': (len(rows) - len(with_outer)) * 100.0 / len(rows),
    }
    print('%-16s n=%-3d 内层密度 %.3f（覆盖 %.0f%%） 外层密度 %.3f（覆盖 %.0f%%，'
          '整层空 %0.f%%） 合起来 %.3f'
          % (label, r['n'], r['baseDensity'], r['baseCover'] * 100,
             r['outerDensity'] or 0, r['outerCover'] * 100,
             r['outerEmptyPct'], r['allDensity'] or 0))
    return r


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--json')
    ap.add_argument('--assets', default='assets/builtin_skins')
    ap.add_argument('--namemc', default=r'D:\MCWorkshop\namemc_raw')
    ap.add_argument('--replacement-recipes', default='tools/replacement_recipes.json')
    ap.add_argument('--old-recipes',
                    default='tools/builtin_recipes.json,tools/demo_recipes.json,'
                            'tools/character_recipes.json')
    a = ap.parse_args()

    def names_of(spec):
        out = set()
        for p in spec.split(','):
            p = p.strip()
            if p and os.path.exists(p):
                for w in json.load(open(p, encoding='utf-8')):
                    f = w.get('file') or (w.get('recipe') or {}).get('file')
                    if f:
                        out.add(f)
        return out

    res = []
    for label, d, names in [
        ('自研-旧 96', a.assets, names_of(a.old_recipes)),
        ('自研-新 100', a.assets, names_of(a.replacement_recipes)),
        ('NameMC 真人', a.namemc, None),
    ]:
        rows, bad = load(d, names)
        if bad:
            print('   （%s 跳过 %d 个）' % (d, bad))
        res.append(report(rows, label))
    if a.json:
        json.dump([r for r in res if r], open(a.json, 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)
        print('已写入 %s' % a.json)


if __name__ == '__main__':
    main()
