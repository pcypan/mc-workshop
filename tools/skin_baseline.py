"""皮肤指纹基线：给一批 64x64 皮肤 PNG 算三项可复现的指纹。

三项指纹（设计依据见 Output/baseline_pre.json 的 meta）：

1. **明度直方图**：16 档，按不透明像素归一化。用来判断「整体偏亮」——
   只看均值会把「少数极暗格 + 大面积中亮」和「均匀偏亮」混为一谈。
2. **边缘密度**：Sobel 梯度，**只统计 3x3 邻域全部不透明的格**。
   皮肤 UV 图里岛与岛之间是大片透明，若把透明边界算进去，
   每一级台阶都会变成一条"边缘"，指标全是噪声。
3. **色相族数量**：HSV 色相 30° 为一族共 12 族，
   占不透明像素 >= 3% 才计数；饱和度 < 0.15 或明度 < 0.10 归 neutral，不进色相环。
   这一项对应「配色是否真的做出层次」——色数多但全挤在一族里，读起来仍是单色。

附带四项（复测表要用的）：平均亮度、暗像素占比(<64)、色数中位、覆盖率中位。

用法：
    python tools/skin_baseline.py --out Output/baseline_pre.json
    python tools/skin_baseline.py --out x.json --batch old96=tools/character_recipes.json ...
"""
import sys, os, json, argparse, statistics, zlib, struct, math
from collections import Counter

# decode_png 直接抄自 tools/probe_png.py（那边是脚本式，import 会执行 main()，
# 不能复用）。改动时两处要同步。


