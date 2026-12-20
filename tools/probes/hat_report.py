"""外层头（帽子/头发）像素数体检。纯标准库。

用法：
  python tools/probes/hat_report.py 标签=目录 [标签=目录 ...]

每个目录统计：外层头为空的张数（0 覆盖）、非空张数的中位数、样例文件名；
给出两个及以上目录时，再按「旧 -> 新」列出帽覆盖下降/上升最多的皮肤。
外层头块取 (32,0,8,8,8)，六面 alpha >= 128 计一格。
"""
import os
import sys
import glob
import statistics

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A  # noqa: E402

HAT_BLOCK = (32, 0, 8, 8, 8)
FACES = ('top', 'right', 'front', 'left', 'back', 'bottom')


def _hat(skin):
    n = 0
    for fa in FACES:
        r = A.face_rect(HAT_BLOCK, fa)
        for c, _x, _y in skin.rect(r):
            if c[3] >= 128:
                n += 1
    return n


def _skins(d):
    """目录下所有非 cape 的 PNG（按文件名排序）。"""
    out = []
    for p in sorted(glob.glob(os.path.join(d, '*.png'))):
        name = os.path.basename(p)
        if '_cape' in name:
            continue
        out.append((name, p))
    return out


def _dirs(argv):
    out = []
    for arg in argv:
        label, _, d = arg.partition('=')
        if not d:
            print('用法: python tools/probes/hat_report.py 标签=目录 [标签=目录 ...]')
            raise SystemExit(2)
        out.append((label, d))
    if not out:
        print('用法: python tools/probes/hat_report.py 标签=目录 [标签=目录 ...]')
        raise SystemExit(2)
    return out


def _one(label, d):
    if not os.path.isdir(d):
        print('[%s] 目录不存在: %s' % (label, d))
        return {}
    vals = {}
    for name, p in _skins(d):
        vals[name] = _hat(A.Skin(p))
    if not vals:
        print('[%s] 目录下没有皮肤 PNG: %s' % (label, d))
        return {}
    zero = sorted(n for n, v in vals.items() if v == 0)
    nz = [v for v in vals.values() if v > 0]
    print('[%s] %s  n=%d' % (label, d, len(vals)))
    print('  外层头为空: %d 张（%.1f%%）' % (len(zero), 100.0 * len(zero) / len(vals)))
    if zero:
        print('  样例: ' + ', '.join(zero[:20]))
    if nz:
        print('  非空 %d 张，中位 %d，均值 %.1f' % (
            len(nz), statistics.median(nz), sum(nz) / float(len(nz))))
    return vals


def _compare(series):
    old_label, old_d = series[0]
    new_label, new_d = series[1]
    rows = []
    for name, p in _skins(new_d):
        q = os.path.join(old_d, name)
        if not os.path.exists(q):
            continue
        a = _hat(A.Skin(q))
        b = _hat(A.Skin(p))
        rows.append((a - b, a, b, name))
    if not rows:
        print('\n两目录没有同名皮肤可对比')
        return
    rows.sort(reverse=True)
    print('\n%s -> %s 外层头覆盖（像素数）' % (old_label, new_label))
    print('下降最多 12 张：')
    for d, a, b, n in rows[:12]:
        print('  %4d -> %4d  %s' % (a, b, n))
    print('上升最多 6 张：')
    for d, a, b, n in rows[-6:]:
        print('  %4d -> %4d  %s' % (a, b, n))
    print('平均 %.1f -> %.1f' % (
        sum(r[1] for r in rows) / float(len(rows)),
        sum(r[2] for r in rows) / float(len(rows))))


if __name__ == '__main__':
    series = _dirs(sys.argv[1:])
    for label, d in series:
        _one(label, d)
    if len(series) >= 2:
        _compare(series)
