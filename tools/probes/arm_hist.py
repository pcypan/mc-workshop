"""手臂外层覆盖率 10 档直方图（看分布双峰是否立起来）。

用法：python tools/probes/arm_hist.py 标签=目录 [标签=目录 ...]
"""
import os, sys, statistics, collections
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A
BLOCKS=[(40,32,4,4,12),(48,48,4,4,12)]
FACES=('right','front','left','back')
def val(s):
    tot=0; per=[]
    for blk in BLOCKS:
        for face in FACES:
            op=0; n=0
            for c,_x,_y in s.rect(A.face_rect(blk,face)):
                n+=1
                if c[3]>=128: op+=1
            per.append(op/float(n))
    return sum(per)/len(per)
def hist(d,label,bins=10):
    vals=[]
    for f in sorted(os.listdir(d)):
        if not f.lower().endswith('.png') or f.startswith('_') or f.endswith('_cape.png'): continue
        try: vals.append(val(A.Skin(os.path.join(d,f))))
        except Exception: pass
    h=collections.Counter(min(bins-1,int(v*bins)) for v in vals)
    print('%-10s n=%d' % (label,len(vals)))
    for b in range(bins):
        print('  %.1f-%.1f  %3d  %s' % (b/bins,(b+1)/bins,h[b],'#'*h[b]))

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
        hist(d, label)
