"""解码 PNG 截图做像素统计（替代 drawImage：WebGL canvas 默认
preserveDrawingBuffer=false，2D drawImage 读到的是已清空的缓冲）。
用法：python tools/probe_png.py <png> [bg_hex]
输出 JSON：尺寸 / 前景占比 / 颜色种类 / 包围盒 / 宽高比。
"""
import sys, json, zlib, struct
from collections import Counter

def decode_png(path):
    d = open(path, 'rb').read()
    i, w, h, ct, idat = 8, None, None, None, b''
    while i < len(d):
        ln = struct.unpack('>I', d[i:i+4])[0]
        typ = d[i+4:i+8]
        data = d[i+8:i+8+ln]
        if typ == b'IHDR':
            w, h, bd, ct = struct.unpack('>IIBB', data[:10])
            assert bd == 8, 'only 8-bit supported'
        elif typ == b'IDAT':
            idat += data
        elif typ == b'IEND':
            break
        i += 12 + ln
    ch = {0: 1, 2: 3, 4: 2, 6: 4}[ct]
    raw = zlib.decompress(idat)
    stride = w * ch
    rows, prev, pos = [], bytearray(stride), 0
    for _ in range(h):
        f = raw[pos]; pos += 1
        line = bytearray(raw[pos:pos+stride]); pos += stride
        for x in range(stride):
            a = line[x-ch] if x >= ch else 0
            b = prev[x]
            c = prev[x-ch] if x >= ch else 0
            if f == 1:   line[x] = (line[x] + a) & 255
            elif f == 2: line[x] = (line[x] + b) & 255
            elif f == 3: line[x] = (line[x] + (a + b) // 2) & 255
            elif f == 4:
                pp = a + b - c
                pa, pb, pc = abs(pp-a), abs(pp-b), abs(pp-c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        rows.append(bytes(line)); prev = line
    return w, h, ch, rows

def main():
    path = sys.argv[1]
    bg = sys.argv[2] if len(sys.argv) > 2 else '1b1d24'
    br, bgc, bb = int(bg[0:2], 16), int(bg[2:4], 16), int(bg[4:6], 16)
    w, h, ch, rows = decode_png(path)
    tot = w * h
    cnt = Counter(); fg = 0
    minx, miny, maxx, maxy = 10**9, 10**9, -1, -1
    for y, line in enumerate(rows):
        for x in range(w):
            px = line[x*ch:(x+1)*ch]
            cnt[px] += 1
            r, g, b = px[0], px[1], px[2]
            if abs(r-br) <= 3 and abs(g-bgc) <= 3 and abs(b-bb) <= 3:
                continue
            fg += 1
            if x < minx: minx = x
            if x > maxx: maxx = x
            if y < miny: miny = y
            if y > maxy: maxy = y
    bw = (maxx - minx + 1) if maxx >= 0 else 0
    bh = (maxy - miny + 1) if maxy >= 0 else 0
    print(json.dumps({
        'file': path, 'w': w, 'h': h,
        'fg': fg, 'fgRatio': round(fg/tot, 4),
        'uniq': len(cnt),
        'bbox': [minx, miny, maxx, maxy] if maxx >= 0 else None,
        'bboxWH': [bw, bh],
        'aspect': round(bh/bw, 3) if bw else None,
        'bgRatio': round(cnt[bytes([br,bgc,bb])]/tot, 4),
        'top': [[list(k[:3]), v] for k, v in cnt.most_common(6)],
    }, ensure_ascii=False, indent=1))

main()
