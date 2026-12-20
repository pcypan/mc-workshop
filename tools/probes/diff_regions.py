"""两批 64x64 皮肤逐像素差异的区域归并（改了哪些 UV 块）。

用法：python tools/probes/diff_regions.py <A目录> <B目录>
  同名文件对齐，输出改动文件数与各文件改动包围盒，再按头部内/外层/其它归并。
"""
import sys, os, glob, collections
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A


def main(a_dir, b_dir):
    tot = 0
    boxes = {}
    all_files = sorted(glob.glob(os.path.join(a_dir, "*.png")))
    for p in all_files:
        n = os.path.basename(p)
        q = os.path.join(b_dir, n)
        if not os.path.exists(q):
            continue
        sa = A.Skin(p); sb = A.Skin(q)
        xs = []; ys = []
        for y in range(64):
            for x in range(64):
                if sa.at(x, y) != sb.at(x, y):
                    xs.append(x); ys.append(y)
        if xs:
            tot += 1
            boxes[n] = (min(xs), min(ys), max(xs), max(ys), len(xs))
    print("改动文件数", tot, "/", len(all_files))
    for k, v in list(boxes.items())[:8]:
        print("  %-28s x%d-%d y%d-%d  %d px" % (k[:28], v[0], v[2], v[1], v[3], v[4]))
    reg = collections.Counter()
    for v in boxes.values():
        if v[2] < 32 and v[3] < 16: reg["head内层0-31"] += 1
        elif v[0] >= 32 and v[3] < 16: reg["head外层32-63"] += 1
        else: reg["其他区域"] += 1
    print(reg)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        print('用法: python tools/probes/diff_regions.py <A目录> <B目录>')
        raise SystemExit(2)
    main(sys.argv[1], sys.argv[2])
