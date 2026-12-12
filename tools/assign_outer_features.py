"""按真人皮肤实测比例分配「外层装备」：头饰 / 外套 / 袖子 / 下装 / 鞋 / 饰品。

背景：`RecipeOuter` 的默认值是「全开」（hat/jacket/sleeves/pants 都是 auto），
理由是「模型拿不准时一律填 none，于是皮肤变成一颗光方块」。这个修法方向对，
但幅度过头了——`tools/outfit_from_namemc.py` 在 145 张带 overlay 的真人皮肤上
量出来：真正穿外套的只有 48%、有下装 59%、有袖子 57%。我们 100% 全开，等于
给每个人套同一件套装，把身体差异也抹平了。

真人实测（分母 145，64×64 RGBA 且带 overlay 区）：
    hat overlay 89.7% ｜ 但其中 65.4% 正面 0 行覆盖 = 头发画在 overlay，不是帽子
    独立帽子 helmet 7.7% + bigcap 3.8% + hood 10.8% ≈ 22%
    jacket 48.3%   sleeves 56.6%   pants 58.6%   独立鞋 53.1%
    belt 15.9%   shoulder 8.3%   cuff 11.0%   collar 11.0%
    外套开合：全封闭 45.7% / 敞怀 20.0%
    鞋色 #0D0D0D #6B6B6B #444444 ｜ 外层主体色普遍比内层低饱和（#262626 #2A272C）

用法：
    python tools/assign_outer_features.py --in Output/recipes_full2.json \
        --out Output/recipes_outer.json --n 10
"""
import argparse
import colorsys
import io
import json


def h(name, salt, mod):
    """与 assign_head_features.py 同一套盐值哈希（稳定、与文件内容无关）。"""
    v = 0
    for ch in (name + '|' + salt):
        v = (v * 131 + ord(ch)) & 0xFFFFFFFF
    return v % mod


def pick_weighted(name, salt, table):
    total = sum(w for _, w in table)
    r = h(name, salt, total)
    acc = 0
    for k, w in table:
        acc += w
        if r < acc:
            return k
    return table[-1][0]


def rgb(hx):
    hx = (hx or '#808080').lstrip('#')
    if len(hx) == 8:
        hx = hx[2:]
    if len(hx) != 6:
        return (128, 128, 128)
    return tuple(int(hx[i:i + 2], 16) for i in (0, 2, 4))


def hx(c):
    return '#%02X%02X%02X' % tuple(max(0, min(255, int(round(v)))) for v in c)


def shift(hexstr, ds=0.0, dl=0.0):
    """降饱和 / 提暗：外层主体色普遍比内层低饱和（真人实测），这里统一压。"""
    r, g, b = [v / 255.0 for v in rgb(hexstr)]
    hh, l, s = colorsys.rgb_to_hls(r, g, b)
    s = max(0.0, min(1.0, s + ds))
    l = max(0.06, min(0.94, l + dl))
    r, g, b = colorsys.hls_to_rgb(hh, l, s)
    return hx((r * 255, g * 255, b * 255))


# —— 配额表（全部来自 outfit_from_namemc.py 的实测） ——
HAT = [('hair', 65), ('hood', 11), ('none', 10), ('helmet', 8), ('cap', 6)]
GARMENT = [('full', 46), ('outline', 34), ('open', 20)]
HEMCUT = [('none', 45), ('ragged', 25), ('split', 18), ('asym', 12)]
BOOT_TONES = ['#0D0D0D', '#6B6B6B', '#444444', '#2A2A2A']

