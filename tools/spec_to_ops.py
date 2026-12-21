"""spec → ops 编译器：把「角色规格」编译成 ops（唯一 IR）。

为什么要有这一步：ops 是执行器唯一认识的东西，spec 只是它的糖。编译器的存在
让「内置手写函数」和「模型写的差异 ops」进了同一台执行器——可对拍、可 diff、
修一次永久生效。

本文件把 direct_skin_gen 的 draw_head / draw_body / draw_limbs / draw_cape
逐行翻译成 ops，顺序、色阶系数、叠压关系全部照抄，目标是**逐像素零差异**。

用法：
    python tools\\spec_to_ops.py --check          # 回归集全量对拍
    python tools\\spec_to_ops.py --dump erlang-shen build\\ops\\erlang.json
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import direct_skin_gen as dg  # noqa: E402
import dsl_skin  # noqa: E402
from ultraman_gen import BASE_BLOCKS, OUTER_BLOCKS, face_rect  # noqa: E402

BLOCKS = dict(BASE_BLOCKS)
BLOCKS.update({'o_' + k: v for k, v in OUTER_BLOCKS.items()})


def hx(c):
    return '#%02X%02X%02X' % (c[0], c[1], c[2])


def sh(var, k):
    return {'shade': [var, k]}


def mx(a, b, t):
    return {'mix': [a, b, t]}


# ---------------------------------------------------------------- 原语

def fc(block, face, color):
    return {'op': 'fill_face', 'block': block, 'face': face, 'color': color}


def r(block, face, dx, dy, w, h, color):
    return {'op': 'face_rect', 'block': block, 'face': face,
            'dx': dx, 'dy': dy, 'w': w, 'h': h, 'color': color}


def fs(block, face, dx, dy, color):
    return {'op': 'face_set', 'block': block, 'face': face,
            'dx': dx, 'dy': dy, 'color': color}


def dims(block, face):
    """面的宽度和高度（不含原点），用来给 w/h 填默认值。"""
    _x, _y, w, h = face_rect(BLOCKS[block], face)
    return w, h


def varsof(sp):
    v = {
        'base': hx(sp.base), 'light': hx(sp.light), 'dark': hx(sp.dark),
        'face': hx(sp.face), 'eye': hx(sp.eye), 'gear': hx(sp.gear),
        'plate': hx(sp.plate), 'trim': hx(sp.trim),
    }
    for k in ('third_eye', 'muzzle', 'ears', 'sash', 'skirt', 'hair',
              'stripe', 'cape', 'cape_trim', 'cape_emblem', 'beard'):
        val = getattr(sp, k)
        if val is not None:
            v[k] = hx(val)
    return v


# ---------------------------------------------------------------- 头

def comp_head(sp):
    ops = [
        fc('head', 'top', sh('light', 1.02)),
        fc('head', 'bottom', sh('dark', 0.84)),
        fc('head', 'right', sh('base', 0.88)),
        fc('head', 'left', sh('base', 0.84)),
        fc('head', 'back', sh('base', 0.80)),
        fc('head', 'front', 'face'),
    ]

    if sp.head == 'monkey':
        ops += [
            r('head', 'front', 0, 0, 8, 3, 'base'),
            r('head', 'front', 0, 2, 8, 1, sh('base', 0.94)),
        ]
        if sp.muzzle is not None:
            ops += [
                r('head', 'front', 2, 5, 4, 2, 'muzzle'),
                r('head', 'front', 3, 4, 2, 1, 'muzzle'),
                r('head', 'front', 2, 5, 4, 1, sh('muzzle', 1.03)),
                r('head', 'front', 3, 6, 2, 1, sh('muzzle', 0.88)),
            ]
        if sp.ears is not None:
            ops += [
                r('head', 'front', 0, 3, 1, 3, 'ears'),
                r('head', 'front', 7, 3, 1, 3, 'ears'),
            ]
    else:
        ops += [
            r('head', 'front', 0, 2, 8, 1, sh('face', 0.90)),
            r('head', 'front', 0, 6, 8, 2, sh('face', 0.94)),
            r('head', 'front', 0, 7, 8, 1, sh('face', 0.86)),
        ]
        if sp.muzzle is not None:
            ops.append(r('head', 'front', 2, 5, 4, 2, 'muzzle'))

    ops += [
        r('head', 'front', 1, 3, 2, 1, 'eye'),
        r('head', 'front', 1, 4, 2, 1, mx('eye', 'dark', 0.18)),
        r('head', 'front', 5, 3, 2, 1, 'eye'),
        r('head', 'front', 5, 4, 2, 1, mx('eye', 'dark', 0.18)),
        fs('head', 'front', 2, 3, mx('eye', 'white', 0.70)),
        fs('head', 'front', 5, 3, mx('eye', 'white', 0.70)),
    ]

    if sp.third_eye is not None:
        ops += [
            r('head', 'front', 2, 1, 4, 3, sh('face', 0.86)),
            r('head', 'front', 3, 2, 2, 2, 'third_eye'),
            fs('head', 'front', 3, 2, mx('third_eye', 'white', 0.60)),
            fs('head', 'front', 4, 3, sh('third_eye', 0.70)),
        ]

    # 胡须：64×64 上唯一还能读出来的"人物标志"（关公美髯、老者白须）。
    # 只占正面下巴两行 + 上唇一行，压在口鼻之后再画，所以能盖住 muzzle。
    if getattr(sp, 'beard', None) is not None:
        ops += [
            r('head', 'front', 2, 5, 4, 1, sh('beard', 0.94)),
            r('head', 'front', 2, 6, 4, 2, sh('beard', 0.86)),
            r('head', 'front', 3, 7, 2, 1, sh('beard', 0.76)),
        ]

    if sp.hair is not None:
        sw, shh = dims('o_head', 'right')
        vw, vh = dims('o_head', 'front')
        bw, bh = dims('o_head', 'back')
        ops += [
            r('o_head', 'right', 0, 2, sw, shh - 2, sh('hair', 0.92)),
            r('o_head', 'right', 0, 2, sw, 1, sh('hair', 0.92 * 1.18)),
            r('o_head', 'left', 0, 2, sw, shh - 2, sh('hair', 0.88)),
            r('o_head', 'left', 0, 2, sw, 1, sh('hair', 0.88 * 1.18)),
            r('o_head', 'back', 0, 1, bw, bh - 1, sh('hair', 0.90)),
            r('o_head', 'front', 0, 1, 1, vh - 1, sh('hair', 0.92)),
            r('o_head', 'front', vw - 1, 1, 1, vh - 1, sh('hair', 0.88)),
        ]

    ow, oh = dims('o_head', 'front')
    tw, th = dims('o_head', 'top')
    bw2, bh2 = dims('o_head', 'back')
    sw2, sh2 = dims('o_head', 'right')

    if sp.headgear == 'band':
        ops += [
            r('o_head', 'front', 0, 1, ow, 1, 'gear'),
            fs('o_head', 'front', 3, 1, mx('gear', 'white', 0.55)),
            fs('o_head', 'front', 4, 1, mx('gear', 'white', 0.35)),
            r('o_head', 'right', 0, 1, sw2, 1, sh('gear', 0.90)),
            r('o_head', 'left', 0, 1, sw2, 1, sh('gear', 0.86)),
            r('o_head', 'back', 0, 1, bw2, 1, sh('gear', 0.80)),
        ]
    elif sp.headgear == 'crown':
        ops += [
            r('o_head', 'front', 0, 0, ow, 1, sh('gear', 0.98)),
            fc('head', 'top', sh('gear', 1.02)),
            r('o_head', 'top', 1, 0, 2, 2, 'gear'),
            r('o_head', 'top', 3, 0, 2, 3, mx('gear', 'white', 0.18)),
            r('o_head', 'top', 5, 0, 2, 2, 'gear'),
            r('o_head', 'right', 0, 0, sw2, 2, sh('gear', 0.90)),
            r('o_head', 'left', 0, 0, sw2, 2, sh('gear', 0.86)),
            r('o_head', 'back', 0, 0, bw2, 2, sh('gear', 0.84)),
            r('o_head', 'back', 3, 0, 2, 4, sh('gear', 0.90)),
        ]
    elif sp.headgear == 'helmet':
        ops += [
            fc('o_head', 'top', sh('gear', 1.04)),
            fc('o_head', 'back', sh('gear', 0.82)),
            r('o_head', 'front', 0, 0, ow, 2, sh('gear', 0.98)),
            r('o_head', 'front', 0, 1, ow, 1, sh('gear', 0.78)),
            r('o_head', 'front', 0, 2, 1, 5, sh('gear', 0.88)),
            r('o_head', 'front', ow - 1, 2, 1, 5, sh('gear', 0.84)),
        ]
    return ops


# ---------------------------------------------------------------- 躯干

def comp_body(sp):
    ops = []
    for face, k in (('top', 1.04), ('bottom', 0.80), ('right', 0.90),
                    ('left', 0.86), ('back', 0.88), ('front', 1.0)):
        ops.append(fc('body', face, sh('base', k)))

    fw, fh = dims('body', 'front')
    bw, bh = dims('body', 'back')

    if sp.torso == 'plate':
        ops += [
            r('body', 'front', 0, 0, fw, 6, 'plate'),
            r('body', 'front', 0, 0, fw, 1, sh('plate', 1.06)),
            r('body', 'front', 0, 2, fw, 1, sh('plate', 0.86)),
            r('body', 'front', 0, 4, fw, 1, sh('plate', 0.86)),
            r('body', 'front', 0, 5, fw, 1, sh('plate', 0.80)),
            r('body', 'front', 0, 0, 1, 6, sh('plate', 0.74)),
            r('body', 'front', fw - 1, 0, 1, 6, sh('plate', 0.70)),
            r('body', 'front', 0, 6, fw, 1, 'trim'),
            r('body', 'back', 0, 0, bw, 6, sh('plate', 0.90)),
            r('body', 'back', 0, 2, bw, 1, sh('plate', 0.78)),
            r('body', 'back', 0, 4, bw, 1, sh('plate', 0.78)),
            r('body', 'back', 0, 6, bw, 1, sh('trim', 0.90)),
        ]
    elif sp.torso == 'robe':
        ops += [
            r('body', 'front', 0, 0, fw, fh - 1, 'plate'),
            r('body', 'front', 5, 0, 2, fh - 1, sh('plate', 0.88)),
            r('body', 'front', 5, 0, 1, fh - 1, 'trim'),
            r('body', 'back', 0, 0, bw, bh - 1, sh('plate', 0.92)),
        ]

    if sp.sash is not None:
        ops += [
            r('body', 'front', 0, 7, fw, 2, 'sash'),
            r('body', 'front', 0, 7, fw, 1, sh('sash', 1.10)),
            r('body', 'front', 0, 8, fw, 1, sh('sash', 0.78)),
            r('body', 'back', 0, 7, bw, 2, sh('sash', 0.92)),
            fs('body', 'front', 3, 7, mx('sash', 'white', 0.50)),
            fs('body', 'front', 4, 7, mx('sash', 'white', 0.50)),
        ]

    if sp.skirt is not None:
        ops += [
            r('body', 'front', 0, 9, fw, 3, 'skirt'),
            r('body', 'front', 0, 9, fw, 1, sh('skirt', 1.06)),
            r('body', 'front', 2, 10, 1, 2, sh('skirt', 0.80)),
            r('body', 'front', 5, 10, 1, 2, sh('skirt', 0.80)),
            r('body', 'back', 0, 9, bw, 3, sh('skirt', 0.90)),
        ]
        if sp.stripe is not None:
            for i in (0, 3, 6):
                ops.append(r('body', 'front', i, 10, 2, 1, 'stripe'))
            ops += [
                r('body', 'back', 1, 10, 2, 1, 'stripe'),
                r('body', 'back', 5, 10, 2, 1, 'stripe'),
            ]

    sw, shh = dims('body', 'right')
    for face, k in (('right', 0.90), ('left', 0.86)):
        if sp.torso == 'plate':
            ops += [
                r('body', face, 0, 0, sw, 6, sh('plate', k)),
                r('body', face, 0, 2, sw, 1, sh('plate', k * 0.86)),
                r('body', face, 0, 6, sw, 1, sh('trim', k)),
            ]
        if sp.sash is not None:
            ops.append(r('body', face, 0, 7, sw, 2, sh('sash', k)))
    return ops


# ---------------------------------------------------------------- 四肢

def comp_limbs(sp):
    ops = []
    for part, k in (('rightArm', 1.0), ('leftArm', 0.97)):
        for face, kk in (('top', 1.06), ('bottom', 0.78), ('right', 0.90),
                         ('left', 0.86), ('back', 0.88), ('front', 1.0)):
            ops.append(fc(part, face, sh('base', k * kk)))
        fw, fh = dims(part, 'front')
        bw, bh = dims(part, 'back')
        if sp.torso == 'plate':
            ops += [
                r(part, 'front', 0, 0, fw, 2, sh('plate', k)),
                fc(part, 'top', sh('plate', k * 1.04)),
                r(part, 'back', 0, 0, bw, 2, sh('plate', k * 0.90)),
            ]
            sw, _sh = dims(part, 'right')
            for face, kk in (('right', 0.90), ('left', 0.86)):
                ops.append(r(part, face, 0, 0, sw, 2, sh('plate', k * kk)))
        ops += [
            r(part, 'front', fw - 1, 2, 1, fh - 2, sh('base', 0.80 * k)),
            r(part, 'front', 0, 2, 1, fh - 2, sh('base', 0.86 * k)),
        ]
        if sp.bracers == 'gold':
            ops += [
                r(part, 'front', 0, 8, fw, 2, 'gear'),
                r(part, 'front', 0, 8, fw, 1, mx('gear', 'white', 0.30)),
                r(part, 'back', 0, 8, bw, 2, sh('gear', 0.88)),
            ]
        if sp.stripe is not None:
            ops.append(r(part, 'front', fw - 1, 2, 1, 6,
                         sh('stripe', k * 0.96)))

    for part, k, edge in (('rightLeg', 1.0, 0), ('leftLeg', 0.97, 3)):
        for face, kk in (('top', 1.04), ('bottom', 0.76), ('right', 0.88),
                         ('left', 0.84), ('back', 0.86), ('front', 1.0)):
            ops.append(fc(part, face, sh('base', k * kk)))
        fw, fh = dims(part, 'front')
        bw, bh = dims(part, 'back')
        if sp.skirt is not None:
            ops += [
                r(part, 'front', 0, 0, fw, 2, sh('skirt', k * 0.96)),
                r(part, 'back', 0, 0, bw, 2, sh('skirt', k * 0.86)),
            ]
        if sp.stripe is not None:
            ops += [
                r(part, 'front', edge, 2, 1, fh - 5, sh('stripe', k * 0.94)),
                r(part, 'back', 3 - edge, 2, 1, bh - 5,
                  sh('stripe', k * 0.86)),
            ]
        if sp.boots == 'dark':
            ops += [
                r(part, 'front', 0, fh - 3, fw, 3, sh('dark', 0.92 * k)),
                r(part, 'front', 0, fh - 3, fw, 1, sh('dark', 0.74 * k)),
                r(part, 'back', 0, bh - 3, bw, 3, sh('dark', 0.84 * k)),
            ]
        elif sp.boots == 'gold':
            ops += [
                r(part, 'front', 0, fh - 3, fw, 3, sh('gear', k)),
                r(part, 'front', 0, fh - 3, fw, 1, sh('gear', 0.78 * k)),
                r(part, 'back', 0, bh - 3, bw, 3, sh('gear', 0.88 * k)),
            ]
        ops.append(r(part, 'front', 0, 6, fw, 1, sh('base', 0.72 * k)))
    return ops


# ---------------------------------------------------------------- 披风

def comp_cape(sp):
    ops = []
    for i in range(16):
        ops.append({'op': 'fill', 'x': 1, 'y': 1 + i, 'w': 10, 'h': 1,
                    'color': sh('cape', 1.06 - i * 0.018)})
    for i in range(16):
        ops.append({'op': 'fill', 'x': 12, 'y': 1 + i, 'w': 10, 'h': 1,
                    'color': sh('cape', 1.12 - i * 0.018)})
    ops += [
        {'op': 'fill', 'x': 1, 'y': 0, 'w': 10, 'h': 1,
         'color': sh('cape_trim', 1.04)},
        {'op': 'fill', 'x': 11, 'y': 0, 'w': 10, 'h': 1,
         'color': sh('cape_trim', 0.82)},
        {'op': 'fill', 'x': 0, 'y': 1, 'w': 1, 'h': 16,
         'color': sh('cape_trim', 0.92)},
        {'op': 'fill', 'x': 11, 'y': 1, 'w': 1, 'h': 16,
         'color': sh('cape_trim', 0.92)},
    ]
    if sp.cape_style in ('border', 'emblem'):
        ops += [
            {'op': 'fill', 'x': 1, 'y': 1, 'w': 10, 'h': 1,
             'color': sh('cape_trim', 1.02)},
            {'op': 'fill', 'x': 1, 'y': 16, 'w': 10, 'h': 1,
             'color': sh('cape_trim', 0.86)},
        ]
    if sp.cape_style == 'emblem' and sp.cape_emblem is not None:
        for row, half in enumerate((0, 1, 2, 3, 2, 1, 0)):
            ops.append({'op': 'fill', 'x': 5 - half, 'y': 5 + row,
                        'w': half * 2 + 1, 'h': 1,
                        'color': sh('cape_emblem', 1.18 - row * 0.06)})
    return ops


# ---------------------------------------------------------------- 对外

def compile_skin(sp):
    ops = comp_head(sp) + comp_body(sp) + comp_limbs(sp)
    return {'canvas': [64, 64], 'vars': varsof(sp), 'ops': ops}


def compile_cape(sp):
    return {'canvas': [64, 32], 'vars': varsof(sp), 'ops': comp_cape(sp)}


def regression():
    """回归集：2 个定稿角色 × (原版 + 3 个抽卡变体)。"""
    cases = []
    for sp in dg.SPECS:
        cases.append((sp.file[:-4], sp))
        for i in range(3):
            v = dg.variant(sp, i, 0)
            cases.append((v.file[:-4], v))
    return cases


def check():
    total_bad = 0
    for name, sp in regression():
        dsl = dsl_skin.run(compile_skin(sp))
        ref = dg.build(sp)
        bad = 0
        first = []
        for i in range(64 * 64):
            a, b = dsl.px[i], ref.px[i]
            if a[:3] != b[:3] or a[3] != b[3]:
                bad += 1
                if len(first) < 6:
                    first.append((i % 64, i // 64, a, b))
        line = '%-24s skin %s' % (name, 'OK ' if bad == 0 else '差 %d' % bad)
        if sp.cape is not None:
            dc = dsl_skin.run(compile_cape(sp))
            rc = dg.draw_cape(sp)
            cbad = 0
            for i in range(64 * 32):
                a, b = dc.px[i], rc.px[i]
                if a[:3] != b[:3] or a[3] != b[3]:
                    cbad += 1
            line += '  cape %s' % ('OK' if cbad == 0 else '差 %d' % cbad)
            bad += cbad
        print(line + ('   [%d ops]' % len(compile_skin(sp)['ops'])))
        for x, y, a, b in first:
            print('    (%2d,%d) ops=%s ref=%s' % (x, y, a, b))
        total_bad += bad
    print('—' * 46)
    print('回归结论：%s' % ('全部零差异' if total_bad == 0
                        else '共有 %d 个像素不一致' % total_bad))
    return total_bad == 0


def main():
    args = sys.argv[1:]
    if '--check' in args:
        ok = check()
        sys.exit(0 if ok else 1)
    if '--dump' in args:
        name = args[args.index('--dump') + 1]
        out = args[args.index('--dump') + 2]
        src = [s for s in dg.SPECS if s.file[:-4] == name]
        if not src:
            raise SystemExit('没有这个角色：%s' % name)
        spec = compile_skin(src[0])
        if src[0].cape is not None:
            spec['cape'] = compile_cape(src[0])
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
