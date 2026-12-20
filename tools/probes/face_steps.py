"""逐面明度跳变率（内层，横向/纵向各一），用来量化「行内碎边」。

用法：python tools/probes/face_steps.py 标签=目录 [标签=目录 ...]
"""
import sys, os, glob, statistics
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

FACES_TO_CHECK = [("head","front"),("head","back"),("body","front"),("rightArm","front"),
                  ("rightLeg","front")]

def face_steps(s, part, face):
    r = A.face_rect(A.BASE_BLOCKS[part], face)
    x0,y0,w,h = r
    vh=vt=hh=ht=0
    for j in range(h):
        for i in range(w):
            x,y = x0+i, y0+j
            if not s.opaque(x,y): continue
            if j+1<h and s.opaque(x,y+1):
                vt+=1
                if abs(A.lum(s.at(x,y))-A.lum(s.at(x,y+1)))>0.075: vh+=1
            if i+1<w and s.opaque(x+1,y):
                ht+=1
                if abs(A.lum(s.at(x,y))-A.lum(s.at(x+1,y)))>0.075: hh+=1
    return (vh/vt if vt else None, hh/ht if ht else None)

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
        acc = {}
        n = 0
        for f in sorted(glob.glob(os.path.join(d, "*.png")))[:150]:
            if "_cape" in f: continue
            try: s = A.Skin(f)
            except Exception: continue
            n += 1
            for part, face in FACES_TO_CHECK:
                v, hh = face_steps(s, part, face)
                if v is None: continue
                acc.setdefault((part, face), []).append((v, hh))
        print("==", label, n)
        for k in FACES_TO_CHECK:
            v = [a for a, b in acc.get(k, [])]
            hh = [b for a, b in acc.get(k, [])]
            if not v: continue
            print("  %-14s v %.2f  h %.2f" % (k[0] + "." + k[1],
                                               statistics.median(v), statistics.median(hh)))
