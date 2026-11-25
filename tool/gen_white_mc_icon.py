# -*- coding: utf-8 -*-
"""生成白底 + Minecraft 草方块 + MC 字标的图标。

输出：
  assets/brand.png                        256x256 UI 用
  windows/runner/resources/app_icon.ico   Windows 多尺寸图标
"""
import os
import random

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = 256
WHITE = (255, 255, 255, 255)
EDGE = (62, 52, 35, 255)        # 深棕描边
DIRT = (139, 90, 43, 255)
DIRT_D = (116, 74, 35, 255)
GRASS = (120, 200, 80, 255)
GRASS_D = (98, 172, 66, 255)
GRASS_L = (146, 220, 102, 255)

img = Image.new('RGBA', (S, S), WHITE)
d = ImageDraw.Draw(img)

# 草方块，居中，约 152x152
x0, y0, x1, y1 = 52, 52, 204, 204
d.rectangle([x0, y0, x1, y1], fill=EDGE)
ix0, iy0, ix1, iy1 = x0 + 6, y0 + 6, x1 - 6, y1 - 6

# 泥土主体 + 像素噪点
d.rectangle([ix0, iy0, ix1, iy1], fill=DIRT)
rnd = random.Random(11)
for gy in range(iy0 + 40, iy1, 8):
    for gx in range(ix0, ix1, 8):
        if rnd.random() < 0.28:
            d.rectangle([gx, gy, gx + 7, gy + 7], fill=DIRT_D)

# 顶部草皮 + 锯齿下沿
grass_bottom = iy0 + 40
d.rectangle([ix0, iy0, ix1, grass_bottom], fill=GRASS)
gx = ix0
k = 0
while gx < ix1:
    drop = 8 if k % 2 == 0 else 4
    color = GRASS if k % 3 else GRASS_D
    d.rectangle([gx, grass_bottom, min(gx + 7, ix1), grass_bottom + drop], fill=color)
    gx += 8
    k += 1
for hx, hy in [(ix0 + 16, iy0 + 8), (ix0 + 56, iy0 + 16),
               (ix0 + 96, iy0 + 8), (ix0 + 120, iy0 + 20)]:
    d.rectangle([hx, hy, hx + 7, hy + 7], fill=GRASS_L)

# 中央 MC 字标：白色 + 深棕描边
font = ImageFont.truetype('C:/Windows/Fonts/simhei.ttf', 76)
text = 'MC'
bbox = d.textbbox((0, 0), text, font=font)
tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
tx = S // 2 - tw / 2 - bbox[0]
ty = S // 2 - th / 2 - bbox[1] + 8
for ox in (-3, -2, -1, 0, 1, 2, 3):
    for oy in (-3, -2, -1, 0, 1, 2, 3):
        if ox * ox + oy * oy <= 12:
            d.text((tx + ox, ty + oy), text, font=font, fill=EDGE)
d.text((tx, ty), text, font=font, fill=WHITE)

brand_path = os.path.join(ROOT, 'assets', 'brand.png')
img.save(brand_path)
print('saved', brand_path, img.size)

ico_path = os.path.join(ROOT, 'windows', 'runner', 'resources', 'app_icon.ico')
img.save(ico_path, format='ICO',
         sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print('saved', ico_path)
