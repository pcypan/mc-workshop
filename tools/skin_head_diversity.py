"""头部差异化度量：AI 皮肤「大同小异」到底有多小异。

为什么需要这个工具：现有画像（skin_baseline.py）只衡量「这批皮肤整体像不像
真人」，完全不管「皮肤和皮肤之间像不像」。于是会出现一种假通过——每张都落进
真人分位区间，但彼此几乎一样，玩家一眼觉得是一套制服换色。

本工具只看头部区域（64×64 皮肤的正面脸 8×8、两侧 8×8、头顶 8×8、后脑 8×8，
共 4 个面），两两比对，回答三个问题：
  1. 唯一性：有多少张皮肤与其他皮肤的头部**完全相同**（像素级）；
  2. 相似度分布：两两平均通道差、不同颜色个数差；
  3. 最像的一对是谁，差几个像素。

用法：
    python tools/skin_head_diversity.py --dir assets/builtin_skins
    python tools/skin_head_diversity.py --dir Output/x --top 5 --json out.json
"""
import os
import sys
import json
import argparse
import itertools

_src = open(os.path.join(os.path.dirname(__file__), 'probe_png.py'),
            encoding='utf-8').read()
_src = _src.rsplit('\nmain()', 1)[0]
_ns = {'__name__': 'probe_png_lib', '__file__':
       os.path.join(os.path.dirname(__file__), 'probe_png.py')}
exec(compile(_src, 'probe_png.py', 'exec'), _ns)
decode_png = _ns['decode_png']

# 64×64 皮肤里和「头部特征」有关的四个面（内层）：正/背/右/左 + 顶/底。
HEAD_FACES = [
    (8, 8, 8, 8),    # 头 正面（脸）
    (24, 8, 8, 8),   # 头 背面（后脑）
    (0, 8, 8, 8),    # 头 右
    (16, 8, 8, 8),   # 头 左
    (8, 0, 8, 8),    # 头 顶（发型轮廓最关键）
    (16, 0, 8, 8),   # 头 底
]


def head_patch(path):
    """取头部六个面拼成一条像素序列（每像素 (r,g,b,a)，全透明归一成 0）。"""
    w, h, ch, rows = decode_png(path)
    if w != 64 or h not in (64, 32):
        return None
    out = []
    for (x0, y0, pw, ph) in HEAD_FACES:
        for y in range(y0, y0 + ph):
            row = rows[y]
            for x in range(x0, x0 + pw):
                o = x * ch
                if ch == 4:
                    r, g, b, a = row[o], row[o + 1], row[o + 2], row[o + 3]
                else:
                    r, g, b = row[o], row[o + 1], row[o + 2]
                    a = 255
                out.append((r, g, b, a) if a >= 8 else (0, 0, 0, 0))
    return out


def diff(a, b):
    """两段头部的平均通道差 + 差超过 24 的像素数。"""
    tot = 0
    big = 0
    for pa, pb in zip(a, b):
        if pa[3] == 0 and pb[3] == 0:
            continue
        d = (abs(pa[0] - pb[0]) + abs(pa[1] - pb[1]) + abs(pa[2] - pb[2])) / 3.0
        if pa[3] == 0 or pb[3] == 0:
            d = 255.0  # 一边有一边没有 = 剪影差异，按最大差算
        tot += d
        if d > 24:
            big += 1
    n = max(1, len(a))
    return tot / n, big


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--dir', required=True)
    ap.add_argument('--top', type=int, default=5)
    ap.add_argument('--json', default='')
    ap.add_argument('--max', type=int, default=0,
                    help='只取前 N 张（等距抽样），真人池几百张时两两比对太慢')
    args = ap.parse_args()

    files = sorted(f for f in os.listdir(args.dir) if f.lower().endswith('.png'))
    if args.max and len(files) > args.max:
        stepf = len(files) / float(args.max)
        files = [files[int(i * stepf)] for i in range(args.max)]
    patches = {}
    for f in files:
        if '_cape' in f:
            continue
        try:
            p = head_patch(os.path.join(args.dir, f))
        except Exception:
            p = None
        if p:
            patches[f] = p
    names = sorted(patches)
    print('参与比对 %d 张（只比头部六面，跳过披风）' % len(names))

    pairs = []
    exact = set()
    for a, b in itertools.combinations(names, 2):
        d, big = diff(patches[a], patches[b])
        pairs.append((d, big, a, b))
        if big == 0 and d == 0:
            exact.update([a, b])

    pairs.sort(key=lambda t: (t[0], t[1]))
    ds = [p[0] for p in pairs]
    ds_sorted = sorted(ds)

    def pct(q):
        if not ds_sorted:
            return 0.0
        return ds_sorted[min(len(ds_sorted) - 1, int(q * len(ds_sorted)))]

    print('头部像素级完全相同：%d 张 / %d' % (len(exact), len(names)))
    print('两两平均通道差：中位 %.1f，25%%分位 %.1f，10%%分位 %.1f'
          % (pct(0.5), pct(0.25), pct(0.10)))
    print('差 >24 的像素数（中位）：%d / %d'
          % (sorted(p[1] for p in pairs)[len(pairs) // 2], len(next(iter(patches.values())))))
    print('\n最像的 %d 对：' % args.top)
    for d, big, a, b in pairs[:args.top]:
        print('  %.1f 差格 %3d  %s  ~  %s' % (d, big, a[:-4], b[:-4]))

    if args.json:
        json.dump({
            'count': len(names),
            'identical': sorted(exact),
            'pairs_sorted': [{'a': a, 'b': b, 'meanDiff': round(d, 2), 'bigPixels': big}
                             for d, big, a, b in pairs],
        }, open(args.json, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print('\n已写入', args.json)


if __name__ == '__main__':
    main()
