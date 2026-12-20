"""四款奥特曼皮肤 —— 独立生成脚本（**不走项目内置绘制器**）。

为什么另起一套：内置绘制器是从「配方 JSON → 通用人物」的通用管线，奥特曼
需要的东西它表达不了——头盔要留脸窗、头部要一条通到后脑的鳍、胸口要有
2×2 的彩色计时器、四肢的红色必须压在指定行列上。硬塞配方只会得到「一个
银色光头的外星人」。

所以这里绕开 `paintPixelSkin` / 配方引擎，直接按 64×64 的 UV 布局逐像素
画，写完 PNG 就落盘。依赖只有 Python 标准库（zlib/struct），没有 Pillow。

用法（项目根目录，Windows）：
    python tools\\ultraman_gen.py                # 写到 assets/builtin_skins
    python tools\\ultraman_gen.py <输出目录>      # 写到别处（扫参/对比用）

UV 布局（64×64，1.8 模型）与 `tools/skin_probe_audit.py` 的 BASE_BLOCKS /
OUTER_BLOCKS 完全一致，改坐标前先去那里对一遍。

四个角色的差异只有三处：配色、头鳍/头镖、胸口与四肢的红纹位置。四套
`Character` 里各自声明，绘制逻辑共用一套。
"""

import os
import struct
import sys
import zlib

# ---------------------------------------------------------------- UV 布局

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


# ---------------------------------------------------------------- 画布

class Canvas(object):
    def __init__(self, w=64, h=64):
        self.w, self.h = w, h
        self.px = [(0, 0, 0, 0)] * (w * h)

    def set(self, x, y, c):
        if 0 <= x < self.w and 0 <= y < self.h:
            self.px[y * self.w + x] = c

    def fill(self, x, y, w, h, c):
        for j in range(h):
            for i in range(w):
                self.set(x + i, y + j, c)

    def clear(self, x, y, w, h):
        self.fill(x, y, w, h, (0, 0, 0, 0))

    def face(self, block, face):
        return face_rect(block, face)

    def fill_face(self, block, face, c):
        self.fill(*face_rect(block, face), c)


def rgb(s):
    """'#RRGGBB' → (r,g,b,255)。已经是元组的原样返回。"""
    if isinstance(s, tuple):
        return s
    s = s.lstrip('#')
    return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16), 255)


def shade(c, k):
    """乘一个明度系数，保住色相。k>1 提亮、k<1 压暗。"""
    r, g, b = c[0], c[1], c[2]
    return (max(0, min(255, int(r * k))),
            max(0, min(255, int(g * k))),
            max(0, min(255, int(b * k))), 255)


def mix(a, b, t):
    return (int(a[0] + (b[0] - a[0]) * t),
            int(a[1] + (b[1] - a[1]) * t),
            int(a[2] + (b[2] - a[2]) * t), 255)


def write_png(path, canvas):
    raw = bytearray()
    for y in range(canvas.h):
        raw.append(0)  # filter: none
        for x in range(canvas.w):
            raw.extend(canvas.px[y * canvas.w + x])

    def chunk(tag, data):
        return (struct.pack('>I', len(data)) + tag + data
                + struct.pack('>I', zlib.crc32(tag + data) & 0xFFFFFFFF))

    png = (b'\x89PNG\r\n\x1a\n'
           + chunk(b'IHDR', struct.pack('>IIBBBBB', canvas.w, canvas.h,
                                        8, 6, 0, 0, 0))
           + chunk(b'IDAT', zlib.compress(bytes(raw), 9))
           + chunk(b'IEND', b''))
    with open(path, 'wb') as f:
        f.write(png)


# ---------------------------------------------------------------- 角色定义
#
# 每个角色只声明：银/红/点缀三色、头饰类型（fin 中央鳍 / horns 两侧头镖）、
# 四肢红纹的行区间、以及「胸前红块」的形状档。

