"""把四款奥特曼的专用绘制函数翻成 ops，用来做词表压力测试。

验收标准不是"能画出来"，是**和 ultraman_gen.build(ch) 逐像素零差异**。
奥特曼这一套是通用 spec 词表完全表达不了的（头盔脸窗、中央鳍、头镖、
彩色计时器、胸板档），所以它走的是"词表外 → ops 覆盖"这条路，
正好检验原语集够不够、缺什么。

用法：
    python tools\\ultraman_to_ops.py --check
    python tools\\ultraman_to_ops.py --dump ultraman-taro build\\ops\\taro.json
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import dsl_skin  # noqa: E402
import ultraman_gen as ug  # noqa: E402
from spec_to_ops import dims, fc, fs, hx, mx, r, sh  # noqa: E402


def afill(x, y, w, h, color):
    return {'op': 'fill', 'x': x, 'y': y, 'w': w, 'h': h, 'color': color}


def varsof(ch):
    return {
        's_mid': hx(ch.silver[0]),
        's_light': hx(ch.silver[1]),
        's_dark': hx(ch.silver[2]),
        'red': hx(ch.red[0]),
        'red_dark': hx(ch.red[1]),
        'accent': hx(ch.accent),
        'eye': hx(ch.eye),
        'crest': hx(ch.crest_color),
        'timer': hx(ch.timer),
        'gold': ug.GOLD,
    }


def comp_head(ch):
    ops = [
        fc('head', 'top', sh('s_light', 1.02)),
        fc('head', 'bottom', sh('s_dark', 0.86)),
        fc('head', 'right', sh('s_mid', 0.88)),
        fc('head', 'left', sh('s_mid', 0.84)),
        fc('head', 'back', sh('s_mid', 0.80)),
        fc('head', 'front', 's_light'),
        r('head', 'front', 0, 2, 8, 1, sh('s_mid', 0.94)),
        r('head', 'front', 0, 6, 8, 2, sh('s_mid', 0.90)),
        r('head', 'front', 0, 7, 8, 1, sh('s_dark', 0.96)),
        # 眼：上排提亮、中排本色、下排收暗
        r('head', 'front', 1, 3, 2, 1, mx('eye', 'white', 0.16)),
        r('head', 'front', 1, 4, 2, 1, 'eye'),
        r('head', 'front', 1, 5, 2, 1, mx('eye', 's_dark', 0.18)),
        r('head', 'front', 5, 3, 2, 1, mx('eye', 'white', 0.16)),
        r('head', 'front', 5, 4, 2, 1, 'eye'),
        r('head', 'front', 5, 5, 2, 1, mx('eye', 's_dark', 0.18)),
        fs('head', 'front', 2, 3, mx('eye', 'white', 0.72)),
        fs('head', 'front', 5, 3, mx('eye', 'white', 0.72)),
        r('head', 'front', 3, 3, 2, 3, sh('s_mid', 0.94)),
        # 外层头盔
        fc('o_head', 'top', sh('s_light', 1.06)),
        fc('o_head', 'back', sh('s_mid', 0.82)),
        r('o_head', 'top', 3, 0, 2, dims('o_head', 'top')[1], 'crest'),
        r('o_head', 'top', 3, 0, 1, dims('o_head', 'top')[1],
          mx('crest', 'white', 0.30)),
    ]
    if ch.horns:
        ops += [
            fs('o_head', 'top', 1, 0, sh('gold', 1.08)),
            fs('o_head', 'top', 2, 0, 'gold'),
            fs('o_head', 'top', 5, 0, 'gold'),
            fs('o_head', 'top', 6, 0, sh('gold', 1.08)),
            fs('o_head', 'top', 1, 1, sh('gold', 0.86)),
            fs('o_head', 'top', 6, 1, sh('gold', 0.86)),
        ]
    if ch.crest == 'fin':
        ops += [
            {'op': 'face_clear', 'block': 'o_head', 'face': 'front'},
            r('o_head', 'front', 0, 0, 8, 2, sh('s_mid', 0.96)),
            r('o_head', 'front', 0, 0, 8, 1, sh('s_mid', 1.02)),
            r('o_head', 'front', 0, 1, 8, 1, sh('s_dark', 0.96)),
            r('o_head', 'front', 3, 0, 2, 2, 'crest'),
            r('o_head', 'front', 3, 0, 1, 2, mx('crest', 'white', 0.26)),
            r('o_head', 'front', 0, 2, 1, 5, sh('s_mid', 0.90)),
            r('o_head', 'front', 7, 2, 1, 5, sh('s_mid', 0.84)),
        ]
    for face, k in (('right', 0.90), ('left', 0.86)):
        sw = dims('o_head', face)[0]
        ops += [
            {'op': 'face_clear', 'block': 'o_head', 'face': face},
            r('o_head', face, 0, 0, sw, 5, sh('s_mid', k)),
            r('o_head', face, 0, 0, sw, 1, sh('s_light', k)),
            r('o_head', face, sw - 1, 1, 1, 4, sh('crest', k)),
        ]
    bw, bh = dims('o_head', 'back')
    ops += [
        r('o_head', 'back', 0, 0, bw, bh, sh('s_mid', 0.82)),
        r('o_head', 'back', 3, 0, 2, bh, sh('crest', 0.88)),
    ]
    return ops


def comp_body(ch):
    b = 's_mid'
    if ch.body_base == 'red':
        b = 'red'
    b_light = 's_light' if ch.body_base != 'red' else {'shade': ['red', 1.10]}
    b_dark = 's_dark' if ch.body_base != 'red' else 'red_dark'

    ops = []
    for face, k in (('top', 1.04), ('bottom', 0.80), ('right', 0.90),
                    ('left', 0.86), ('back', 0.88), ('front', 1.0)):
        ops.append(fc('body', face, sh(b, k)))

    # 正面
    if ch.body_base != 'red':
        ops += [
            r('body', 'front', 0, 0, 8, 2, 'red'),
            r('body', 'front', 0, 1, 8, 1, 'red_dark'),
        ]
        if ch.chest == 'collar':
            ops.append(r('body', 'front', 3, 0, 2, 1, sh('s_light', 1.02)))
    else:
        ops.append(r('body', 'front', 1, 0, 6, 1, sh('red_dark', 0.92)))
    if ch.chest == 'panel':
        ops += [
            r('body', 'front', 1, 0, 6, 6, sh('s_light', 1.02)),
            r('body', 'front', 1, 5, 6, 1, sh('s_mid', 0.90)),
            r('body', 'front', 0, 0, 1, 6, sh('s_dark', 0.92)),
            r('body', 'front', 7, 0, 1, 6, sh('s_dark', 0.92)),
        ]
    if ch.accent_zone == 'sides':
        ops += [
            r('body', 'front', 0, 2, 1, 7, sh('accent', 0.92)),
            r('body', 'front', 7, 2, 1, 7, sh('accent', 0.86)),
        ]
    ty = 3 if ch.chest != 'panel' else 2
    ops += [
        r('body', 'front', 2, ty - 1, 4, 4, mx('timer', 'black', 0.55)),
        r('body', 'front', 3, ty, 2, 2, 'timer'),
        fs('body', 'front', 3, ty, mx('timer', 'white', 0.75)),
        r('body', 'front', 0, 11, 8, 1, sh(b_dark, 0.90)),
    ]
    # 腹部中缝：原版写的是 `fh - ty - 3`，把面高(12)减掉了绝对 y(20+ty)，
    # 结果恒为负数 → range(负数) 空转，这行**从来没画出来过**。
    # 转译必须照抄这个结果（不画），否则和已发布的皮肤对不上。
    seam = 12 - (20 + ty) - 3
    if seam > 0:
        ops.append(r('body', 'front', 4, ty + 3, 1, seam, sh(b, 0.94)))

    # 背面
    if ch.body_base != 'red':
        ops += [
            r('body', 'back', 0, 0, 8, 2, sh('red', 0.92)),
            r('body', 'back', 3, 2, 2, 10, sh('red', 0.90)),
        ]
    else:
        ops.append(r('body', 'back', 2, 0, 4, 10, sh('s_mid', 0.96)))
    ops.append(r('body', 'back', 0, 10, 8, 1, sh('red', 0.86)))

    # 两侧
    for face, k in (('right', 0.90), ('left', 0.86)):
        sw = dims('body', face)[0]
        if ch.body_base != 'red':
            ops.append(r('body', face, 0, 0, sw, 2, sh('red', k)))
        else:
            ops.append(r('body', face, 0, 0, sw, 2, sh('red_dark', k)))
        ops.append(r('body', face, 0, 11, sw, 1, sh(b_dark, k * 0.92)))
        if ch.accent_zone == 'sides':
            ops.append(r('body', face, 0, 2, sw, 6, sh('accent', k * 0.95)))
    return ops


def comp_limbs(ch):
    ops = []
    for part, k in (('rightArm', 1.0), ('leftArm', 0.97)):
        a_mid = 's_mid'
        if ch.body_base == 'red' and ch.chest == 'panel':
            a_mid = {'shade': ['red', 0.98]}
        for face, kk in (('top', 1.06), ('bottom', 0.78), ('right', 0.90),
                         ('left', 0.86), ('back', 0.88), ('front', 1.0)):
            ops.append(fc(part, face, sh(a_mid, k * kk)))
        ops += [
            r(part, 'front', 0, 0, 4, 2, sh('red', k)),
            r(part, 'back', 0, 0, 4, 2, sh('red', k * 0.92)),
            fc(part, 'top', sh('red', k * 1.02)),
            r(part, 'right', 0, 0, dims(part, 'right')[0], 2, sh('red', k * 0.90)),
            r(part, 'left', 0, 0, dims(part, 'left')[0], 2, sh('red', k * 0.86)),
            r(part, 'front', 3, 2, 1, 10, sh(a_mid, 0.82 * k)),
            r(part, 'front', 0, 2, 1, 10, sh(a_mid, 0.88 * k)),
        ]
        if ch.arm_red in ('band', 'stripe'):
            ops += [
                r(part, 'front', 1, 7, 2, 2, sh('red', k * 0.98)),
                r(part, 'back', 0, 7, 4, 2, sh('red', k * 0.92)),
            ]
        if ch.arm_red == 'stripe':
            ops.append(r(part, 'front', 3, 9, 1, 1, sh('red', k)))
        if ch.arm_accent:
            ops += [
                r(part, 'front', 1, 4, 2, 4, sh('accent', k * 0.92)),
                r(part, 'back', 1, 4, 2, 4, sh('accent', k * 0.86)),
            ]
        if ch.horns:
            ops += [
                r(part, 'front', 0, 10, 4, 1, sh('gold', k)),
                r(part, 'back', 0, 10, 4, 1, sh('gold', k * 0.9)),
            ]

    for part, k, edge in (('rightLeg', 1.0, 0), ('leftLeg', 0.97, 3)):
        l_mid = 's_mid'
        if ch.body_base == 'red' and ch.leg_red == 'both':
            l_mid = {'shade': ['red', 0.98]}
        for face, kk in (('top', 1.04), ('bottom', 0.76), ('right', 0.88),
                         ('left', 0.84), ('back', 0.86), ('front', 1.0)):
            ops.append(fc(part, face, sh(l_mid, k * kk)))
        if ch.leg_red in ('boot', 'both'):
            ops += [
                r(part, 'front', 0, 9, 4, 3, sh('red', k)),
                r(part, 'back', 0, 9, 4, 3, sh('red', k * 0.92)),
                r(part, 'front', 0, 9, 4, 1, sh('red_dark', k)),
                r(part, 'back', 0, 9, 4, 1, sh('red_dark', k * 0.92)),
            ]
        if ch.leg_red in ('stripe', 'both'):
            ops += [
                r(part, 'front', edge, 1, 1, 8, sh('red', k)),
                r(part, 'back', 3 - edge, 1, 1, 8, sh('red', k * 0.92)),
            ]
        ops.append(r(part, 'front', 0, 6, 4, 1,
                     sh(mx(l_mid, 'black', 0.45), k)))
    return ops


def compile_ch(ch):
    return {'canvas': [64, 64], 'vars': varsof(ch),
            'ops': comp_head(ch) + comp_body(ch) + comp_limbs(ch)}


def check():
    total = 0
    for ch in ug.CHARACTERS:
        spec = compile_ch(ch)
        dsl = dsl_skin.run(spec)
        ref = ug.build(ch)
        bad = 0
        first = []
        for i in range(64 * 64):
            a, b = dsl.px[i], ref.px[i]
            if a[:3] != b[:3] or a[3] != b[3]:
                bad += 1
                if len(first) < 8:
                    first.append((i % 64, i // 64, a, b))
        print('%-22s %s  [%d ops]' % (
            ch.file[:-4], 'OK' if bad == 0 else '差 %d' % bad, len(spec['ops'])))
        for x, y, a, b in first:
            print('    (%2d,%d) ops=%s ref=%s' % (x, y, a, b))
        total += bad
    print('—' * 40)
    print('奥特曼回归：%s' % ('四款全零差异' if total == 0 else '%d 处不一致' % total))
    return total == 0


def main():
    args = sys.argv[1:]
    if '--check' in args:
        sys.exit(0 if check() else 1)
    if '--dump' in args:
        name = args[args.index('--dump') + 1]
        out = args[args.index('--dump') + 2]
        src = [c for c in ug.CHARACTERS if c.file[:-4] == name]
        if not src:
            raise SystemExit('没有这个角色：%s' % name)
        spec = compile_ch(src[0])
        d = os.path.dirname(out)
        if d and not os.path.isdir(d):
            os.makedirs(d)
        json.dump(spec, open(out, 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)
        print('写出 %s（%d 条 op）' % (out, len(spec['ops'])))
        return
    print(__doc__)


if __name__ == '__main__':
    main()
