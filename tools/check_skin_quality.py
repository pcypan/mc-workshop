#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""检查皮肤 PNG 的像素质量：不透明覆盖率、色数、明度标准差、近黑占比。

用途：批量渲染后快速判断有没有「整块平色 / 塌成死黑 / 大片透明」这类渲染 bug。
不依赖 Pillow（本机托管 Python 装不了第三方包），自带最小 PNG 解码。

用法：
    python tools/check_skin_quality.py [--src assets/builtin_skins] file1.png ...
不带文件名时读取 tools/replacement_recipes.json 的全部条目。
"""

import argparse
import json
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def read_png(path):
    """解出 (w, h, channels, 原始像素 bytes)。只支持非隔行 8 位。"""
    d = open(path, "rb").read()
    if d[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("不是 PNG: " + str(path))
    pos = 8
    idat = b""
    w = h = bitd = colt = 0
    while pos < len(d):
        ln = struct.unpack(">I", d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        data = d[pos + 8:pos + 8 + ln]
        if typ == b"IHDR":
            w, h, bitd, colt, _comp, _filt, inter = struct.unpack(
                ">IIBBBBB", data)
            if inter != 0:
                raise ValueError("不支持隔行 PNG")
            if bitd != 8:
                raise ValueError("只支持 8 位色深")
        elif typ == b"IDAT":
            idat += data
        elif typ == b"IEND":
            break
        pos += 12 + ln

    raw = zlib.decompress(idat)
    ch = {0: 1, 2: 3, 4: 2, 6: 4}[colt]
    bpp = ch
    stride = w * bpp
    out = bytearray()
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
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[i] = (line[i] + pr) & 0xFF
        out += line
        prev = line
    return w, h, ch, bytes(out)


def stats(path):
    w, h, ch, px = read_png(path)
    n = w * h
    opaque = 0
    colors = set()
    lums = []
    for i in range(n):
        o = i * ch
        r, g, b = px[o], px[o + 1], px[o + 2]
        a = px[o + 3] if ch == 4 else 255
        if a > 0:
            opaque += 1
            colors.add((r, g, b))
            lums.append(0.2126 * r + 0.7152 * g + 0.0722 * b)
    if not lums:
        return w, h, 0.0, 0, 0.0, 0.0
    mean = sum(lums) / len(lums)
    sd = (sum((x - mean) ** 2 for x in lums) / len(lums)) ** 0.5
    near_black = sum(1 for x in lums if x < 20) / len(lums) * 100
    return w, h, opaque / n * 100, len(colors), sd, near_black


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("files", nargs="*")
    ap.add_argument("--src", default="assets/builtin_skins")
    ap.add_argument("--density", action="store_true",
                    help="追加内层/外层边缘密度检查（慢，逐像素 Sobel）")
    ap.add_argument("--strict", action="store_true",
                    help="密度超标也算失败（默认只提示，不改退出码）")
    args = ap.parse_args()

    src = ROOT / args.src
    if args.files:
        files = args.files
    else:
        rec = json.load(open(ROOT / "tools/replacement_recipes.json",
                             encoding="utf-8"))
        files = [x["file"] for x in rec]

    hdr = f"{'file':30s} {'size':>9s} {'opaque%':>8s} {'colors':>7s} " \
          f"{'lumSD':>7s} {'black%':>7s}  flags"
    print(hdr)
    print("-" * len(hdr))
    problems = []
    for f in files:
        p = src / f
        if not p.exists():
            print(f"{f:30s} {'MISSING':>9s}")
            problems.append((f, "缺失"))
            continue
        w, h, op, cols, sd, nb = stats(p)
        flags = []
        # 阈值说明：Minecraft 64x64 皮肤 UV 图本来就有大片未使用区域，
        # 不透明覆盖率 50~80% 是**正常**范围。下面的下限取自现有 96 张已发布
        # 自研皮肤的实测分布（opaque min 49.2% / p05 69.8% / 中位 72.7%，
        # colors min 20 / 中位 28，lumSD min 48.1，black% p95 10.4）。
        # 用更严格的标准会把正常皮肤全判成坏的——第一版就是这么错的。
        if op < 60:
            flags.append("透明过多")
        if cols < 18:
            flags.append("色数过少(平色)")
        if sd < 45:
            flags.append("明度层次不足")
        if nb > 12:
            flags.append("近黑过多")
        if flags:
            problems.append((f, "/".join(flags)))
        print(f"{f:30s} {w}x{h:<6d} {op:7.1f}% {cols:7d} "
              f"{sd:7.1f} {nb:6.1f}%  {' '.join(flags)}")

    print()
    if problems:
        print(f"⚠ {len(problems)} 项可疑（阈值见脚本内注释）：")
        for f, why in problems:
            print(f"   {f}  →  {why}")
    else:
        print(f"✓ {len(files)} 张全部通过"
              f"（覆盖率≥60%、色数≥18、明度SD≥45、近黑≤12%）")

    if args.density:
        return _density_check(src, files, args.strict)
    return 0


# —— 密度硬线 ——
#
# 为什么需要这条线：色数、覆盖率、明度 SD 全部达标，皮肤看上去仍然"比真人手绘
# 碎"。三项常规指标都量不到这一点——它量的是**颜色的空间分布**，不是颜色数量。
# 实测（100 张自研 vs 583 张 NameMC 真人，见 tools/edge_density_layers.py）：
#   自研 内层 0.917 / 外层 0.853（覆盖 88%）/ 合 0.890
#   真人 内层 0.642 / 外层 0.727（覆盖 18%）/ 合 0.626
# 内层单层就高 43%，不是内外层重叠造成的，所以两层分开设线。
#
# 阈值取真人中位 + 10% 余量：内层 0.72、外层覆盖 40%。这两条是**目标线**，
# 不是发布门禁——现有皮肤全部超标，`--strict` 才会让它变成失败。
BASE_DENSITY_MAX = 0.72
OUTER_COVER_MAX = 0.40


def _density_check(src, files, strict):
    """复用 tools/edge_density_layers.py 的 UV 分区与 Sobel 定义，避免口径漂移。"""
    ns = {"__name__": "edge_lib",
          "__file__": str(ROOT / "tools" / "edge_density_layers.py")}
    src_path = ROOT / "tools" / "edge_density_layers.py"
    code = src_path.read_text(encoding="utf-8").split("\ndef main(")[0]
    exec(compile(code, str(src_path), "exec"), ns)
    analyse = ns["analyse"]

    bad = []
    print()
    print(f"{'file':30s} {'inner':>7s} {'outer':>7s} {'cover':>7s}  flags")
    for f in files:
        p = src / f
        if not p.exists():
            continue
        try:
            r = analyse(str(p))
        except Exception as e:  # 解码失败不在这里重复报
            print(f"{f:30s} {'DECODE':>7s}  {e}")
            continue
        if r is None:
            continue
        flags = []
        if r["baseDensity"] > BASE_DENSITY_MAX:
            flags.append("内层过密")
        if r["outerCover"] > OUTER_COVER_MAX:
            flags.append("外层太满")
        if flags:
            bad.append((f, "/".join(flags)))
        print(f"{f:30s} {r['baseDensity']:7.3f} "
              f"{(r['outerDensity'] or 0):7.3f} "
              f"{r['outerCover'] * 100:6.0f}%  {' '.join(flags)}")

    print()
    print(f"密度硬线：内层 ≤{BASE_DENSITY_MAX}、外层覆盖 ≤{OUTER_COVER_MAX*100:.0f}%")
    if bad:
        print(f"{'✗' if strict else '⚠'} {len(bad)}/{len(files)} 张超线"
              f"{'（--strict 视为失败）' if not strict else ''}")
        if strict:
            return 1
    else:
        print(f"✓ {len(files)} 张全部在线内")
    return 0


if __name__ == "__main__":
    sys.exit(main())
