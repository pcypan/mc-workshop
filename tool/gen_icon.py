# -*- coding: utf-8 -*-
"""生成「MC 模组工坊」品牌图标：草方块 + 译 + 播放键，像素风。

输出：
  assets/brand.png                  256x256 UI 用
  windows/runner/resources/app_icon.ico  多尺寸 Windows 图标
"""
import os
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
S = 256
PX = 8  # 像素网格单位

# MC 草方块色板
GRASS_EDGE   = (47, 92, 31)     # 深绿描边
GRASS_TOP    = (147, 217, 94)   # 亮草绿（顶部草皮）
GRASS_TOP_D  = (124, 191, 74)   # 草皮暗格
GRASS_BODY   = (109, 190, 62)   # 主体草绿
DEEP         = (63, 112, 37)    # 深绿（文字描边/播放底）
WHITE        = (255, 255, 255)

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
d = ImageDraw.Draw(img)


def rst(x, y, w, h, color):
    d.rectangle([x, y, x + w, y + h], fill=color)


# ---- 外框：切角方形（像素圆角） ----
m = 8  # 外边距
# 先画一个深绿底作为描边，角上切掉 2 格
d.rectangle([m + 2*PX, m, S - m - 2*PX, S - m], fill=GRASS_EDGE)
d.rectangle([m, m + 2*PX, S - m, S - m - 2*PX], fill=GRASS_EDGE)
d.rectangle([m + PX, m + PX, S - m - PX, S - m - PX], fill=GRASS_EDGE)

# 内部主体草绿
i0, i1 = m + 2*PX, S - m - 2*PX
d.rectangle([i0, i0, i1, i1], fill=GRASS_BODY)

# ---- 顶部草皮：亮绿 + 像素锯齿下沿 ----
top_h = 5 * PX  # 40px
d.rectangle([i0, i0, i1, i0 + top_h], fill=GRASS_TOP)
# 锯齿下沿：按 8px 一格高低交错，模拟草方块顶部草皮垂下
saw_y = i0 + top_h
gx = i0
k = 0
while gx < i1:
    depth = GRASS_TOP if (k % 3 != 0) else GRASS_TOP_D
    drop = (2 if k % 2 == 0 else 1) * PX
    d.rectangle([gx, saw_y, gx + PX - 1, saw_y + drop], fill=depth)
    gx += PX
    k += 1

# 草皮上点缀几处更亮的像素高光
for (hx, hy) in [(i0 + 4*PX, i0 + 1*PX), (i0 + 11*PX, i0 + 2*PX),
                 (i0 + 20*PX, i0 + 1*PX), (i0 + 25*PX, i0 + 3*PX)]:
    rst(hx, hy, PX, PX, GRASS_TOP_D)

# ---- 中央「译」字：白色 + 深绿描边 ----
font_path = "C:/Windows/Fonts/simhei.ttf"
font = ImageFont.truetype(font_path, 116)
text = "译"
# 先描边（深绿，8 方向）再填白，保证在任何底色上都清晰
cx, cy = S // 2, S // 2 + 14
bbox = d.textbbox((0, 0), text, font=font)
tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
tx, ty = cx - tw / 2 - bbox[0], cy - th / 2 - bbox[1]
for ox in (-3, -2, -1, 0, 1, 2, 3):
    for oy in (-3, -2, -1, 0, 1, 2, 3):
        if ox * ox + oy * oy <= 12:
            d.text((tx + ox, ty + oy), text, font=font, fill=DEEP)
d.text((tx, ty), text, font=font, fill=WHITE)

# ---- 右下角播放键 chip：代表「启动」 ----
chip_cx, chip_cy = i1 - 4*PX, i1 - 4*PX
r = 3 * PX + 2
d.ellipse([chip_cx - r - 3, chip_cy - r - 3, chip_cx + r + 3, chip_cy + r + 3],
          fill=GRASS_EDGE)
d.ellipse([chip_cx - r, chip_cy - r, chip_cx + r, chip_cy + r], fill=DEEP)
# 白色三角，略右移视觉居中
tri = [(chip_cx - PX + 2, chip_cy - (2*PX - 2)),
       (chip_cx - PX + 2, chip_cy + (2*PX - 2)),
       (chip_cx + (2*PX - 4), chip_cy)]
d.polygon(tri, fill=WHITE)

# ---- 顶部外框高光（让方块有立体感） ----
d.line([m + 2*PX, m + PX, S - m - 2*PX, m + PX], fill=GRASS_TOP, width=PX // 2)

brand_path = os.path.join(ROOT, "assets", "brand.png")
img.save(brand_path)
print("saved", brand_path, img.size)

# ---- 导出多尺寸 ICO ----
ico_path = os.path.join(ROOT, "windows", "runner", "resources", "app_icon.ico")
# 用高分辨率图直接缩放，保证各尺寸清晰
base = img.convert("RGBA")
base.save(ico_path, format="ICO",
          sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print("saved", ico_path)
