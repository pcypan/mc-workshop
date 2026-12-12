# 从 588 张真实 NameMC 皮肤挖"高辨识度小件"，生成可重着色的部件池 JSON。
#
# 三类资产：
#   categories.REGIONS —— 局部贴片（内层小块 + 外层半透明片），透明处不覆盖。
#   categories.PANELS  —— 完整 UV 面（头正/身正等），整块替换。
#   shells.SHELLS      —— 帽/外套/外袖/外裤的整套六面，从同一张皮肤挖，配套换色。
# 外层锚点按 kOuterBlocks 六面布局（见 pixel_skin_painter.dart 的 _OuterFaces）。
#
# ## 部件为什么存"模板"而不是死 RGB
# 重着色的前提是保留结构（眼睛的高光/瞳孔/描边三档不能糊成一片），所以每个像素
# 存的是相对信息：
#   l  = 该像素明度相对本部件主明度的档位 (-2..+2)
#   h  = 相对主色相的偏移 (度，钳到 -180..180)，中性色记 0
#   s  = 相对主饱和度的比例 (0..2)
#   a  = alpha（0=透明，部件可带镂空）
# 应用时给一个目标基色，逐像素 base.hsl + 偏移即可还原层次，再整体换色也不散架。
#
# ## 去重
# 真实皮肤里眼睛/衣领高度雷同（大量默认 Steve 派生），用模板量化后取签名去重，
# 同签名保留"对比度最高"的那份作为代表——辨识度强的优先。
#
# 输出 assets/skin_part_pool.json。bake 后由 lib/core/skin_part_pool.dart 读取。

import json
import os
import sys
import colorsys
import collections

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import load_png, luminance

RAW = 'D:/MCWorkshop/namemc_raw'
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                   '..', 'assets', 'skin_part_pool.json')

# 整面：单个完整 UV 面（全填满，整块替换，不是贴片）。
# 从 skin_feature_census 挑结构丰富的六面：头正88%/身正80%/头侧70% 等。
PANELS = {
    'headFace':  (8, 8, 8, 8),
    'headSide':  (0, 8, 8, 8),
    'headBack':  (24, 8, 8, 8),
    'bodyFront': (20, 20, 8, 12),
    'bodyBack':  (32, 20, 8, 12),
    # 右臂/右腿正面（内层 y16 区）。左侧四肢在 64×64 里另占 y48 区，
    # 不是同一块的左右镜像——必须单独挖，否则画面另一半永远没有款式可选。
    'armFront':  (44, 20, 4, 12),
    'legFront':  (4, 20, 4, 12),
    'leftArmFront': (36, 52, 4, 12),
    'leftLegFront': (20, 52, 4, 12),
}

# 联动壳：从同一张皮肤挖整套六面，保证颜色配套。
# 块起点 (x,y,w,d,h)，六面布局见 pixel_skin_painter.dart 的 _OuterFaces。
# key 对应 kOuterBlocks，只做 Steve 模型（宽4的袖/裤用右臂/右腿）。
SHELLS = {
    'hat':      (32, 0, 8, 8, 8),
    'jacket':   (16, 32, 8, 4, 12),
    'outerSleeve': (40, 32, 4, 4, 12),
    'pants':    (0, 32, 4, 4, 12),
}

# 内层整肢：四肢是立方体六面，只补 front 单面时侧面/背面仍黑。
# 块起点与 kBaseBlocks（pixel_skin_painter.dart）一一对应，六面布局与外层同构。
# rightArm[40,16,4,4,12] / leftArm[32,48,4,4,12]
# rightLeg[0,16,4,4,12]  / leftLeg[16,48,4,4,12]
LIMB_SHELLS = {
    'baseRightArm':  (40, 16, 4, 4, 12),
    'baseLeftArm':   (32, 48, 4, 4, 12),
    'baseRightLeg':  (0, 16, 4, 4, 12),
    'baseLeftLeg':   (16, 48, 4, 4, 12),
}

