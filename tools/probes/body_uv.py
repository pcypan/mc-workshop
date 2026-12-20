"""躯干外层 UV 放大对比：每条皮肤上排 = A(旧)，下排 = B(新)。

每排 4 个面：躯干 right/front/left/back，
每面 8x12 像素，灰 = 该格没有外层像素。

用法：python tools/probes/body_uv.py <A目录> <B目录> <输出png> [条数] [每行条数] [倍数]
"""
import sys, os, glob, struct, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

BLOCKS = ((16, 32, 8, 4, 12),)
FACES = ('right', 'front', 'left', 'back')
GREY = (205, 205, 205)
SPLIT = (90, 90, 90)


def write_png(path, w, h, rows):
    raw = b''.join(b'\x00' + bytes(v for px in r for v in px) for r in rows)

    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data
                + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF))
    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))
    open(path, 'wb').write(png)


def armpx(s):
    n = 0
    for blk in BLOCKS:
        for face in FACES:
            for c, _x, _y in s.rect(A.face_rect(blk, face)):
                if c[3] >= 128:
                    n += 1
    return n


def strip(s):
    """8 个面横向拼成一条 32x12 的 color 网格。"""
    grid = [[GREY] * 32 for _ in range(12)]
    ox = 0
    for blk in BLOCKS:
        for face in FACES:
            r = A.face_rect(blk, face)
            for j in range(r[3]):
                for i in range(r[2]):
                    c = s.at(r[0] + i, r[1] + j)
                    if c[3] >= 128:
                        grid[j][ox + i] = (c[0], c[1], c[2])
            ox += r[2]
    return grid


def main():
    a_dir, b_dir, out = sys.argv[1], sys.argv[2], sys.argv[3]
    cells = int(sys.argv[4]) if len(sys.argv) > 4 else 8
    cols = int(sys.argv[5]) if len(sys.argv) > 5 else 4
    scale = int(sys.argv[6]) if len(sys.argv) > 6 else 9

    cand = []
    for p in sorted(glob.glob(os.path.join(a_dir, '*.png'))):
        n = os.path.basename(p)
        if '_cape' in n:
            continue
        q = os.path.join(b_dir, n)
        if os.path.exists(q):
            cand.append((armpx(A.Skin(q)), n))
    cand.sort()
    if len(cand) > cells:
        step = (len(cand) - 1) / float(cells - 1)
        names = [cand[min(len(cand) - 1, int(round(i * step)))][1] for i in range(cells)]
    else:
        names = [n for _v, n in cand]

    cellw, cellh = 32 * scale, (12 * 2 + 3) * scale
    gap, pad = 12, 14
    rows_n = (len(names) + cols - 1) // cols
    w = pad * 2 + cols * cellw + (cols - 1) * gap
    h = pad * 2 + rows_n * cellh + (rows_n - 1) * gap
    canvas = [[(255, 255, 255)] * w for _ in range(h)]

    for idx, n in enumerate(names):
        cx = pad + (idx % cols) * (cellw + gap)
        cy = pad + (idx // cols) * (cellh + gap)
        for k, d in enumerate((a_dir, b_dir)):
            grid = strip(A.Skin(os.path.join(d, n)))
            oy = cy + k * (12 + 3) * scale
            for y in range(12):
                for x in range(32):
                    col = grid[y][x]
                    for dy in range(scale):
                        row = canvas[oy + y * scale + dy]
                        for dx in range(scale):
                            row[cx + x * scale + dx] = col
        # 四个面之间的竖分隔（只画在带子内部，不画进中间的白缝）
        for k in range(2):
            oy = cy + k * (12 + 3) * scale
            for face_i in (1, 2, 3):
                for y in range(12 * scale):
                    for dx in range(max(1, scale // 5)):
                        canvas[oy + y][cx + face_i * 8 * scale + dx] = SPLIT
    write_png(out, w, h, canvas)
    print('写出 %s  %d 条  %dx%d' % (out, len(names), w, h))
    print('样本：' + ', '.join(names))


main()


