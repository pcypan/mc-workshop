"""按 UV 区域量「四级明度阶梯」，可直接和真人皮肤（NameMC）对比。

为什么要另写一个：`tools/ladder_audit.dart` 是从配方色名算的，只能看自研批次；
要判断「我们的阶梯是不是和人差一个量级」，必须用同一把尺子量两边的 PNG。

尺子（标准 64×64 皮肤 UV，只取正面，避免侧面受朝向光影响）：
    head   x 8..16   y 8..16     脸/头部正面
    body   x 20..28  y 20..32    躯干正面
    legs   x 4..8    y 20..28    右腿正面（大腿段）
    boots  x 4..8    y 28..32    右腿正面（靴段）

每块只统计不透明像素的平均亮度（0.299/0.587/0.114，与 skin_baseline 一致），
然后算三级相邻落差 head-body、body-legs、legs-boots。
落差为正 = 向下变暗，符合「四级阶梯」的设计意图。

用法：
    python tools/ladder_png_audit.py                       # 默认：assets 全量 + NameMC
    python tools/ladder_png_audit.py --json out.json
"""

import argparse
import json
import os
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import skin_baseline as sb  # noqa: E402  复用同一份 PNG 解码与亮度口径

REGIONS = {
    'head': (8, 8, 16, 16),
    'body': (20, 20, 28, 32),
    'legs': (4, 20, 8, 28),
    'boots': (4, 28, 8, 32),
}


def region_lum(w, h, px, rect):
    x0, y0, x1, y1 = rect
    if w < x1 or h < y1:
        return None
    tot = 0
    n = 0
    for y in range(y0, y1):
        base = y * w
        for x in range(x0, x1):
            c = px[base + x]
            a = c[3] if len(c) > 3 else 255
            if a < 128:
                continue
            tot += 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]
            n += 1
    return (tot / n / 255.0) if n else None


def skin_ladder(path):
    w, h, px = sb.decode_rgba(path)
    vals = {k: region_lum(w, h, px, r) for k, r in REGIONS.items()}
    if any(v is None for v in vals.values()):
        return None
    return {
        'file': os.path.basename(path),
        'lum': vals,
        'steps': [vals['head'] - vals['body'],
                  vals['body'] - vals['legs'],
                  vals['legs'] - vals['boots']],
    }


def summarize(rows, label):
    if not rows:
        print('%s: 无可用样本' % label)
        return None
    mins = [min(r['steps']) for r in rows]
    spreads = [r['lum']['head'] - r['lum']['boots'] for r in rows]
    mono = sum(1 for r in rows if all(s >= -0.02 for s in r['steps']))
    print('%-26s n=%3d  单调 %5.1f%%  最小台阶中位 %+.3f  总落差中位 %+.3f'
          % (label, len(rows), mono * 100.0 / len(rows),
             statistics.median(mins), statistics.median(spreads)))
    return {
        'label': label, 'n': len(rows),
        'monotonicPct': mono * 100.0 / len(rows),
        'minStepMedian': statistics.median(mins),
        'spreadMedian': statistics.median(spreads),
    }


def load_dir(d, names=None):
    out = []
    skipped = 0
    if not os.path.isdir(d):
        return out
    for f in sorted(os.listdir(d)):
        if not f.endswith('.png'):
            continue
        if names is not None and f not in names:
            continue
        try:
            r = skin_ladder(os.path.join(d, f))
        except Exception:
            # 目录里混着非 PNG（下载失败留下的 HTML）、隔行 PNG 等，跳过即可。
            skipped += 1
            continue
        if r:
            out.append(r)
        else:
            skipped += 1
    if skipped:
        print('   （%s 跳过 %d 个无法解析/尺寸不符的文件）' % (d, skipped))
    return out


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
            if not p or not os.path.exists(p):
                continue
            for w in json.load(open(p, encoding='utf-8')):
                f = w.get('file') or (w.get('recipe') or {}).get('file')
                if f:
                    out.add(f)
        return out

    rep = []
    rep.append(summarize(load_dir(a.assets, names_of(a.old_recipes)), '自研-旧 96'))
    rep.append(summarize(load_dir(a.assets, names_of(a.replacement_recipes)), '自研-新 100'))
    rep.append(summarize(load_dir(a.namemc), 'NameMC 真人'))
    if a.json:
        json.dump([r for r in rep if r], open(a.json, 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)
        print('已写入 %s' % a.json)


if __name__ == '__main__':
    main()
