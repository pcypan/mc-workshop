"""直绘引擎的通用版：一套「角色规格 → 64×64 皮肤」的绘制器。

和 `ultraman_gen.py` 的关系：那个是奥特曼专用（头盔脸窗、中央鳍、计时器都
写死在函数里）；这个是**按规格画**——规格里只放受控词表里的值，绘制函数按
值选分支。目的就是验证「换角色只写数据、不动引擎」这条路走不走得通。

依赖只有标准库；画布/PNG 写出/UV 坐标直接复用 `ultraman_gen` 里的实现。

用法：
    python tools\\direct_skin_gen.py            # 写到 build\direct_test
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from ultraman_gen import (  # noqa: E402
    BASE_BLOCKS, OUTER_BLOCKS, Canvas, face_rect, mix, rgb, shade, write_png)

WHITE = (255, 255, 255, 255)
BLACK = (0, 0, 0, 255)


# ---------------------------------------------------------------- 规格

class Spec(object):
    """一个角色的绘制规格。字段全部是受控值，引擎按值分支。"""

    def __init__(self, file, name, base, light, dark,
                 head='general', face=None, eye='#F5D547',
                 third_eye=None, headgear='none', gear_color='#D8B24A',
                 muzzle=None, ears=None,
                 torso='plate', plate=None, trim='#C0261F',
                 sash=None, skirt=None, hair=None,
                 bracers='plain', boots='plain', stripe=None,
                 cape=None, cape_trim=None, cape_style='border',
                 cape_emblem=None, beard=None):
        self.file = file
        self.name = name
        self.base = rgb(base)
        self.light = rgb(light)
        self.dark = rgb(dark)
        self.head = head            # general / monkey
        self.face = rgb(face) if face else self.light
        self.eye = rgb(eye)
        self.third_eye = rgb(third_eye) if third_eye else None
        self.headgear = headgear    # none / band / crown / helmet
        self.gear = rgb(gear_color)
        self.muzzle = rgb(muzzle) if muzzle else None
        self.ears = rgb(ears) if ears else None
        self.torso = torso          # plate / robe / bare
        self.plate = rgb(plate) if plate else self.base
        self.trim = rgb(trim)
        self.sash = rgb(sash) if sash else None
        self.skirt = rgb(skirt) if skirt else None
        self.hair = rgb(hair) if hair else None
        self.bracers = bracers      # plain / gold
        self.boots = boots          # plain / dark / gold
        self.stripe = rgb(stripe) if stripe else None
        # 披风：完全独立的 64×32 PNG（不走皮肤 UV，见 lib 的 paintCape）。
        # 没披风的角色留 None，就不会产出 _cape.png。
        self.cape = rgb(cape) if cape else None
        self.cape_trim = rgb(cape_trim) if cape_trim else self.cape
        self.cape_style = cape_style        # plain / border / emblem
        self.cape_emblem = rgb(cape_emblem) if cape_emblem else None
        self.beard = rgb(beard) if beard else None


SPECS = [
    # 孙悟空：金褐猴毛 + 火眼金睛 + 金箍 + 锁子甲 + 虎皮裙
    Spec('sun-wukong.png', '孙悟空 Monkey King',
         base='#A97840', light='#D8AC74', dark='#6E4A22',
         head='monkey', face='#A97840', eye='#FFD24A',
         muzzle='#F0DCBE', ears='#C79A62',
         headgear='band', gear_color='#E0B540',
         torso='plate', plate='#C9922C', trim='#B4231C',
         sash='#E0B540', skirt='#C9922C',
         bracers='gold', boots='dark', stripe='#6E4A22'),
    # 杨戬：银白战袍 + 三只眼 + 三山冠 + 蓝绦金边
    Spec('erlang-shen.png', '杨戬 Erlang Shen',
         base='#DCE2EC', light='#F4F7FB', dark='#A6AFC0',
         head='general', face='#F0DCC8', eye='#3A4A6B',
         third_eye='#E8B830',
         headgear='crown', gear_color='#D8B24A',
         torso='plate', plate='#EFF3FA', trim='#D8B24A',
         sash='#2F5FA8', skirt='#C9D2E0', hair='#2E2E36',
         bracers='gold', boots='dark', stripe='#2F5FA8',
         # 披风：银蓝大氅 + 金边 + 金菱徽（二郎真君有披风，悟空传统是虎皮裙）
         cape='#1E3E6E', cape_trim='#D8B24A', cape_style='emblem',
         cape_emblem='#E8C24A'),
    # 关羽：青绿战袍 + 枣红脸 + 美髯 + 金冠（回归集里唯一带 beard 的样本）
    Spec('guan-yu.png', '关羽 Guan Yu',
         base='#2E6B4F', light='#4C9A74', dark='#1D4735',
         head='general', face='#8E3B2E', eye='#241A16',
         beard='#1A1A1A',
         headgear='crown', gear_color='#C9A227',
         torso='plate', plate='#2E6B4F', trim='#C9A227',
         sash='#8B2E2E', skirt='#1D4735', hair='#1A1A1A',
         bracers='gold', boots='dark', stripe='#C9A227'),
]


# ---------------------------------------------------------------- 头

def draw_head(cv, sp):
    hb = BASE_BLOCKS['head']
    base, light, dark = sp.base, sp.light, sp.dark
    if sp.head == 'monkey':
        base, light, dark = sp.base, sp.light, sp.dark
    cv.fill_face(hb, 'top', shade(light, 1.02))
    cv.fill_face(hb, 'bottom', shade(dark, 0.84))
    cv.fill_face(hb, 'right', shade(base, 0.88))
    cv.fill_face(hb, 'left', shade(base, 0.84))
    cv.fill_face(hb, 'back', shade(base, 0.80))
    cv.fill_face(hb, 'front', sp.face)

    fx, fy, fw, fh = face_rect(hb, 'front')

    if sp.head == 'monkey':
        # 猴脸：脸上部是毛，下部是浅色口鼻；两颊各压一块耳
        cv.fill(fx, fy, fw, 3, sp.base)
        cv.fill(fx, fy + 2, fw, 1, shade(sp.base, 0.94))
        if sp.muzzle is not None:
            cv.fill(fx + 2, fy + 5, 4, 2, sp.muzzle)      # 口鼻
            cv.fill(fx + 3, fy + 4, 2, 1, sp.muzzle)      # 鼻梁
            cv.fill(fx + 2, fy + 5, 4, 1, shade(sp.muzzle, 1.03))
            cv.fill(fx + 3, fy + 6, 2, 1, shade(sp.muzzle, 0.88))
        if sp.ears is not None:
            cv.fill(fx, fy + 3, 1, 3, sp.ears)
            cv.fill(fx + fw - 1, fy + 3, 1, 3, sp.ears)
    else:
        # 人形：额线 + 下颌压暗，脸颊略收
        cv.fill(fx, fy + 2, fw, 1, shade(sp.face, 0.90))
        cv.fill(fx, fy + 6, fw, 2, shade(sp.face, 0.94))
        cv.fill(fx, fy + 7, fw, 1, shade(sp.face, 0.86))
        if sp.muzzle is not None:
            cv.fill(fx + 2, fy + 5, 4, 2, sp.muzzle)

    # 眼
    for i in (1, 2, 5, 6):
        for j in (3, 4):
            c = sp.eye
            if j == 4:
                c = mix(sp.eye, dark, 0.18)
            cv.set(fx + i, fy + j, c)
    cv.set(fx + 2, fy + 3, mix(sp.eye, WHITE, 0.70))
    cv.set(fx + 5, fy + 3, mix(sp.eye, WHITE, 0.70))

    # 第三只眼（杨戬）：额头正中的竖眼，带一圈暗框
    if sp.third_eye is not None:
        cv.fill(fx + 2, fy + 1, 4, 3, shade(sp.face, 0.86))
        cv.fill(fx + 3, fy + 2, 2, 2, sp.third_eye)
        cv.set(fx + 3, fy + 2, mix(sp.third_eye, WHITE, 0.60))
        cv.set(fx + 4, fy + 3, shade(sp.third_eye, 0.70))

    # 胡须：上唇一行 + 下巴两行，压在口鼻之上
    if getattr(sp, 'beard', None) is not None:
        cv.fill(fx + 2, fy + 5, 4, 1, shade(sp.beard, 0.94))
        cv.fill(fx + 2, fy + 6, 4, 2, shade(sp.beard, 0.86))
        cv.fill(fx + 3, fy + 7, 2, 1, shade(sp.beard, 0.76))

    # 头饰（外层头）
    ob = OUTER_BLOCKS['head']
    if sp.hair is not None:
        # 披发：外层头两侧与后脑铺发色，正面留空别挡脸
        h = sp.hair
        for face, k in (('right', 0.92), ('left', 0.88)):
            sx, sy, sw, sh = face_rect(ob, face)
            cv.fill(sx, sy + 2, sw, sh - 2, shade(h, k))
            cv.fill(sx, sy + 2, sw, 1, shade(h, k * 1.18))
        hx, hy, hw, hh = face_rect(ob, 'back')
        cv.fill(hx, hy + 1, hw, hh - 1, shade(h, 0.90))
        vx, vy, vw, vh = face_rect(ob, 'front')
        cv.fill(vx, vy + 1, 1, vh - 1, shade(h, 0.92))
        cv.fill(vx + vw - 1, vy + 1, 1, vh - 1, shade(h, 0.88))
    if sp.headgear == 'none':
        return
    g = sp.gear
    tx, ty, tw, td = face_rect(ob, 'top')
    ox, oy, ow, oh = face_rect(ob, 'front')
    if sp.headgear == 'band':
        # 金箍：窄环，正面 + 两侧 + 后脑各一道
        cv.fill(ox, oy + 1, ow, 1, g)
        cv.set(ox + 3, oy + 1, mix(g, WHITE, 0.55))       # 正中一点反光
        cv.set(ox + 4, oy + 1, mix(g, WHITE, 0.35))
        for face, k in (('right', 0.90), ('left', 0.86)):
            sx, sy, sw, sh = face_rect(ob, face)
            cv.fill(sx, sy + 1, sw, 1, shade(g, k))
        bx, by, bw, bh = face_rect(ob, 'back')
        cv.fill(bx, by + 1, bw, 1, shade(g, 0.80))
    elif sp.headgear == 'crown':
        # 三山冠：顶面三峰 + 正面一条冠带
        cv.fill(ox, oy, ow, 1, shade(g, 0.98))
        cv.fill_face(hb, 'top', shade(g, 1.02))
        cv.fill(tx + 1, ty, 2, 2, g)
        cv.fill(tx + 3, ty, 2, 3, mix(g, WHITE, 0.18))     # 中峰最高
        cv.fill(tx + 5, ty, 2, 2, g)
        for face, k in (('right', 0.90), ('left', 0.86)):
            sx, sy, sw, sh = face_rect(ob, face)
            cv.fill(sx, sy, sw, 2, shade(g, k))
        bx, by, bw, bh = face_rect(ob, 'back')
        cv.fill(bx, by, bw, 2, shade(g, 0.84))
        cv.fill(bx + 3, by, 2, 4, shade(g, 0.90))          # 后脑垂带
    elif sp.headgear == 'helmet':
        cv.fill_face(ob, 'top', shade(g, 1.04))
        cv.fill_face(ob, 'back', shade(g, 0.82))
        cv.fill(ox, oy, ow, 2, shade(g, 0.98))
        cv.fill(ox, oy + 1, ow, 1, shade(g, 0.78))
        cv.fill(ox, oy + 2, 1, 5, shade(g, 0.88))
        cv.fill(ox + ow - 1, oy + 2, 1, 5, shade(g, 0.84))


# ---------------------------------------------------------------- 躯干

def draw_body(cv, sp):
    bb = BASE_BLOCKS['body']
    base, light, dark = sp.base, sp.light, sp.dark
    for face, k in (('top', 1.04), ('bottom', 0.80), ('right', 0.90),
                    ('left', 0.86), ('back', 0.88), ('front', 1.0)):
        cv.fill_face(bb, face, shade(base, k))
    fx, fy, fw, fh = face_rect(bb, 'front')
    bx, by, bw, bh = face_rect(bb, 'back')

    if sp.torso == 'plate':
        # 甲片：上胸整块 + 两道横缝 + 左右暗边
        cv.fill(fx, fy, fw, 6, sp.plate)
        cv.fill(fx, fy, fw, 1, shade(sp.plate, 1.06))
        cv.fill(fx, fy + 2, fw, 1, shade(sp.plate, 0.86))
        cv.fill(fx, fy + 4, fw, 1, shade(sp.plate, 0.86))
        cv.fill(fx, fy + 5, fw, 1, shade(sp.plate, 0.80))
        cv.fill(fx, fy, 1, 6, shade(sp.plate, 0.74))
        cv.fill(fx + fw - 1, fy, 1, 6, shade(sp.plate, 0.70))
        # 甲缘镶边
        cv.fill(fx, fy + 6, fw, 1, sp.trim)
        cv.fill(bx, by, bw, 6, shade(sp.plate, 0.90))
        cv.fill(bx, by + 2, bw, 1, shade(sp.plate, 0.78))
        cv.fill(bx, by + 4, bw, 1, shade(sp.plate, 0.78))
        cv.fill(bx, by + 6, bw, 1, shade(sp.trim, 0.90))
    elif sp.torso == 'robe':
        cv.fill(fx, fy, fw, fh - 1, sp.plate)
        cv.fill(fx + 5, fy, 2, fh - 1, shade(sp.plate, 0.88))   # 斜襟
        cv.fill(fx + 5, fy, 1, fh - 1, sp.trim)
        cv.fill(bx, by, bw, bh - 1, shade(sp.plate, 0.92))

    # 腰封 / 腰带
    if sp.sash is not None:
        cv.fill(fx, fy + 7, fw, 2, sp.sash)
        cv.fill(fx, fy + 7, fw, 1, shade(sp.sash, 1.10))
        cv.fill(fx, fy + 8, fw, 1, shade(sp.sash, 0.78))
        cv.fill(bx, by + 7, bw, 2, shade(sp.sash, 0.92))
        cv.set(fx + 3, fy + 7, mix(sp.sash, WHITE, 0.50))       # 带扣
        cv.set(fx + 4, fy + 7, mix(sp.sash, WHITE, 0.50))

    # 下摆（虎皮裙 / 战裙）
    if sp.skirt is not None:
        cv.fill(fx, fy + 9, fw, 3, sp.skirt)
        cv.fill(fx, fy + 9, fw, 1, shade(sp.skirt, 1.06))
        cv.fill(fx + 2, fy + 10, 1, 2, shade(sp.skirt, 0.80))   # 褶
        cv.fill(fx + 5, fy + 10, 1, 2, shade(sp.skirt, 0.80))
        cv.fill(bx, by + 9, bw, 3, shade(sp.skirt, 0.90))
        if sp.stripe is not None:
            # 虎皮纹：下摆压几道深色斜纹
            for i in (0, 3, 6):
                cv.fill(fx + i, fy + 10, 2, 1, sp.stripe)
            cv.fill(bx + 1, by + 10, 2, 1, sp.stripe)
            cv.fill(bx + 5, by + 10, 2, 1, sp.stripe)

    # 两侧
    for face, k in (('right', 0.90), ('left', 0.86)):
        sx, sy, sw, sh = face_rect(bb, face)
        if sp.torso == 'plate':
            cv.fill(sx, sy, sw, 6, shade(sp.plate, k))
            cv.fill(sx, sy + 2, sw, 1, shade(sp.plate, k * 0.86))
            cv.fill(sx, sy + 6, sw, 1, shade(sp.trim, k))
        if sp.sash is not None:
            cv.fill(sx, sy + 7, sw, 2, shade(sp.sash, k))


# ---------------------------------------------------------------- 四肢

def draw_limbs(cv, sp):
    base, light, dark = sp.base, sp.light, sp.dark

    for part, k in (('rightArm', 1.0), ('leftArm', 0.97)):
        blk = BASE_BLOCKS[part]
        for face, kk in (('top', 1.06), ('bottom', 0.78), ('right', 0.90),
                         ('left', 0.86), ('back', 0.88), ('front', 1.0)):
            cv.fill_face(blk, face, shade(base, k * kk))
        fx, fy, fw, fh = face_rect(blk, 'front')
        bx, by, bw, bh = face_rect(blk, 'back')
        # 肩甲
        if sp.torso == 'plate':
            cv.fill(fx, fy, fw, 2, shade(sp.plate, k))
            cv.fill_face(blk, 'top', shade(sp.plate, k * 1.04))
            cv.fill(bx, by, bw, 2, shade(sp.plate, k * 0.90))
            for face, kk in (('right', 0.90), ('left', 0.86)):
                sx, sy, sw, sh = face_rect(blk, face)
                cv.fill(sx, sy, sw, 2, shade(sp.plate, k * kk))
        # 内侧暗缝，把手臂和躯干分开
        cv.fill(fx + fw - 1, fy + 2, 1, fh - 2, shade(base, 0.80 * k))
        cv.fill(fx, fy + 2, 1, fh - 2, shade(base, 0.86 * k))
        # 护腕
        if sp.bracers == 'gold':
            cv.fill(fx, fy + 8, fw, 2, sp.gear)
            cv.fill(fx, fy + 8, fw, 1, mix(sp.gear, WHITE, 0.30))
            cv.fill(bx, by + 8, bw, 2, shade(sp.gear, 0.88))
        if sp.stripe is not None:
            cv.fill(fx + fw - 1, fy + 2, 1, 6, shade(sp.stripe, k * 0.96))

    for part, k, edge in (('rightLeg', 1.0, 0), ('leftLeg', 0.97, 3)):
        blk = BASE_BLOCKS[part]
        for face, kk in (('top', 1.04), ('bottom', 0.76), ('right', 0.88),
                         ('left', 0.84), ('back', 0.86), ('front', 1.0)):
            cv.fill_face(blk, face, shade(base, k * kk))
        fx, fy, fw, fh = face_rect(blk, 'front')
        bx, by, bw, bh = face_rect(blk, 'back')
        if sp.skirt is not None:
            # 裙摆盖住大腿上两行
            cv.fill(fx, fy, fw, 2, shade(sp.skirt, k * 0.96))
            cv.fill(bx, by, bw, 2, shade(sp.skirt, k * 0.86))
        if sp.stripe is not None:
            cv.fill(fx + edge, fy + 2, 1, fh - 5, shade(sp.stripe, k * 0.94))
            cv.fill(bx + (3 - edge), by + 2, 1, bh - 5, shade(sp.stripe, k * 0.86))
        if sp.boots == 'dark':
            cv.fill(fx, fy + fh - 3, fw, 3, shade(dark, 0.92 * k))
            cv.fill(fx, fy + fh - 3, fw, 1, shade(dark, 0.74 * k))
            cv.fill(bx, by + bh - 3, bw, 3, shade(dark, 0.84 * k))
        elif sp.boots == 'gold':
            cv.fill(fx, fy + fh - 3, fw, 3, shade(sp.gear, k))
            cv.fill(fx, fy + fh - 3, fw, 1, shade(sp.gear, 0.78 * k))
            cv.fill(bx, by + bh - 3, bw, 3, shade(sp.gear, 0.88 * k))
        # 膝线
        cv.fill(fx, fy + 6, fw, 1, shade(base, 0.72 * k))


# ---------------------------------------------------------------- 披风

# 披风是**独立的 64×32 图**，只占左上角 22×17，不抢皮肤 UV。
# 布局与原版模板一致，和 lib/launcher/pixel_skin_outer_draw.dart 的
# paintCape 一一对应：
#   outside (1,1)  10×16 别人从背后看到的外面
#   inside  (12,1) 10×16 贴身体的内面
#   top (1,0) 10×1 / bottom (11,0) 10×1 / 左右 (0,1)、(11,1) 各 1×16 边条
# 其余像素全透明。图案只画在 outside 面——那面才是别人看得到的。
def draw_cape(sp):
    cv = Canvas(64, 32)
    base, trim = sp.cape, sp.cape_trim
    # outside：自上而下略暗，模拟布面自然下垂的明度衰减
    for i in range(16):
        cv.fill(1, 1 + i, 10, 1, shade(base, 1.06 - i * 0.018))
    # inside：贴身体那面稍亮
    for i in range(16):
        cv.fill(12, 1 + i, 10, 1, shade(base, 1.12 - i * 0.018))
    # 四条边条
    cv.fill(1, 0, 10, 1, shade(trim, 1.04))
    cv.fill(11, 0, 10, 1, shade(trim, 0.82))
    cv.fill(0, 1, 1, 16, shade(trim, 0.92))
    cv.fill(11, 1, 1, 16, shade(trim, 0.92))
    # border / emblem：外边上下各压一行 trim
    if sp.cape_style in ('border', 'emblem'):
        cv.fill(1, 1, 10, 1, shade(trim, 1.02))
        cv.fill(1, 16, 10, 1, shade(trim, 0.86))
    # emblem：居中 7 行菱形（x=2..8 / y=5..11），尺寸与 paintCape 一致
    if sp.cape_style == 'emblem' and sp.cape_emblem is not None:
        for row, half in enumerate((0, 1, 2, 3, 2, 1, 0)):
            cv.fill(5 - half, 5 + row, half * 2 + 1, 1,
                    shade(sp.cape_emblem, 1.18 - row * 0.06))
    return cv


def build(sp):
    cv = Canvas()
    draw_head(cv, sp)
    draw_body(cv, sp)
    draw_limbs(cv, sp)
    return cv


# ---------------------------------------------------------------- 抽卡变体

# 「再抽一轮」不能是空按钮：同规格同结果，必须真的改东西。
#
# v1 教训：拿"对比度/提亮"这种连续型杠杆做变异，在 64×64 上肉眼几乎为零——
# 三张变体摆一起分不出来，按钮等于没点。所以杠杆必须是**离散部件组合**：
#   头饰（无/额带/冠/盔） × 配色方案（冷银/玄黑/镀金/青玉/朱红） × 披风风格
# 三张候选之间至少差一个部件，才谈得上"抽卡"。
PALETTES = [
    ('cold', None),          # 原配色
    ('obsidian', '#2E323A'),  # 玄甲：整身压向冷黑
    ('gilt', '#C9A227'),      # 镀金：整身压向暖金
    ('jade', '#2F6B57'),      # 青玉
    ('crimson', '#8C2F27'),   # 朱红
]
CHIPS = [  # (头饰动作, 配色, 披风风格)
    (None, 'cold', None),        # 忠实原作
    ('prev', 'obsidian', 'plain'),
    ('next', 'gilt', 'border'),
    (None, 'jade', 'emblem'),
    ('next', 'crimson', 'plain'),
]

HEADGEAR_CYCLE = ['none', 'band', 'crown', 'helmet']


def _step_headgear(g, d):
    if g not in HEADGEAR_CYCLE:
        return g
    return HEADGEAR_CYCLE[(HEADGEAR_CYCLE.index(g) + d) % len(HEADGEAR_CYCLE)]


def variant(sp, idx, seed=0):
    """返回第 idx 个抽卡变体（深拷贝，不改原 spec）。"""
    import copy
    v = copy.copy(sp)
    gear_act, pal_name, cape_style = CHIPS[(seed + idx) % len(CHIPS)]

    if gear_act == 'next':
        v.headgear = _step_headgear(sp.headgear, 1)
        v.gear = mix(sp.gear, WHITE, 0.16)
    elif gear_act == 'prev':
        v.headgear = _step_headgear(sp.headgear, -1)

    target = dict(PALETTES)[pal_name]
    if target is not None:
        t = rgb(target)
        k = 0.42
        v.base = mix(sp.base, t, k)
        v.light = mix(sp.light, t, k * 0.55)
        v.dark = mix(sp.dark, t, k * 0.9)
        v.plate = mix(sp.plate, t, k * 0.8)

    if cape_style is not None and v.cape is not None:
        v.cape_style = cape_style

    stem = sp.file[:-4]
    v.file = '%s_v%d.png' % (stem, idx + 1)
    return v


def main():
    args = sys.argv[1:]
    if '--gacha' in args:
        # python tools\direct_skin_gen.py --gacha erlang-shen --out build\gacha --count 3
        name = args[args.index('--gacha') + 1]
        out = args[args.index('--out') + 1] if '--out' in args else 'build/gacha'
        count = int(args[args.index('--count') + 1]) if '--count' in args else 3
        seed = int(args[args.index('--seed') + 1]) if '--seed' in args else 0
        src = [s for s in SPECS if s.file[:-4] == name]
        if not src:
            print('没有这个角色：%s（可选：%s）' % (
                name, ', '.join(s.file[:-4] for s in SPECS)))
            return
        if not os.path.isdir(out):
            os.makedirs(out)
        sp = src[0]
        for i in range(count):
            v = variant(sp, i, seed)
            path = os.path.join(out, v.file)
            write_png(path, build(v))
            note = ''
            if v.cape is not None:
                cp = path[:-4] + '_cape.png'
                write_png(cp, draw_cape(v))
                note = ' + 披风'
            print('抽到 %-28s 头饰=%-6s %s' % (v.file, v.headgear, note))
        return

    out = args[0] if args else 'build/direct_test'
    if not os.path.isdir(out):
        os.makedirs(out)
    for sp in SPECS:
        path = os.path.join(out, sp.file)
        write_png(path, build(sp))
        note = ''
        if sp.cape is not None:
            cape_path = path[:-4] + '_cape.png'
            write_png(cape_path, draw_cape(sp))
            note = ' + ' + os.path.basename(cape_path)
        print('写出 %-34s %s%s' % (path, sp.name, note))


if __name__ == '__main__':
    main()
