"""把两批皮肤并排拼成一张对比图（纯标准库，无 Pillow）。

用法：python tools/probes/montage.py <A目录> <B目录> <输出png> [每行条数] [放大倍数]

按文件名对齐 A/B 两批的同名皮肤，左右并排，最近邻放大。
"""
import sys, os, glob, struct, zlib

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A


def write_png(path, w, h, rgb_rows):
    raw = b''.join(b'\x00' + bytes(v for px in r for v in px) for r in rgb_rows)
    def chunk(tag, data):
        c = struct.pack('>I', len(data)) + tag + data
        return c + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF)
    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(raw, 9))
           + chunk(b'IEND', b''))
    with open(path, 'wb') as f:
        f.write(png)


def main():
    a_dir, b_dir, out = sys.argv[1], sys.argv[2], sys.argv[3]
    cols = int(sys.argv[4]) if len(sys.argv) > 4 else 5
    scale = int(sys.argv[5]) if len(sys.argv) > 5 else 3

    names = []
    for p in sorted(glob.glob(os.path.join(a_dir, '*.png'))):
        n = os.path.basename(p)
        if '_cape' in n:
            continue
        if os.path.exists(os.path.join(b_dir, n)):
            names.append(n)
    cell = 64 * scale
    gap = 6
    w = cols * (cell * 2 + gap) + gap
    rows = (len(names) + cols - 1) // cols
    h = rows * (cell + gap) + gap
    canvas = [[(28, 28, 32)] * w for _ in range(h)]

    for idx, n in enumerate(names):
        cx = gap + (idx % cols) * (cell * 2 + gap)
        cy = gap + (idx // cols) * (cell + gap)
        for k, d in enumerate((a_dir, b_dir)):
            s = A.Skin(os.path.join(d, n))
            ox = cx + k * cell
            for y in range(64):
                for x in range(64):
                    c = s.at(x, y)
                    if c[3] < 128:
                        continue
                    col = (c[0], c[1], c[2])
                    for dy in range(scale):
                        row = canvas[cy + y * scale + dy]
                        for dx in range(scale):
                            row[ox + x * scale + dx] = col
    write_png(out, w, h, canvas)
    print('写出 %s  %d 张  %dx%d' % (out, len(names), w, h))


main()
