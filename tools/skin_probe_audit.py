#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""64x64 皮肤的量化评估器：把「像不像一件成品皮肤」拆成可复现的数字。

用途：给两批皮肤（程序配方画的 / 模型直出的 / 社区真人做的）算同一套指标，
在同一把尺子上对比。不做审美判断，只回答「硬约束有没有守、层次有没有做」。

指标（全部按 64x64 标准 1.8 UV 布局算）：
  1. 格式：尺寸、alpha 是否二值（0/255）、不透明覆盖率
  2. 色数：不透明像素里的精确色数 + 按 RGB 距离 16 合并后的「视觉色数」
  3. 边缘密度：只统计 3x3 邻域全不透明的格（避开岛与岛之间的透明边界）
  4. 明度阶梯：头 / 身 / 四肢 / 靴的平均亮度，以及相邻两级的差值
  5. 左右镜像：右臂 vs 左臂、右腿 vs 左腿的正面对称一致率
  6. 逐面平色：六部位正背面各自的色数与最大单色占比，报最差的一面
  7. 外层：overlay 层不透明像素占比（0 = 没有第二层）
  8. 脸：眼睛带（第 11-12 行）对比度、嘴行是否与颊行不同

用法：
    python tools/skin_probe_audit.py --batch real=D:\\MCWorkshop\\_skin_before_50_214509
    python tools/skin_probe_audit.py --batch prog=D:\\MCWorkshop\\userdata\\skins --batch model=build\\probe
    python tools/skin_probe_audit.py build\\probe\\a.png build\\probe\\b.png --json out.json

