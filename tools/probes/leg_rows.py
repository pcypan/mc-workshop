"""腿部外层逐行剖面（前/背各 12 行均值）+ 有/无比例 + 起止行分布。

用法：python tools/probes/leg_rows.py 标签=目录 [标签=目录 ...]
"""
import sys, os, glob, statistics, collections
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

def row_profile(s, part, face):
    r = A.face_rect(A.OUTER_BLOCKS[part], face)
    x0,y0,w,h = r
    out=[]
    for j in range(h):
        op=sum(1 for i in range(w) if s.at(x0+i,y0+j)[3]>=128)
        out.append(op/float(w))
    return out

def _dirs(argv):
    """命令行：标签=目录 [标签=目录 ...]。"""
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
        for part in ('rightLeg', 'leftLeg'):
            for face in ('front', 'back'):
                acc = []; spans = collections.Counter()
                for f in sorted(glob.glob(os.path.join(d, "*.png")))[:150]:
                    if "_cape" in f: continue
                    try: s = A.Skin(f)
                    except Exception: continue
                    p = row_profile(s, part, face); acc.append(p)
                    cov = sorted([j for j in range(len(p)) if p[j] > 0])
                    if cov: spans[(cov[0], cov[-1])] += 1
                if not acc: continue
                n = len(acc); m = len(acc[0])
                print("== %s %s.%s  均值逐行（%d 张）" % (label, part, face, n))
                print("   " + " ".join("%.2f" % statistics.mean([a[j] for a in acc]) for j in range(m)))
                print("   有外层的皮肤：%d/%d；起止行分布 %s" % (
                    sum(1 for a in acc if any(a)), n, spans.most_common(5)))
