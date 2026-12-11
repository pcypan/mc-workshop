# 槽位盘点：现有 12 个决策槽覆盖了哪些字段，还有哪些字段完全没被任何槽驱动。
#
# 为什么要这个：扩写器只输出 12 条决策槽，配方模型读它们来做选择。
# 一个字段如果没有任何槽提到，配方模型就只能靠"自己看图猜"，命中率极低
# （实证：eyeStyle=detailed 只有 10% 命中，而槽里明明写了推荐 detailed）。
#
# 用法：python tools/slot_coverage_audit.py
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# 扩写器的 12 个决策槽（从 prompt_expander.dart 的实际输出核对）
SLOTS = [
    'motif', 'rampSteps', 'edgeLight', 'eyeStyle', 'garmentStyle', 'hemCut',
    'colorLimit', 'ladder', 'materials', 'seams', 'face', 'pattern',
]

# 各槽实际驱动哪些"枚举/结构决策"类字段（来自扩写提示词正文，不含纯颜色字段）
SLOT_DRIVES = {
    'motif': ['（自由描述，不是字段）'],
    'rampSteps': ['outer.rampSteps'],
    'edgeLight': ['outer.edgeLight'],
    'eyeStyle': ['head.eyeStyle'],
    'garmentStyle': ['outer.garmentStyle'],
    'hemCut': ['outer.hemCut'],
    'colorLimit': ['colorLimit'],
    'ladder': ['（分层配色描述）'],
    'materials': ['（材质清单）'],
    'seams': ['body.chest', 'body.side', 'body.inner', 'body.emblem',
              'arms.shoulder', 'arms.wrist', 'legs.belt', 'legs.boot',
              'outer.cuffs', 'outer.shoulder', 'outer.sash',
              'outer.belt', 'outer.buckle', 'outer.collar',
              'outer.chestEmblem'],
    'face': ['head.brow', 'head.mouth', 'head.blush',
             # v12 新增，已并入 face 槽
             'head.jawStyle', 'head.eyeShape', 'head.pupilStyle',
             'head.eyeColorL', 'head.eyeColorR'],
    'pattern': ['body.pattern', 'arms.pattern', 'legs.pattern'],
}

# 头部 + 外层 + 披风的全部字段（枚举/结构类）
HEAD_STRUCT = ['crestStyle', 'foreheadGem', 'eyeStyle', 'jawStyle', 'eyeShape',
               'pupilStyle', 'mouthStyle', 'scar', 'beard', 'nose', 'faceAccent']
OUTER_STRUCT = ['hatStyle', 'garmentStyle', 'hemCut', 'glassesStyle',
                'cuffStyle', 'armStyle', 'legStyle', 'edgeLight',
                'rampSteps', 'trimOutline', 'recess']
CAPE_STRUCT = ['cape.style', 'cape.enabled']


def slot_of(field):
    """返回哪个槽驱动这个字段；None = 没有任何槽驱动。"""
    hit = []
    for s, fields in SLOT_DRIVES.items():
        for f in fields:
            if f == field or f.endswith('.' + field):
                hit.append(s)
    return hit


def main():
    driven = set()
    for fields in SLOT_DRIVES.values():
        driven.update(fields)

    def report(title, fields, prefix=''):
        print(f'\n=== {title} ===')
        miss = []
        for f in fields:
            key = prefix + f
            hits = slot_of(f)
            if hits:
                print(f'  {f:16} <- {" / ".join(hits)}')
            else:
                print(f'  {f:16} <- 无槽驱动  <<< 缺口')
                miss.append(f)
        return miss

    miss_head = report('头部结构字段', HEAD_STRUCT)
    miss_outer = report('外层结构字段', OUTER_STRUCT)
    miss_cape = report('披风结构字段', CAPE_STRUCT)

    print('\n' + '=' * 60)
    print(f'现有决策槽：{len(SLOTS)} 个 -> {", ".join(SLOTS)}')
    print(f'\n头部缺口 {len(miss_head)} 个：{", ".join(miss_head)}')
    print(f'外层缺口 {len(miss_outer)} 个：{", ".join(miss_outer)}')
    print(f'披风缺口 {len(miss_cape)} 个：{", ".join(miss_cape)}')

    # 缺口按"能否合并到同一个槽"分组
    print('\n--- 缺口可以合并成的候选槽 ---')
    groups = [
        ('headShape', ['crestStyle', 'foreheadGem'],
         '头顶装饰：发冠形态 + 额饰'),
        ('faceExtra', ['scar', 'beard', 'nose', 'faceAccent'],
         '面部附加：伤疤/胡须/鼻影/骨相 —— 可并入现有 face 槽'),
        ('hat', ['hatStyle', 'glassesStyle'],
         '头戴物：帽子形态 + 眼镜形态'),
        ('limbStyle', ['cuffStyle', 'armStyle', 'legStyle'],
         '四肢造型：袖口/手臂/腿部三选一'),
        ('cape', ['cape.enabled', 'cape.style'],
         '披风：开关 + 三选一样式'),
        ('trimOutline', ['trimOutline'], '轮廓描边（可渲染侧固定，类似 shading）'),
        ('recess', ['recess'], '凹陷深度（可渲染侧固定）'),
    ]
    for name, fields, desc in groups:
        print(f'  {name:14} 覆盖 {len(fields)} 个字段（{", ".join(fields)}）— {desc}')

    print(f'\n结论：最少需要新增 {len(groups) - 2} 个独立槽（去掉可按渲染侧固定的两类），')
    print(f'      若把 faceExtra 并入现有 face 槽，则为 {len(groups) - 3} 个新增槽。')


if __name__ == '__main__':
    main()
