"""对比「贴图原色亮度」与「3D 预览渲染后亮度」，判断变暗发生在素材侧还是渲染侧。

用法：python tools/brightness_compare.py
读取 build/review3d/*.png 与 assets/builtin_skins/<同名>。
"""
import sys, os, json
_ns = {}
_src = open(os.path.join(os.path.dirname(__file__), 'probe_png.py'), encoding='utf-8').read()
exec(_src.split('def main()')[0], _ns)
decode_png = _ns['decode_png']

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# 可用 argv[1] 指定渲染目录（默认 build/review3d）
R3D = os.path.join(ROOT, sys.argv[1] if len(sys.argv) > 1 else 'build/review3d')
SKIN = os.path.join(ROOT, 'assets', 'builtin_skins')


def lum(r, g, b):
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def stats(values):
    values = sorted(values)
    n = len(values)
    if n == 0:
        return None
    mean = sum(values) / n
    med = values[n // 2]
    dark = sum(1 for v in values if v < 64) / n
    return {'n': n, 'mean': round(mean, 1), 'median': round(med, 1),
            'dark_lt64': round(dark * 100, 1)}


def skin_lum(path):
    w, h, ch, rows = decode_png(path)
    vals = []
    for y in range(h):
        line = rows[y]
        for x in range(w):
            px = line[x * ch:(x + 1) * ch]
            a = px[3] if ch == 4 else 255
            if a < 128:
                continue
            vals.append(lum(px[0], px[1], px[2]))
    return stats(vals)


def render_lum(path, bg=(27, 29, 36), tol=4):
    w, h, ch, rows = decode_png(path)
    vals = []
    for y in range(h):
        line = rows[y]
        for x in range(w):
            px = line[x * ch:(x + 1) * ch]
            if abs(px[0] - bg[0]) <= tol and abs(px[1] - bg[1]) <= tol and abs(px[2] - bg[2]) <= tol:
                continue
            vals.append(lum(px[0], px[1], px[2]))
    return stats(vals)


rows = []
for f in sorted(os.listdir(R3D)):
    if not f.endswith('.png'):
        continue
    sp = os.path.join(SKIN, f)
    if not os.path.exists(sp):
        continue
    s = skin_lum(sp)
    r = render_lum(os.path.join(R3D, f))
    if not s or not r:
        continue
    rows.append({
        'file': f,
        'skin_mean': s['mean'], 'skin_med': s['median'],
        'skin_dark': s['dark_lt64'],
        'rnd_mean': r['mean'], 'rnd_med': r['median'],
        'rnd_dark': r['dark_lt64'],
        'mean_ratio': round(r['mean'] / s['mean'], 2) if s['mean'] else None,
        'med_ratio': round(r['median'] / s['median'], 2) if s['median'] else None,
    })

print(json.dumps(rows, ensure_ascii=False, indent=1))
if rows:
    avg_s = sum(x['skin_mean'] for x in rows) / len(rows)
    avg_r = sum(x['rnd_mean'] for x in rows) / len(rows)
    print(f"\n==== 汇总 ({len(rows)} 张) ====")
    print(f"贴图平均亮度  {avg_s:.1f} / 255")
    print(f"渲染平均亮度  {avg_r:.1f} / 255   (比值 {avg_r/avg_s:.2f})")
    print(f"贴图暗像素(<64)均值  {sum(x['skin_dark'] for x in rows)/len(rows):.1f}%")
    print(f"渲染暗像素(<64)均值  {sum(x['rnd_dark'] for x in rows)/len(rows):.1f}%")
