"""躯干外层（jacket）逐面覆盖率对照。

用法：python tools/probes/body_report.py 标签=目录 [标签=目录 ...]
"""
import os, sys, statistics
from pathlib import Path
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

BLK = (16, 32, 8, 4, 12)
SIDES = ("right", "front", "left", "back")

def per_faces(s, faces):
    out = []
    for face in faces:
        r = A.face_rect(BLK, face)
        op = n = 0
        for c, _x, _y in s.rect(r):
            n += 1
            if c[3] >= 128: op += 1
        out.append(op / float(n))
    return out

def run(d, label):
    vals = []
    for f in sorted(os.listdir(d)):
        if not f.lower().endswith(".png") or "_cape" in f: continue
        try: s = A.Skin(os.path.join(d, f))
        except Exception: continue
        vals.append((per_faces(s, SIDES), f))
    if not vals:
        print("%-8s n=0" % label); return
    flat = [sum(p) / len(p) for p, _f in vals]
    nz = [v for v in flat if v > 0]
    print("%-8s n=%d  有外层=%.1f%%  均值=%.3f  中位=%.3f  有则均值=%.3f" % (
        label, len(vals), 100.0 * len(nz) / len(vals),
        statistics.mean(flat), statistics.median(flat),
        statistics.mean(nz) if nz else 0.0))
    for i, face in enumerate(SIDES):
        col = [p[i] for p, _f in vals]
        print("     %-6s 中位=%.3f 均值=%.3f 有则=%.3f" % (
            face, statistics.median(col), statistics.mean(col),
            statistics.mean([v for v in col if v > 0]) if any(col) else 0.0))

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
