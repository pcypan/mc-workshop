"""手臂外层（袖子）覆盖率对照：真人 vs 我们的对照集。

用法：python tools/probes/arm_report.py 标签=目录 [标签=目录 ...]
输出：每个块 4 个侧面的覆盖率、有/无比例、逐行分布。
"""
import os, sys, statistics
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import skin_probe_audit as A

BLOCKS = {'rightArm': (40, 32, 4, 4, 12), 'leftArm': (48, 48, 4, 4, 12)}
FACES = ('right', 'front', 'left', 'back')


def faces_cov(s, blk):
    out = {}
    for face in FACES:
        op = tot = 0
        for c, _x, _y in s.rect(A.face_rect(blk, face)):
            tot += 1
            if c[3] >= 128:
                op += 1
        out[face] = op / float(tot)
    return out


def rows_cov(s, blk, face='front'):
    r = A.face_rect(blk, face)
    rows = []
    for j in range(r[3]):
        op = 0
        for i in range(r[2]):
            if s.at(r[0] + i, r[1] + j)[3] >= 128:
                op += 1
        rows.append(op / float(r[2]))
    return rows


def run(d, label):
    vals, per_face, rows_all = [], {f: [] for f in FACES}, []
    if not os.path.isdir(d):
        print('== %s  n=0（目录不存在：%s）' % (label, d))
        return
    for f in sorted(os.listdir(d)):
        if not f.lower().endswith('.png') or f.startswith('_') or f.endswith('_cape.png'):
            continue
        try:
            s = A.Skin(os.path.join(d, f))
        except Exception:
            continue
        cov = [faces_cov(s, BLOCKS['rightArm']), faces_cov(s, BLOCKS['leftArm'])]
        vals.append(sum(sum(c.values()) for c in cov) / 8.0)
        for c in cov:
            for k in FACES:
                per_face[k].append(c[k])
        rows_all.append(rows_cov(s, BLOCKS['rightArm']))
    if not vals:
        print('== %s  n=0（目录里没有皮肤 PNG）' % label)
        return
    nz = [v for v in vals if v > 0]
    print('== %s  n=%d' % (label, len(vals)))
    print('  有外层=%.1f%%  均值=%.3f  中位=%.3f  有则均值=%.3f' % (
        100.0 * len(nz) / len(vals), sum(vals) / len(vals),
        statistics.median(vals), sum(nz) / len(nz)))
    print('  逐面中位：' + '  '.join('%s=%.3f' % (k, statistics.median(per_face[k])) for k in FACES))
    if rows_all:
        med_rows = [statistics.median([r[j] for r in rows_all]) for j in range(12)]
        print('  rightArm.front 逐行：' + ' '.join('%.2f' % v for v in med_rows))


if __name__ == '__main__':
    # 用法：python tools/probes/arm_report.py <标签=目录> [标签=目录 ...]
    # 例：python tools/probes/arm_report.py 真人=D:/MCWorkshop/namemc_raw 新版=build/control/prog
    if len(sys.argv) < 2:
        sys.exit('用法: python tools/probes/arm_report.py 标签=目录 [标签=目录 ...]')
    for arg in sys.argv[1:]:
        label, _, d = arg.partition('=')
        run(d, label)







