"""新旧两目录逐皮肤像素差排序（挑 3D 对比样本用）。纯标准库。

用法：
  python tools/probes/regen_diff.py 旧目录 新目录 [前N名]

逐张统计：改动像素比例（RGB 均差 > 12 的像素 / 任一不透明像素计）、
画到透明或从透明画出的格数；按改动比例从高到低列出，最后给平均。
"""
import os
import sys
import glob

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A  # noqa: E402


def run(a_dir, b_dir, top=40):
    if not os.path.isdir(a_dir) or not os.path.isdir(b_dir):
        print('目录不存在: %s / %s' % (a_dir, b_dir))
        return
    rows = []
    for p in sorted(glob.glob(os.path.join(a_dir, '*.png'))):
        n = os.path.basename(p)
        if '_cape' in n:
            continue
        q = os.path.join(b_dir, n)
        if not os.path.exists(q):
            continue
        sa, sb = A.Skin(p), A.Skin(q)
        diff = 0
        tot = 0
        outw = 0
        for y in range(64):
            for x in range(64):
                ca, cb = sa.at(x, y), sb.at(x, y)
                if ca[3] < 128 and cb[3] < 128:
                    continue
                tot += 1
                if (ca[3] >= 128) != (cb[3] >= 128):
                    outw += 1
                d = (abs(ca[0] - cb[0]) + abs(ca[1] - cb[1]) + abs(ca[2] - cb[2])) / 3.0
                if d > 12:
                    diff += 1
        rows.append((diff / float(tot), outw, n))
    if not rows:
        print('两目录没有同名皮肤可对比')
        return
    rows.sort(reverse=True)
    for f, o, n in rows[:top]:
        print('%.3f  改前画到透明/反向 %3d  %s' % (f, o, n))
    print('共 %d 张，平均改动像素比例 %.3f' % (
        len(rows), sum(r[0] for r in rows) / float(len(rows))))


if __name__ == '__main__':
    if len(sys.argv) < 3:
        print('用法: python tools/probes/regen_diff.py 旧目录 新目录 [前N名]')
        raise SystemExit(2)
    run(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 40)