class Character(object):
    def __init__(self, file, name, silver, red, accent, eye,
                 crest='fin', crest_color=None, horns=False,
                 chest='collar', timer='#3FD8F0', arm_red='shoulder',
                 leg_red='boot', accent_zone='none', body_base='silver',
                 arm_accent=False):
        self.file = file
        self.name = name
        self.silver = tuple(rgb(c) for c in silver)
        self.red = tuple(rgb(c) for c in red)
        self.accent = rgb(accent)
        self.eye = rgb(eye)
        self.crest = crest
        self.crest_color = rgb(crest_color) if crest_color else self.red[0]
        self.horns = horns
        self.chest = chest          # collar / vee / full / panel
        self.timer = rgb(timer)
        self.arm_red = arm_red      # shoulder / band / stripe
        self.leg_red = leg_red      # boot / stripe / both
        self.accent_zone = accent_zone
        self.body_base = body_base    # silver / red
        self.arm_accent = arm_accent  # 小臂上是否压点缀色


SILVER = '#D9DEE8'
SILVER_LIGHT = '#F2F5FA'
SILVER_DARK = '#A7B0C0'
RED = '#D0202E'
RED_DARK = '#8E1520'
GOLD = "#E8B830"
GOLD_C = rgb(GOLD)

CHARACTERS = [
    # 初代：银底 + 红肩胸 + 中央银鳍 + 黄眼
    Character('ultraman-classic.png', '奥特曼 Ultraman',
              silver=(SILVER, SILVER_LIGHT, SILVER_DARK),
              red=(RED, RED_DARK), accent=GOLD, eye='#F5D547',
              crest='fin', crest_color=RED, chest='collar', arm_red='shoulder', leg_red='both'),
    # 迪迦：银底 + 红上身 + 紫蓝侧带 + 红鳍 + 黄眼
    Character('ultraman-tiga.png', '迪迦奥特曼 Ultraman Tiga',
              silver=(SILVER, SILVER_LIGHT, SILVER_DARK),
              red=('#C8102E', '#8B0A20'), accent='#6E3FA8', eye='#F5D547',
              crest='fin', crest_color='#C8102E', chest='collar',
              arm_red='shoulder', leg_red='both', accent_zone='sides'),
    # 赛罗：银底 + 红肩 + 金头镖 + 蓝眼 + 蓝侧带
    Character('ultraman-zero.png', '赛罗奥特曼 Ultraman Zero',
              silver=('#DDE3EC', '#F4F7FB', '#A5AEC0'),
              red=('#CE1F33', '#8C1222'), accent='#2E5FA8', eye='#4FC3F7',
              crest='fin', crest_color=GOLD, horns=True, chest='collar', arm_accent=True,
              arm_red='band', leg_red='stripe', accent_zone='sides'),
    # 泰罗：红底 + 银胸板 + 金头镖 + 黄眼
    Character('ultraman-taro.png', '泰罗奥特曼 Ultraman Taro',
              silver=('#E4E8EF', '#F7F9FC', '#B6BDCB'),
              red=('#D8382C', '#8F1E16'), accent=GOLD, eye='#F5D547',
              crest='fin', crest_color=GOLD, horns=True, chest='panel',
              arm_red='band', leg_red='both', accent_zone='none', body_base='red'),
]


# ---------------------------------------------------------------- 绘制