# (x0, y0, w, h)。内层是矩形替换块，外层是半透明叠加片。
REGIONS = {
    # —— 内层·头 ——
    'brow':      (8, 8, 8, 2),     # 眉眼上方
    'eye':       (8, 10, 8, 4),    # 眼睛带
    'mouth':     (8, 14, 8, 2),    # 嘴/胡须
    # —— 内层·躯干 ——
    'collar':    (20, 20, 8, 3),   # 衣领
    'chest':     (20, 23, 8, 6),   # 胸腹印花
    'hem':       (20, 29, 8, 3),   # 下摆
    # —— 内层·四肢（左右都是独立 UV 区，各自挖，不能靠块内镜像代替）——
    # 右臂 (44,20) / 右腿 (4,20) 在 y16 区；左臂 (36,52) / 左腿 (20,52) 在 y48 区。
    'sleeve':    (44, 20, 4, 4),   # 短袖口（上臂顶段）
    'glove':     (44, 29, 4, 3),   # 手套
    'belt':      (4, 20, 4, 3),    # 腰带
    'shoe':      (4, 29, 4, 3),    # 鞋
    'leftSleeve': (36, 52, 4, 4),  # 左臂短袖口
    'leftGlove':  (36, 61, 4, 3),  # 左手套
    'leftBelt':   (20, 52, 4, 3),  # 左腿腰带
    'leftShoe':   (20, 61, 4, 3),  # 左鞋
    # —— 外层·帽子（overlay UV）——
    # 帽子层六面 = 头层 +32：top(40,0) right(32,8) front(40,8) left(48,8) back(56,8)。
    # 之前 hatFront 挖的是 (32,8)（帽子右面、只 4 高）、hatSide 挖的是 (40,8)（正面），
    # 标签与 UV 面错位——用户点"帽檐"，花纹长在帽子侧面。
    'hatTop':    (40, 0, 8, 8),    # 帽顶
    'hatFront':  (40, 8, 8, 8),    # 帽子正面
    'hatSide':   (32, 8, 8, 8),    # 帽子右侧
    'hatBack':   (56, 8, 8, 8),    # 帽后
    # —— 外层·衣袖/裤 ——
    'jacket':    (20, 36, 8, 6),   # 外套胸前片
    'outerSleeve': (44, 36, 4, 6), # 右臂外袖
    'pants':     (4, 36, 4, 6),    # 右腿外裤腿正面
    # 左臂 outer 层在 x48 区：base 左臂 front (36,52)，outer 层再 +16 → (52,52)。
    # 原值 (44,52) 是左臂**背面**，贴上去后袖口出现在手臂后侧。
    'leftOuterSleeve': (52, 52, 4, 6),  # 左臂外袖（overlay x48 区）
    'leftPants': (4, 52, 4, 6),    # 左腿外裤腿正面
}

# 内层贴片所属的整面：用该面外圈的底色当"背景色"，把贴片里跟背景同色的
# 像素抠成透明。眼睛/衣领挖出来时带着原皮肤的肤色/布料底色，整块矩形贴到
# 别的肤色上就会留一圈方块边——这是"一眼看出是贴上去的"的根源。
PANEL_FOR = {
    'brow': 'headFace', 'eye': 'headFace', 'mouth': 'headFace',
    'collar': 'bodyFront', 'chest': 'bodyFront', 'hem': 'bodyFront',
    'sleeve': 'armFront', 'glove': 'armFront',
    'belt': 'legFront', 'shoe': 'legFront',
    'leftSleeve': 'leftArmFront', 'leftGlove': 'leftArmFront',
    'leftBelt': 'leftLegFront', 'leftShoe': 'leftLegFront',
}
MAX_PER_CATEGORY = 40   # 每类保留多少份代表，控制资产体积
MIN_OPAQUE = 4
MIN_COLORS = 2
MIN_LUMA_SPREAD = 12


def rgb_hsl(r, g, b):
    h, l, s = colorsys.rgb_to_hls(r / 255.0, g / 255.0, b / 255.0)
    return h * 360.0, s, l * 255.0


def hue_delta(a, b):
    d = (a - b + 180) % 360 - 180
    return d


def quant(v, step):
    return int(round(v / step)) * step


