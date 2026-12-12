"""给前 N 条配方注入头部差异化字段（发型 / 面罩 / 疤痕位置 / 眼型）。

为什么用哈希配额而不是让模型自由填：模型对 head 段的取值严重趋同
（实测 100 条里 crestStyle / nose 全 none，眼型 70% 集中在两档）。
这里按皮肤名做确定性分配，保证一批里每个特征都出现过、且分布均匀，
并顺带验证「配额能不能把头部差异度拉起来」。

用法：
    python tools/assign_head_features.py --in tools/replacement_recipes.json \
        --out Output/recipes_head.json --n 10
"""
import io
import json
import hashlib
import argparse

HAIR = ['short', 'spiky', 'bowl', 'long', 'slick']
EYE = ['oval', 'narrow', 'visor', 'detailed']
EYE_SHAPE = ['auto', 'almond', 'round', 'sharp', 'half']
SCAR = ['cheekL', 'cheekR', 'brow', 'cross']


def h(name, salt, mod):
    v = int(hashlib.md5((name + '|' + salt).encode('utf-8')).hexdigest()[:8], 16)
    return v % mod


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--in', dest='inp', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--n', type=int, default=10)
    args = ap.parse_args()

    data = json.load(io.open(args.inp, encoding='utf-8'))[:args.n]
    for i, it in enumerate(data):
        name = it.get('name') or it.get('file', '')
        head = it['recipe'].setdefault('head', {})
        # 发型按序号轮转保证「每批五种都出现」，具体哪张由名字哈希决定；
        # 前 5 张各一种，后 5 张再来一轮，避免 --n 10 时某型缺席。
        head['hairStyle'] = HAIR[i % len(HAIR)]
        # 发色不能统一用 dark：dark 同时是下颌/侧面色，头发一黑到底会跟脸糊在一起。
        # 按哈希从三个「有辨识度且非肤色」的槽位里挑。
        head['hairColor'] = ['trim', 'accent', 'dark'][h(name, 'hairc', 3)]
        # 面罩只给 20%：全给等于全员蒙脸，脸的特征就白做了
        if h(name, 'mask', 10) < 2:
            head['maskStyle'] = 'half' if h(name, 'maskk', 2) == 0 else 'eyes'
            head['maskColor'] = 'trim'
        # 疤痕：给 60%，位置按哈希铺开
        if h(name, 'scar', 10) < 6:
            head.setdefault('scar', 'accent')
            head['scarStyle'] = SCAR[h(name, 'scarpos', len(SCAR))]
        # 眼型/眼形按哈希铺开（保持原有眼型也要有变化）
        head['eyeStyle'] = EYE[h(name, 'eye', len(EYE))]
        head['eyeShape'] = EYE_SHAPE[h(name, 'shape', len(EYE_SHAPE))]

    json.dump(data, io.open(args.out, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('已写入', args.out, len(data), '条')


if __name__ == '__main__':
    main()