只依赖标准库（本机托管 Python 装不了 Pillow），自带非隔行 PNG 解码。
"""
import argparse
import json
import math
import statistics
import struct
import sys
import zlib
from pathlib import Path


# ---------------------------------------------------------------- PNG 解码

def decode_png(path):
    """解成 (w, h, [(r,g,b,a), ...])。支持 8/16 位、灰度/RGB/调色板/带 alpha，不支持隔行。"""
    d = Path(path).read_bytes()
    if d[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("不是 PNG: %s" % path)
    pos = 8
    w = h = bitd = colt = 0
    idat = b""
    plte = b""
    trns = b""
    while pos < len(d):
        ln = struct.unpack(">I", d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        chunk = d[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            w, h, bitd, colt, _c, _f, inter = struct.unpack(">IIBBBBB", chunk[:13])
            if inter != 0:
                raise ValueError("不支持隔行 PNG")
        elif typ == b"PLTE":
            plte = chunk
        elif typ == b"tRNS":
            trns = chunk
        elif typ == b"IDAT":
            idat += chunk
        elif typ == b"IEND":
            break
        pos += 12 + ln

    raw = zlib.decompress(idat)
    nch = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[colt]
    bpp = max(1, (bitd * nch + 7) // 8)
    stride = (w * bitd * nch + 7) // 8
    out = []
    prev = bytearray(stride)
    p = 0
    for _y in range(h):
        ft = raw[p]
        p += 1
        line = bytearray(raw[p:p + stride])
        p += stride
        if ft == 1:
            for i in range(bpp, stride):
                line[i] = (line[i] + line[i - bpp]) & 0xFF
        elif ft == 2:
            for i in range(stride):
                line[i] = (line[i] + prev[i]) & 0xFF
        elif ft == 3:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                line[i] = (line[i] + ((a + prev[i]) >> 1)) & 0xFF
        elif ft == 4:
            for i in range(stride):
                a = line[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 0xFF
        prev = line
        out.append(_row_pixels(line, w, bitd, colt, plte, trns))

    px = [p for row in out for p in row]
    return w, h, px


def _samples(line, bitd, n):
    """取出一行里的 n 个样本值（16 位取高字节；1/2/4 位按位拆包）。"""
    if bitd == 8:
        return list(line[:n])
    if bitd == 16:
        return [line[i * 2] for i in range(n)]
    per = 8 // bitd
    mask = (1 << bitd) - 1
    out = []
    for i in range(n):
        byte = line[i // per] if i // per < len(line) else 0
        shift = 8 - bitd * (i % per + 1)
        out.append((byte >> shift) & mask)
    return out


def _row_pixels(line, w, bitd, colt, plte, trns):
    px = []
    scale = 255 // ((1 << bitd) - 1) if bitd < 8 else 1
    n = w * {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[colt]
    vals = _samples(line, bitd, n)
    for x in range(w):
        if colt == 3:
            idx = vals[x]
            if idx * 3 + 2 >= len(plte):
                px.append((0, 0, 0, 0))
                continue
            r, g, b = plte[idx * 3], plte[idx * 3 + 1], plte[idx * 3 + 2]
            a = trns[idx] if idx < len(trns) else 255
        elif colt in (0, 4):
            v = vals[x * (1 if colt == 0 else 2)] * scale
            r = g = b = v
            a = vals[x * 2 + 1] if colt == 4 else 255
        else:
            per = 3 if colt == 2 else 4
            o = x * per
            r, g, b = vals[o], vals[o + 1], vals[o + 2]
            a = vals[o + 3] if colt == 6 else 255
        px.append((r, g, b, a))
    return px


# ---------------------------------------------------------------- UV 布局
# 与 lib/core/skin_uv_layout.dart 同源：块起点 (x, y, w, d, h)，六面由公式推导。
BASE_BLOCKS = {
    'head': (0, 0, 8, 8, 8),
    'body': (16, 16, 8, 4, 12),
    'rightArm': (40, 16, 4, 4, 12),
    'leftArm': (32, 48, 4, 4, 12),
    'rightLeg': (0, 16, 4, 4, 12),
    'leftLeg': (16, 48, 4, 4, 12),
}
OUTER_BLOCKS = {
    'head': (32, 0, 8, 8, 8),
    'body': (16, 32, 8, 4, 12),
    'rightArm': (40, 32, 4, 4, 12),
    'leftArm': (48, 48, 4, 4, 12),
    'rightLeg': (0, 32, 4, 4, 12),
    'leftLeg': (0, 48, 4, 4, 12),
}
FACES = ('top', 'bottom', 'right', 'front', 'left', 'back')


def face_rect(block, face):
    x, y, w, d, h = block
    if face == 'top':
        return x + d, y, w, d
    if face == 'bottom':
        return x + d + w, y, w, d
    if face == 'right':
        return x, y + d, d, h
    if face == 'front':
        return x + d, y + d, w, h
    if face == 'left':
        return x + d + w, y + d, d, h
    return x + 2 * d + w, y + d, w, h


# ---------------------------------------------------------------- 指标

def lum(c):
    return (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) / 255.0


class Skin(object):
    def __init__(self, path):
        self.path = str(path)
        self.w, self.h, self.px = decode_png(path)

    def at(self, x, y):
        if 0 <= x < self.w and 0 <= y < self.h:
            return self.px[y * self.w + x]
        return (0, 0, 0, 0)

    def opaque(self, x, y):
        return self.at(x, y)[3] >= 128

    def rect(self, r):
        x, y, w, h = r
        return [(self.at(x + i, y + j), x + i, y + j)
                for j in range(h) for i in range(w)]


def analyze(path):
    s = Skin(path)
    n = s.w * s.h
    op = [p for p in s.px if p[3] >= 128]
    m = {}

    m['w'], m['h'] = s.w, s.h
    m['size_ok'] = (s.w, s.h) in ((64, 64), (64, 32))
    m['partial_alpha'] = round(sum(1 for p in s.px if 0 < p[3] < 255) / float(n), 4)
    m['coverage'] = round(len(op) / float(n), 4)

    # 色数
    rgb = [(p[0], p[1], p[2]) for p in op]
    exact = len(set(rgb))
    uniq = {}
    for c in rgb:
        uniq[c] = uniq.get(c, 0) + 1
    kept = []
    for c, _cnt in sorted(uniq.items(), key=lambda kv: -kv[1]):
        if all(_dist2(c, k) >= 16 * 16 for k in kept):
            kept.append(c)
    m['colors_exact'] = exact
    m['colors_visual'] = len(kept)

    # 边缘密度：3x3 全不透明的格
    edge_hits = 0
    edge_total = 0
    for y in range(1, s.h - 1):
        for x in range(1, s.w - 1):
            if not all(s.opaque(x + dx, y + dy) for dx in (-1, 0, 1) for dy in (-1, 0, 1)):
                continue
            edge_total += 1
            gx = (lum(s.at(x - 1, y - 1)) + 2 * lum(s.at(x - 1, y)) + lum(s.at(x - 1, y + 1))
                  - lum(s.at(x + 1, y - 1)) - 2 * lum(s.at(x + 1, y)) - lum(s.at(x + 1, y + 1)))
            gy = (lum(s.at(x - 1, y - 1)) + 2 * lum(s.at(x, y - 1)) + lum(s.at(x + 1, y - 1))
                  - lum(s.at(x - 1, y + 1)) - 2 * lum(s.at(x, y + 1)) - lum(s.at(x + 1, y + 1)))
            if math.hypot(gx, gy) / 4.0 > 0.08:
                edge_hits += 1
    m['edge_density'] = round(edge_hits / float(edge_total), 4) if edge_total else 0.0

    # 明度阶梯（只看正面，按不透明像素求均值）
    def mean_lum(rect):
        vals = [lum(c) for c, _x, _y in s.rect(rect) if c[3] >= 128]
        return round(statistics.mean(vals), 3) if vals else None

    head = mean_lum(face_rect(BASE_BLOCKS['head'], 'front'))
    body = mean_lum(face_rect(BASE_BLOCKS['body'], 'front'))
    arms = [v for v in (mean_lum(face_rect(BASE_BLOCKS['rightArm'], 'front')),
                        mean_lum(face_rect(BASE_BLOCKS['leftArm'], 'front'))) if v is not None]
    legs = [v for v in (mean_lum(face_rect(BASE_BLOCKS['rightLeg'], 'front')),
                        mean_lum(face_rect(BASE_BLOCKS['leftLeg'], 'front'))) if v is not None]
    limb = round(statistics.mean(arms + legs), 3) if (arms or legs) else None
    m['lum_head'], m['lum_body'], m['lum_limb'] = head, body, limb
    m['d_head_body'] = round(head - body, 3) if (head is not None and body is not None) else None
    m['d_body_limb'] = round(body - limb, 3) if (body is not None and limb is not None) else None

    # 左右镜像一致率
    def mirror_match(part_r, part_l):
        rr = face_rect(BASE_BLOCKS[part_r], 'front')
        lr = face_rect(BASE_BLOCKS[part_l], 'front')
        w_, h_ = rr[2], rr[3]
        same = tot = 0
        for j in range(h_):
            for i in range(w_):
                ca = s.at(rr[0] + i, rr[1] + j)
                cb = s.at(lr[0] + (w_ - 1 - i), lr[1] + j)
                if ca[3] < 128 and cb[3] < 128:
                    continue
                tot += 1
                if ca[3] >= 128 and cb[3] >= 128 and _dist2(ca[:3], cb[:3]) <= 24 * 24:
                    same += 1
        return round(same / float(tot), 3) if tot else None

    m['mirror_arm'] = mirror_match('rightArm', 'leftArm')
    m['mirror_leg'] = mirror_match('rightLeg', 'leftLeg')

    # 逐面平色（六部位正背面里最差的一面）
    worst = None
    for part, blk in BASE_BLOCKS.items():
        for face in ('front', 'back'):
            cells = [c for c, _x, _y in s.rect(face_rect(blk, face)) if c[3] >= 128]
            if not cells:
                continue
            cnt = {}
            for c in cells:
                k = (c[0], c[1], c[2])
                cnt[k] = cnt.get(k, 0) + 1
            top = max(cnt.values()) / float(len(cells))
            rec = (part + '.' + face, len(cnt), round(top, 3))
            if worst is None or rec[2] > worst[2]:
                worst = rec
    m['flattest_face'] = '%s colors=%d top=%.3f' % worst if worst else ''

    # 外层：整层 + 按部位（整层被头发撑高，只看整层会误判躯干）
    outer_op = 0
    outer_tot = 0
    per_part = {}
    for part, blk in OUTER_BLOCKS.items():
        op_ = tot_ = 0
        for face in FACES:
            for c, _x, _y in s.rect(face_rect(blk, face)):
                tot_ += 1
                if c[3] >= 128:
                    op_ += 1
        per_part[part] = op_ / float(tot_) if tot_ else 0.0
        outer_op += op_
        outer_tot += tot_
    m['overlay_ratio'] = round(outer_op / float(outer_tot), 4) if outer_tot else 0.0
    m['ovl_head'] = round(per_part['head'], 4)
    m['ovl_body'] = round(per_part['body'], 4)
    m['ovl_arms'] = round((per_part['rightArm'] + per_part['leftArm']) / 2.0, 4)
    m['ovl_legs'] = round((per_part['rightLeg'] + per_part['leftLeg']) / 2.0, 4)

    # 脸：眼睛带对比度 + 嘴行是否与颊行不同
    fr = face_rect(BASE_BLOCKS['head'], 'front')  # (8,8,8,8)
    eye = [lum(c) for c, _x, _y in s.rect((fr[0], fr[1] + 3, 8, 2)) if c[3] >= 128]
    cheek = [lum(c) for c, _x, _y in s.rect((fr[0], fr[1] + 5, 8, 1)) if c[3] >= 128]
    mouth = [lum(c) for c, _x, _y in s.rect((fr[0], fr[1] + 6, 8, 1)) if c[3] >= 128]
    m['eye_contrast'] = round(max(eye) - min(eye), 3) if eye else None
    m['mouth_delta'] = (round(abs(statistics.mean(mouth) - statistics.mean(cheek)), 3)
                        if mouth and cheek else None)
    return m


def _dist2(a, b):
    return (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 + (a[2] - b[2]) ** 2


# ---------------------------------------------------------------- 汇总

NUM_KEYS = ['coverage', 'colors_exact', 'colors_visual', 'edge_density',
            'lum_head', 'lum_body', 'lum_limb', 'd_head_body', 'd_body_limb',
            'mirror_arm', 'mirror_leg', 'overlay_ratio', 'ovl_head', 'ovl_body',
            'ovl_arms', 'ovl_legs', 'eye_contrast', 'mouth_delta']


def summarize(rows):
    out = {'n': len(rows)}
    for k in NUM_KEYS:
        vals = [r[k] for r in rows if isinstance(r.get(k), (int, float))]
        if vals:
            out[k] = round(statistics.median(vals), 3)
    out['size_ok_pct'] = round(100.0 * sum(1 for r in rows if r.get('size_ok')) / len(rows), 1)
    out['alpha_binary_pct'] = round(
        100.0 * sum(1 for r in rows if (r.get('partial_alpha') or 0) <= 0.001) / len(rows), 1)
    return out


def collect(targets):
    files = []
    for t in targets:
        p = Path(t)
        if p.is_dir():
            # 披风是 64x32 的另一张贴图，混进来会污染 UV 口径
            files += [f for f in sorted(p.glob('*.png')) if not f.stem.endswith('_cape')]
        elif p.is_file():
            files.append(p)
    return files


HEAD = ('%-28s %5s %5s %6s %6s %6s %6s %6s %6s %6s %6s %5s %5s' %
        ('skin', 'size', 'cov', 'cols', 'vis', 'edge', 'head', 'body', 'limb',
         'mirA', 'mirL', 'ovl', 'eye'))


def fmt_row(name, m):
    def g(k, f='%.3f'):
        v = m.get(k)
        return f % v if isinstance(v, (int, float)) else '-'
    return '%-28s %5s %5s %6d %6d %6s %6s %6s %6s %6s %6s %5s %5s' % (
        name[:28], '%dx%d' % (m['w'], m['h']), g('coverage'), m['colors_exact'],
        m['colors_visual'], g('edge_density'), g('lum_head'), g('lum_body'),
        g('lum_limb'), g('mirror_arm'), g('mirror_leg'), g('overlay_ratio'),
        g('eye_contrast'))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('paths', nargs='*', help='PNG 文件或目录')
    ap.add_argument('--batch', action='append', default=[],
                    help='label=目录，可多次；与 paths 可混用')
    ap.add_argument('--json', help='结果写到这个 json')
    ap.add_argument('--per-file', action='store_true', help='逐张打印')
    args = ap.parse_args()

    groups = []
    if args.paths:
        groups.append(('(paths)', collect(args.paths)))
    for b in args.batch:
        if '=' not in b:
            sys.exit('--batch 需要 label=目录 的形式：%s' % b)
        label, d = b.split('=', 1)
        groups.append((label, collect([d])))

    if not groups:
        sys.exit('没有输入。用 --batch label=目录 或直接给 PNG 路径。')

    report = {}
    for label, files in groups:
        rows = []
        bad = 0
        for f in files:
            try:
                rows.append(analyze(f))
            except Exception as e:  # 单张坏图不终止整批
                bad += 1
                print('  ! %s: %s' % (Path(f).name, e))
        report[label] = {'summary': summarize(rows) if rows else {}, 'files': len(rows), 'failed': bad}
        print('\n== %s ==  %d 张（失败 %d）' % (label, len(rows), bad))
        if rows:
            print(HEAD)
            if args.per_file:
                for f, r in zip(files, rows):
                    print(fmt_row(Path(f).stem, r))
            s = report[label]['summary']
            print('-' * len(HEAD))
            print(fmt_row('MEDIAN(%d)' % s['n'], {
                'w': 64, 'h': 64,
                'coverage': s.get('coverage'), 'colors_exact': s.get('colors_exact', 0),
                'colors_visual': s.get('colors_visual', 0),
                'edge_density': s.get('edge_density'), 'lum_head': s.get('lum_head'),
                'lum_body': s.get('lum_body'), 'lum_limb': s.get('lum_limb'),
                'mirror_arm': s.get('mirror_arm'), 'mirror_leg': s.get('mirror_leg'),
                'overlay_ratio': s.get('overlay_ratio'), 'eye_contrast': s.get('eye_contrast'),
            }))
            print('  size_ok %s%%  alpha_binary %s%%  d(head-body)=%s  d(body-limb)=%s  mouth_delta=%s' % (
                s.get('size_ok_pct'), s.get('alpha_binary_pct'),
                s.get('d_head_body'), s.get('d_body_limb'), s.get('mouth_delta')))
            print('  外层按部位：head=%s body=%s arms=%s legs=%s' % (
                s.get('ovl_head'), s.get('ovl_body'), s.get('ovl_arms'), s.get('ovl_legs')))

    if args.json:
        Path(args.json).parent.mkdir(parents=True, exist_ok=True)
        Path(args.json).write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
        print('\n已写 %s' % args.json)


if __name__ == '__main__':
    main()
