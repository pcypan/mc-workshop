"""腿部外层（pants）覆盖率对照。

用法：python tools/probes/leg_report.py 标签=目录 [标签=目录 ...]
"""
import os, sys, statistics
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

def legcov(s, blk):
    op = tot = 0
    for face in ('right', 'front', 'left', 'back'):
        for c, _x, _y in s.rect(A.face_rect(blk, face)):
            tot += 1
            if c[3] >= 128: op += 1
    return op / float(tot)

def run(d, label):
    vals = []
    if not os.path.isdir(d):
        print('== %s  n=0（目录不存在：%s）' % (label, d))
        return
    for f in sorted(os.listdir(d)):
        if not f.lower().endswith('.png') or f.startswith('_') or f.endswith('_cape.png'):
            continue
        try: s = A.Skin(os.path.join(d, f))
        except Exception: continue
        vals.append((legcov(s, A.OUTER_BLOCKS['rightLeg']) + legcov(s, A.OUTER_BLOCKS['leftLeg'])) / 2)
    if not vals:
        print('%-8s n=0（目录里没有皮肤 PNG）' % label)
        return
    nz = [v for v in vals if v > 0]
    print('%-8s n=%-4d 有外层=%.1f%%  均值=%.3f  中位=%.3f  有则均值=%.3f' % (
        label, len(vals), 100.0*len(nz)/len(vals), sum(vals)/len(vals),
        statistics.median(vals), sum(nz)/len(nz)))

def _dirs(argv):
    """命令行：标签=目录 [标签=目录 ...]；没给就报用法退出。"""
    out = []
    for arg in argv:
        label, _, d = arg.partition('=')
        if not d:
            print('用法: python tools/probes/%s 标签=目录 [标签=目录 ...]' % Path(__file__).name)
            raise SystemExit(2)
        out.append((label, d))
    if not out:
        print('用法: python tools/probes/%s 标签=目录 [标签=目录 ...]' % Path(__file__).name)
        raise SystemExit(2)
    return out


if __name__ == '__main__':
    for label, d in _dirs(sys.argv[1:]):
        run(d, label)
