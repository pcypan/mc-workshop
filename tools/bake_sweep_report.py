"""扫参结果对比表：把若干渲染目录的指纹并列，并给出相对基线的变化量。

用法：
    python tools/bake_sweep_report.py --baseline assets/builtin_skins \
        --dirs Output/bake_sweep/s008_a0,Output/bake_sweep/s012_a0

判定门槛（与验收单一致）：
    meanLum 112~118、darkPct 30%~36%、edgeDensity 上升不超过 0.02
"""
import sys, os, json, argparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import skin_baseline as sb  # noqa: E402

KEYS = ['meanLum', 'darkPct', 'uniqColors', 'coverage',
        'edgeDensity', 'hueFamilies']


def batch_agg(d):
    rows = []
    for f in sorted(os.listdir(d)):
        if not f.lower().endswith('.png') or f.endswith('_cape.png'):
            continue
        try:
            fp = sb.fingerprint(os.path.join(d, f))
        except Exception:
            continue
        if fp and (fp['w'], fp['h']) in ((64, 64), (64, 32)):
            rows.append(fp)
    return sb.agg(rows), len(rows)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--baseline', required=True)
    ap.add_argument('--dirs', required=True)
    ap.add_argument('--json', default='')
    args = ap.parse_args()

    base, n0 = batch_agg(args.baseline)
    print(f"{'dir':<24}{'n':>4}" + ''.join(f'{k:>12}' for k in KEYS))
    print(f"{'BASELINE':<24}{n0:>4}" + ''.join(f"{base[k+'_mean']:>12}" for k in KEYS))

    out = {'baseline': {'n': n0, 'agg': base}, 'runs': {}}
    ok_runs = []
    for d in [x.strip() for x in args.dirs.split(',') if x.strip()]:
        agg, n = batch_agg(d)
        name = os.path.basename(d.rstrip('\\/'))
        print(f"{name:<24}{n:>4}" + ''.join(f"{agg[k+'_mean']:>12}" for k in KEYS))
        delta = {k: round(agg[k + '_mean'] - base[k + '_mean'], 3) for k in KEYS}
        out['runs'][name] = {'dir': d, 'n': n, 'agg': agg, 'delta': delta}
        hits = (112 <= agg['meanLum_mean'] <= 118
                and 0.30 <= agg['darkPct_mean'] <= 0.36
                and agg['edgeDensity_mean'] - base['edgeDensity_mean'] <= 0.02)
        out['runs'][name]['pass'] = hits
        if hits:
            ok_runs.append(name)

    print()
    if ok_runs:
        print('命中门槛：' + ', '.join(ok_runs))
    else:
        print('没有组合完全命中门槛，见 --json 里的 delta 挑最接近的一组。')
    if args.json:
        with open(args.json, 'w', encoding='utf-8') as f:
            json.dump(out, f, ensure_ascii=False, indent=1)
        print('写出 ' + args.json)


if __name__ == '__main__':
    main()
