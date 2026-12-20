"""躯干外层逐行剖面（正/背/两侧各 12 行均值）+ 每皮肤均值 10 档直方图。

用法：python tools/probes/body_rows.py 标签=目录 [标签=目录 ...]
"""
import os, sys, statistics
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A
BLK=(16,32,8,4,12); SIDES=("right","front","left","back")
def rows(s, face):
    r=A.face_rect(BLK,face); out=[]
    for j in range(r[3]):
        op=0
        for i in range(r[2]):
            c=s.at(r[0]+i, r[1]+j)
            if c[3]>=128: op+=1
        out.append(op/float(r[2]))
    return out
def prof(d,label):
    fs=sorted(f for f in os.listdir(d) if f.endswith(".png") and "_cape" not in f)
    acc={f:[] for f in SIDES}
    n=0
    for name in fs:
        try: s=A.Skin(os.path.join(d,name))
        except Exception: continue
        n+=1
        for face in SIDES: acc[face].append(rows(s,face))
    print("== %s n=%d" % (label,n))
    for face in SIDES:
        print("  %-6s " % face + " ".join("%.2f" % statistics.mean([r[j] for r in acc[face]]) for j in range(12)))
    # 每皮肤均值直方图
    vals=[]
    for i in range(n):
        vals.append(sum(sum(acc[f][i])/12 for f in SIDES)/4)
    import collections
    h=collections.Counter(min(9,int(v*10)) for v in vals)
    print("  分布:", " ".join("%d" % h[b] for b in range(10)))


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
        prof(d, label)
