# 从真实 NameMC 皮肤纹理反推 15 个渲染决策槽的真实分布。
#
# ## 为什么需要这个
#
# 现在扩写器里的所有枚举值，都是从渲染器源码反推出来的，不是从真实皮肤
# 归纳的。源码告诉你「渲染器支持哪些值」，但告诉不了你「真实玩家皮肤里
# 这些值各占多少」——而后者才是判断「这个槽该不该存在、默认值该是什么、
# 枚举边界在哪」的唯一依据。
#
# ## 15 槽 → 可测量指标的映射
#
# 每个槽都必须能从 64×64 像素算出量化指标，否则这个分析就是空话：
#
#  1. motif         ← 全图剪影：不透明像素数、头部/躯干/四肢覆盖比
#  2. rampSteps     ← 单一面内的明度阶数（相邻色阶差 >8 记一阶）
#  3. edgeLight     ← 外层壳边缘的亮像素占比（比内层同位置亮多少）
#  4. eyeStyle      ← 头部正面眼睛区的行数结构（几行有非肤色像素）
#  5. headwear      ← 头顶 UV 区是否被覆盖 + 覆盖行数（hair/cap/hood/helmet）
#  6. garmentStyle  ← 躯干外层与内层的关系（是否露出内层 → outline/open）
#  7. limbStyle     ← 四肢末端的裸露行数（前臂/小腿下端是皮肤色？）
#  8. cuffStyle     ← 袖口两行的色带对比（有无实带 / 明暗交替褶边）
#  9. hemCut        ← 下摆行的透明度/锯齿（ragged/split/asym/none）
# 10. colorLimit    ← 全图去重色数
# 11. ladder        ← 头/躯干/四肢/靴 四级的平均明度排序
# 12. materials     ← 各部件明度方差（低=单一材质，高=多材质）
# 13. seams         ← 部件接缝处的明度突变点数量
# 14. face          ← 额头下沿到下巴的可用行数（被头饰遮掉多少）
# 15. pattern       ← 同一面内重复的 2×2 色块周期（条纹/格子/点）
#
# ## 口径纪律（都是踩过坑的）
#
# · 「肤色」判据不能写死 hex。Minecraft 皮肤肤色跨度极大（米白到深棕），
#   必须用「该皮肤自己最亮的非白、低饱和、暖色相」动态判定。
# · 层内明度阶数用「唯一明度值个数」而不是「直方图峰数」——后者对噪声敏感。
#   Minecraft 纹理是调色板压缩过的，本身就很少噪声，这是可依赖的前提。
# · 色数用整图去重（含 alpha），这与渲染器的 colorLimit 口径一致。

import collections
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import (load_png, SURFACES, OUTER_BLOCKS,
                                 face_px, luminance)

RAW_DIR = 'D:/MCWorkshop/namemc_raw'


# ---------------------------------------------------------------- 基础工具

def sat(c):
    r, g, b = c[0], c[1], c[2]
    mx, mn = max(r, g, b), min(r, g, b)
    return 0 if mx == 0 else (mx - mn) / mx


def hue(c):
    r, g, b = [v / 255.0 for v in c[:3]]
    mx, mn = max(r, g, b), min(r, g, b)
    d = mx - mn
    if d == 0:
        return 0
    if mx == r:
        h = ((g - b) / d) % 6
    elif mx == g:
        h = (b - r) / d + 2
    else:
        h = (r - g) / d + 4
    return h * 60


def get(px, w, x, y):
    o = (y * w + x) * 4
    if px[o + 3] < 8:
        return None
    return (px[o], px[o + 1], px[o + 2])


def uniq_lums(pixels, tol=8):
    """一行/一面内唯一的明度值个数（相差 <=tol 的合并）。"""
    ls = sorted(luminance(p) for p in pixels)
    if not ls:
        return 0
    n = 1
    last = ls[0]
    for v in ls[1:]:
        if v - last > tol:
            n += 1
            last = v
    return n


