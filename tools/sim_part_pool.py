"""用部件池模板合成皮肤，检查「整面拼贴」与「贴片带背景」两类实际效果。

不依赖 Flutter：按 skin_part_pool.dart 的 recolorPart/placePart 逻辑重实现。
输出：build/partpool_sim/*.png（64×64，另存 x8 放大）
"""
import json, os, sys, colorsys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import load_png

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
POOL = json.load(open(os.path.join(ROOT, 'assets', 'skin_part_pool.json'), encoding='utf-8'))
OUT = os.path.join(ROOT, 'build', 'partpool_sim')
os.makedirs(OUT, exist_ok=True)


def recolor(pixels, base_hsl, step=0.09):
    """base_hsl = (h_deg, s, l)；返回 [(r,g,b,a)]"""
    bh, bs, bl = base_hsl
    out = []
    for p in pixels:
        a = p['a']
        if a < 8:
            out.append((0, 0, 0, 0))
            continue
        h = ((bh + p['h']) % 360) / 360.0
        s = min(1.0, max(0.0, bs * p['s']))
        l = min(1.0, max(0.0, bl + p['l'] * step))
        r, g, b = colorsys.hls_to_rgb(h, l, s)
        out.append((round(r * 255), round(g * 255), round(b * 255), a))
    return out


def place(buf, px, w, h, ax, ay):
    for y in range(h):
        ty = ay + y
        if not (0 <= ty < 64):
            continue
        for x in range(w):
            tx = ax + x
            if not (0 <= tx < 64):
                continue
            i = y * w + x
            if px[i][3] < 8:
                continue
            buf[(ty * 64 + tx) * 4:(ty * 64 + tx) * 4 + 4] = bytes(px[i])


def base_of(part):
    b = part['base']
    return (b['h'], b['s'], b['l'] / 255.0)


def write_png(buf, name):
    from zlib import crc32
    import struct
    raw = b''
    for y in range(64):
        raw += b'\x00' + buf[y * 64 * 4:(y + 1) * 64 * 4]

    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', crc32(t + d) & 0xffffffff)

    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', 64, 64, 8, 6, 0, 0, 0))
           + chunk(b'IDAT', __import__('zlib').compress(raw))
           + chunk(b'IEND', b''))
    open(os.path.join(OUT, name), 'wb').write(png)
    # x8 放大
    big = bytearray()
    for y in range(64 * 8):
        big.append(0)
        row = (y // 8) * 64 * 4
        for x in range(64 * 8):
            o = row + (x // 8) * 4
            big += buf[o:o + 4]
    png2 = (b'\x89PNG\r\n\x1a\n'
            + chunk(b'IHDR', struct.pack('>IIBBBBB', 512, 512, 8, 6, 0, 0, 0))
            + chunk(b'IDAT', __import__('zlib').compress(bytes(big)))
            + chunk(b'IEND', b''))
    open(os.path.join(OUT, name.replace('.png', '_x8.png')), 'wb').write(png2)


def pick(cat, idx=0):
    return POOL['categories'][cat][idx]


# ---- A. 整面拼贴：头正 + 身正 + 臂正 + 腿正 + 头侧/头后 都用不同来源
buf = bytearray(64 * 64 * 4)
picks = {}
for cat, ax, ay, w, h in [
    ('headFace', 8, 8, 8, 8), ('headSide', 0, 8, 8, 8), ('headBack', 24, 8, 8, 8),
    ('bodyFront', 20, 20, 8, 12), ('bodyBack', 32, 20, 8, 12),
    ('armFront', 44, 20, 4, 12), ('legFront', 4, 20, 4, 12),
    ('leftArmFront', 36, 52, 4, 12), ('leftLegFront', 20, 52, 4, 12),
]:
    p = pick(cat, 3)
    picks[cat] = p.get('from')
    px = recolor(p['pixels'], base_of(p))
    place(buf, [tuple(x) for x in px], p['w'], p['h'], ax, ay)
write_png(buf, 'A_panel_mosaic.png')
print('A 来源皮肤:', json.dumps(picks, ensure_ascii=False, indent=1))

# ---- B. 贴片：把别人的 eye 贴到一张纯肤色头上，看是否带背景块
buf2 = bytearray(64 * 64 * 4)
skin = (0xE8, 0xBD, 0x93, 255)
for y in range(8, 16):
    for x in range(8, 16):
        o = (y * 64 + x) * 4
        buf2[o:o + 4] = bytes(skin)
eye = pick('eye', 7)
px = recolor(eye['pixels'], base_of(eye))
place(buf2, [tuple(x) for x in px], eye['w'], eye['h'], 8, 10)
write_png(buf2, 'B_eye_patch.png')
print('B eye 来源:', eye.get('from'))

# ---- C. 贴片：衣领贴到纯色身体
buf3 = bytearray(64 * 64 * 4)
for y in range(20, 32):
    for x in range(20, 28):
        o = (y * 64 + x) * 4
        buf3[o:o + 4] = bytes((46, 90, 60, 255))
col = pick('collar', 5)
px = recolor(col['pixels'], base_of(col))
place(buf3, [tuple(x) for x in px], col['w'], col['h'], 20, 20)
write_png(buf3, 'C_collar_patch.png')
print('C collar 来源:', col.get('from'))

# ---- D. 整面替换：把一张完整皮肤的 headFace 换到另一张上（撞脸演示）
s1 = load_png(os.path.join('D:/MCWorkshop/namemc_raw', 'be8b010e00dfaa1f.png'))
print('D done (仅记录来源)')
print('输出目录:', OUT)