def draw_head(cv, ch):
    """内层头：银色脸 + 大眼；外层：只留头盔框，脸窗敞开。"""
    s_mid = ch.silver[0]
    s_light = ch.silver[1]
    s_dark = ch.silver[2]

    hb = BASE_BLOCKS['head']
    # 六个面都先铺银，再按朝向压明度（3D 里靠这个出体积）
    cv.fill_face(hb, 'top', shade(s_light, 1.02))
    cv.fill_face(hb, 'bottom', shade(s_dark, 0.86))
    cv.fill_face(hb, 'right', shade(s_mid, 0.88))
    cv.fill_face(hb, 'left', shade(s_mid, 0.84))
    cv.fill_face(hb, 'back', shade(s_mid, 0.80))
    cv.fill_face(hb, 'front', s_light)

    fx, fy, fw, fh = face_rect(hb, 'front')
    # 脸上分区：额线（第 2 行）压一档、下颌（第 6~7 行）压一档
    cv.fill(fx, fy + 2, fw, 1, shade(s_mid, 0.94))
    cv.fill(fx, fy + 6, fw, 2, shade(s_mid, 0.90))
    cv.fill(fx, fy + 7, fw, 1, shade(s_dark, 0.96))
    # 眼：2×3 实心杏仁，外上角略亮（上挑），只留一个白高光，别在眼里塞暗点
    for i in (1, 2, 5, 6):
        for j in (3, 4, 5):
            c = ch.eye
            if j == 5:
                c = mix(ch.eye, s_dark, 0.18)       # 下眼睑收边
            if j == 3:
                c = mix(ch.eye, (255, 255, 255, 255), 0.16)
            cv.set(fx + i, fy + j, c)
    cv.set(fx + 2, fy + 3, mix(ch.eye, (255, 255, 255, 255), 0.72))
    cv.set(fx + 5, fy + 3, mix(ch.eye, (255, 255, 255, 255), 0.72))
    # 鼻梁：中间两列压一档，把两只眼分开
    cv.fill(fx + 3, fy + 3, 2, 3, shade(s_mid, 0.94))

    # —— 外层头盔 ——
    ob = OUTER_BLOCKS['head']
    crest = ch.crest_color
    cv.fill_face(ob, 'top', shade(s_light, 1.06))
    cv.fill_face(ob, 'back', shade(s_mid, 0.82))
    tx, ty, tw, td = face_rect(ob, 'top')
    # 中央鳍：顶面正中 2 列，从前沿贯到后沿
    cv.fill(tx + 3, ty, 2, td, crest)
    cv.fill(tx + 3, ty, 1, td, mix(crest, (255, 255, 255, 255), 0.30))
    if ch.horns:
        # 头镖：顶面左右前角各一条金刺，向外挑
        cv.set(tx + 1, ty, shade(rgb(GOLD), 1.08))
        cv.set(tx + 2, ty, GOLD_C)
        cv.set(tx + 5, ty, GOLD_C)
        cv.set(tx + 6, ty, shade(rgb(GOLD), 1.08))
        cv.set(tx + 1, ty + 1, shade(rgb(GOLD), 0.86))
        cv.set(tx + 6, ty + 1, shade(rgb(GOLD), 0.86))

    # 正面：只留 0~1 行的额带 + 两条颊护栏，中间全开（露出内层脸）
    ox, oy, ow, oh = face_rect(ob, 'front')
    cv.clear(ox, oy, ow, oh)
    cv.fill(ox, oy, ow, 2, shade(s_mid, 0.96))         # 壳比脸深一档才分得开
    cv.fill(ox, oy, ow, 1, shade(s_mid, 1.02))
    cv.fill(ox, oy + 1, ow, 1, shade(s_dark, 0.96))    # 额带下缘暗线
    cv.fill(ox + 3, oy, 2, 2, crest)                    # 鳍压到额头
    cv.fill(ox + 3, oy, 1, 2, mix(crest, (255, 255, 255, 255), 0.26))
    cv.fill(ox, oy + 2, 1, 5, shade(s_mid, 0.90))       # 左颊护
    cv.fill(ox + ow - 1, oy + 2, 1, 5, shade(s_mid, 0.84))
    # 侧面：上半铺满，下半（耳/颚）敞开
    for face, k in (('right', 0.90), ('left', 0.86)):
        sx, sy, sw, sh = face_rect(ob, face)
        cv.clear(sx, sy, sw, sh)
        cv.fill(sx, sy, sw, 5, shade(s_mid, k))
        cv.fill(sx, sy, sw, 1, shade(s_light, k))
        cv.fill(sx + (sw - 1), sy + 1, 1, 4, shade(crest, k))
    # 背面：整面 + 中央鳍
    bx, by, bw, bh = face_rect(ob, 'back')
    cv.fill(bx, by, bw, bh, shade(s_mid, 0.82))
    cv.fill(bx + 3, by, 2, bh, shade(crest, 0.88))


