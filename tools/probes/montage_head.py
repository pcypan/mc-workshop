"""只裁头部 UV 块做放大对比（纯标准库）。

用法：python tools/probes/montage_head.py <A目录> <B目录> <输出png> [条数] [放大倍数]

头部 UV：top(8,0) bottom(16,0) right(0,8) front(8,8) left(16,8) back(24,8)
裁 x0..32 / y0..16（含 top、bottom 两行与四个侧面）。
"""
import sys, os, glob, struct, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

CW, CH = 32, 16
X0 = 32  # 外层头（hat 层）从 x=32 开始，0..31 是内层头


def write_png(path, w, h, rgb_rows):
    raw = b''.join(b'\x00' + bytes(v for px in r for v in px) for r in rgb_rows)
    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data
                + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF))
    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(raw, 9))
           + chunk(b'IEND', b''))
    with open(path, 'wb') as f:
        f.write(png)


def main():
    a_dir, b_dir, out = sys.argv[1], sys.argv[2], sys.argv[3]
    limit = int(sys.argv[4]) if len(sys.argv) > 4 else 6
    scale = int(sys.argv[5]) if len(sys.argv) > 5 else 14

    names = []
    for p in sorted(glob.glob(os.path.join(a_dir, '*.png'))):
        n = os.path.basename(p)
        if '_cape' in n:
            continue
        if os.path.exists(os.path.join(b_dir, n)):
            names.append(n)
    names = names[:limit]

    cellw, cellh = CW * scale, CH * scale
    gap = 10
    w = cellw * 2 + gap * 3
    h = len(names) * (cellh + gap) + gap
    canvas = [[(150, 150, 150)] * w for _ in range(h)]

    for idx, n in enumerate(names):
        cy = gap + idx * (cellh + gap)
        for k, d in enumerate((a_dir, b_dir)):
            s = A.Skin(os.path.join(d, n))
            ox = gap + k * (cellw + gap)
            for y in range(CH):
                for x in range(CW):
                    c = s.at(X0 + x, y)
                    col = (c[0], c[1], c[2]) if c[3] >= 128 else (150, 150, 150)
                    for dy in range(scale):
                        row = canvas[cy + y * scale + dy]
                        for dx in range(scale):
                            row[ox + x * scale + dx] = col
    write_png(out, w, h, canvas)
    print('写出 %s  %d 条  %dx%d' % (out, len(names), w, h))


main()
