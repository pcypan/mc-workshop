"""把 6 个定稿角色的 IR 和「Python 引擎画出来的 RGBA」一起导出，给 Dart 侧对拍。

导出两样东西（成对）：
    build/ir/<name>.json    ops IR（Dart 执行器的输入）
    build/ir/<name>.rgba    Python 引擎的像素（Dart 输出要和它逐字节相同）

比 PNG 更适合对拍：PNG 编码器不同（Python zlib+filter0 / Flutter 引擎）
字节必然不同，但 RGBA 必须完全相同。

用法：python tools\\dump_ir.py [输出目录]
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import direct_skin_gen as dg  # noqa: E402
import spec_to_ops  # noqa: E402
import ultraman_gen as ug  # noqa: E402
import ultraman_to_ops  # noqa: E402


def dump_one(out, name, spec, canvas):
    with open(os.path.join(out, name + '.json'), 'w', encoding='utf-8') as f:
        json.dump(spec, f, ensure_ascii=False)
    raw = bytearray()
    for px in canvas.px:
        raw.extend(px)
    with open(os.path.join(out, name + '.rgba'), 'wb') as f:
        f.write(bytes(raw))
    return len(spec['ops'])


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else 'build/ir'
    if not os.path.isdir(out):
        os.makedirs(out)
    n = 0
    for sp in dg.SPECS:
        stem = sp.file[:-4]
        dump_one(out, stem, spec_to_ops.compile_skin(sp), dg.build(sp)); n += 1
        if sp.cape is not None:
            dump_one(out, stem + '_cape', spec_to_ops.compile_cape(sp), dg.draw_cape(sp)); n += 1
    for ch in ug.CHARACTERS:
        dump_one(out, ch.file[:-4], ultraman_to_ops.compile_ch(ch), ug.build(ch)); n += 1
    print('导出 %d 份 IR 到 %s（每份含 .json + .rgba）' % (n, out))


if __name__ == '__main__':
    main()
