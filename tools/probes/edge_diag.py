"""Sobel 边缘密度（内层 / 外层分桶），看「像剪纸、过密」是不是某处 pass 造成的。

用法：python tools/probes/edge_diag.py 标签=目录 [标签=目录 ...]
"""
import sys, os, glob, math, statistics
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

OUTER_KEYS = list(A.OUTER_BLOCKS.keys())

def outer_mask(s):
    m = [[False]*s.h for _ in range(s.w)]
    for part, blk in A.OUTER_BLOCKS.items():
        for face in A.FACES:
            r = A.face_rect(blk, face)
            for y in range(r[1], r[1]+r[3]):
                for x in range(r[0], r[0]+r[2]):
                    if s.opaque(x, y): m[x][y] = True
    return m

def diag(path):
    s = A.Skin(path)
    om = outer_mask(s)
    buckets = {"inner":[], "outer":[]}
    for y in range(1, s.h-1):
        for x in range(1, s.w-1):
            if not all(s.opaque(x+dx, y+dy) for dx in (-1,0,1) for dy in (-1,0,1)): continue
            gx = (A.lum(s.at(x-1,y-1)) + 2*A.lum(s.at(x-1,y)) + A.lum(s.at(x-1,y+1))
                  - A.lum(s.at(x+1,y-1)) - 2*A.lum(s.at(x+1,y)) - A.lum(s.at(x+1,y+1)))
            gy = (A.lum(s.at(x-1,y-1)) + 2*A.lum(s.at(x,y-1)) + A.lum(s.at(x+1,y-1))
                  - A.lum(s.at(x-1,y+1)) - 2*A.lum(s.at(x,y+1)) + 0)
            gy = (A.lum(s.at(x-1,y-1)) + 2*A.lum(s.at(x,y-1)) + A.lum(s.at(x+1,y-1))
                  - A.lum(s.at(x-1,y+1)) - 2*A.lum(s.at(x,y+1)) - A.lum(s.at(x+1,y+1)))
            g = math.hypot(gx, gy)/4.0
            buckets["outer" if om[x][y] else "inner"].append(g)
    res = {}
    for k, v in buckets.items():
        if not v: continue
        e = [g for g in v if g > 0.08]
        res[k+"_n"] = len(v)
        res[k+"_dens"] = round(len(e)/len(v), 3)
        res[k+"_strong"] = round(sum(1 for g in v if g > 0.25)/len(v), 3)
        res[k+"_mean_g"] = round(statistics.mean(v), 3)
    return res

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
        for f in sorted(glob.glob(os.path.join(d, "*.png")))[:120]:
            if "_cape" in f: continue
            try: rows.append(diag(f))
            except Exception: pass
        keys = sorted(set(k for r in rows for k in r))
        print("==", label, len(rows))
        for k in keys:
            vals = [r[k] for r in rows if k in r]
            print("  %-16s %.3f" % (k, statistics.median(vals)))