def draw_body(cv, ch):
    """躯干：主色（银 or 红）+ 上胸红块 + 彩色计时器。外层不铺（紧身衣）。"""
    s_mid, s_light, s_dark = ch.silver
    red, red_dark = ch.red
    accent = ch.accent
    if ch.body_base == 'red':
        b_mid, b_light, b_dark = red, shade(red, 1.10), red_dark
    else:
        b_mid, b_light, b_dark = s_mid, s_light, s_dark

    bb = BASE_BLOCKS['body']
    for face, k in (('top', 1.04), ('bottom', 0.80), ('right', 0.90),
                    ('left', 0.86), ('back', 0.88), ('front', 1.0)):
        cv.fill_face(bb, face, shade(b_mid, k))

    # —— 正面 ——
    fx, fy, fw, fh = face_rect(bb, 'front')
    if ch.body_base != 'red':
        cv.fill(fx, fy, fw, 2, red)                   # 上胸红块
        cv.fill(fx, fy + 1, fw, 1, red_dark)          # 红块下缘暗线
        if ch.chest == 'collar':
            cv.fill(fx + 3, fy, 2, 1, shade(s_light, 1.02))   # 领口 V 开口
    else:
        # 红底：胸板反过来，正中银块
        cv.fill(fx + 1, fy, 6, 1, shade(red_dark, 0.92))      # 领线
    if ch.chest == 'panel':
        # 胸板：正中 4 列银，外圈一道暗边
        cv.fill(fx + 1, fy, 6, 6, shade(s_light, 1.02))
        cv.fill(fx + 1, fy + 5, 6, 1, shade(s_mid, 0.90))
        cv.fill(fx, fy, 1, 6, shade(s_dark, 0.92))
        cv.fill(fx + 7, fy, 1, 6, shade(s_dark, 0.92))
    # 侧带：迪迦紫 / 赛罗蓝
    if ch.accent_zone == 'sides':
        cv.fill(fx, fy + 2, 1, 7, shade(accent, 0.92))
        cv.fill(fx + fw - 1, fy + 2, 1, 7, shade(accent, 0.86))
    # 彩色计时器：正中 2×2 + 外圈暗边
    tx = fx + 3
    ty = fy + 3 if ch.chest != 'panel' else fy + 2
    cv.fill(tx - 1, ty - 1, 4, 4, mix(ch.timer, (0, 0, 0, 255), 0.55))
    cv.fill(tx, ty, 2, 2, ch.timer)
    cv.set(tx, ty, mix(ch.timer, (255, 255, 255, 255), 0.75))
    # 腹部：中缝压暗一列，避免整块平色
    cv.fill(fx + 4, ty + 3, 1, fh - ty - 3, shade(b_mid, 0.94))
    # 腰线：压一条暗缝分躯干/腿，别用红色（红横带会读成腰带/红内裤）
    cv.fill(fx, fy + fh - 1, fw, 1, shade(b_dark, 0.90))

    # —— 背面 ——
    bx, by, bw, bh = face_rect(bb, 'back')
    if ch.body_base != 'red':
        cv.fill(bx, by, bw, 2, shade(red, 0.92))
        cv.fill(bx + 3, by + 2, 2, bh - 2, shade(red, 0.90))   # 背脊红条
    else:
        cv.fill(bx + 2, by, 4, bh - 2, shade(s_mid, 0.96))     # 红底银背脊
    cv.fill(bx, by + bh - 2, bw, 1, shade(red, 0.86))

    # —— 两侧 ——
    for face, k in (('right', 0.90), ('left', 0.86)):
        sx, sy, sw, sh = face_rect(bb, face)
        if ch.body_base != 'red':
            cv.fill(sx, sy, sw, 2, shade(red, k))
        else:
            cv.fill(sx, sy, sw, 2, shade(red_dark, k))
        cv.fill(sx, sy + sh - 1, sw, 1, shade(b_dark, k * 0.92))
        if ch.accent_zone == 'sides':
            cv.fill(sx, sy + 2, sw, 6, shade(accent, k * 0.95))


