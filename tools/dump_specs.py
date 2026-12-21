"""导出「模型要写的 spec」和「Python 编译出来的 IR」，给 Dart 编译器对拍。

导出三样：
    build/specs/<name>.spec.json        26 字段的角色规格（模型只需要写这个）
    build/specs/<name>.ir.json          Python 编译出的皮肤 IR
    build/specs/<name>_cape.ir.json     Python 编译出的披风 IR（有披风才有）

Dart 侧 `DirectSpec.fromJson(spec)` 编译出来的 IR 必须和 .ir.json 结构完全相等。
相等了就等价于像素相等——执行器本身已经逐字节对拍过了。

用法：python tools\\dump_specs.py [输出目录]
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import direct_skin_gen as dg  # noqa: E402
import spec_to_ops  # noqa: E402


def hx(c):
    return None if c is None else '#%02X%02X%02X' % (c[0], c[1], c[2])


def spec_json(sp):
    """把 Spec 对象摊成 26 个字段的纯 JSON（模型看到的就是这个形状）。"""
    return {
        'name': sp.name,
        'base': hx(sp.base),
        'light': hx(sp.light),
        'dark': hx(sp.dark),
        'head': sp.head,
        'face': hx(sp.face),
        'eye': hx(sp.eye),
        'third_eye': hx(sp.third_eye),
        'headgear': sp.headgear,
        'gear': hx(sp.gear),
        'muzzle': hx(sp.muzzle),
        'ears': hx(sp.ears),
        'torso': sp.torso,
        'plate': hx(sp.plate),
        'trim': hx(sp.trim),
        'sash': hx(sp.sash),
        'skirt': hx(sp.skirt),
        'hair': hx(sp.hair),
        'bracers': sp.bracers,
        'boots': sp.boots,
        'stripe': hx(sp.stripe),
        'cape': hx(sp.cape),
        'cape_trim': hx(sp.cape_trim),
        'cape_style': sp.cape_style,
        'cape_emblem': hx(sp.cape_emblem),
        'beard': hx(getattr(sp, 'beard', None)),
    }


def write_json(path, data):
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, indent=1)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else 'build/specs'
    if not os.path.isdir(out):
        os.makedirs(out)
    n = 0
    for name, sp in spec_to_ops.regression():
        write_json(os.path.join(out, name + '.spec.json'), spec_json(sp))
        write_json(os.path.join(out, name + '.ir.json'), spec_to_ops.compile_skin(sp))
        if sp.cape is not None:
            write_json(os.path.join(out, name + '_cape.ir.json'),
                       spec_to_ops.compile_cape(sp))
        n += 1
    print('导出 %d 个角色规格到 %s' % (n, out))


if __name__ == '__main__':
    main()
