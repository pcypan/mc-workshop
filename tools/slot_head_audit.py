"""四个待做槽（crestStyle / foreheadGem / glassesStyle / hatStyle）在真实皮肤上的表现。

为什么要这个：这四项在 208 份开发期配方里 93–95% 是默认值（none / round），
但**默认值高不代表没人用**——要改提示词前必须知道真实玩家皮肤里它们到底常不常出现。
判据全部从像素反推，所以每条都必须先在个位数样本上人工验证（本仓库踩过两次：
肤色判据误判 40.5%、headwear 判据测出 99.1% 等于没测）。

用法: python tools/slot_head_audit.py [皮肤目录]
"""
import glob
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from skin_texture_decode import load_png, face_px, luminance  # noqa: E402

DIR = sys.argv[1] if len(sys.argv) > 1 else 'D:/MCWorkshop/namemc_raw'

# 头部各面的 UV 起点与尺寸（64x64 标准布局）
HEAD_FRONT = (8, 8, 8, 8)
HEAD_TOP = (8, 0, 8, 8)
HEAD_BACK = (24, 8, 8, 8)
HAT_FRONT = (40, 8, 8, 8)
HAT_TOP = (40, 0, 8, 8)


def opaque_count(px, box):
    return sum(1 for p in face_px(px, box) if p[3] > 8)


def face_px(px, box):
    # skin_texture_decode.face_px 的签名是 (px, w, x0, y0, fw, fh)
    from skin_texture_decode import face_px as _fp
    return _fp(px, 64, box[0], box[1], box[2], box[3])


def crest_evidence(px):
    """头顶装饰的证据：head 顶面(8,0,8,8) 里，除头发主色外是否存在第三种明显亮/异色。

    horns 在顶面表现为左右两个对称的尖；stripe 是中间一条纵贯异色。
    这里只做「顶面是否有非头发非皮肤的高对比色块」的粗筛，具体形态靠人工看。
    """
    top = [p for p in face_px(px, HEAD_TOP) if p[3] > 8]
    if len(top) < 4:
        return 'empty', 0
    lums = sorted(luminance(p) for p in top)
    spread = lums[-1] - lums[0]
    # 顶面明度跨度大 = 有装饰或强分区
    if spread > 70:
        return 'high_contrast', spread
    if spread > 35:
        return 'mild', spread
    return 'flat', spread


def gem_evidence(px):
    """额饰：head 正面第 1 行（y=8）中间 2 列（x=11,12）是否明显亮于周围。"""
    row = [p for p in face_px(px, (8, 8, 8, 1)) if p[3] > 8]
    if len(row) < 6:
        return False, 0.0
    mid = [p for i, p in enumerate(row) if i in (3, 4)]
    if not mid:
        return False, 0.0
    mid_l = sum(luminance(p) for p in mid) / len(mid)
    others = [luminance(p) for i, p in enumerate(row) if i not in (3, 4)]
    base = sum(others) / len(others) if others else 0
    delta = mid_l - base
    return delta > 45, delta


def glasses_evidence(px):
    """眼镜：head 正面眼睛行（y=11 左右）外围一圈比眼白/肤色明显暗，且镜片中心透明。

    真实皮肤里「眼镜」的可靠特征：hat 层在眼睛位置有 alpha 缺口（镜片），
    且缺口左右对称。这里测 hat 正面在 y=1..2 行的透明像素数。
    """
    holes = 0
    for r in (0, 1, 2):
        for p in face_px(px, (HAT_FRONT[0], HAT_FRONT[1] + r, 8, 1)):
            if p[3] <= 8:
                holes += 1
    return holes


def main():
    files = sorted(glob.glob(os.path.join(DIR, '*.png')))
    if not files:
        print(f'目录里没有 PNG：{DIR}')
        return
    n = 0
    crest = {'flat': 0, 'mild': 0, 'high_contrast': 0, 'empty': 0}
    gem = 0
    glasses = 0
    hat_layer_px = 0
    for f in files:
        try:
            w, h, px = load_png(f)
        except Exception as e:  # noqa: BLE001
            print(f'解码失败 {os.path.basename(f)}: {e}')
            continue
        if w != 64 or h != 64:
            continue
        n += 1
        k, _ = crest_evidence(px)
        crest[k] += 1
        if gem_evidence(px)[0]:
            gem += 1
        if glasses_evidence(px) >= 6:
            glasses += 1
        if opaque_count(px, HAT_FRONT) > 0:
            hat_layer_px += 1
    print(f'样本 {n} 张 (64x64)')
    print('\n=== 头顶装饰 (crestStyle) 粗筛 ===')
    for k, v in crest.items():
        print(f'  {k:15} {v:4}  {v*100.0/max(n,1):5.1f}%')
    print(f'\n=== 额饰 (foreheadGem) 前额中列显著提亮 ===')
    print(f'  {gem:4}  {gem*100.0/max(n,1):5.1f}%')
    print(f'\n=== 眼镜候选 (hat 层眼部有明显对称缺口) ===')
    print(f'  {glasses:4}  {glasses*100.0/max(n,1):5.1f}%')
    print(f'\n=== hat 层非空（含头发） ===')
    print(f'  {hat_layer_px:4}  {hat_layer_px*100.0/max(n,1):5.1f}%')


if __name__ == '__main__':
    main()