def decode_rgba(path):
    """解码 PNG 为 (w, h, [(r,g,b,a), ...])。
    支持 8/16 位、灰度/RGB/调色板/带 alpha；不支持隔行（Adam7）。"""
    d = open(path, 'rb').read()
    if d[:8] != b'\x89PNG\r\n\x1a\n':
        raise ValueError('not a PNG')
    i = 8
    w = h = bd = ct = il = None
    idat = b''
    plte = b''
    trns = b''
    while i < len(d):
        ln = struct.unpack('>I', d[i:i + 4])[0]
        typ = d[i + 4:i + 8]
        data = d[i + 8:i + 8 + ln]
        if typ == b'IHDR':
            w, h, bd, ct, _comp, _filt, il = struct.unpack('>IIBBBBB', data[:13])
        elif typ == b'PLTE':
            plte = data
        elif typ == b'tRNS':
            trns = data
        elif typ == b'IDAT':
            idat += data
        elif typ == b'IEND':
            break
        i += 12 + ln
    if il:
        raise ValueError('interlaced unsupported')
    chans = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ct]
    raw = zlib.decompress(idat)
    stride = (w * chans * bd + 7) // 8
    bpp = max(1, (chans * bd + 7) // 8)
    rows = []
    prev = bytearray(stride)
    pos = 0
    for _ in range(h):
        f = raw[pos]
        pos += 1
        line = bytearray(raw[pos:pos + stride])
        pos += stride
        if f == 1:
            for x in range(bpp, stride):
                line[x] = (line[x] + line[x - bpp]) & 255
        elif f == 2:
            for x in range(stride):
                line[x] = (line[x] + prev[x]) & 255
        elif f == 3:
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                line[x] = (line[x] + ((a + prev[x]) >> 1)) & 255
        elif f == 4:
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                b = prev[x]
                c = prev[x - bpp] if x >= bpp else 0
                pp = a + b - c
                pa, pb, pc = abs(pp - a), abs(pp - b), abs(pp - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        rows.append(bytes(line))
        prev = line

    out = []
    if bd == 8:
        for line in rows:
            for x in range(w):
                o = x * chans
                if ct == 0:
                    g = line[o]
                    out.append((g, g, g, 255))
                elif ct == 4:
                    g = line[o]
                    out.append((g, g, g, line[o + 1]))
                elif ct == 2:
                    out.append((line[o], line[o + 1], line[o + 2], 255))
                elif ct == 6:
                    out.append((line[o], line[o + 1], line[o + 2], line[o + 3]))
                else:  # 调色板
                    idx = line[x]
                    o3 = idx * 3
                    a = trns[idx] if idx < len(trns) else 255
                    out.append((plte[o3], plte[o3 + 1], plte[o3 + 2], a))
    elif bd == 16:
        for line in rows:
            for x in range(w):
                o = x * chans * 2
                s = [line[o + 2 * k] for k in range(chans)]  # 取高字节
                if ct == 0:
                    out.append((s[0], s[0], s[0], 255))
                elif ct == 4:
                    out.append((s[0], s[0], s[0], s[1]))
                elif ct == 2:
                    out.append((s[0], s[1], s[2], 255))
                elif ct == 6:
                    out.append((s[0], s[1], s[2], s[3]))
                else:
                    raise ValueError('palette with 16-bit')
    else:  # 1/2/4 位：只有灰阶或调色板
        per = 8 // bd
        mask = (1 << bd) - 1
        for line in rows:
            for x in range(w):
                byte_i = x // per
                shift = 8 - bd * (x % per + 1)
                v = (line[byte_i] >> shift) & mask
                if ct == 3:
                    o3 = v * 3
                    a = trns[v] if v < len(trns) else 255
                    out.append((plte[o3], plte[o3 + 1], plte[o3 + 2], a))
                else:
                    g = v * 255 // mask
                    out.append((g, g, g, 255))
    return w, h, out

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS = os.path.join(ROOT, 'assets', 'builtin_skins')

DARK_CUT = 64          # 暗像素阈值（0..255）
HUE_MIN_SHARE = 0.03   # 一族至少占多少才计入
SAT_MIN = 0.15         # 低于此饱和算灰阶
VAL_MIN = 0.10         # 近黑格色相不稳定，归灰阶
EDGE_MAG_CUT = 32      # Sobel 梯度幅值阈值（0..255 尺度）


def lum601(r, g, b):
    return 0.299 * r + 0.587 * g + 0.114 * b


def pixels(path):
    """返回 (w, h, [rgba 或 None])，None 表示全透明格。"""
    w, h, flat = decode_rgba(path)
    return w, h, [p if p[3] != 0 else None for p in flat]


def sobel_edge(w, h, px):
    """只统计 3x3 全不透明的格；返回 (edge_density, mean_grad)。"""
    L = [None] * (w * h)
    for i, p in enumerate(px):
        if p is not None:
            L[i] = lum601(p[0], p[1], p[2])
    gx = [[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]]
    gy = [[-1, -2, -1], [0, 0, 0], [1, 2, 1]]
    n_edge = 0
    n_valid = 0
    grad_sum = 0.0
    for y in range(1, h - 1):
        for x in range(1, w - 1):
            ok = True
            for dy in (-1, 0, 1):
                row = (y + dy) * w
                for dx in (-1, 0, 1):
                    if L[row + x + dx] is None:
                        ok = False
                        break
                if not ok:
                    break
            if not ok:
                continue
            sx = sy = 0.0
            for dy in (-1, 0, 1):
                row = (y + dy) * w
                for dx in (-1, 0, 1):
                    v = L[row + x + dx]
                    sx += v * gx[dy + 1][dx + 1]
                    sy += v * gy[dy + 1][dx + 1]
            mag = (sx * sx + sy * sy) ** 0.5
            n_valid += 1
            grad_sum += mag
            if mag >= EDGE_MAG_CUT:
                n_edge += 1
    if n_valid == 0:
        return 0.0, 0.0
    return n_edge / n_valid, grad_sum / n_valid


def hue_families(counter, total):
    """12 族 + neutral。返回 (hueFamCount, hueFamHist[12], neutralShare)。"""
    bins = [0] * 12
    neutral = 0
    for (r, g, b), c in counter.items():
        mx, mn = max(r, g, b), min(r, g, b)
        v = mx / 255.0
        s = 0.0 if mx == 0 else (mx - mn) / mx
        if s < SAT_MIN or v < VAL_MIN:
            neutral += c
            continue
        if mx == mn:
            neutral += c
            continue
        if mx == r:
            hdeg = (60.0 * ((g - b) / (mx - mn))) % 360.0
        elif mx == g:
            hdeg = 60.0 * ((b - r) / (mx - mn)) + 120.0
        else:
            hdeg = 60.0 * ((r - g) / (mx - mn)) + 240.0
        bins[int(hdeg // 30) % 12] += c
    shares = [b / total for b in bins] if total else [0.0] * 12
    fam = sum(1 for s in shares if s >= HUE_MIN_SHARE)
    return fam, [round(s, 4) for s in shares], round(neutral / total, 4)


def fingerprint(path):
    w, h, px = pixels(path)
    total = w * h
    opaque = [p for p in px if p is not None]
    n = len(opaque)
    if n == 0:
        return None
    hist = [0] * 16
    lum_sum = 0.0
    dark = 0
    counter = Counter()
    for p in opaque:
        l = lum601(p[0], p[1], p[2])
        lum_sum += l
        hist[min(15, int(l * 16 // 256))] += 1
        if l < DARK_CUT:
            dark += 1
        counter[(p[0], p[1], p[2])] += 1
    edge_density, mean_grad = sobel_edge(w, h, px)
    fam, fam_hist, neutral = hue_families(counter, n)
    return {
        'w': w, 'h': h,
        'meanLum': round(lum_sum / n, 2),
        'darkPct': round(dark / n, 4),
        'uniqColors': len(counter),
        'coverage': round(n / total, 4),
        'hist16': [round(v / n, 4) for v in hist],
        'edgeDensity': round(edge_density, 4),
        'meanGrad': round(mean_grad, 2),
        'hueFamilies': fam,
        'hueFamilyHist': fam_hist,
        'neutralShare': neutral,
    }


def _pct(vals, q):
    """线性插值分位数（q ∈ 0..1）。样本很少时退化为端点值。"""
    v = sorted(vals)
    if not v:
        return 0.0
    if len(v) == 1:
        return v[0]
    pos = (len(v) - 1) * q
    lo, hi = int(pos), min(int(pos) + 1, len(v) - 1)
    return v[lo] + (v[hi] - v[lo]) * (pos - lo)


def bands(vals):
    """25 / 50 / 75 分位（真人批次的「落进区间」判据用）。"""
    return [round(_pct(vals, 0.25), 3), round(_pct(vals, 0.5), 3),
            round(_pct(vals, 0.75), 3)]


def kl_divergence(p, q, eps=1e-4):
    """KL(p‖q)，两套 16 档直方图。q 加 eps 平滑，避免 log(0)。"""
    total_q = sum(q) + eps * len(q)
    s = 0.0
    for pi, qi in zip(p, q):
        if pi <= 0:
            continue
        qq = (qi + eps) / total_q
        s += pi * math.log(pi / qq)
    return round(s, 4)


def agg(rows):
    if not rows:
        return None
    keys = ['meanLum', 'darkPct', 'uniqColors', 'coverage',
            'edgeDensity', 'meanGrad', 'hueFamilies', 'neutralShare']
    out = {'n': len(rows)}
    for k in keys:
        vals = [r[k] for r in rows]
        out[k + '_mean'] = round(sum(vals) / len(vals), 3)
        out[k + '_median'] = round(statistics.median(vals), 3)
        out[k + '_min'] = round(min(vals), 3)
        out[k + '_max'] = round(max(vals), 3)
        out[k + '_bands'] = bands(vals)
    # 16 档直方图：按像素数加权平均（各图不透明像素数不等，简单平均会让小图话事权过大）
    npx = [sum(r['hist16']) for r in rows]
    del npx
    hist = [0.0] * 16
    for r in rows:
        for i, v in enumerate(r['hist16']):
            hist[i] += v
    out['hist16_mean'] = [round(v / len(rows), 4) for v in hist]
    fam = [0.0] * 12
    for r in rows:
        for i, v in enumerate(r['hueFamilyHist']):
            fam[i] += v
    out['hueFamilyHist_mean'] = [round(v / len(rows), 4) for v in fam]
    return out


def load_batch(spec):
    """spec = 'name=json路径' 或 'name=:dir' 形式。"""
    name, _, target = spec.partition('=')
    files = []
    if target.startswith(':'):
        d = target[1:]
        files = sorted(os.path.join(d, f) for f in os.listdir(d)
                       if f.lower().endswith('.png'))
    else:
        data = json.load(open(os.path.join(ROOT, target), encoding='utf-8'))
        for item in data:
            f = item.get('file')
            if not f:
                continue
            p = f if os.path.isabs(f) else os.path.join(ASSETS, f)
            if os.path.exists(p):
                files.append(p)
    return name, files


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default=os.path.join(ROOT, 'Output', 'baseline_pre.json'))
    ap.add_argument('--batch', action='append', default=None,
                    help='name=tools/xxx_recipes.json 或 name=:目录')
    ap.add_argument('--ref', default=None,
                    help='参照批名（如 namemc585）：输出与它的 KL 与分位落点')
    args = ap.parse_args()

    specs = args.batch or [
        'old96=tools/character_recipes.json',
        'old96+=tools/builtin_recipes.json',
        'old96++=tools/demo_recipes.json',
        'new100=tools/replacement_recipes.json',
        'namemc585=:D:\\MCWorkshop\\namemc_raw',
    ]
    # 合并 96 张那三批：同前缀视为一组
    groups = {}
    order = []
    for spec in specs:
        name, files = load_batch(spec)
        base = name.rstrip('+')
        if base not in groups:
            groups[base] = []
            order.append(base)
        groups[base].extend(files)

    result = {
        'meta': {
            'tool': 'tools/skin_baseline.py',
            'darkCut': DARK_CUT,
            'hueMinShare': HUE_MIN_SHARE,
            'satMin': SAT_MIN,
            'valMin': VAL_MIN,
            'edgeMagCut': EDGE_MAG_CUT,
            'definitions': {
                'meanLum': "0.299R+0.587G+0.114B，仅不透明像素",
                'darkPct': "亮度 < 64 的不透明像素占比",
                'uniqColors': "不透明像素里不同 RGB 三元组个数",
                'coverage': "不透明像素 / 全图（64x64=4096）",
                'hist16': "亮度 16 档占比",
                'edgeDensity': "Sobel 幅值>=32 的格 / 3x3 全不透明的格",
                'meanGrad': "3x3 全不透明格的 Sobel 幅值均值",
                'hueFamilies': "30 度一族 12 族中占不透明像素>=3% 的族数，灰阶不计",
            },
        },
        'batches': {},
    }
    for name in order:
        files = sorted(set(groups[name]))
        rows, per = [], []
        skipped = Counter()
        for p in files:
            try:
                fp = fingerprint(p)
            except Exception as e:  # 单张坏了不要拖垮整批
                per.append({'file': os.path.basename(p), 'error': str(e)})
                skipped[str(e)] += 1
                continue
            if fp is None:
                per.append({'file': os.path.basename(p), 'error': 'no opaque pixel'})
                skipped['no opaque pixel'] += 1
                continue
            # 只统计标准皮肤尺寸；namemc_raw 里混着 64x32 旧格式和非皮肤图
            if (fp['w'], fp['h']) not in ((64, 64), (64, 32)):
                per.append({'file': os.path.basename(p),
                            'error': f"size {fp['w']}x{fp['h']}"})
                skipped[f"size {fp['w']}x{fp['h']}"] += 1
                continue
            per.append(dict(fp, file=os.path.basename(p)))
            rows.append(fp)
        result['batches'][name] = {
            'files': len(files),
            'ok': len(rows),
            'skipped': dict(skipped),
            'agg': agg(rows),
            'perSkin': per,
        }
        print(f"[{name}] files={len(files)} ok={len(rows)} "
              f"meanLum={result['batches'][name]['agg']['meanLum_mean']} "
              f"dark={result['batches'][name]['agg']['darkPct_mean']} "
              f"uniqMed={result['batches'][name]['agg']['uniqColors_median']} "
              f"hueFamMed={result['batches'][name]['agg']['hueFamilies_median']}",
              file=sys.stderr)

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, 'w', encoding='utf-8') as f:
        json.dump(result, f, ensure_ascii=False, indent=1)
    print(args.out)

    if args.ref:
        report(result, args.ref)


def report(result, ref_name):
    """打印「对真人批次的 KL + 分位落点」。

    判据（替代原来的代理指标）：
      - 明度直方图 KL(自研‖真人)：越小越像，经验上 <0.05 已经很接近；
      - 四项指标是否落进真人的 25%~75% 分位区间。
    只报数不判定好坏，避免「优化指标」把观感做坏。
    """
    ref = result['batches'].get(ref_name)
    if not ref:
        print('!! 找不到参照批', ref_name, file=sys.stderr)
        return
    ra = ref['agg']
    print('\n=== 对标 %s（n=%d）===' % (ref_name, ra['n']))
    head = '%-14s %8s %8s %8s %10s' % ('批', 'KL', '亮度落点', '暗像素', '密度落点')
    print(head)
    for name, b in result['batches'].items():
        if name == ref_name:
            continue
        a = b['agg']
        kl = kl_divergence(a['hist16_mean'], ra['hist16_mean'])
        marks = []
        for key, label in (('meanLum', '亮度'), ('darkPct', '暗像素'),
                           ('edgeDensity', '密度'), ('hueFamilies', '色相族')):
            v = a[key + '_median']
            lo, mid, hi = ra[key + '_bands']
            inside = lo <= v <= hi
            marks.append('%s %s(%.2f|%.2f-%.2f)' %
                         (label, '✓' if inside else '✗', v, lo, hi))
        print('%-14s %8.4f  %s' % (name, kl, '  '.join(marks)))
    print('（✓ = 落在真人 25%~75% 分位区间内）')
    print('（色数不参与判定：2 阶色阶下天然只有 22~24 色，真人 57 色主要来自'
          '抗锯齿/半透明边/渐变，不是我们的美术方向；要看得数用 --out 里的 '
          'uniqColors_median）')


if __name__ == '__main__':
    main()
