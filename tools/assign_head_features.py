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

HAIR = [('bang', 30), ('bob', 24), ('short', 16), ('crop', 8),
        ('bun', 6), ('side', 6), ('long', 4), ('twintail', 3), ('mohawk', 3)]
# 权重不是拍的，是 tools/hair_from_namemc.py 在 163 张 NameMC 真人皮肤上
# 聚出来的簇占比：厚刘海/齐肩类 32%、最厚一类 26%、中等 19%、薄档 9%、小型 7%、
# 侧分 7%。我们把人家的「最厚一类（front 4）」收到 front 2（bob），因为
# 再往下压会把眉毛和 detailed 眼的上睫毛整行盖掉——真人 front=4 是因为
# 他们的眼睛本来就比我们低一行，动五官坐标是另一件事。
# 三种异型（long / twintail / mohawk）真人里合计不到 3%，但差异度收益最高，
# 各给 3% 保底出现。
# 眼型按权重而不是轮转：只有 detailed 能吃到「瞳孔 × 眼部轮廓 × 异色瞳」
# 那批组合，四档均分等于 3/4 的皮肤只有一种死板画法。
EYE_WEIGHTED = [('narrow', 40), ('detailed', 30), ('oval', 20), ('visor', 5),
                ('none', 5)]
EYE_SHAPE = ['auto', 'almond', 'round', 'sharp', 'half', 'wide']
SCAR = ['cheekL', 'cheekR', 'brow', 'cross']

# —— 下面这些权重全部来自 tools/face_features_from_namemc.py 的实测分布 ——
# 眼行数 1:50% / 2:17% / 3:8% / 4:25%，所以窄眼 40%、detailed 30%。
PUPIL_WEIGHTED = [('round', 40), ('vertical', 25), ('slit', 20), ('none', 15)]
BROW_WEIGHTED = [('straight', 45), ('thick', 25), ('angry', 20), ('sad', 10)]
# 嘴宽实测：满宽 52% / 6px 22% / 4px 8% → wide 40、line 20（4px）、grin 用 6px。
MOUTH_WEIGHTED = [('wide', 40), ('line', 20), ('smile', 15), ('smirk', 10),
                  ('grim', 8), ('grin', 5), ('fang', 2)]
NOSE_WEIGHTED = [('dot', 40), ('line', 35), ('bridge', 25)]
SCAR_WEIGHTED = [('cheekL', 40), ('cheekR', 25), ('brow', 20), ('cross', 15)]
CREST_WEIGHTED = [('center', 40), ('horns', 35), ('stripe', 25)]
JAW_WEIGHTED = [('plain', 45), ('round', 30), ('jawline', 15), ('chin', 10)]

# 正常肤色档：亮 → 深，覆盖亚洲/白/棕/深棕四类。用于把「金属脸/蓝灰脸」
# 的配额往人脸上挪一点——真人皮肤里绝大多数角色露出来的是正常肤色。
# 肤色档与占比：来自 tools/skin_tone_from_namemc.py 在 35 张「确实像皮肤」的
# 真人脸上下半脸众数的聚类（灰调簇已剔除，那是灰衣/护甲误判）。
# 原六档是拍的、且全是橙棕，缺「浅粉白」这一档——真人里它占 11%。
FLESH = [('#F2D6CA', 16), ('#DDA883', 29), ('#C2967B', 38),
         ('#6C5342', 9), ('#8C5A3C', 4), ('#803517', 4)]

# 发色档（色值, 权重/百分比）。真人皮肤的发色分布极偏：黑+深棕过半，
# 金/红/银是少数，蓝紫这种异色个位数。
#
# 为什么不再用「从原发色偏移 18–34°」那套：实测 10 条里 9 条落在
# #5F5F52 / #5F6C6E / #635C55 这种灰调上——因为原 palette.hair 本来就灰，
# 小幅偏移 + 压暗只会更灰。发色灰掉之后，剪影再怎么变，远看还是同一批人。
# 这里直接按分布给自然发色，明度与肤色的差距交给 painter 的 _hairVsFace 兜。
HAIR_TONES = [
    ('#1B1512', 26),  # 黑
    ('#2E211A', 18),  # 深棕
    ('#4A3123', 16),  # 棕
    ('#6B4226', 12),  # 栗
    ('#8B5E34', 6),   # 浅棕
    ('#C8993F', 6),   # 金
    ('#8C3A2A', 6),   # 红棕
    ('#A9A29B', 5),   # 亚麻灰
    ('#D8D3CB', 3),   # 银白
    ('#3A4E6B', 1),   # 蓝黑
    ('#5B4B6E', 1),   # 紫
]


def pick(name, salt, table):
    """按权重做确定性挑选：table = [(值, 权重), ...]。"""
    total = sum(w for _, w in table)
    v = h(name, salt, total)
    for val, w in table:
        if v < w:
            return val
        v -= w
    return table[-1][0]


def _pick_weighted(name, salt, table):
    """按权重（百分比）确定性挑一个值。table = [(值, 权重), ...]。"""
    total = sum(w for _, w in table)
    v = h(name, salt, total)
    for val, w in table:
        if v < w:
            return val
        v -= w
    return table[-1][0]