def draw_limbs(cv, ch):
    s_mid, s_light, s_dark = ch.silver
    red, red_dark = ch.red

    # —— 手臂 ——
    for part, k in (('rightArm', 1.0), ('leftArm', 0.97)):
        blk = BASE_BLOCKS[part]
        if ch.body_base == 'red' and ch.chest == 'panel':
            a_mid = shade(red, 0.98)
        else:
            a_mid = s_mid
        for face, kk in (('top', 1.06), ('bottom', 0.78), ('right', 0.90),
                         ('left', 0.86), ('back', 0.88), ('front', 1.0)):
            cv.fill_face(blk, face, shade(a_mid, k * kk))
        fx, fy, fw, fh = face_rect(blk, 'front')
        bx, by, bw, bh = face_rect(blk, 'back')
        # 肩头红：正面 + 背面 + **顶面**（3D 俯视看到肩是红的才不糊）
        cv.fill(fx, fy, fw, 2, shade(red, k))
        cv.fill(bx, by, bw, 2, shade(red, k * 0.92))
        cv.fill_face(blk, 'top', shade(red, k * 1.02))
        for face, kk in (('right', 0.90), ('left', 0.86)):
            sx, sy, sw, sh = face_rect(blk, face)
            cv.fill(sx, sy, sw, 2, shade(red, k * kk))
        # 内侧一列压暗：手臂与躯干都是银时靠这条缝分开
        cv.fill(fx + fw - 1, fy + 2, 1, fh - 2, shade(a_mid, 0.82 * k))
        cv.fill(fx, fy + 2, 1, fh - 2, shade(a_mid, 0.88 * k))
        if ch.arm_red in ('band', 'stripe'):
            # 小臂红环（赛罗/泰罗）
            cv.fill(fx + 1, fy + 7, fw - 2, 2, shade(red, k * 0.98))
            cv.fill(bx, by + 7, bw, 2, shade(red, k * 0.92))
        if ch.arm_red == 'stripe':
            cv.fill(fx + fw - 1, fy + 9, 1, 1, shade(red, k))
        if ch.arm_accent:
            # 赛罗的小臂蓝：正面 4~6 行
            cv.fill(fx + 1, fy + 4, 2, 4, shade(ch.accent, k * 0.92))
            cv.fill(bx + 1, by + 4, 2, 4, shade(ch.accent, k * 0.86))
        # 金色腕环（赛罗/泰罗）
        if ch.horns:
            cv.fill(fx, fy + fh - 2, fw, 1, shade(rgb(GOLD), k))
            cv.fill(bx, by + bh - 2, bw, 1, shade(rgb(GOLD), k * 0.9))

    # —— 腿 ——
    for part, k, edge in (('rightLeg', 1.0, 0), ('leftLeg', 0.97, 3)):
        blk = BASE_BLOCKS[part]
        l_mid = shade(red, 0.98) if (ch.body_base == 'red'
                                     and ch.leg_red == 'both') else s_mid
        for face, kk in (('top', 1.04), ('bottom', 0.76), ('right', 0.88),
                         ('left', 0.84), ('back', 0.86), ('front', 1.0)):
            cv.fill_face(blk, face, shade(l_mid, k * kk))
        fx, fy, fw, fh = face_rect(blk, 'front')
        bx, by, bw, bh = face_rect(blk, 'back')
        if ch.leg_red in ('boot', 'both'):
            cv.fill(fx, fy + fh - 3, fw, 3, shade(red, k))
            cv.fill(bx, by + bh - 3, bw, 3, shade(red, k * 0.92))
            # 靴口一道暗线
            cv.fill(fx, fy + fh - 3, fw, 1, shade(red_dark, k))
            cv.fill(bx, by + bh - 3, bw, 1, shade(red_dark, k * 0.92))
        if ch.leg_red in ('stripe', 'both'):
            cv.fill(fx + edge, fy + 1, 1, fh - 4, shade(red, k))
            cv.fill(bx + (3 - edge), by + 1, 1, bh - 4, shade(red, k * 0.92))
        # 膝线
        cv.fill(fx, fy + 6, fw, 1,
                shade(mix(l_mid, (0, 0, 0, 255), 0.45), k))


def build(ch):
    cv = Canvas()
    draw_head(cv, ch)
    draw_body(cv, ch)
    draw_limbs(cv, ch)
    return cv


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else 'assets/builtin_skins'
    if not os.path.isdir(out):
        os.makedirs(out)
    for ch in CHARACTERS:
        cv = build(ch)
        path = os.path.join(out, ch.file)
        write_png(path, cv)
        print('写出 %-28s %s' % (path, ch.name))


if __name__ == '__main__':
    main()
