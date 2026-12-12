"""标定 3D 预览的环境光强度：找出「渲染亮度 ≈ 贴图亮度」的 globalLight 值。

用法：python tools/calibrate_light.py
需要先跑 node tools/review_3d_batch.js <names>（LIGHTMUL 由本脚本控制）。
"""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PY = sys.executable
SKINS = ['magnetar-judge.png', 'ultraman-tiga.png', 'crimson-lancer.png']

_ns = {}
_src = open(os.path.join(ROOT, 'tools', 'probe_png.py'), encoding='utf-8').read()
exec(_src.split('def main()')[0], _ns)
decode_png = _ns['decode_png']


def lum(r, g, b):
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def skin_mean(path):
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
    return sum(vals) / len(vals)


def render_mean(path, bg=(27, 29, 36), tol=4):
    w, h, ch, rows = decode_png(path)
    vals = []
    for y in range(h):
        line = rows[y]
        for x in range(w):
            px = line[x * ch:(x + 1) * ch]
            if (abs(px[0] - bg[0]) <= tol and abs(px[1] - bg[1]) <= tol
                    and abs(px[2] - bg[2]) <= tol):
                continue
            vals.append(lum(px[0], px[1], px[2]))
    return sum(vals) / len(vals)


def run(mul):
    outdir = f'build/cal/m{mul}'
    env = dict(os.environ)
    env['LIGHTMUL'] = str(mul)
    env['OUTDIR'] = outdir
    subprocess.run(['node', 'tools/review_3d_batch.js'] + SKINS, cwd=ROOT, env=env,
                   check=True, capture_output=True)
    ratios = []
    for n in SKINS:
        s = skin_mean(os.path.join(ROOT, 'assets', 'builtin_skins', n))
        r = render_mean(os.path.join(ROOT, outdir, n))
        ratios.append(r / s)
    return sum(ratios) / len(ratios)


print('LIGHTMUL 是 preview.html 里 1.05 的倍数；intensity = 1.05 * mul')
for mul in [1.0, 2.0, 2.6, 3.2, 3.8, 4.4, 5.0]:
    ratio = run(mul)
    print(f'  mul={mul:<4} intensity={1.05 * mul:>5.2f}  渲染/贴图 = {ratio:.3f}')