def panel_background(px, box):
    """取整面「边框环」的中位色，作为该面的背景色（肤色/布料底色）。

    贴片是从脸上/衣服上直接裁下来的矩形，四周裹着一圈它原本贴在什么底色上。
    用整面最外一圈像素做估计：脸的边缘是脸颊/额头，身体边缘是布料。
    """
    x0, y0, w, h = box
    ring = []
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            if x not in (x0, x0 + w - 1) and y not in (y0, y0 + h - 1):
                continue
            o = (y * 64 + x) * 4
            if px[o + 3] < 128:
                continue
            hh, ss, ll = rgb_hsl(px[o], px[o + 1], px[o + 2])
            ring.append((hh, ss, ll))
    if len(ring) < 4:
        return None
    ring.sort(key=lambda c: c[2])
    return ring[len(ring) // 2]


def is_background(hh, ss, ll, bg):
    """该像素是不是背景（该抠掉的底色）。色相/饱和接近，明度容差放宽。"""
    bh, bs, bl = bg
    if ss >= 0.12 and bs >= 0.12 and hue_delta(hh, bh) > 16:
        return False
    if abs(ss - bs) > 0.18:
        return False
    return abs(ll - bl) <= 26  # 明度按 0..255 计


def extract(px, box, bg=None):
    """返回 (模板 list, 主色 hsl, 质量分) 或 None。

    [bg] 给出时，与底色接近的像素会被抠成透明（见 PANEL_FOR）。"""
    x0, y0, w, h = box
    cells = []
    opaque_colors = []
    keyed = 0
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            o = (y * 64 + x) * 4
            r, g, b, a = px[o], px[o + 1], px[o + 2], px[o + 3]
            if a < 8:
                cells.append((0, 0, 0, 0, 0))
                continue
            hh, ss, ll = rgb_hsl(r, g, b)
            if bg is not None and is_background(hh, ss, ll, bg):
                cells.append((0, 0, 0, 0, 0))
                keyed += 1
                continue
            cells.append((hh, ss, ll, a, luminance((r, g, b))))
            opaque_colors.append((r, g, b, hh, ss, ll))

    if len(opaque_colors) < MIN_OPAQUE:
        return None
    uniq = len(set((c[0], c[1], c[2]) for c in opaque_colors))
    if uniq < MIN_COLORS:
        return None
    luma = [luminance((c[0], c[1], c[2])) for c in opaque_colors]
    if max(luma) - min(luma) < MIN_LUMA_SPREAD:
        return None

    # 主色 = 不透明像素里出现最多的色相族 + 中位明度/饱和
    hues = [c[3] for c in opaque_colors if c[4] >= 0.12]
    base_h = quant(collections.Counter(int(h // 20) * 20 for h in hues).most_common(1)[0][0] + 10
                   if hues else 0, 10) % 360
    base_s = sorted(c[4] for c in opaque_colors)[len(opaque_colors) // 2]
    base_l = sorted(c[5] for c in opaque_colors)[len(opaque_colors) // 2]

    tpl = []
    for hh, ss, ll, a, lum in cells:
        if a < 8:
            tpl.append({'a': 0, 'l': 0, 'h': 0, 's': 0})
            continue
        # 明度档：相对中位明度，22 为一档
        li = max(-2, min(2, int(round((ll - base_l) / 22))))
        # 色相偏移只有饱和够高才有意义
        hi = quant(hue_delta(hh, base_h), 15) if ss >= 0.12 else 0
        si = max(0, min(2, int(round(ss / max(base_s, 0.15)))))
        tpl.append({'a': 255 if a >= 128 else a, 'l': li, 'h': int(hi), 's': si})

    score = (max(luma) - min(luma)) + uniq * 4
    return tpl, {'h': base_h, 's': round(base_s, 3), 'l': round(base_l, 1)}, score


def signature(tpl):
    # 只按"骨架"去重：明度档 + 透明，不看色相/饱和。
    # 真实皮肤里同一款眼睛换了发色/肤色会被算成不同模板，合并掉才能让池子
    # 覆盖更多"结构不同"的款式，而不是塞满 24 份结构雷同的配色。
    return json.dumps([[c['a'] > 8, c['l']] for c in tpl], separators=(',', ':'))


def quality(tpl, w):
    """结构分：明度档越丰富、左右越对称越高（好部件的特征）。"""
    cells = tpl
    levels = set(c['l'] for c in cells if c['a'] > 8)
    h = len(levels)
    sym = 0
    total = 0
    for y in range(len(cells) // w):
        row = cells[y * w:(y + 1) * w]
        for x in range(w // 2):
            a, b = row[x], row[w - 1 - x]
            if a['a'] > 8 or b['a'] > 8:
                total += 1
                if a['l'] == b['l'] and (a['a'] > 8) == (b['a'] > 8):
                    sym += 1
    return h * 10 + (sym / max(total, 1)) * 20


def outer_faces(block):
    """块起点 (x,y,w,d,h) → 六面 [(wire,x,y,w,h)]，与 _OuterFaces 一致。
    顶底是 w×d，四个侧面是 (d或w)×h。"""
    x, y, w, d, h = block
    side_y = y + d
    front_x = x + d
    left_x = x + d + w
    back_x = x + 2 * d + w
    return [
        ('top',   x + d, y,      w, d),
        ('bottom',x + d + w, y,  w, d),
        ('right', x,      side_y, d, h),
        ('front', front_x,side_y, w, h),
        ('left',  left_x, side_y, d, h),
        ('back',  back_x, side_y, w, h),
    ]


def extract_shell(px, block):
    """从同一张皮肤挖整套六面。任一关键面全空则退回 None（该皮肤没穿这层）。"""
    faces = []
    opaque_total = 0
    for wire, x, y, w, h in outer_faces(block):
        got = extract(px, (x, y, w, h))
        if got is None:
            faces.append(None)
            continue
        tpl, base, score = got
        opaque_total += sum(1 for c in tpl if c['a'] > 8)
        faces.append({'wire': wire, 'w': w, 'h': h, 'pixels': tpl,
                      'base': base, 'score': score, 'anchor': [x, y]})
    # 至少要有一半面有内容，才算"这套壳真的存在"。
    present_idx = [i for i, f in enumerate(faces) if f is not None]
    if len(present_idx) < 3 or opaque_total < 16:
        return None
    # 缺失的面用同套最接近面的主色填一个纯色块（按该面自己的 w×h），保证六面齐全且配套。
    # 真实皮肤里帽子侧面常因纯色被 quality 过滤，但 3D 上那一面仍要有颜色。
    face_boxes = outer_faces(block)
    for i in range(len(faces)):
        if faces[i] is None:
            donor = faces[min(present_idx, key=lambda j: abs(j - i))]
            fw, fh = face_boxes[i][3], face_boxes[i][4]
            # 纯色模板：全不透明、明度档0、无偏移，重着色时跟整套一个基色。
            solid = [{'a': 255, 'l': 0, 'h': 0, 's': 1} for _ in range(fw * fh)]
            faces[i] = {
                'wire': face_boxes[i][0],
                'w': fw, 'h': fh,
                'pixels': solid,
                'base': dict(donor['base']), 'score': 0,
                'anchor': list(face_boxes[i][1:3]),
            }
    # 整套主色 = 各面 base 按不透明像素数加权的中位色相；明度/饱和取中位。
    present = [f for f in faces if f is not None]
    hues = [f['base']['h'] for f in present if f['base']['s'] >= 0.12]
    base_h = quant(collections.Counter(int(h // 20) * 20 for h in hues).most_common(1)[0][0] + 10
                   if hues else 0, 10) % 360
    base_s = round(sorted(f['base']['s'] for f in present)[len(present) // 2], 3)
    base_l = round(sorted(f['base']['l'] for f in present)[len(present) // 2], 1)
    # 中性色帽/外套的 base_s 很低，extract 会把像素 s 算成 0 → 重着色全灰无反应。
    # 壳是整套换色用的，至少给每像素 s=1，换色才生效（明度层次仍保留）。
    for f in faces:
        for c in f['pixels']:
            if c['a'] > 8 and c['s'] < 1:
                c['s'] = 1
    # 整套签名：六面的明度骨架拼起来，保证去重重的是"配套款式"。
    sig = json.dumps([[f['wire'], [[c['a'] > 8, c['l']] for c in f['pixels']]]
                      for f in faces if f is not None], separators=(',', ':'))
    score = sum(f['score'] for f in present)
    return faces, {'h': base_h, 's': base_s, 'l': base_l}, sig, score


def clip_background(px, cat, box):
    """给[该贴片]算一个可用的背景色；判不准就返回 None（保持原样）。

    抠掉的多是正常情况（眼睛四周本来就是脸），所以不按比例否决——
    只剩骨架时 extract 的 MIN_OPAQUE / MIN_COLORS 门槛会自然淘汰它。
    只有"几乎整块都是背景"（>95%）才认为估计错了，直接放弃。
    """
    panel = PANEL_FOR.get(cat)
    if panel is None:
        return None
    bg = panel_background(px, PANELS[panel])
    if bg is None:
        return None
    x0, y0, w, h = box
    total = 0
    hit = 0
    for y in range(y0, y0 + h):
        for x in range(x0, x0 + w):
            o = (y * 64 + x) * 4
            if px[o + 3] < 128:
                continue
            total += 1
            hh, ss, ll = rgb_hsl(px[o], px[o + 1], px[o + 2])
            if is_background(hh, ss, ll, bg):
                hit += 1
    if total == 0 or hit / total > 0.95:
        return None
    return bg


def main():
    files = sorted(f for f in os.listdir(RAW) if f.endswith('.png'))
    print(f'样本 {len(files)} 张')
    pool = {'version': 1, 'source': 'NameMC real skins', 'categories': {}, 'shells': {}}
    # 整面与贴片共用一套挖件/去重/评分，只是 REGIONS 不同。
    all_regions = {}
    all_regions.update(PANELS)
    all_regions.update(REGIONS)
    for cat, box in all_regions.items():
        best = {}
        seen = 0
        for fn in files:
            try:
                w, h, px = load_png(os.path.join(RAW, fn))
            except Exception:
                continue
            if w != 64 or h != 64:
                continue
            bg = clip_background(px, cat, box)
            got = extract(px, box, bg=bg)
            if got is None:
                continue
            seen += 1
            tpl, base, _ = got
            sig = signature(tpl)
            score = quality(tpl, box[2])
            old = best.get(sig)
            if old is None or score > old['score']:
                best[sig] = {
                    'id': f'{cat}_{len(best):03d}',
                    'category': cat,
                    'w': box[2],
                    'h': box[3],
                    'base': base,
                    'score': score,
                    'pixels': tpl,
                    'from': fn,
                }
        ranked = sorted(best.values(), key=lambda p: -p['score'])[:MAX_PER_CATEGORY]
        for p in ranked:
            p.pop('score', None)
        pool['categories'][cat] = ranked
        print(f'  {cat}: 有 {seen} 张合格, 去重 {len(best)} 种, 保留 {len(ranked)} 份')

    # —— 联动壳：同一张皮肤的六面成套（含内层四肢整肢）——
    all_shells = {}
    all_shells.update(SHELLS)
    all_shells.update(LIMB_SHELLS)
    for name, block in all_shells.items():
        best = {}
        seen = 0
        for fn in files:
            try:
                w, h, px = load_png(os.path.join(RAW, fn))
            except Exception:
                continue
            if w != 64 or h != 64:
                continue
            got = extract_shell(px, block)
            if got is None:
                continue
            seen += 1
            faces, base, sig, score = got
            old = best.get(sig)
            if old is None or score > old['score']:
                best[sig] = {
                    'id': f'{name}_{len(best):03d}',
                    'name': name,
                    'base': base,
                    'score': score,
                    'faces': faces,
                    'from': fn,
                }
        ranked = sorted(best.values(), key=lambda p: -p['score'])[:MAX_PER_CATEGORY]
        for p in ranked:
            p.pop('score', None)
            # 每面清掉自己的 score/base 冗余（整套统一用外层 base）。
            for f in p['faces']:
                if f is None:
                    continue
                f.pop('score', None)
                f.pop('base', None)
        pool['shells'][name] = ranked
        print(f'  [壳]{name}: 有 {seen} 张合格, 去重 {len(best)} 种, 保留 {len(ranked)} 份')

    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    with open(OUT, 'w', encoding='utf-8') as f:
        json.dump(pool, f, ensure_ascii=False, separators=(',', ':'))
    size = os.path.getsize(OUT)
    print(f'写出 {os.path.relpath(OUT)}: {size} 字节')


if __name__ == '__main__':
    main()
