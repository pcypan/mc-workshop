"""候选择优：按「真人分位区间」给一批候选皮肤打分排序。

为什么不是「按像不像排序」就完事：单指标（尤其边缘密度）越低越像，于是
单纯最小化会系统性选出「平得像纸」的那张。这里是**双向**打分：

- 落在真人 25%~75% 分位区间内 → 该项 0 分（不奖励更极端）；
- 落在区间外 → 按「超出量 / 区间宽度」计罚；
- 明度直方图 KL(候选‖真人) 单独一项，权重最大（它同时管「整体偏亮」和
  「明暗分布形状」）；
- 体检四项作为硬门槛（覆盖率 / 明度SD / 近黑占比 / 尺寸），不过的直接出局，
  不参与排名。色数只报数不判定（理由见下方 COLORS_MIN 注释）。

用法：
    python tools/rank_candidates.py --dir Output/候选目录
    python tools/rank_candidates.py --dir Output/候选目录 --top 10 --json out.json
    python tools/rank_candidates.py --dir 目录 --profile Output/profile.json
"""
import os
import sys
import json
import argparse

_src = open(os.path.join(os.path.dirname(__file__), 'skin_baseline.py'),
            encoding='utf-8').read()
_src = _src.rsplit('\nif __name__', 1)[0]
# skin_baseline.py 里 main() 只在 __main__ 下调用，exec 时不会跑
_ns = {'__name__': 'skin_baseline_lib', '__file__':
       os.path.join(os.path.dirname(__file__), 'skin_baseline.py')}
exec(compile(_src, 'skin_baseline.py', 'exec'), _ns)
fingerprint = _ns['fingerprint']
kl_divergence = _ns['kl_divergence']

# 体检硬门槛（与 tools/check_skin_quality.py 的常规项一致）
COVER_MIN = 0.60
# COLORS_MIN 保留常量但不再参与判定：见主循环里的注释（2 阶色阶下色数
# 天然 22~24，真人 57 色来自抗锯齿，不是我们的美术方向）。
COLORS_MIN = 18
SD_MIN = 45.0
NEAR_BLACK_MAX = 0.12


def lum_sd(hist16):
    """由 16 档直方图还原明度标准差（0..255 尺度）。"""
    m = sum(i * 16 + 8 for i, v in enumerate(hist16) if v) / max(1e-9, sum(hist16))
    var = 0.0
    for i, v in enumerate(hist16):
        c = i * 16 + 8
        var += v * (c - m) ** 2
    return (var / max(1e-9, sum(hist16))) ** 0.5


def near_black(hist16):
    return sum(hist16[:2])  # 0..31 两档


def band_penalty(v, band):
    lo, hi = band[0], band[2]
    if lo <= v <= hi:
        return 0.0
    w = max(1e-6, hi - lo)
    return (lo - v) / w if v < lo else (v - hi) / w


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', required=True, help='候选皮肤目录')
    ap.add_argument('--profile', default=os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        'Output', 'profile.json'))
    ap.add_argument('--ref', default='namemc585', help='画像里的真人批名')
    ap.add_argument('--top', type=int, default=10)
    ap.add_argument('--json', default=None)
    args = ap.parse_args()

    prof = json.load(open(args.profile, encoding='utf-8'))
    ref = prof['batches'][args.ref]['agg']
    kl_ref = ref['hist16_mean']

    rows = []
    rejects = []
    for f in sorted(os.listdir(args.dir)):
        if not f.lower().endswith('.png'):
            continue
        if '_cape' in f:
            continue  # 披风是 64x32 的另一类资产，覆盖率天然低，不参与皮肤排名
        p = os.path.join(args.dir, f)
        try:
            fp = fingerprint(p)
        except Exception as e:
            rejects.append((f, 'decode: %s' % e))
            continue
        if fp is None:
            rejects.append((f, '空图'))
            continue
        if (fp['w'], fp['h']) not in ((64, 64), (64, 32)):
            rejects.append((f, '尺寸 %dx%d' % (fp['w'], fp['h'])))
            continue
        sd = lum_sd(fp['hist16'])
        nb = near_black(fp['hist16'])
        if fp['coverage'] < COVER_MIN:
            rejects.append((f, '覆盖率 %.2f' % fp['coverage']))
            continue
        # 色数不做判定：2 阶色阶下天然只有 22~24 色，而真人 57 色主要来自
        # 抗锯齿/半透明边/渐变（我们刻意为压密度去掉了）。实测把 colorLimit
        # 22→32、色距 260→90，色数都不动；放开到不限则 678 色且密度破线。
        # 也就是说这一项测的是「有没有抗锯齿」，不是我们的美术方向，只报数。
        if sd < SD_MIN:
            rejects.append((f, '明度SD %.1f' % sd))
            continue
        if nb > NEAR_BLACK_MAX:
            rejects.append((f, '近黑 %.2f' % nb))
            continue

        kl = kl_divergence(fp['hist16'], kl_ref)
        # 各项先各自截断到 1.0 再相加：否则 KL 一项（量纲大）会把区间项
        # 完全淹没，等于又退回单指标排序。KL 权重 3.0 表示「明暗分布形状
        # 比单项区间更值钱，但不许独裁」。
        pen = {
            'kl': min(1.0, kl / 1.0) * 3.0,
            'density': min(1.0, band_penalty(fp['edgeDensity'], ref['edgeDensity_bands'])),
            'dark': min(1.0, band_penalty(fp['darkPct'], ref['darkPct_bands'])),
            'lum': min(1.0, band_penalty(fp['meanLum'], ref['meanLum_bands'])),
            'hue': min(1.0, band_penalty(float(fp['hueFamilies']), ref['hueFamilies_bands'])),
        }
        rows.append({
            'file': f,
            'score': round(sum(pen.values()), 4),
            'penalty': {k: round(v, 4) for k, v in pen.items()},
            'kl': kl,
            'edgeDensity': fp['edgeDensity'],
            'meanLum': fp['meanLum'],
            'darkPct': fp['darkPct'],
            'uniqColors': fp['uniqColors'],
            'hueFamilies': fp['hueFamilies'],
        })

    rows.sort(key=lambda r: (r['score'], r['file']))
    print('候选 %d 张，通过体检 %d 张，出局 %d 张'
          % (len(rows) + len(rejects), len(rows), len(rejects)))
    print('\n%-32s %7s %7s %7s %7s %7s %7s' %
          ('文件', '总分', 'KL项', '密度项', '暗部项', '亮度项', '色相项'))
    for r in rows[:args.top]:
        p = r['penalty']
        print('%-32s %7.3f %7.3f %7.3f %7.3f %7.3f %7.3f' % (
            r['file'][:32], r['score'], p['kl'], p['density'],
            p['dark'], p['lum'], p['hue']))
    if rejects:
        print('\n出局（前 5）：')
        for f, why in rejects[:5]:
            print('  %-30s %s' % (f, why))
    if args.json:
        json.dump({'ranked': rows, 'rejected': rejects},
                  open(args.json, 'w', encoding='utf-8'),
                  ensure_ascii=False, indent=1)
        print('\n已写入', args.json)


if __name__ == '__main__':
    main()



