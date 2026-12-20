"""把 64x64 UV 拼成「正面视图」（纯标准库），用于肉眼判断裤子/外层观感。

正面取内层各面的 front，再把外层 front 按 alpha 叠上去：
  x0..4 右臂 | x4..12 躯干 | x12..16 左臂
  y0..8 头 | y8..20 躯干 | y20..32 腿
用法：python tools/probes/frontview.py <A目录> <B目录> <输出png> [条数] [每行对数] [倍数]
每对 = 旧 | 新。
"""
import sys, os, glob, struct, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

# (源块, 面, 画布 x, 画布 y)
BASE = [
    ((0, 0, 8, 8, 8), 'front', 4, 0),     # 头
    ((16, 16, 8, 4, 12), 'front', 4, 8),  # 躯干
    ((40, 16, 4, 4, 12), 'front', 0, 8),  # 右臂
    ((32, 48, 4, 4, 12), 'front', 12, 8), # 左臂
    ((0, 16, 4, 4, 12), 'front', 4, 20),  # 右腿
    ((16, 48, 4, 4, 12), 'front', 8, 20), # 左腿
]
OUTER = [
    ((32, 0, 8, 8, 8), 'front', 4, 0),
    ((16, 32, 8, 4, 12), 'front', 4, 8),
    ((40, 32, 4, 4, 12), 'front', 0, 8),
    ((48, 48, 4, 4, 12), 'front', 12, 8),
    ((0, 32, 4, 4, 12), 'front', 4, 20),
    ((0, 48, 4, 4, 12), 'front', 8, 20),
]
W, H = 16, 32


def write_png(path, w, h, rows):
    raw = b''.join(b'\x00' + bytes(v for px in r for v in px) for r in rows)

    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data
                + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF))
    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))
    open(path, 'wb').write(png)


def front(s):
    buf = [[None] * W for _ in range(H)]
    for blk, face, ox, oy in BASE:
        r = A.face_rect(blk, face)
        for j in range(r[3]):
            for i in range(r[2]):
                c = s.at(r[0] + i, r[1] + j)
                if c[3] >= 128:
                    buf[oy + j][ox + i] = c
    for blk, face, ox, oy in OUTER:
        r = A.face_rect(blk, face)
        for j in range(r[3]):
            for i in range(r[2]):
                c = s.at(r[0] + i, r[1] + j)
                if c[3] >= 128:
                    buf[oy + j][ox + i] = c
    return buf


def legop(s):
    n = 0
    for blk in ((0, 32, 4, 4, 12), (0, 48, 4, 4, 12)):
        for face in ('right', 'front', 'left', 'back'):
            for c, _x, _y in s.rect(A.face_rect(blk, face)):
                if c[3] >= 128:
                    n += 1
    return n


def main():
    a_dir, b_dir, out = sys.argv[1], sys.argv[2], sys.argv[3]
    cells = int(sys.argv[4]) if len(sys.argv) > 4 else 6
    cols = int(sys.argv[5]) if len(sys.argv) > 5 else 3
    scale = int(sys.argv[6]) if len(sys.argv) > 6 else 10

    cand = []
    for p in sorted(glob.glob(os.path.join(a_dir, '*.png'))):
        n = os.path.basename(p)
        if '_cape' in n:
            continue
        q = os.path.join(b_dir, n)
        if not os.path.exists(q):
            continue
        cand.append((-abs(legop(A.Skin(p)) - legop(A.Skin(q))), n))
    cand.sort()
    names = [n for _d, n in cand[:cells]]

    cellw, cellh = W * scale * 2 + 6, H * scale
    gap, pad = 10, 12
    rows_n = (len(names) + cols - 1) // cols
    w = pad * 2 + cols * cellw + (cols - 1) * gap
    h = pad * 2 + rows_n * cellh + (rows_n - 1) * gap
    canvas = [[(150, 150, 150)] * w for _ in range(h)]

    for idx, n in enumerate(names):
        cx = pad + (idx % cols) * (cellw + gap)
        cy = pad + (idx // cols) * (cellh + gap)
        for k, d in enumerate((a_dir, b_dir)):
            buf = front(A.Skin(os.path.join(d, n)))
            ox = cx + k * (W * scale + 6)
            for y in range(H):
                for x in range(W):
                    c = buf[y][x]
                    col = (c[0], c[1], c[2]) if c else (150, 150, 150)
                    for dy in range(scale):
                        row = canvas[cy + y * scale + dy]
                        for dx in range(scale):
                            row[ox + x * scale + dx] = col
    write_png(out, w, h, canvas)
    print('写出 %s  %d 条  %dx%d  %s' % (out, len(names), w, h, ','.join(names)))


main()
