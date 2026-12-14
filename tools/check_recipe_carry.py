# -*- coding: utf-8 -*-
"""对账：扩写 brief 的槽 → 配方 JSON 的字段，找出「brief 写了但落地丢了」。

为什么需要它：整条链路有三道硬保证（schema → RecipeHead.fromJson → painter），
但中间那一段——brief 的 17 个自然语言槽变成 JSON 的具体字段——是模型在做
映射，代码里没有任何校验。模型把 `hair = bob, black` 写成
`hairStyle:"bob"` 而不是 `"long"`，或者把 `mark = 左脸交叉疤` 整个咽掉，
都只会在看图时才发现。这个脚本把那段变成可检查的。

用法：
  python tools/check_recipe_carry.py build/regen/all.json
  python tools/check_recipe_carry.py build/regen/all.json --strict
  python tools/check_recipe_carry.py build/regen/all.json --dist

退出码：0 全部通过；1 有断链（--strict 时连「头发与肤色太近」也算断）。

规则只看 brief 里真的写了的槽，没写的不算漏：
  hair = <style>, <colour>   -> hairStyle 落成合法档位，hairHex 是 #RRGGBB
  mark = ...                 -> scar / maskStyle / beard 至少落一个
  face 行里的 brow/nose/blush/mouth=   -> 对应 head 字段不是 none
  face 行里的 xxxStyle=                -> 对应形状槽非空
"""
import io
import json
import re
import sys
from collections import Counter

HAIR_STYLES = {'none', 'hair', 'short', 'crop', 'side', 'bob', 'long', 'bang',
               'mohawk', 'bun', 'twintail', 'slick', 'swept', 'spiky', 'bowl',
               'part', 'partR', 'curtain', 'wispy', 'messy', 'longpart',
               'longpartR', 'ponytail'}
HEX = re.compile(r'^#[0-9A-Fa-f]{6}$')
SLOT = re.compile(r'^\s*([a-zA-Z]+)\s*=\s*(.+)$')


def parse_slots(text):
    out = {}
    for line in (text or '').split('\n'):
        m = SLOT.match(line)
        if m:
            out[m.group(1)] = m.group(2).strip()
    return out


def lum(hexv):
    r, g, b = (int(hexv[i:i + 2], 16) / 255.0 for i in (1, 3, 5))
    return 0.299 * r + 0.587 * g + 0.114 * b


