# 把 skin_slot_analyze.py 的 analysis.json 汇总成 15 槽的真实枚举分布。
#
# ## 为什么要单独一个报告层
#
# analysis.json 是每张皮一堆原始指标；判断「这个槽该不该存在、默认值该是什么」
# 要的是分布和分桶，不是逐张数字。分开写的好处是口径可以反复调而不用重跑解码。
#
# ## 口径纪律（踩过的坑，别重犯）
#
# · 分桶阈值一律从数据的分位数取，不拍脑袋。第一次跑完先看分布再定切点。
# · 「无数据」和「值为 0」必须分开统计。很多槽在大量皮肤上根本不存在
#   （没有叠加层就没有 edgeLight 可言），把它算成「关」会得出荒谬结论。
# · 占比一律以「该槽可测的样本数」为分母，不是 570。否则稀有槽的分布会失真。

import collections
import json
import os

SRC = 'D:/MCWorkshop/namemc_raw/analysis.json'


def pct(n, d):
    return round(100.0 * n / d, 1) if d else 0.0


def dist(recs, key, buckets, labels, skip_none=True):
    """按 buckets 切点分桶。skip_none=True 时把 None 剔除出分母。"""
    vals = [r.get(key) for r in recs]
    usable = [v for v in vals if v is not None] if skip_none else vals
    miss = sum(1 for v in vals if v is None)
    out = collections.OrderedDict((lb, 0) for lb in labels)
    for v in usable:
        if v is None:
            continue
        idx = 0
        for i, b in enumerate(buckets):
            if v >= b:
                idx = i + 1
        # 值超出最高切点时归入最右桶，不能越界
        idx = min(idx, len(labels) - 1)
        out[labels[idx]] += 1
    return out, len(usable), miss


def show(title, d, n, miss, note=''):
    print(f'\n── {title}  (可测 {n}，无数据 {miss}) {note}')
    for k, v in d.items():
        bar = '#' * int(pct(v, n) / 2.5)
        print(f'   {k:<16} {v:>5}  {pct(v, n):>5.1f}%  {bar}')


