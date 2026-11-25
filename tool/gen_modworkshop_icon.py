# -*- coding: utf-8 -*-
"""从用户提供的「模组工坊」图标素材生成应用图标。

源图：clipboard-2026-11-19T16-29-07-933Z-890fb7b1.png（1536x1536，
上半为圆角灰底 + 草方块 + 扳手图形，下半为「模组工坊」文字）。
脚本自动检测图形主体边界，裁掉文字，居中放到正方形画布，输出：
  assets/brand.png                        256x256 UI 用
  windows/runner/resources/app_icon.ico   Windows 多尺寸图标
"""
import os

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = r'C:\Users\asus\.workbuddy\clipboard-images\clipboard-2026-11-19T16-29-07-933Z-890fb7b1.png'
S = 256


def content_bbox(img):
    """返回非白、非透明像素的包围盒。"""
    w, h = img.size
    px = img.load()
    minx, miny, maxx, maxy = w, h, 0, 0
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if a > 10 and not (r > 245 and g > 245 and b > 245):
                minx = min(minx, x)
                miny = min(miny, y)
                maxx = max(maxx, x)
                maxy = max(maxy, y)
    return minx, miny, maxx + 1, maxy + 1


def row_intervals(img):
    """按行统计内容，返回连续内容行的区间，用于分离图形与文字。"""
    w, h = img.size
    px = img.load()
    rows = []
    for y in range(h):
        c = sum(
            1 for x in range(w)
            if px[x, y][3] > 10
            and not (px[x, y][0] > 245 and px[x, y][1] > 245 and px[x, y][2] > 245)
        )
        if c > 0:
            rows.append(y)
    if not rows:
        return []
    intervals = []
    start = prev = rows[0]
    for y in rows[1:]:
        if y - prev > 3:
            intervals.append((start, prev))
            start = y
        prev = y
    intervals.append((start, prev))
    return intervals


img = Image.open(SRC).convert('RGBA')
intervals = row_intervals(img)
if len(intervals) < 1:
    raise SystemExit('源图未检测到图标内容')
# 第一段连续内容即图形主体；后续段落是文字/装饰，全部丢弃
图形上下 = intervals[0]
bx0, _, bx1, _ = content_bbox(img)
crop = img.crop((bx0, 图形上下[0], bx1, 图形上下[1] + 1))

# 居中放到正方形透明画布（保持比例）
cw, ch = crop.size
side = max(cw, ch)
canvas = Image.new('RGBA', (side, side), (0, 0, 0, 0))
canvas.alpha_composite(crop, ((side - cw) // 2, (side - ch) // 2))
icon = canvas.resize((S, S), Image.LANCZOS)

brand_path = os.path.join(ROOT, 'assets', 'brand.png')
icon.save(brand_path)
print('saved', brand_path, icon.size)

ico_path = os.path.join(ROOT, 'windows', 'runner', 'resources', 'app_icon.ico')
icon.save(
    ico_path,
    format='ICO',
    sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
)
print('saved', ico_path)