def check_one(entry, strict):
    h = ((entry.get('recipe') or {}).get('head') or {})
    slots = parse_slots(entry.get('expanded'))
    miss = []

    if 'hair' in slots:
        hs = h.get('hairStyle') or 'none'
        hx = h.get('hairHex') or ''
        # `hair = none` 是合法答案（头盔/全包面罩下确实看不到头发），此时只
        # 要求 JSON 也别硬塞一个发型。之前一律要求非 none，4 张奥特曼全被
        # 判成断链——它们 brief 里明写 "head is fully covered by the silver
        # shell, no hair visible"。
        is_none = (slots.get('hair') or '').strip().lower().startswith('none')
        if is_none:
            if hs != 'none':
                miss.append('hair=none -> 却 hairStyle=%r' % hs)
        else:
            if hs not in HAIR_STYLES or hs == 'none':
                miss.append('hair -> hairStyle=%r' % hs)
            if not HEX.match(hx):
                miss.append('hair -> hairHex=%r' % hx)
            elif strict:
                pal = (entry.get('recipe') or {}).get('palette') or {}
                skin = pal.get(h.get('base') or 'skin') or ''
                if HEX.match(str(skin)):
                    gap = abs(lum(hx) - lum(skin))
                    if gap < 0.18:
                        miss.append('hair -> 发色 %s 与肤色 %s 明度差 %.2f'
                                    % (hx, skin, gap))

    if 'mark' in slots:
        # `mark = none` 是合法答案，且必须落到三个字段都为 none —— 这才是
        # 「一致」。之前把「brief 有 mark 行」等同于「一定有疤」，6 条全部
        # 误报断链。
        val = (slots.get('mark') or '').strip().lower()
        is_none = val.startswith('none')
        # 落点不止「疤/面罩/胡须」：额饰走 foreheadGem。crest（头冠/角）和
        # faceAccent（机械线、发光纹）在 brief 里由 headwear/motif 描述，
        # 语义上不属于 mark，所以只在「brief 说有 mark」的正向检查里放宽，
        # 反向（mark=none）不查它们——否则标准头盔角色会被判成矛盾。
        # 反向（mark=none）只查「脸上的标记」：疤、面罩、胡须。foreheadGem
        # 不在此列——它的真实来源经常是**头饰上的宝石**（crown-helm 的 brow
        # band、头盔的 brow emblem），brief 会把那颗宝石写在 headwear 里，
        # 模型于是落到 foreheadGem。abyssal-contractee / aqua-tempest 两条
        # 都是这个情况：mark=none 指的是「脸上无疤无面罩」，与头冠宝石不冲突。
        # 正向（brief 说有 mark）仍把 foreheadGem 算作落点，见下面 filled。
        strict_marks = ('scar', 'maskStyle', 'beard')
        # 整头覆盖物（纸袋、麻袋、全罩兜帽）走 outer.hatStyle，因为 maskStyle
        # 只有 half（盖下半脸）和 eyes（盖眼带）两档，都表达不了「整个头套住」。
        # paperbag-jester 重跑两次都是 hatStyle=cap + maskStyle=none，这是对
        # 的设计选择，不是丢字段。
        outer = (entry.get('recipe') or {}).get('outer') or {}
        cover = str(outer.get('hatStyle') or '')
        whole_head = cover in ('helmet', 'hood') or (
            cover not in ('', 'none', 'auto', 'hair')
            and re.search(r'bag|sack|veil|helm|mask|cover', val) is not None)
        if is_none:
            bad = [k for k in strict_marks if h.get(k) not in (None, '', 'none')]
            if outer.get('glasses') not in (None, '', 'none'):
                bad.append('outer.glasses')
            if bad:
                miss.append('mark=none -> 却有 %s 非空' % ','.join(bad))
        else:
            filled = [k for k in ('scar', 'maskStyle', 'beard', 'foreheadGem',
                                  'faceAccent', 'crest')
                      if h.get(k) not in (None, '', 'none')]
            # 眼镜不是 head 的字段：配方里落在 outer.glasses（颜色，'none'
            # 表示不戴）。bookbinder 的「round glasses」被误判成断链，因为
            # 上面 filled 只查 head 的四项，独独漏了眼镜这一路。
            glasses = outer.get('glasses')
            if glasses not in (None, '', 'none'):
                filled.append('outer.glasses')
            if not filled and not whole_head:
                # 按语义点名落点，报错能直接告诉人改哪个字段，而不是只报「都空」
                hint = []
                if re.search(r'glass|eyewear|spectacle|lens|monocle', val):
                    hint.append('outer.glasses(颜色)')
                if re.search(r'mustache|beard|stubble|sideburn|facial hair', val):
                    hint.append('head.beard(颜色)')
                if re.search(r'scar|slash|cut', val):
                    hint.append('head.scar')
                if re.search(r'mask|goggle', val):
                    hint.append('head.maskStyle')
                miss.append('mark=%s... -> 所有标记字段都空%s'
                            % (val[:18],
                               '（这条描述指向 %s）' % '/'.join(hint) if hint else ''))

    face = slots.get('face', '')
    # 无眉设计（面甲、头盔脸罩）：brief 会在别处写「没有单独的眉形 / no brows」，
    # 而 face 行仍填一个 brow 色以求字段完整。此时 head.brow=none 才是对的画法
    # （painter 里 none 就是不画眉），不该判断链。ultraman-taro 即此例。
    browless = re.search(r'no brows?|no eyebrows?|没有眉毛|没有眉|无眉|'
                         r'没有单独的眉|面甲|faceplate', entry.get('expanded') or '')
    for src in ('brow', 'nose', 'blush', 'mouth'):
        if re.search(r'\b%s\s*=\s*(?!none)\w' % src, face):
            if h.get(src) in (None, '', 'none'):
                if src == 'brow' and browless and h.get('browStyle'):
                    continue
                miss.append('face.%s -> head.%s 空' % (src, src))
    for key in ('browStyle', 'noseStyle', 'blushStyle', 'mouthStyle',
                'jawStyle', 'eyeShape'):
        if re.search(r'\b%s\s*=' % key, face):
            if h.get(key) in (None, '', 'none'):
                miss.append('face.%s -> head.%s 空' % (key, key))
    return miss, slots


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    strict = '--strict' in sys.argv
    show_dist = '--dist' in sys.argv
    path = args[0] if args else 'build/regen/all.json'
    data = json.load(io.open(path, encoding='utf-8'))
    data = [e for e in data if isinstance(e, dict) and e.get('ok') is True]

    rows, bad = [], 0
    for e in data:
        miss, slots = check_one(e, strict)
        rows.append((e.get('file') or e.get('name') or '?', len(slots), miss))
        if miss:
            bad += 1

    print('%-28s %4s  %s' % ('文件', '槽数', '落地情况'))
    print('-' * 92)
    for name, n, miss in rows:
        if miss:
            print('%-28s %4d  X ' % (name, n) + '; '.join(miss))
        else:
            print('%-28s %4d  ok' % (name, n))

    print('')
    print('对账 %d 条，断链 %d 条%s' % (len(rows), bad,
                                   '（strict）' if strict else ''))

    if show_dist or bad == 0:
        heads = [((e.get('recipe') or {}).get('head') or {}) for e in data]
        print('')
        print('--- 特征分布 ---')
        for key in ('hairStyle', 'browStyle', 'noseStyle', 'blushStyle',
                    'scarStyle', 'maskStyle', 'mouthStyle', 'eyeShape'):
            c = Counter(str(h.get(key)) for h in heads)
            top = ', '.join('%s %d%%' % (k, round(v * 100.0 / len(heads)))
                            for k, v in c.most_common(5))
            print('%-12s %2d 档  %s' % (key, len(c), top))
        nohair = sum(1 for h in heads if (h.get('hairStyle') or 'none') == 'none')
        print('%-12s 空 %d%%' % ('hairStyle', round(nohair * 100.0 / len(heads))))
        if heads:
            dark = sum(1 for h in heads
                       if HEX.match(str(h.get('hairHex') or ''))
                       and lum(h['hairHex']) < 0.22)
            print('%-12s 深色发 %d%%' % ('hairHex', round(dark * 100.0 / len(heads))))

    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
