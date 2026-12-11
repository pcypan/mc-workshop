# 从 588 张真实 NameMC 皮肤挖"高辨识度小件"，生成可重着色的部件池 JSON。
#
# 三类小件（第一版，实测有足够样本，见 skin_part_feasibility 的结果）：
#   eye     8×4  头部正面眼睛带 (8,10)
#   collar  8×3  躯干正面最上三行 (20,20)
#   hem     8×3  躯干正面最下三行 (20,29)
#
# ## 部件为什么存"模板"而不是死 RGB
# 重着色的前提是保留结构（眼睛的高光/瞳孔/描边三档不能糊成一片），所以每个像素
# 存的是相对信息：
#   l  = 该像素明度相对本部件主明度的档位 (-2..+2)
#   h  = 相对主色相的偏移 (度，钳到 -180..180)，中性色记 0
#   s  = 相对主饱和度的比例 (0..2)
#   a  = alpha（0=透明，部件可带镂空）
# 应用时给一个目标基色，逐像素 base.hsl + 偏移即可还原层次，再整体换色也不散架。
#
# ## 去重
# 真实皮肤里眼睛/衣领高度雷同（大量默认 Steve 派生），用模板量化后取签名去重，
# 同签名保留"对比度最高"的那份作为代表——辨识度强的优先。
#
# 输出 assets/skin_part_pool.json。bake 后由 lib/core/skin_part_pool.dart 读取。

import json
import os
import sys
import colorsys
import collections

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import load_png, luminance

RAW = 'D:/MCWorkshop/namemc_raw'
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                   '..', 'assets', 'skin_part_pool.json')

REGIONS = {
    'eye':    (8, 10, 8, 4),
    'collar': (20, 20, 8, 3),
    'hem':    (20, 29, 8, 3),
}
MAX_PER_CATEGORY = 24   # 每类保留多少份代表，控制资产体积
MIN_OPAQUE = 4
MIN_COLORS = 2
MIN_LUMA_SPREAD = 12


def rgb_hsl(r, g, b):
    h, l, s = colorsys.rgb_to_hls(r / 255.0, g / 255.0, b / 255.0)
    return h * 360.0, s, l * 255.0


def hue_delta(a, b):
    d = (a - b + 180) % 360 - 180
    return d


def quant(v, step):
    return int(round(v / step)) * step


def extract(px, box):
    """返回 (模板 list, 主色 hsl, 质量分) 或 None。"""
    x0, y0, w, h = box
    cells = []
    opaque_colors = []
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            o = (y * 64 + x) * 4
            r, g, b, a = px[o], px[o + 1], px[o + 2], px[o + 3]
            if a < 8:
                cells.append((0, 0, 0, 0, 0))
                continue
            hh, ss, ll = rgb_hsl(r, g, b)
            cells.append((hh, ss, ll, a, luminance((r, g, b))))
            opaque_colors.append((r, g, b, hh, ss, ll))

    if len(opaque_colors) < MIN_OPAQUE:
        return None
    uniq = len(set((c[0], c[1], c[2]) for c in opaque_colors))
    if uniq < MIN_COLORS:
        return None
    luma = [luminance((c[0], c[1], c[2])) for c in opaque_colors]
    if max(luma) - min(luma) < MIN_LUMA_SPREAD:
        return None

    # 主色 = 不透明像素里出现最多的色相族 + 中位明度/饱和
    hues = [c[3] for c in opaque_colors if c[4] >= 0.12]
    base_h = quant(collections.Counter(int(h // 20) * 20 for h in hues).most_common(1)[0][0] + 10
                   if hues else 0, 10) % 360
    base_s = sorted(c[4] for c in opaque_colors)[len(opaque_colors) // 2]
    base_l = sorted(c[5] for c in opaque_colors)[len(opaque_colors) // 2]

    tpl = []
    for hh, ss, ll, a, lum in cells:
        if a < 8:
            tpl.append({'a': 0, 'l': 0, 'h': 0, 's': 0})
            continue
        # 明度档：相对中位明度，22 为一档
        li = max(-2, min(2, int(round((ll - base_l) / 22))))
        # 色相偏移只有饱和够高才有意义
        hi = quant(hue_delta(hh, base_h), 15) if ss >= 0.12 else 0
        si = max(0, min(2, int(round(ss / max(base_s, 0.15)))))
        tpl.append({'a': 255 if a >= 128 else a, 'l': li, 'h': int(hi), 's': si})

    score = (max(luma) - min(luma)) + uniq * 4
    return tpl, {'h': base_h, 's': round(base_s, 3), 'l': round(base_l, 1)}, score


def signature(tpl):
    # 只按"骨架"去重：明度档 + 透明，不看色相/饱和。
    # 真实皮肤里同一款眼睛换了发色/肤色会被算成不同模板，合并掉才能让池子
    # 覆盖更多"结构不同"的款式，而不是塞满 24 份结构雷同的配色。
    return json.dumps([[c['a'] > 8, c['l']] for c in tpl], separators=(',', ':'))


def quality(tpl):
    """结构分：明度档越丰富、左右越对称越高（好部件的特征）。"""
    cells = tpl
    w = REGIONS['eye'][2]  # 三类都是 8 宽
    levels = set(c['l'] for c in cells if c['a'] > 8)
    h = len(levels)
    sym = 0
    total = 0
    for y in range(len(cells) // w):
        row = cells[y * w:(y + 1) * w]
        for x in range(w // 2):
            a, b = row[x], row[w - 1 - x]
            if a['a'] > 8 or b['a'] > 8:
                total += 1
                if a['l'] == b['l'] and (a['a'] > 8) == (b['a'] > 8):
                    sym += 1
    return h * 10 + (sym / max(total, 1)) * 20


def main():
    files = sorted(f for f in os.listdir(RAW) if f.endswith('.png'))
    print(f'样本 {len(files)} 张')
    pool = {'version': 1, 'source': 'NameMC real skins', 'categories': {}}
    for cat, box in REGIONS.items():
        best = {}
        seen = 0
        for fn in files:
            try:
                w, h, px = load_png(os.path.join(RAW, fn))
            except Exception:
                continue
            if w != 64 or h != 64:
                continue
            got = extract(px, box)
            if got is None:
                continue
            seen += 1
            tpl, base, _ = got
            sig = signature(tpl)
            score = quality(tpl)
            old = best.get(sig)
            if old is None or score > old['score']:
                best[sig] = {
                    'id': f'{cat}_{len(best):03d}',
                    'category': cat,
                    'w': box[2],
                    'h': box[3],
                    'base': base,
                    'score': score,
                    'pixels': tpl,
                    'from': fn,
                }
        ranked = sorted(best.values(), key=lambda p: -p['score'])[:MAX_PER_CATEGORY]
        for p in ranked:
            p.pop('score', None)
        pool['categories'][cat] = ranked
        print(f'  {cat}: 有 {seen} 张合格, 去重 {len(best)} 种, 保留 {len(ranked)} 份')

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, 'w', encoding='utf-8') as f:
        json.dump(pool, f, ensure_ascii=False, separators=(',', ':'))
    size = os.path.getsize(OUT)
    print(f'写出 {os.path.relpath(OUT)}: {size} 字节')


if __name__ == '__main__':
    main()
