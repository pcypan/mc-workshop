"""生成「换浅色糊成白板」修复前后对照图。

用法：python tools/show_recolor_fix.py
输出 build/recolor_fix/{orig,old,new}.png + _x8 放大版。
皮肤：crimson-lancer（红衣服，l≈0.27）→ 目标亮橙 l=0.85。
"""
import os, sys, colorsys, math
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import load_png

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'build', 'recolor_fix')
os.makedirs(OUT, exist_ok=True)


def rgb_hsl(r, g, b):
    h, l, s = colorsys.rgb_to_hls(r / 255, g / 255, b / 255)
    return h * 360, s, l


def hsl_rgb(h, s, l):
    r, g, b = colorsys.hls_to_rgb(h / 360.0, l, s)
    return int(round(r * 255)), int(round(g * 255)), int(round(b * 255))


def is_neutral(h, s, l):
    return s < 0.12 or l < 0.06 or l > 0.94


def hue_gap(a, b):
    d = abs(a - b) % 360
    return 360 - d if d > 180 else d


def soft_lightness(v):
    hi, lo = 0.82, 0.18
    if v > hi:
        t = (v - hi) / (1.0 - hi)
        return hi + (1.0 - hi) * (1.0 - math.exp(-t))
    if v < lo:
        t = (lo - v) / lo
        return lo - lo * (1.0 - math.exp(-t))
    return v


def write_png(buf, name):
    from zlib import crc32
    import struct, zlib

    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', crc32(t + d) & 0xffffffff)

    raw = b''
    for y in range(64):
        raw += b'\x00' + bytes(buf[y * 64 * 4:(y + 1) * 64 * 4])
    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', 64, 64, 8, 6, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(raw))
           + chunk(b'IEND', b''))
    open(os.path.join(OUT, name), 'wb').write(png)

    scale = 8
    big = bytearray()
    for y in range(64 * scale):
        big.append(0)
        row = (y // scale) * 64 * 4
        for x in range(64 * scale):
            o = row + (x // scale) * 4
            big += bytes(buf[o:o + 4])
    png2 = (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', 512, 512, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(bytes(big)))
            + chunk(b'IEND', b''))
    open(os.path.join(OUT, name.replace('.png', '_x8.png')), 'wb').write(png2)


def find_dominant_red(px):
    best = None
    for i in range(0, len(px), 4):
        if px[i + 3] == 0:
            continue
        ph, ps, pl = rgb_hsl(px[i], px[i + 1], px[i + 2])
        if is_neutral(ph, ps, pl):
            continue
        warm = min(hue_gap(ph, 0), hue_gap(ph, 350))
        score = ps - warm / 90.0
        if best is None or score > best[0]:
            best = (score, ph, ps, pl)
    return best[1:]


def recolor(px, src, dst, mode):
    src_h, src_s, src_l = src
    dst_h, dst_s, dst_l = dst
    src_neutral = is_neutral(*src)
    picked = []
    for i in range(0, len(px), 4):
        if px[i + 3] == 0:
            continue
        ph, ps, pl = rgb_hsl(px[i], px[i + 1], px[i + 2])
        pn = is_neutral(ph, ps, pl)
        ok = (pn and abs(pl - src_l) <= 0.30) if src_neutral else (
            (not pn) and hue_gap(ph, src_h) <= 20 and abs(ps - src_s) <= 0.20)
        if ok:
            picked.append(i)

    offset = dst_l - src_l
    if mode == 'shift' and picked:
        mn = min(rgb_hsl(px[i], px[i + 1], px[i + 2])[2] - src_l for i in picked)
        mx = max(rgb_hsl(px[i], px[i + 1], px[i + 2])[2] - src_l for i in picked)
        if src_l + mx + offset > 0.98:
            offset = 0.98 - src_l - mx
        if src_l + mn + offset < 0.02:
            offset = 0.02 - src_l - mn

    out = bytearray(px)
    for i in picked:
        ph, ps, pl = rgb_hsl(px[i], px[i + 1], px[i + 2])
        raw = pl + offset
        nl = max(0.0, min(1.0, raw)) if mode == 'old' else soft_lightness(raw)
        nh = dst_h if src_neutral else (dst_h + (ph - src_h) * 0.25) % 360
        ns = dst_s if src_neutral else max(0.0, min(1.0, dst_s + (ps - src_s) * 0.30))
        r, g, b = hsl_rgb(nh, ns, nl)
        out[i], out[i + 1], out[i + 2] = r, g, b
    return out


src_png = os.path.join(ROOT, 'assets', 'builtin_skins', 'crimson-lancer.png')
w, h, px = load_png(src_png)
src = find_dominant_red(px)
target = (30.0, 1.0, 0.85)  # 亮橙

write_png(px, 'orig.png')
write_png(recolor(px, src, target, 'old'), 'old_clamp.png')
write_png(recolor(px, src, target, 'shift'), 'new_shift.png')

# 统计纯白比例，确认与测试口径一致
def white_ratio(buf):
    n = k = 0
    for i in range(0, len(buf), 4):
        if buf[i + 3] == 0:
            continue
        ph, ps, pl = rgb_hsl(buf[i], buf[i + 1], buf[i + 2])
        if not (ps < 0.12 or pl < 0.06 or pl > 0.94):
            n += 1
            if pl > 0.94:
                k += 1
    return k / max(n, 1)


print('源色: h%.0f s%.2f l%.2f' % src)
print('旧实现(硬 clamp) 彩色像素里近白占比: %.1f%%' % (white_ratio(recolor(px, src, target, 'old')) * 100))
print('新实现(整体位移) 彩色像素里近白占比: %.1f%%' % (white_ratio(recolor(px, src, target, 'shift')) * 100))
print('输出:', OUT)
