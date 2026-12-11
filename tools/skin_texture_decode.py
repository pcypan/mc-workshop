# Minecraft 皮肤纹理解码 + 15 槽分析
#
# Minecraft 纹理是 64×64 PNG，常见 palette(indexed) bit depth 4 或 8，
# 也见过 RGBA。标准库 zlib 能解 IDAT，但 palette/bit-depth 必须自己展开。
#
# 为什么不用 PIL：本机 Python 环境不保证装 Pillow，而这些分析要长期复用，
# 自带解码器比依赖外部库稳。

import struct
import zlib


def load_png(path):
    """解码 PNG 为 (w, h, rgba bytearray)。支持 palette(1/2/4/8bit)、RGB、RGBA、灰度。"""
    d = open(path, 'rb').read()
    if d[:8] != b'\x89PNG\r\n\x1a\n':
        raise ValueError(f'{path}: 不是 PNG')

    pos = 8
    w = h = bd = ct = 0
    palette = []
    trns = b''
    idat = b''
    while pos < len(d):
        ln = struct.unpack('>I', d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        data = d[pos + 8:pos + 8 + ln]
        if typ == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', data[:10])
        elif typ == b'PLTE':
            palette = [tuple(data[i:i + 3]) for i in range(0, len(data), 3)]
        elif typ == b'tRNS':
            trns = data
        elif typ == b'IDAT':
            idat += data
        elif typ == b'IEND':
            break
        pos += 12 + ln

    raw = zlib.decompress(idat)

    # 每个像素的通道数
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ct]
    # 每像素位数
    bits_per_px = channels * bd
    # 每行字节数（含 filter byte）
    stride = (w * bits_per_px + 7) // 8
    bpp = max(1, bits_per_px // 8)  # filter 用的「字节每像素」

    out = bytearray(w * h * 4)
    prev = bytearray(stride)
    i = 0
    for y in range(h):
        f = raw[i]
        i += 1
        line = bytearray(raw[i:i + stride])
        i += stride
        if f == 1:      # Sub
            for x in range(bpp, stride):
                line[x] = (line[x] + line[x - bpp]) & 255
        elif f == 2:    # Up
            for x in range(stride):
                line[x] = (line[x] + prev[x]) & 255
        elif f == 3:    # Average
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                line[x] = (line[x] + ((a + prev[x]) >> 1)) & 255
        elif f == 4:    # Paeth
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                b = prev[x]
                c = prev[x - bpp] if x >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255

        # 把这一行解成 RGBA
        for x in range(w):
            if ct == 3:
                # palette：按 bit depth 取索引
                if bd == 8:
                    idx = line[x]
                elif bd == 4:
                    byte = line[x >> 1]
                    idx = (byte >> 4) if (x & 1) == 0 else (byte & 0x0F)
                elif bd == 2:
                    byte = line[x >> 2]
                    shift = (3 - (x & 3)) * 2
                    idx = (byte >> shift) & 0x03
                else:  # 1bit
                    byte = line[x >> 3]
                    shift = 7 - (x & 7)
                    idx = (byte >> shift) & 0x01
                if idx < len(palette):
                    r, g, b = palette[idx]
                else:
                    r = g = b = 0
                a = 255
                if idx < len(trns):
                    a = trns[idx]
            elif ct == 0:
                if bd == 8:
                    r = g = b = line[x]
                else:
                    byte = line[x >> 1]
                    r = g = b = ((byte >> 4) if (x & 1) == 0 else (byte & 0x0F)) * 17
                a = 255
            elif ct == 4:
                gv = line[x * 2]
                r = g = b = gv
                a = line[x * 2 + 1]
            elif ct == 2:
                r, g, b = line[x * 3:x * 3 + 3]
                a = 255
            else:  # ct == 6
                r, g, b, a = line[x * 4:x * 4 + 4]

            o = (y * w + x) * 4
            out[o] = r
            out[o + 1] = g
            out[o + 2] = b
            out[o + 3] = a
        prev = line
    return w, h, out


# —— 标准 Minecraft UV 分区（64×64 皮肤）——
# 每部件四面 [x, y, w, h]，第一面是正面。
SURFACES = {
    'head':     [[8, 8, 8, 8], [24, 8, 8, 8], [0, 8, 8, 8], [16, 8, 8, 8]],
    'body':     [[20, 20, 8, 12], [32, 20, 8, 12], [16, 20, 4, 12], [28, 20, 4, 12]],
    'rightArm': [[44, 20, 4, 12], [52, 20, 4, 12], [40, 20, 4, 12], [48, 20, 4, 12]],
    'leftArm':  [[36, 52, 4, 12], [44, 52, 4, 12], [32, 52, 4, 12], [40, 52, 4, 12]],
    'rightLeg': [[4, 20, 4, 12], [12, 20, 4, 12], [0, 20, 4, 12], [8, 20, 4, 12]],
    'leftLeg':  [[20, 52, 4, 12], [28, 52, 4, 12], [16, 52, 4, 12], [24, 52, 4, 12]],
}

# 叠加层（hat / jacket / sleeve / pants）的 UV 起点与尺寸
# hat:   头顶 (8,0) 起；jacket: (20,16) 起；sleeves: (40,16) 起；pants: (0,16) 起
OUTER_BLOCKS = {
    'hat':     [8, 0, 8, 8, 8],
    'jacket':  [20, 16, 8, 8, 12],
    'sleeves': [40, 16, 4, 4, 12],
    'pants':   [0, 16, 4, 4, 12],
}


def face_px(px, w, x0, y0, fw, fh):
    """取一个面的所有不透明像素 [(r,g,b,a)]。"""
    out = []
    for y in range(y0, y0 + fh):
        for x in range(x0, x0 + fw):
            o = (y * w + x) * 4
            a = px[o + 3]
            if a < 8:
                continue
            out.append((px[o], px[o + 1], px[o + 2], a))
    return out


def luminance(c):
    r, g, b = c[0], c[1], c[2]
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def is_transparent_at(px, w, x, y):
    o = (y * w + x) * 4
    return px[o + 3] < 8


def color_at(px, w, x, y):
    o = (y * w + x) * 4
    if px[o + 3] < 8:
        return None
    return (px[o], px[o + 1], px[o + 2])


if __name__ == '__main__':
    import sys
    w, h, px = load_png(sys.argv[1])
    print(f'{w}x{h}')
    for part, faces in SURFACES.items():
        cnt = sum(len(face_px(px, w, *f)) for f in faces)
        print(f'  {part:9s} 不透明像素 {cnt}')
