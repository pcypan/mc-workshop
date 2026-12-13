"""修 50 条日常题材配方的画质缺陷，把它们拉到与内置 96 张同一水平。

## 背景

这 50 条配方由外部按「描述不重复、写具体服装构件」的思路重写过，输入质量
明显好于内置那批（描述 50/50 唯一、0 条"戴帽子"）。但它们**没走过内置配方
那套后处理管线**，所以带着两类可修的系统性缺陷：

1. **相邻明度挤压**（5 张 lumSD 37~44，内置 min 是 48.1）
   明度跨度看着够（0.06~0.79），但六七个角色色全挤在 0.19~0.32 的窄带里，
   画面上就是"一整片灰"。这不是配色错，是层次没分开。

2. **外层 UV 空白**（gardener 覆盖率 56.3%，低于 60）
   `outer.sleeves` / `outer.pants` 是 none，袖子和裤腿的 UV 区整片透明。
   和 2026-12-12 做替换 100 时遇到的是同一个问题。

## 第一版改法为什么被推翻（重要，别再犯）

第一版是「把角色色推到固定锚点 0.24 / 0.42 / 0.60」。跑出来 128 处改动，
`chrome-dancer` 的 `base #2B2B2E→#6B6B6D`（lum 0.17→0.42）——**深灰外套
变成了中灰外套**，`dark` 也从 0.10 推到 0.37。

问题在于：这 50 条的描述里明确写了颜色（"black bob cut"、"purple-to-grey
gradient"、"chrome silver"）。把 `base`/`dark` 强推到固定锚点，等于**擅自
改了用户描述的颜色**。色阶可以重新分档，颜色本身不能换。

## 现在的做法

**保持每个颜色的原明度位置不动，只把「贴在一起」的相邻色分开。**

找出 palette 里明度相邻差 < GAP 的色对，各往两侧推 DELTA。总改动幅度每条
只有几处、每处 0.04——足以让 64×64 上分辨出层次，又不动整体明暗关系。

这样 `chrome-dancer` 的深灰仍是深灰，只是"外套灰"和"衬里灰"之间多出可辨的
一条缝。

## 不做什么

**不动 hair 的近黑色。** 实测内置 96 张里 64% 的 hair 低于 lum 0.20、
23% 的皮肤近黑占比超过 12%——说明"头发很黑"本来就是既有基线的一部分，
不是这批新皮肤的毛病。统一抬亮反而会让两批皮肤风格割裂。
（体检脚本里 <12% 那条阈值对内置皮肤同样会报 22 张，说明阈值比基线严。）

## 用法

    python tools/fix_daily_recipes.py
原地改写 tools/daily_recipes.json。改完必须重渲染再体检。
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_character_recipes as g  # noqa: E402

RECIPE_FILE = "tools/daily_recipes.json"

# 相邻两色明度差小于这个值就算"贴在一起"，需要分开。
# 0.06 的依据：64×64 上一档色阶的典型明度差约 0.08~0.12；低于 0.06 的两色
# 在缩略图和 3D 远景里几乎无法分辨，等于白占一个调色板槽。
GAP = 0.06

# 每次分离推开的幅度。
# 0.04 是刻意取小的：一轮推完 0.08（两侧各 0.04）刚好超过 GAP，一轮就够；
# 再大就会明显改变颜色的观感。允许跑两轮以处理三连挤的情况。
DELTA = 0.04

# 不参与分离的角色键。
#   skin / skinShade —— 脸和下颌的明度差是 ensure_jaw_contrast 的硬约束对象
#   eye / glow       —— 眼睛与发光物要保住"跳出来"的对比，不能被推开
#   hair / trim      —— 已由 ensure_dark_floor 管，且大面积深色推了会脏
PROTECTED = {"skin", "skinShade", "eye", "glow", "hair", "trim"}


def _shift(hex_value, delta):
    """沿明度轴平移 delta（正=变亮，负=变暗），保持色相与饱和度。"""
    cur = g._lum(hex_value)
    target = min(max(cur + delta, 0.03), 0.97)
    if cur < target:
        factor = min((target - cur) / max(1.0 - cur, 1e-6), 0.92)
        return g._lighten(hex_value, factor)
    factor = min((cur - target) / max(cur, 1e-6), 0.92)
    return g._darken(hex_value, 1.0 - factor)


def separate_neighbours(entry, rounds=2):
    """把 palette 里明度贴得太近的相邻色推开。返回改动处数。"""
    pal = entry["recipe"]["palette"]
    keys = [k for k, v in pal.items()
            if isinstance(v, str) and v.startswith("#") and k not in PROTECTED]
    if len(keys) < 2:
        return 0

    total = 0
    for _ in range(rounds):
        ordered = sorted(keys, key=lambda k: g._lum(pal[k]))
        changed_this_round = 0
        for lower, upper in zip(ordered, ordered[1:]):
            lo, hi = g._lum(pal[lower]), g._lum(pal[upper])
            if hi - lo >= GAP:
                continue
            # 下沿再往下、上沿再往上，两侧都动，避免整体明暗中心漂移。
            # 只有一侧有空间时（已经贴到边界）就只动另一侧。
            new_lo = _shift(pal[lower], -DELTA)
            new_hi = _shift(pal[upper], DELTA)
            if g._lum(new_lo) != lo:
                pal[lower] = new_lo
                changed_this_round += 1
            if g._lum(new_hi) != hi:
                pal[upper] = new_hi
                changed_this_round += 1
        total += changed_this_round
        if changed_this_round == 0:
            break
    return total


def ensure_sleeves_and_pants(entry):
    """外层袖子/裤腿为空时补上，避免 UV 大片透明。

    跟随 jacket 的槽位；jacket 也是 none 时用 base（主体衣服色），
    这样袖子和躯干同色，视觉上就是"同一件衣服的袖子"。
    """
    o = entry["recipe"]["outer"]
    changed = False
    slot = o.get("jacket") or "base"
    if slot in ("none", None, ""):
        slot = "base"
    if o.get("sleeves", "none") in ("none", None, ""):
        o["sleeves"] = slot
        changed = True
    if o.get("pants", "none") in ("none", None, ""):
        o["pants"] = slot
        changed = True
    return changed


def main():
    os.chdir(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    data = json.load(open(RECIPE_FILE, encoding="utf-8"))

    n_sep = 0
    n_places = 0
    n_sleeve = 0
    for entry in data:
        places = separate_neighbours(entry)
        if places:
            n_sep += 1
            n_places += places
        if ensure_sleeves_and_pants(entry):
            n_sleeve += 1

    with open(RECIPE_FILE, "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print(f"相邻色分离：{n_sep} 条，共 {n_places} 处")
    print(f"袖裤补齐：{n_sleeve} 条")
    print(f"已写回 {RECIPE_FILE}")


if __name__ == "__main__":
    main()