def is_flesh(hexstr):
    """判断一个颜色像不像正常皮肤：色相 15–45°、中等饱和、明度不极端。"""
    hh, s, l = _to_hsl(_rgb(hexstr))
    deg = hh * 360.0
    return 12.0 <= deg <= 50.0 and 0.12 <= s <= 0.72 and 0.30 <= l <= 0.90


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


def _scale_hex(hexstr, k):
    """按通道乘 k（保持色相，只压暗/提亮）。"""
    return _hex(tuple(c * k for c in _rgb(hexstr)))


def _blush_hex(skin_hex):
    """由肤色派生腮红色：同色相偏红 12°、饱和 +0.18、明度 +0.04。

    不直接给固定红：深肤色配亮粉红会变成两块贴纸，浅肤色配正红又太艳。
    """
    hh, s, l = _to_hsl(_rgb(skin_hex))
    hh = (hh + 0.965) % 1.0  # 往红方向偏约 12°
    s = min(1.0, s + 0.18)
    l = min(0.92, l + 0.04)
    return _hex(_from_hsl(hh, s, l))


def _from_hsl(hh, s, l):
    if s <= 0:
        v = int(round(l * 255))
        return (v, v, v)
    q = l * (1 + s) if l < 0.5 else l + s - l * s
    p = 2 * l - q

    def ch(t):
        t = t % 1.0
        if t < 1 / 6:
            v = p + (q - p) * 6 * t
        elif t < 0.5:
            v = q
        elif t < 2 / 3:
            v = p + (q - p) * (2 / 3 - t) * 6
        else:
            v = p
        return int(round(v * 255))

    return (ch(hh + 1 / 3), ch(hh), ch(hh - 1 / 3))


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
        # 正常肤色配额：70% 的「非肤色脸」（金属灰、护甲蓝）改成真人肤色，
        # 剩下的保留原来的机械/异色设定。改的是 palette.skin 本身，
        # 所以 head.base='skin' 就会跟着变。
        if not is_flesh(skin_hex) and h(name, 'flesh', 10) < 7:
            skin_hex = _pick_weighted(name, 'fleshhex', FLESH)
            pal['skin'] = skin_hex
            head['base'] = 'skin'
        # 发型按「真人皮肤聚出来的簇占比」加权挑（见 HAIR 注释）。
        head['hairStyle'] = _pick_weighted(name, 'hairstyle', HAIR)
        # 发色给**具体 hex**（hairHex 优先于槽位名），按自然发色配额挑。
        # 同时避开「发色与肤色色相几乎重合」的那一档（金发配黄脸、红棕配
        # 红脸会糊成一片），最多换两次。
        head['hairColor'] = 'hair'
        tone = _pick_weighted(name, 'hairtone', HAIR_TONES)
        for _ in range(2):
            th, ts, tl = _to_hsl(_rgb(tone))
            sh, ss, sl = _to_hsl(_rgb(skin_hex))
            dh = abs(th - sh)
            dh = min(dh, 1.0 - dh) * 360.0
            same_hue = dh < 12.0 and ts > 0.25
            if not same_hue:
                break
            tone = _pick_weighted(name, 'hairtone2', HAIR_TONES)
        head['hairHex'] = tone
        # 浅肤色 + 亮发色 = 整头一片白，脸没有轮廓（实测第 1、9 张：白肤配
        # 银白/亚麻发，脸和头发并成一块）。浅肤（明度 > 0.80）时把发色限到
        # 深色四档（黑/深棕/棕/栗），保证脸上有一条明确的发际线。
        if _lum(_rgb(skin_hex)) > 0.80 and _lum(_rgb(tone)) > 0.55:
            head['hairHex'] = HAIR_TONES[h(name, 'darkhair', 4)][0]
        # —— 面罩：真人 0.9%，这里给 4%（保留少量，但不再是一批里两成蒙脸） ——
        # 有面罩时发型退到 `slick`（只占最上一行），否则两层深色叠起来脸就没了。
        if h(name, 'mask', 100) < 4:
            head['maskStyle'] = 'half' if h(name, 'maskk', 2) == 0 else 'eyes'
            head['maskColor'] = 'trim'
            head['maskHex'] = _away_from(
                pal.get('trim') or '#1A1A1E', skin_hex, name,
                hue_deg=20 + h(name, 'maskhue', 2) * 10, gap=0.30)
            head['hairStyle'] = 'slick'

        # —— 眼型：按真人「眼行数」分布配 ——
        # 实测 1 行 50% / 2 行 17% / 3 行 8% / 4 行 25%。原来 detailed 吃 55%、
        # narrow 只有 18%，与真人正好反过来（真人半数是最细的一行眼）。
        head['eyeStyle'] = _pick_weighted(name, 'eye', EYE_WEIGHTED)
        head['eyeShape'] = EYE_SHAPE[h(name, 'shape', len(EYE_SHAPE))]
        head['pupilStyle'] = _pick_weighted(name, 'pupil', PUPIL_WEIGHTED)

        # —— 眉毛：真人绝大多数有眉（检测到的 13.6% 是被刘海盖住的），保留 85% ——
        if h(name, 'brow', 100) < 85:
            # 眉/嘴/鼻/须一律用**肤色派生的暗阶**，不用 palette 里的 trim：	rim 在浅肤脸上是近黑，五个五官叠上去整张脸就成了黑点集合（10 张里 2 张读不出五官）。真人皮肤的五官是同色族内压 2 档。\r\n            head['brow'] = _scale_hex(skin_hex, 0.55)
            head['browStyle'] = _pick_weighted(name, 'browstyle', BROW_WEIGHTED)
        else:
            head['brow'] = 'none'

        # —— 嘴：真人 41% 有明显嘴、但露脸角色几乎都该有嘴，取 60% ——
        # 宽度按实测 mouth_w 分布：满宽 52%、6px 22%、4px 8%。
        if h(name, 'mouth', 100) < 60:
            head['mouth'] = _scale_hex(skin_hex, 0.62)
            head['mouthStyle'] = _pick_weighted(name, 'mouthstyle', MOUTH_WEIGHTED)
        else:
            head['mouth'] = 'none'

        # —— 鼻影：真人 31% ——
        if h(name, 'noseon', 100) < 31:
            head['nose'] = _scale_hex(skin_hex, 0.80)
            head['noseStyle'] = _pick_weighted(name, 'nosestyle', NOSE_WEIGHTED)
        else:
            head['nose'] = 'none'

        # —— 腮红：真人 37%，颜色由肤色派生（同一色族内偏红、略提亮） ——
        if h(name, 'blushon', 100) < 37:
            head['blush'] = _blush_hex(skin_hex)
            head['blushStyle'] = 'band' if h(name, 'blushband', 10) < 3 else 'cheek'
        else:
            head['blush'] = 'none'

        # —— 胡须：真人「下半脸偏暗」34.6%，但那多数是下颌阴影；取 8% ——
        if h(name, 'beard', 100) < 8:
            head['beard'] = _scale_hex(skin_hex, 0.72)
        else:
            head['beard'] = 'none'

        # —— 疤痕：8×8 里做不出「疤」，只保留 6% 做点缀 ——
        if h(name, 'scar', 100) < 6:
            head['scar'] = 'light'
            head['scarStyle'] = _pick_weighted(name, 'scarstyle', SCAR_WEIGHTED)
        else:
            head['scar'] = 'none'

        # —— 额头/发冠/面部点缀：真人里少见，各给低配额 ——
        head['faceAccent'] = _scale_hex(skin_hex, 0.90) if h(name, 'accent', 100) < 10 else 'none'
        if h(name, 'crest', 100) < 5:
            head['crest'] = 'accent'
            head['crestStyle'] = _pick_weighted(name, 'creststyle', CREST_WEIGHTED)
        else:
            head['crest'] = 'none'
            head['crestStyle'] = 'none'
        head['foreheadGem'] = 'light' if h(name, 'gem', 100) < 4 else 'none'

        # —— 异色瞳：真人极少，4% ——
        if h(name, 'hetero', 100) < 4:
            head['eyeColorL'] = 'accent'
            head['eyeColorR'] = 'accent2'
        else:
            head['eyeColorL'] = 'none'
            head['eyeColorR'] = 'none'

        # —— 下颌：四种形状按可读性配（真人里方/圆都有） ——
        head['jawStyle'] = _pick_weighted(name, 'jaw', JAW_WEIGHTED)
        # 下颌色由肤色**派生**（明度 ×0.86、色相不变），而不是沿用 palette 里
        # 那个深棕/深灰槽：脸是浅肤、下颌是深棕时，row 14–15 会变成一条横贯
        # 全脸的深色带（10 张里有 3 张整张脸读成「戴了下巴护具」）。
        head['jaw'] = _scale_hex(skin_hex, 0.86)

        # 遮眼 guard：`bang`（厚刘海，压到第 10 行）会把 detailed 眼的
        # 上睫毛整行吃掉，四行结构只剩三行。遇到这种组合退成 `bob`
        # （只盖第 8–9 行，不碰眉眼）。
        if head['hairStyle'] == 'bang' and head['eyeStyle'] == 'detailed':
            head['hairStyle'] = 'bob'

        # 糊脸 guard：厚刘海 + 极暗发色 + 深肤色，三样叠起来脸只剩中轴一条
        # （10 张里有 1 张整脸读成黑块）。任一条命中就退成 `side`
        # （只占第 8 行 + 两鬓，露出额头）。
        dark_hair = _lum(_rgb(head['hairHex'])) < 0.20
        dark_skin = _lum(_rgb(skin_hex)) < 0.40
        if head['hairStyle'] == 'bang' and (dark_hair or dark_skin):
            head['hairStyle'] = 'side'

        # 腮红与胡须互斥：两个都是「下半脸铺色」，叠在一起读成橙色围嘴
        # （实测第 6 张）。胡须优先，腮红让路。
        if head['beard'] != 'none' and head['blush'] != 'none':
            head['blush'] = 'none'

    json.dump(data, io.open(args.out, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('已写入', args.out, len(data), '条')


if __name__ == '__main__':
    main()
