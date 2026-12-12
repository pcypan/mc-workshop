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


# —— 颜色工具：只为了在「离肤色够远」的前提下给出发色/面罩色 ——

def _rgb(hx):
    hx = (hx or '#808080').lstrip('#')
    if len(hx) == 8:
        hx = hx[2:]
    if len(hx) != 6:
        hx = '808080'
    return tuple(int(hx[i:i + 2], 16) for i in (0, 2, 4))


def _hex(rgb):
    return '#%02X%02X%02X' % tuple(max(0, min(255, int(round(c)))) for c in rgb)


def _lum(rgb):
    r, g, b = [c / 255.0 for c in rgb]
    return 0.299 * r + 0.587 * g + 0.114 * b


def _to_hsl(rgb):
    r, g, b = [c / 255.0 for c in rgb]
    mx, mn = max(r, g, b), min(r, g, b)
    l = (mx + mn) / 2
    if mx == mn:
        return 0.0, 0.0, l
    d = mx - mn
    s = d / (2 - mx - mn) if l > 0.5 else d / (mx + mn)
    if mx == r:
        hh = ((g - b) / d) % 6
    elif mx == g:
        hh = (b - r) / d + 2
    else:
        hh = (r - g) / d + 4
    return hh / 6.0, s, l


def _from_hsl(hh, s, l):
    def f(n):
        k = (n + hh * 12) % 12
        a = s * min(l, 1 - l)
        return l - a * max(-1, min(k - 3, 9 - k, 1))
    return tuple(int(round(f(n) * 255)) for n in (0, 8, 4))


def _shift(rgb, dh, dl):
    hh, s, l = _to_hsl(rgb)
    return _from_hsl((hh + dh) % 1.0, s, max(0.04, min(0.96, l + dl)))


def _away_from(seed_hex, skin_hex, name, hue_deg, gap):
    """把 seed 调成「色相偏离肤色、明度差 >= gap」的颜色。

    只在色相上躲开还不够：8×8 的脸上明度才是主因（2 阶色阶会把相近明度
    并成一阶），所以两条约束一起兜。
    """
    rgb = _rgb(seed_hex)
    skin_l = _lum(_rgb(skin_hex))
    sign = -1 if h(name, 'hue%d' % hue_deg, 2) else 1
    rgb = _shift(rgb, sign * hue_deg / 360.0, 0.0)
    for _ in range(14):
        if abs(_lum(rgb) - skin_l) >= gap:
            break
        rgb = _shift(rgb, 0.0, -0.05 if skin_l > 0.5 else 0.05)
    return _hex(rgb)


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
        pal = it['recipe'].get('palette') or {}
        base = head.get('base') or 'skin'
        skin_hex = base if str(base).startswith('#') else pal.get(str(base))
        if not str(skin_hex or '').startswith('#'):
            skin_hex = pal.get('skin') or '#E8BD93'
        # 发型按序号轮转保证「每批五种都出现」，具体哪张由名字哈希决定；
        # 前 5 张各一种，后 5 张再来一轮，避免 --n 10 时某型缺席。
        head['hairStyle'] = HAIR[i % len(HAIR)]
        # 发色给**具体 hex**（hairHex 优先于槽位名）：槽位只有十来个可选，
        # accent 常是荧光黄绿、dark 又跟下颌同色，怎么挑都会撞。
        head['hairColor'] = 'hair'
        head['hairHex'] = _away_from(
            pal.get('hair') or pal.get('trim') or '#5F5952', skin_hex, name,
            hue_deg=18 + h(name, 'hairhue', 3) * 8, gap=0.22)
        # 面罩只给 20%：全给等于全员蒙脸，脸的特征就白做了
        if h(name, 'mask', 10) < 2:
            head['maskStyle'] = 'half' if h(name, 'maskk', 2) == 0 else 'eyes'
            head['maskColor'] = 'trim'
            head['maskHex'] = _away_from(
                pal.get('trim') or '#1A1A1E', skin_hex, name,
                hue_deg=20 + h(name, 'maskhue', 2) * 10, gap=0.30)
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