def detect_skin_tones(px, w, h):
    """动态判定这张皮肤的肤色集合。

    ## 为什么不再用「全局色相阈值」

    第一版用「sat<0.5 且 hue 10-50 且 lum>80」筛全图，结果 231/570（40.5%）
    的皮肤被判成「整张脸没有肤色」。逐张翻像素后发现全是**误判**：

      · 02bf9db0 脸是纯白 F4F9FF —— lum 通过，但 hue 是冷色被卡
      · 069f740e 脸是 F29F5F 橙 —— sat≈0.59 略超 0.5 被卡（暖肤色被误杀）
      · 037fe215 暗紫调皮肤，脸明度只有 ~0x86，hue 不在暖区
      · 05f6675e 脸是 CDE0DE 青灰（机器人/史莱姆），本来就不是人类肤色

    Minecraft 肤色跨度太大，「暖色相」这个假设本身就是错的——史莱姆、
    苦力怕、机器人、僵尸都有非人类肤色，而它们照样有「脸」这个概念。

    ## 现在的做法：从头部正面区域内部归纳，而不是从全图猜

    真正稳定的信号是：**头部正面区域内出现频次最高的那几组颜色就是这张
    皮肤的「脸色」**，无论它是米白、深棕、橙、青灰还是纯白。理由：
    脸部 8×8 里肤色永远是最大色块，眼睛/嘴/腮红只占少数像素。

    只保留一条弱约束：饱和度极高（sat>0.75）的通常是装饰色（红色围巾、
    绿色面罩），不是脸色，排除。
    """
    fx, fy, fw, fh = SURFACES['head'][0]
    counts = collections.Counter()
    reps = {}
    for yy in range(fy, fy + fh):
        for xx in range(fx, fx + fw):
            c = get(px, w, xx, yy)
            if c is None:
                continue
            if sat(c) > 0.75:          # 极端饱和 = 装饰色，不当脸色
                continue
            key = (c[0] // 12, c[1] // 12, c[2] // 12)
            counts[key] += 1
            reps.setdefault(key, c)
    if not counts:
        return []
    # 取覆盖头部正面 >=30% 的色组作为肤色（一张脸通常 1-3 档）
    total = sum(counts.values())
    tones = []
    for key, cnt in counts.most_common():
        if cnt / total < 0.30 and tones:
            break
        tones.append(reps[key])
        if len(tones) >= 4:
            break
    return tones


def is_skin_like(c, tones):
    if c is None:
        return False
    for t in tones:
        if abs(c[0] - t[0]) <= 22 and abs(c[1] - t[1]) <= 22 and abs(c[2] - t[2]) <= 22:
            return True
    return False


# ---------------------------------------------------------------- 15 槽分析

def analyze(path):
    w, h, px = load_png(path)
    tones = detect_skin_tones(px, w, h)
    rec = {'hash': os.path.basename(path).replace('.png', '')}

    # --- 基础：全域统计 ---
    all_opaque = []
    for y in range(h):
        for x in range(w):
            c = get(px, w, x, y)
            if c:
                all_opaque.append(c)
    rec['opaque_px'] = len(all_opaque)
    rec['distinct_colors'] = len(set(all_opaque))
    rec['skin_tone_count'] = len(tones)

    # --- 1. motif：各部件覆盖率 ---
    cov = {}
    for part, faces in SURFACES.items():
        total = sum(f[2] * f[3] for f in faces)
        filled = sum(len(face_px(px, w, *f)) for f in faces)
        cov[part] = round(filled / total, 3) if total else 0
    rec['part_fill'] = cov

    # --- 2. rampSteps：躯干正面的唯一明度阶数 ---
    body_front = face_px(px, w, *SURFACES['body'][0])
    rec['body_ramp_steps'] = uniq_lums(body_front)
    head_front = face_px(px, w, *SURFACES['head'][0])
    rec['head_ramp_steps'] = uniq_lums(head_front)

    # --- 3. edgeLight：外层壳（jacket）边缘 vs 中心的明度差 ---
    # jacket 正面 8×12 在 (20,16)
    jx, jy, jw, jh = OUTER_BLOCKS['jacket'][0], 16, 8, 12
    edge_lums, inner_lums = [], []
    for yy in range(jy, jy + jh):
        for xx in range(jx, jx + jw):
            c = get(px, w, xx, yy)
            if c is None:
                continue
            on_edge = (xx == jx or xx == jx + jw - 1 or
                       yy == jy or yy == jy + jh - 1)
            (edge_lums if on_edge else inner_lums).append(luminance(c))
    if edge_lums and inner_lums:
        rec['edge_light_delta'] = round(
            sum(edge_lums) / len(edge_lums) - sum(inner_lums) / len(inner_lums), 1)
    else:
        rec['edge_light_delta'] = None

    # --- 4. eyeStyle：头部正面 y=9..13 逐行非肤色像素数 ---
    hfx, hfy, hfw, hfh = SURFACES['head'][0]
    eye_rows = []
    for yy in range(hfy, hfy + hfh):
        cnt = 0
        for xx in range(hfx, hfx + hfw):
            c = get(px, w, xx, yy)
            if c is not None and not is_skin_like(c, tones):
                cnt += 1
        eye_rows.append(cnt)
    rec['eye_rows'] = eye_rows
    # 眼睛结构行数 = 连续有非肤色像素的行数（在脸中段）
    rec['eye_struct_rows'] = sum(1 for v in eye_rows[1:6] if v >= 2)

    # --- 5. headwear：头顶 UV (8,0)-(15,7) 覆盖 ---
    hat_filled = 0
    hat_rows = 0
    for yy in range(0, 8):
        row_has = False
        for xx in range(8, 16):
            if get(px, w, xx, yy):
                hat_filled += 1
                row_has = True
        if row_has:
            hat_rows += 1
    rec['hat_fill'] = round(hat_filled / 64, 3)
    rec['hat_rows'] = hat_rows
    # 正面发际线：头部正面第 0 行是否整行覆盖
    front_row0 = sum(1 for xx in range(hfx, hfx + hfw)
                     if get(px, w, xx, hfy))
    rec['hat_front_row0'] = round(front_row0 / 8, 2)

    # hat 层的**几何形状**——这才是区分 hair / cap / hood / helmet 的真信号。
    # 「hat 层有像素」在真实皮肤里恒为真（565/570 行数=8），因为那层
    # 画的是头发。hair 与 cap 的区别不在「有没有」，而在：
    #   · hair  ：头顶有覆盖，但**正面额头那几行是皮肤色**（发际线以上才有头发）
    #   · cap   ：正面额头也被帽檐盖住，且帽檐与帽子主体不同色（有一条带）
    #   · hood  ：正面中段有 alpha 洞（露出脸），周围是布
    #   · helmet：正面几乎全盖，额头完全不可见
    hat_shape = 'hair'
    # (a) 正面额头行的肤色可见度（顶部 3 行）
    top_skin = 0
    top_total = 0
    for yy in range(hfy, hfy + 3):
        for xx in range(hfx, hfx + hfw):
            top_total += 1
            if is_skin_like(get(px, w, xx, yy), tones):
                top_skin += 1
    rec['hat_top_skin_ratio'] = round(top_skin / top_total, 2) if top_total else 0
    # (b) 正面是否有 alpha 洞（hood 的透明留白）——看头部正面区
    front_holes = 0
    for yy in range(hfy, hfy + hfh):
        for xx in range(hfx, hfx + hfw):
            if get(px, w, xx, yy) is None:
                front_holes += 1
    rec['head_front_holes'] = front_holes
    # (c) hat 层与头部正面是否同色（同色=头发贴着脑袋；异色=外戴头饰）
    hat_lums, face_lums = [], []
    for yy in range(0, 8):
        for xx in range(8, 16):
            c = get(px, w, xx, yy)
            if c:
                hat_lums.append(luminance(c))
    for yy in range(hfy, hfy + hfh):
        for xx in range(hfx, hfx + hfw):
            c = get(px, w, xx, yy)
            if c and is_skin_like(c, tones):
                face_lums.append(luminance(c))
    if hat_lums and len(face_lums) >= 8:
        hl = sum(hat_lums) / len(hat_lums)
        fl = sum(face_lums) / len(face_lums)
        rec['hat_face_lum_diff'] = round(hl - fl, 1)
        # 头发和脸色通常明显不同（脸更亮/更暖），差值大就是「头上有东西」
        hat_shape = 'headgear' if abs(hl - fl) > 18 else 'hair'
    else:
        rec['hat_face_lum_diff'] = None
        hat_shape = 'covered'
    # (d) 额头完全看不到 → 罩住型
    if rec['hat_top_skin_ratio'] <= 0.05 and rec['head_front_holes'] <= 2:
        hat_shape = 'covered'
    rec['hat_shape_class'] = hat_shape

    # --- 6. garmentStyle：躯干正面中心是否露出内层（与四角不同色）---
    # 中心 (23..24, 25..26) vs 上下沿
    center = [get(px, w, 23, 25), get(px, w, 24, 25),
              get(px, w, 23, 26), get(px, w, 24, 26)]
    center = [c for c in center if c]
    rim = [get(px, w, 20, 20), get(px, w, 27, 20),
           get(px, w, 20, 31), get(px, w, 27, 31)]
    rim = [c for c in rim if c]
    if center and rim:
        dc = sum(luminance(a) for a in center) / len(center)
        dr = sum(luminance(a) for a in rim) / len(rim)
        rec['torso_center_delta'] = round(dc - dr, 1)
    else:
        rec['torso_center_delta'] = None

    # --- 7. limbStyle：右臂正面的裸露行数（下半段是肤色？）---
    rax, ray, raw_, rah = SURFACES['rightArm'][0]
    bare_rows = 0
    for yy in range(ray, ray + rah):
        row = [get(px, w, xx, yy) for xx in range(rax, rax + raw_)]
        row = [c for c in row if c]
        if row and all(is_skin_like(c, tones) for c in row):
            bare_rows += 1
    rec['arm_bare_rows'] = bare_rows
    # 前 1/3 是否衣着（判断是否 sleeve）
    upper = []
    for yy in range(ray, ray + 4):
        for xx in range(rax, rax + raw_):
            c = get(px, w, xx, yy)
            if c:
                upper.append(c)
    rec['arm_upper_is_skin'] = bool(upper) and all(
        is_skin_like(c, tones) for c in upper)

    # --- 8. cuffStyle：手臂末端两行的色带对比 ---
    end_rows = []
    for yy in [ray + rah - 2, ray + rah - 1]:
        row = [get(px, w, xx, yy) for xx in range(rax, rax + raw_)]
        end_rows.extend([c for c in row if c])
    above_rows = []
    for yy in [ray + rah - 4, ray + rah - 3]:
        row = [get(px, w, xx, yy) for xx in range(rax, rax + raw_)]
        above_rows.extend([c for c in row if c])
    if end_rows and above_rows:
        de = sum(luminance(c) for c in end_rows) / len(end_rows)
        da = sum(luminance(c) for c in above_rows) / len(above_rows)
        rec['cuff_delta'] = round(de - da, 1)
        # 交替亮暗（褶边）：末端两行内明度方差
        lums = [luminance(c) for c in end_rows]
        m = sum(lums) / len(lums)
        rec['cuff_var'] = round(
            (sum((v - m) ** 2 for v in lums) / len(lums)) ** 0.5, 1)
    else:
        rec['cuff_delta'] = None
        rec['cuff_var'] = None

    # --- 9. hemCut：躯干最下两行的透明率 ---
    hem_total = 0
    hem_empty = 0
    for yy in [jy + jh - 2, jy + jh - 1]:
        for xx in range(jx, jx + jw):
            hem_total += 1
            if get(px, w, xx, yy) is None:
                hem_empty += 1
    rec['hem_transparent'] = round(hem_empty / hem_total, 2) if hem_total else 0

    # hemCut 的真实信号不是「透明」——Minecraft 皮肤躯干几乎从不留 alpha
    # （实测 566/570 完全不透明）。下摆的变化是**底边颜色断开**：
    # 同一条下摆横线上，颜色分组数 >1 就说明下摆被切了色块（ragged/asym/split）。
    bottom_lums = []
    for xx in range(jx, jx + jw):
        c = get(px, w, xx, jy + jh - 1)
        if c:
            bottom_lums.append(luminance(c))
    rec['hem_bottom_groups'] = uniq_lums(
        [(int(v), int(v), int(v)) for v in bottom_lums], tol=14) if bottom_lums else 0
    # 下摆两侧是否不对称（左右各 4px 的平均明度差）
    if len(bottom_lums) == 8:
        left = sum(bottom_lums[:4]) / 4
        right = sum(bottom_lums[4:]) / 4
        rec['hem_lr_delta'] = round(left - right, 1)
    else:
        rec['hem_lr_delta'] = None

    # --- 10. colorLimit 已在 distinct_colors ---

    # --- 11. ladder：四级平均明度 ---
    def avg_lum(part):
        vals = []
        for f in SURFACES[part]:
            vals.extend(luminance(c) for c in face_px(px, w, *f))
        return round(sum(vals) / len(vals), 1) if vals else None
    rec['lum_head'] = avg_lum('head')
    rec['lum_body'] = avg_lum('body')
    rec['lum_arm'] = avg_lum('rightArm')
    rec['lum_leg'] = avg_lum('rightLeg')
    # 靴子：腿部最后两行
    lx, ly, lw_, lh = SURFACES['rightLeg'][0]
    boot = []
    for yy in [ly + lh - 2, ly + lh - 1]:
        for xx in range(lx, lx + lw_):
            c = get(px, w, xx, yy)
            if c:
                boot.append(c)
    rec['lum_boot'] = round(sum(luminance(c) for c in boot) / len(boot), 1) if boot else None

    # --- 12. materials：各部件明度标准差 ---
    def lum_std(part):
        vals = []
        for f in SURFACES[part]:
            vals.extend(luminance(c) for c in face_px(px, w, *f))
        if len(vals) < 2:
            return None
        m = sum(vals) / len(vals)
        return round((sum((v - m) ** 2 for v in vals) / len(vals)) ** 0.5, 1)
    rec['std_body'] = lum_std('body')
    rec['std_arm'] = lum_std('rightArm')
    rec['std_head'] = lum_std('head')

    # --- 13. seams：躯干正面横向相邻列的明度突变次数 ---
    jumps = 0
    for yy in range(jy, jy + jh):
        prev = None
        for xx in range(20, 28):
            c = get(px, w, xx, yy)
            if c is None:
                prev = None
                continue
            l = luminance(c)
            if prev is not None and abs(l - prev) > 30:
                jumps += 1
            prev = l
    rec['torso_seam_jumps'] = jumps

    # --- 14. face：额头下沿到下巴的可用行数 ---
    face_rows = 0
    for yy in range(hfy, hfy + hfh):
        row = [get(px, w, xx, yy) for xx in range(hfx, hfx + hfw)]
        row = [c for c in row if c]
        if row and any(is_skin_like(c, tones) for c in row):
            face_rows += 1
    rec['face_visible_rows'] = face_rows

    # --- 15. pattern：同一面内 2×2 周期重复率 ---
    def period2(part, fi=0):
        f = SURFACES[part][fi]
        fx, fy, fw_, fh_ = f
        matches = 0
        total = 0
        for yy in range(fy, fy + fh_ - 2):
            for xx in range(fx, fx + fw_ - 2):
                a = get(px, w, xx, yy)
                b = get(px, w, xx + 2, yy)
                cc = get(px, w, xx, yy + 2)
                if a is None or b is None or cc is None:
                    continue
                total += 1
                if (abs(a[0] - b[0]) < 12 and abs(a[1] - b[1]) < 12 and
                        abs(a[2] - b[2]) < 12 and
                        abs(a[0] - cc[0]) < 12 and abs(a[1] - cc[1]) < 12 and
                        abs(a[2] - cc[2]) < 12):
                    matches += 1
        return round(matches / total, 3) if total else 0
    rec['pattern_period_body'] = period2('body')
    rec['pattern_period_leg'] = period2('rightLeg')

    return rec


def main():
    files = sorted(f for f in os.listdir(RAW_DIR) if f.endswith('.png'))
    files = [f for f in files if f != '_probe.png' and f != '_t2.png']
    out = []
    errs = 0
    for i, f in enumerate(files):
        try:
            out.append(analyze(os.path.join(RAW_DIR, f)))
        except Exception as e:
            errs += 1
        if (i + 1) % 100 == 0:
            print(f'  {i + 1}/{len(files)}', flush=True)
    print(f'\n分析完成 {len(out)} 张，失败 {errs} 张')
    dst = os.path.join(RAW_DIR, 'analysis.json')
    with open(dst, 'w', encoding='utf-8') as fp:
        json.dump(out, fp, ensure_ascii=False)
    print(f'已写出 {dst}')


if __name__ == '__main__':
    main()
