"""内层相邻明度跳变率（v_step / h_step），跳过外层像素。

用法：python tools/probes/step_diag.py 标签=目录 [标签=目录 ...]
"""
import sys, os, glob, statistics
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

def outer_mask(s):
    mm = [[False]*s.h for _ in range(s.w)]
    for part, blk in A.OUTER_BLOCKS.items():
        for face in A.FACES:
            r = A.face_rect(blk, face)
            for y in range(r[1], r[1]+r[3]):
                for x in range(r[0], r[0]+r[2]):
                    if s.opaque(x, y): mm[x][y] = True
    return mm

def steps(path):
    s = A.Skin(path); om = outer_mask(s)
    vh=vt=hh=ht=0
    for y in range(1, s.h-1):
        for x in range(1, s.w-1):
            if om[x][y] or not s.opaque(x,y): continue
            if s.opaque(x,y+1):
                vt+=1
                if abs(A.lum(s.at(x,y))-A.lum(s.at(x,y+1)))>0.075: vh+=1
            if s.opaque(x+1,y):
                ht+=1
                if abs(A.lum(s.at(x,y))-A.lum(s.at(x+1,y)))>0.075: hh+=1
    return (vh/vt if vt else 0, hh/ht if ht else 0)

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
        rows = []
        for f in sorted(glob.glob(os.path.join(d, "*.png")))[:150]:
            if "_cape" in f: continue
            try: rows.append(steps(f))
            except Exception: pass
        if not rows: continue
        print("%-8s n=%3d  v_step %.3f  h_step %.3f" % (
            label, len(rows),
            statistics.median([r[0] for r in rows]),
            statistics.median([r[1] for r in rows])))