JACKET_ON = 48
SLEEVE_ON = 57
PANTS_ON = 59
BOOT_ON = 53
BELT_ON = 16
SHOULDER_ON = 8
CUFF_ON = 11
COLLAR_ON = 11


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--in', dest='inp', required=True)
    ap.add_argument('--out', required=True)
    ap.add_argument('--n', type=int, default=10)
    args = ap.parse_args()

    data = json.load(io.open(args.inp, encoding='utf-8'))[:args.n]
    for it in data:
        name = it.get('name') or it.get('file', '')
        rec = it['recipe']
        pal = rec.setdefault('palette', {})
        out = rec.setdefault('outer', {})
        legs = rec.setdefault('legs', {})
        cloth = pal.get('cloth') or pal.get('base') or '#7A7A7A'
        skin = pal.get('skin') or '#E8BD93'
        arms = rec.setdefault('arms', {})
        body = rec.setdefault('body', {})

        def is_skin(slot):
            """内层这个槽是不是「裸露的皮肤」。"""
            if not isinstance(slot, str) or not slot:
                return False
            if slot.startswith('#'):
                return slot.upper() == skin.upper()
            return slot == 'skin'

        def wear(slot_key, part):
            """关掉外层时，内层不能还是皮肤，也不能留一块高亮。

            真人皮肤里「没有外套」占 52%，但看起来都穿着衣服——因为他们的
            内层（base 区）本身画的就是布料。我们的内层是「皮肤 + 套一层外壳」，
            直接照抄频率就会露出一身肉色。所以剥掉外层的同时把内层换成布料色：
            剪影上仍然「没有外套的厚度」，但至少是件贴身的衣服。

            次要槽（arms.shoulder / arms.wrist / body.chest …）常有 accent /
            light 这类高亮色，剥掉外套后会变成肩上一块亮斑，一并压暗。
            """
            if is_skin(part.get('base')):
                part['base'] = shift(cloth, ds=-0.08, dl=-0.10)
            for k in ('shoulder', 'wrist', 'lower', 'side', 'chest', 'center'):
                v = part.get(k)
                if not isinstance(v, str) or not v or v == 'none':
                    continue
                c = pal.get(v) or (v if v.startswith('#') else None)
                if not c:
                    continue
                r, g, b = [x / 255.0 for x in rgb(c)]
                if colorsys.rgb_to_hls(r, g, b)[1] > 0.72:
                    part[k] = shift(c, dl=-0.22)

        # —— 头饰：绝大多数是「头发画在 overlay」，独立帽子只占 22% ——
        hs = pick_weighted(name, 'hatstyle', HAT)
        out['hatStyle'] = hs
        if hs == 'none':
            out['hat'] = 'none'
            out['hatTrim'] = 'none'
        elif hs == 'hair':
            # 头发层用头顶发色，明度比 base 头发略亮一档（overlay 层受光）
            out['hat'] = shift(pal.get('hair') or '#3A2A22', dl=0.04)
            out['hatTrim'] = 'none'
        else:
            # helmet / cap / hood：独立的帽子，色相与衣服同一族、明度压暗
            out['hat'] = shift(cloth, ds=-0.05, dl=-0.12)
            out['hatTrim'] = pal.get('accent') or shift(cloth, dl=0.10) \
                if h(name, 'hattrim', 100) < 40 else 'none'

        # —— 外套：48% 有，52% 不穿（真人一半是「贴身衣物」） ——
        if h(name, 'jacket', 100) < JACKET_ON:
            out['jacket'] = shift(cloth, ds=-0.12, dl=-0.04)
            out['garmentStyle'] = pick_weighted(name, 'garment', GARMENT)
            out['hemCut'] = pick_weighted(name, 'hem', HEMCUT) \
                if out['garmentStyle'] != 'full' else 'none'
        else:
            out['jacket'] = 'none'
            out['garmentStyle'] = 'full'
            wear('jacket', body)
            out['hemCut'] = 'none'

        # —— 袖子 / 下装：各自独立（真人袖子 57%、下装 59%） ——
        # 有外套时袖子强制开：painter 在 sleeves='none' 但 armStyle='full' 时，
        # 手臂上段会露出一块浅色（读成裸肩），而真人「有外套无袖」的背心造型
        # 本来也只占少数。
        if out['jacket'] != 'none' or h(name, 'sleeve', 100) < SLEEVE_ON:
            out['sleeves'] = shift(cloth, ds=-0.10, dl=0.03)
            out['armStyle'] = 'auto' if out['jacket'] != 'none' else 'outline'
        else:
            out['sleeves'] = 'none'
            out['armStyle'] = 'full'
            wear('sleeves', arms)
        if h(name, 'pants', 100) < PANTS_ON:
            out['pants'] = shift(cloth, ds=-0.12, dl=-0.10)
            # 真人 pants_h 中位 0、p90 才 12：多数是「只盖住裤腰和上段」的
            # 短款，不是整条腿。所以默认走 outline（只描边露内层）。
            out['legStyle'] = pick_weighted(
                name, 'legstyle', [('outline', 55), ('full', 30), ('open', 15)])
        else:
            out['pants'] = 'none'
            out['legStyle'] = 'full'
            wear('pants', legs)

        # —— 鞋：53% 有独立鞋，色以近黑/深灰为主 ——
        if h(name, 'boot', 100) < BOOT_ON:
            legs['boot'] = BOOT_TONES[h(name, 'boottone', len(BOOT_TONES))]
        else:
            legs['boot'] = 'none'

        # —— 饰品：真人低频但确实存在（8%–16%），现在我们是 0 ——
        if h(name, 'belt2', 100) < BELT_ON:
            out['belt'] = pal.get('accent2') or pal.get('trim') or shift(cloth, dl=-0.16)
            out['buckle'] = pal.get('accent') or '#C8A050' \
                if h(name, 'buckle', 100) < 55 else 'none'
        else:
            out['belt'] = 'none'
            out['buckle'] = 'none'
        out['shoulder'] = pal.get('trim') or shift(cloth, dl=-0.10) \
            if h(name, 'shoulder', 100) < SHOULDER_ON else 'none'
        if h(name, 'cuff', 100) < CUFF_ON:
            out['cuffs'] = pal.get('accent') or pal.get('trim') or shift(cloth, dl=0.08)
            out['cuffStyle'] = 'frill' if h(name, 'cuffstyle', 10) < 3 else 'band'
        else:
            out['cuffs'] = 'none'
        if h(name, 'collar', 100) < COLLAR_ON:
            out['collar'] = pal.get('light') or pal.get('accent') or shift(cloth, dl=0.10)
        else:
            out['collar'] = 'none'
        # 斜挎带/胸徽真人不常见，给低配额点缀
        out['sash'] = pal.get('trim') or shift(cloth, dl=-0.12) \
            if h(name, 'sash', 100) < 5 else 'none'
        out['chestEmblem'] = 'accent' if h(name, 'chemb', 100) < 6 else 'none'
        # 眼镜：真人少见，3%
        if h(name, 'glasses', 100) < 3:
            out['glasses'] = 'trim'
            out['glassesStyle'] = ['round', 'square', 'visor'][h(name, 'gs', 3)]
        else:
            out['glasses'] = 'none'

    json.dump(data, io.open(args.out, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('已写入', args.out, len(data), '条')


if __name__ == '__main__':
    main()