def main():
    with open(SRC, encoding='utf-8') as fp:
        recs = json.load(fp)
    N = len(recs)
    print(f'样本 {N} 张 64×64 真实 NameMC 皮肤\n' + '=' * 60)

    # ============ 全局基底 ============
    print('\n\n########## 全局基底 ##########')
    cols = sorted(r['distinct_colors'] for r in recs)
    print(f'去重色数  中位 {cols[N // 2]}   25% {cols[N // 4]}   75% {cols[3 * N // 4]}   '
          f'max {cols[-1]}')
    for c, th in [('≤16', 16), ('17-24', 24), ('25-32', 32), ('33-48', 48), ('>48', 10 ** 9)]:
        lo = 0 if c == '≤16' else 17 if c == '17-24' else 25 if c == '25-32' else 33 if c == '33-48' else 49
        n = sum(1 for v in cols if lo <= v <= th)
        print(f'   {c:<8} {n:>4}  {pct(n, N):>5.1f}%')

    st = sorted(r['skin_tone_count'] for r in recs)
    print(f'\n肤色档数  中位 {st[N // 2]}  均值 {sum(st) / N:.2f}  max {st[-1]}')

    # ============ 1. motif ============
    print('\n\n########## 1. motif（剪影 / 部件覆盖） ##########')
    parts = ['head', 'body', 'rightArm', 'leftArm', 'rightLeg', 'leftLeg']
    for p in parts:
        vs = [r['part_fill'][p] for r in recs]
        full = sum(1 for v in vs if v >= 0.99)
        part = sum(1 for v in vs if 0.05 < v < 0.99)
        none = sum(1 for v in vs if v <= 0.05)
        print(f'   {p:<10} 满铺 {pct(full, N):>5.1f}%   部分 {pct(part, N):>5.1f}%   '
              f'缺失 {pct(none, N):>5.1f}%   均 {sum(vs) / N:.2f}')
    # 有没有缺胳膊少腿/无头的极端剪影
    no_head = [r['hash'] for r in recs if r['part_fill']['head'] < 0.5]
    no_arm = [r['hash'] for r in recs
              if r['part_fill']['rightArm'] < 0.3 or r['part_fill']['leftArm'] < 0.3]
    print(f'   头部缺失过半: {len(no_head)}   单侧手臂缺失过半: {len(no_arm)}')

    # ============ 2. rampSteps ============
    print('\n\n########## 2. rampSteps（面内明度阶数） ##########')
    d, n, m = dist(recs, 'body_ramp_steps', [1, 2, 3, 4, 5, 6, 7],
                   ['1阶', '2阶', '3阶', '4阶', '5阶', '6阶', '7+阶'])
    show('躯干正面明度阶数', d, n, m)
    d, n, m = dist(recs, 'head_ramp_steps', [1, 2, 3, 4, 5, 6, 7],
                   ['1阶', '2阶', '3阶', '4阶', '5阶', '6阶', '7+阶'])
    show('头部正面明度阶数', d, n, m)

    # ============ 3. edgeLight ============
    print('\n\n########## 3. edgeLight（外层壳边缘亮差） ##########')
    d, n, m = dist(recs, 'edge_light_delta', [-15, -5, 0, 5, 15, 30],
                   ['边缘暗得多', '边缘略暗', '基本持平', '边缘略亮', '边缘明显亮', '边缘很亮'])
    show('躯干外壳 边缘-中心 明度差', d, n, m, '（负=外圈更暗，正=外圈反光）')
    ed = [r['edge_light_delta'] for r in recs if r['edge_light_delta'] is not None]
    if ed:
        ed.sort()
        print(f'   中位 {ed[len(ed) // 2]:+.1f}   均值 {sum(ed) / len(ed):+.1f}')

    # ============ 4. eyeStyle ============
    print('\n\n########## 4. eyeStyle（眼睛结构行数） ##########')
    d, n, m = dist(recs, 'eye_struct_rows', [0, 1, 2, 3, 4, 5],
                   ['0行(无眼)', '1行(点眼)', '2行(简眼)', '3行', '4行(结构眼)', '5行+'])
    show('脸中段连续结构行数', d, n, m)

    # ============ 5. headwear ============
    print('\n\n########## 5. headwear（头顶覆盖） ##########')
    print('   ⚠ hat 层「有像素」在真实皮肤里恒为真（那层画的是头发），')
    print('     真正区分 hair/cap/hood/helmet 的是几何形状，不是有无。')
    sc = collections.Counter(r.get('hat_shape_class') for r in recs)
    for k, c in sc.most_common():
        print(f'   {k:<12} {c:>4}  {pct(c, N):>5.1f}%')
    d, n, m = dist(recs, 'hat_top_skin_ratio', [0.01, 0.1, 0.3, 0.6],
                   ['额头全被盖', '额头零星露', '额头露一点', '额头半露', '额头大露'])
    show('头顶3行 肤色可见比', d, n, m)
    d, n, m = dist(recs, 'hat_face_lum_diff', [-40, -18, 0, 18, 40],
                   ['头饰暗很多', '头饰略暗', '与脸接近(=头发)', '头饰略亮', '头饰亮很多'])
    show('hat层 - 脸色 明度差', d, n, m)

    # ============ 6. garmentStyle ============
    print('\n\n########## 6. garmentStyle（躯干内外层） ##########')
    d, n, m = dist(recs, 'torso_center_delta', [-20, -8, -3, 3, 8, 20],
                   ['中心深很多', '中心略深', '略有差', '略有差', '中心略亮', '中心亮很多'])
    show('躯干中心 - 四角 明度差', d, n, m)

    # ============ 7. limbStyle ============
    print('\n\n########## 7. limbStyle（四肢裸露） ##########')
    d, n, m = dist(recs, 'arm_bare_rows', [0.5, 2, 4, 6, 8],
                   ['0行(全长袖)', '1-2行', '3-4行', '5-6行', '7-8行', '9行+(裸臂)'])
    show('右臂正面「整行都是肤色」的行数', d, n, m)
    up = sum(1 for r in recs if r['arm_upper_is_skin'])
    print(f'   上臂前4行整段肤色（裸臂或无袖T）: {up}  {pct(up, N):.1f}%')

    # ============ 8. cuffStyle ============
    print('\n\n########## 8. cuffStyle（袖口） ##########')
    d, n, m = dist(recs, 'cuff_delta', [-20, -8, -3, 3, 8, 20],
                   ['袖口深很多', '袖口略深', '略有差', '略有差', '袖口略亮', '袖口亮很多'])
    show('末端2行 - 上方2行 明度差', d, n, m)
    d, n, m = dist(recs, 'cuff_var', [2, 5, 10, 18],
                   ['均一(var<2)', '轻微', '中等', '较强', '强交替(褶边)'])
    show('末端2行内明度方差', d, n, m)

    # ============ 9. hemCut ============
    print('\n\n########## 9. hemCut（下摆） ##########')
    print('   ⚠ 躯干几乎从不留 alpha（真实皮肤下摆是实心的），')
    print('     真正的信号是底边颜色断开——同一条下摆线上出现几组颜色。')
    d, n, m = dist(recs, 'hem_transparent', [0.01, 0.2, 0.5, 0.9],
                   ['完全不透明', '零星透明', '部分透明', '大半透明', '几乎全透明'])
    show('躯干最下2行透明率', d, n, m)
    d, n, m = dist(recs, 'hem_bottom_groups', [2, 3, 4, 6],
                   ['1组(纯色下摆)', '2组', '3组', '4-5组', '6+组(碎下摆)'])
    show('下摆底边 明度分组数', d, n, m)
    d, n, m = dist(recs, 'hem_lr_delta', [-25, -8, 8, 25],
                   ['左明显更暗', '左略暗', '左右对称', '右略暗', '右明显更暗'])
    show('下摆 左4px - 右4px 明度差', d, n, m)

    # ============ 10. colorLimit ============
    print('\n\n########## 10. colorLimit（见全局基底色数） ##########')
    print('   ← 与 distinct_colors 同口径，见上文')

    # ============ 11. ladder ============
    print('\n\n########## 11. ladder（四级明度排序） ##########')
    order = collections.Counter()
    for r in recs:
        pairs = [('H', r['lum_head']), ('B', r['lum_body']),
                 ('A', r['lum_arm']), ('L', r['lum_leg'])]
        pairs = [(k, v) for k, v in pairs if v is not None]
        if len(pairs) < 3:
            continue
        seq = ''.join(k for k, _ in sorted(pairs, key=lambda p: -p[1]))
        order[seq] += 1
    tot = sum(order.values())
    print(f'   （按明度从亮到暗排序，样本 {tot}）')
    for seq, c in order.most_common(12):
        print(f'   {seq:<6} {c:>4}  {pct(c, tot):>5.1f}%')

    # ============ 12. materials ============
    print('\n\n########## 12. materials（部件明度方差） ##########')
    for k in ['std_head', 'std_body', 'std_arm']:
        vs = sorted(r[k] for r in recs if r[k] is not None)
        if not vs:
            continue
        print(f'   {k:<10} 中位 {vs[len(vs) // 2]:>6.1f}  25% {vs[len(vs) // 4]:>6.1f}  '
              f'75% {vs[3 * len(vs) // 4]:>6.1f}  max {vs[-1]:>6.1f}')

    # ============ 13. seams ============
    print('\n\n########## 13. seams（接缝突变） ##########')
    d, n, m = dist(recs, 'torso_seam_jumps', [1, 3, 6, 10, 16],
                   ['0处', '1-2处', '3-5处', '6-9处', '10-15处', '16+处'])
    show('躯干正面横向明度突变(>30)次数', d, n, m)

    # ============ 14. face ============
    print('\n\n########## 14. face（可用脸部行数） ##########')
    d, n, m = dist(recs, 'face_visible_rows', [1, 3, 5, 7],
                   ['0行', '1-2行', '3-4行', '5-6行', '7-8行(全露)'])
    show('头部正面含肤色像素的行数', d, n, m)

    # ============ 15. pattern ============
    print('\n\n########## 15. pattern（2×2 周期重复） ##########')
    for k, lab in [('pattern_period_body', '躯干'), ('pattern_period_leg', '腿部')]:
        d, n, m = dist(recs, k, [0.05, 0.2, 0.45, 0.7],
                       ['0(纯色块)', '轻微', '少部分', '较多', '大面重复'])
        show(f'{lab} 2×2 周期匹配率', d, n, m)


if __name__ == '__main__':
    main()
