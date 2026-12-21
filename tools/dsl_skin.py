"""DSL 直绘试点：**模型只写 ops，引擎内置**。

这条路的假设是"模型不该重写渲染器，只该描述画法"。所以本文件是唯一内置的
执行器，模型的产出是一段 JSON ops（受控原语序列），不碰 PNG 编码、不碰 UV 表。

原语只有 5 个（全部落在 Canvas 上）：
    fill_face      整面铺色
    face_rect      在某个面的坐标系里画一块（允许越界溢出到相邻面，冠峰要靠这个）
    face_set       在某个面里点一个像素
    fill           画布绝对坐标画一块（跨面长笔用）
    set            画布绝对坐标点一个像素

颜色只接受三种写法：
    "#RRGGBB"              字面量
    "base"                 引用 vars 里的命名色
    {"shade":["base",1.02]} 明度缩放
    {"mix":["eye","white",0.7]} 线性插值（t=0 取前，t=1 取后）

用法：
    python tools\\dsl_skin.py specs.json --out build\\dsl_head.png
    python tools\\dsl_skin.py specs.json --out ... --diff-head erlang-shen
        （和 direct_skin_gen.build(spec) 的头部区域逐像素对比）
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from ultraman_gen import (  # noqa: E402
    BASE_BLOCKS, OUTER_BLOCKS, Canvas, face_rect, mix, rgb, shade, write_png)

WHITE = (255, 255, 255, 255)
BLACK = (0, 0, 0, 255)


def blocks():
    """块名表：外层加 o_ 前缀，避免模型去记两套偏移。"""
    b = dict(BASE_BLOCKS)
    for k, v in OUTER_BLOCKS.items():
        b['o_' + k] = v
    return b


BLOCKS = blocks()


def col(expr, env):
    if isinstance(expr, str):
        if expr.startswith('#'):
            return rgb(expr)
        if expr == 'white':
            return WHITE
        if expr == 'black':
            return BLACK
        if expr in env:
            return env[expr]
        raise ValueError('未知颜色：%s' % expr)
    if isinstance(expr, dict):
        if 'shade' in expr:
            c, k = expr['shade']
            return shade(col(c, env), float(k))
        if 'mix' in expr:
            a, b, t = expr['mix']
            return mix(col(a, env), col(b, env), float(t))
    raise ValueError('看不懂的颜色表达式：%r' % (expr,))


def run(spec):
    env = {k: rgb(v) for k, v in spec.get('vars', {}).items()}
    w, h = spec.get('canvas', [64, 64])
    cv = Canvas(w, h)
    for i, op in enumerate(spec['ops']):
        try:
            kind = op['op']
            if kind == 'fill_face':
                cv.fill_face(BLOCKS[op['block']], op['face'],
                             col(op['color'], env))
            elif kind == 'face_rect':
                x, y, fw, fh = face_rect(BLOCKS[op['block']], op['face'])
                dx = op.get('dx', 0)
                dy = op.get('dy', 0)
                ww = op.get('w', fw - dx)
                hh = op.get('h', fh - dy)
                cv.fill(x + dx, y + dy, ww, hh, col(op['color'], env))
            elif kind == 'face_clear':
                x, y, fw, fh = face_rect(BLOCKS[op['block']], op['face'])
                cv.clear(x, y, fw, fh)
            elif kind == 'clear':
                cv.clear(op['x'], op['y'], op['w'], op['h'])
            elif kind == 'face_set':
                x, y, fw, fh = face_rect(BLOCKS[op['block']], op['face'])
                cv.set(x + op['dx'], y + op['dy'], col(op['color'], env))
            elif kind == 'fill':
                cv.fill(op['x'], op['y'], op['w'], op['h'],
                        col(op['color'], env))
            elif kind == 'set':
                cv.set(op['x'], op['y'], col(op['color'], env))
            else:
                raise ValueError('未知原语：%s' % kind)
        except Exception as e:
            raise SystemExit('第 %d 条 op 出错（%s）：%s' % (i + 1, op, e))
    return cv


def diff_head(path_json, name):
    """和手写引擎的头部区域逐像素对拍。"""
    import direct_skin_gen as dg

    spec = json.load(open(path_json, encoding='utf-8'))
    dsl = run(spec)
    src = [s for s in dg.SPECS if s.file[:-4] == name]
    if not src:
        raise SystemExit('没有这个角色：%s' % name)
    ref = dg.build(src[0])

    # 头部区域：内层头 x0..32 / 外层头 x32..56，行 0..9（外层头从 y=1 起 8 行）
    bad = []
    for y in range(0, 9):
        for x in range(0, 56):
            a = dsl.px[y * dsl.w + x]
            b = ref.px[y * ref.w + x]
            if a[:3] != b[:3] or a[3] != b[3]:
                bad.append((x, y, a, b))
    total = 9 * 56
    print('头部对拍：%d 像素，差异 %d 个（%.2f%%）' % (
        total, len(bad), 100.0 * len(bad) / total))
    for x, y, a, b in bad[:12]:
        print('  (%2d,%d) dsl=%s ref=%s' % (x, y, a, b))
    return not bad


def validate(path, cape=False):
    """校验器：模型不能给自己判过，这四条是硬断言。

    1. 尺寸在白名单里（皮肤 64×64 / 披风 64×32）
    2. alpha 必须二值（0 或 255），半透明会让游戏里出现鬼影
    3. 覆盖率在 0.20~0.85 之间（太低=画了个背心，太高=糊成一块）
    4. 头部正面不能整片空（那是"画了身体忘了头"）
    """
    from skin_probe_audit import decode_png

    w, h, px = decode_png(path)
    errs = []
    ok_sizes = {(64, 32)} if cape else {(64, 64)}
    if (w, h) not in ok_sizes:
        errs.append('尺寸 %dx%d 不在白名单 %s' % (w, h, sorted(ok_sizes)))
    alphas = set(p[3] for p in px)
    if not alphas <= {0, 255}:
        errs.append('alpha 不是二值：出现 %d 个中间值'
                    % len([a for a in alphas if a not in (0, 255)]))
    opaque = sum(1 for p in px if p[3] == 255)
    cov = opaque / float(len(px))
    if not 0.20 <= cov <= 0.85:
        errs.append('覆盖率 %.3f 超出 0.20~0.85' % cov)
    if not cape:
        # 头部正面在 (1..8, 1..8)，整片透明说明头没画
        face_opaque = sum(1 for y in range(1, 9) for x in range(1, 9)
                          if px[y * w + x][3] == 255)
        if face_opaque == 0:
            errs.append('头部正面整片透明（忘了画头？）')
    print('校验 %s：%s  尺寸 %dx%d 覆盖 %.3f' % (
        os.path.basename(path), '通过' if not errs else '不通过', w, h, cov))
    for e in errs:
        print('  ✗ ' + e)
    return not errs


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return
    if args[0] == '--validate':
        ok = True
        for p in args[1:]:
            ok = validate(p) and ok
        sys.exit(0 if ok else 1)
    path = args[0]
    spec = json.load(open(path, encoding='utf-8'))
    cv = run(spec)
    out = args[args.index('--out') + 1] if '--out' in args else 'build/dsl.png'
    d = os.path.dirname(out)
    if d and not os.path.isdir(d):
        os.makedirs(d)
    write_png(out, cv)
    print('写出 %s（%d 条 op）' % (out, len(spec['ops'])))
    if '--diff-head' in args:
        name = args[args.index('--diff-head') + 1]
        ok = diff_head(path, name)
        print('结论：%s' % ('零差异，ops 能替代手写函数' if ok else '有差异'))


if __name__ == '__main__':
    main()
