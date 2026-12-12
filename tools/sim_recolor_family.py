"""模拟 uv_paint_ops.recolorFamily，量化「智能换色」在深/亮目标色下的层次保留情况。

对比两种实现：
  clamp —— 旧版：newL = dst_l + (px_l - src_l) 后硬 clamp 到 [0,1]
  shift —— 新版：先量出这批像素的明度跨度，把整体偏移收进不越界的范围
"""
import os, sys, colorsys, statistics, json, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import load_png

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def rgb_hsl(r, g, b):
    h, l, s = colorsys.rgb_to_hls(r / 255, g / 255, b / 255)
    return h * 360, s, l


def is_neutral(h, s, l):
    return s < 0.12 or l < 0.06 or l > 0.94


def hue_gap(a, b):
    d = abs(a - b) % 360
    return 360 - d if d > 180 else d


def soft_lightness(v):
    """复刻 uv_paint_ops._softLightness（只做兜底）。"""
    hi, lo = 0.82, 0.18
    if v > hi:
        t = (v - hi) / (1.0 - hi)
        return hi + (1.0 - hi) * (1.0 - math.exp(-t))
    if v < lo:
        t = (lo - v) / lo
        return lo - lo * (1.0 - math.exp(-t))
    return v


def simulate(path, src_hsl, dst_hsl, mode='shift', tol_h=20, tol_s=0.20):
    w, h, px = load_png(path)
    src_h, src_s, src_l = src_hsl
    dst_h, dst_s, dst_l = dst_hsl
    src_neutral = is_neutral(src_h, src_s, src_l)

    picked = []
    for y in range(h):
        for x in range(w):
            o = (y * w + x) * 4
            if px[o + 3] == 0:
                continue
            ph, ps, pl = rgb_hsl(px[o], px[o + 1], px[o + 2])
            pn = is_neutral(ph, ps, pl)
            if src_neutral:
                ok = pn and abs(pl - src_l) <= 0.30
            else:
                ok = (not pn) and hue_gap(ph, src_h) <= tol_h and abs(ps - src_s) <= tol_s
            if ok:
                picked.append(pl)
    if not picked:
        return None

    if mode == 'shift':
        min_d = min(pl - src_l for pl in picked)
        max_d = max(pl - src_l for pl in picked)
        offset = dst_l - src_l
        if src_l + max_d + offset > 0.98:
            offset = 0.98 - src_l - max_d
        if src_l + min_d + offset < 0.02:
            offset = 0.02 - src_l - min_d
        after = [soft_lightness(pl + offset) for pl in picked]
        eff_mean_target = dst_l + offset
    else:
        after = [max(0.0, min(1.0, dst_l + (pl - src_l))) for pl in picked]
        eff_mean_target = dst_l

    flat = sum(1 for v in after if v > 0.995 or v < 0.005)
    return {
        'file': os.path.basename(path),
        'matched': len(picked),
        'flat_pct': round(flat / len(picked) * 100, 1),
        'std_before': round(statistics.pstdev(picked), 3),
        'std_after': round(statistics.pstdev(after), 3),
        'mean_before': round(statistics.mean(picked), 3),
        'mean_after': round(statistics.mean(after), 3),
        'target_l': dst_l,
        'effective_shift': round(eff_mean_target - src_l, 3),
    }


def find_dominant_red(path):
    """取该皮肤里最饱和的暖色（h 在 330..30）作为「红衣服」源色。"""
    w, h, px = load_png(path)
    best = None
    for y in range(h):
        for x in range(w):
            o = (y * w + x) * 4
            a = px[o + 3]
            if a == 0:
                continue
            ph, ps, pl = rgb_hsl(px[o], px[o + 1], px[o + 2])
            if is_neutral(ph, ps, pl):
                continue
            warm = min(hue_gap(ph, 0), hue_gap(ph, 350))
            score = ps - warm / 90.0
            if best is None or score > best[0]:
                best = (score, ph, ps, pl)
    return None if best is None else best[1:]


SKINS = [
    'assets/builtin_skins/crimson-lancer.png',
    'assets/builtin_skins/ember-sentinel.png',
    'assets/builtin_skins/scarlet-illusionist.png',
    'assets/builtin_skins/thunderbolt-vanguard.png',
    'assets/builtin_skins/ultraman-tiga.png',
]

rows_out = []
for rel in SKINS:
    p = os.path.join(ROOT, rel)
    if not os.path.exists(p):
        continue
    src = find_dominant_red(p)
    if not src:
        print('skip (no color)', rel)
        continue
    for name, dst in [('深蓝 l=0.20', (215, 1.0, 0.20)),
                      ('亮橙 l=0.85', (30, 1.0, 0.85)),
                      ('中蓝 l=0.50', (215, 1.0, 0.50))]:
        for mode in ('clamp', 'shift'):
            r = simulate(p, src, dst, mode=mode)
            if r:
                r['src'] = f'h{src[0]:.0f} s{src[1]:.2f} l{src[2]:.2f}'
                r['to'] = name
                r['mode'] = mode
                rows_out.append(r)

print(json.dumps(rows_out, ensure_ascii=False, indent=1))
