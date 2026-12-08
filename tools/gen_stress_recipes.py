#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成器压力测试配方：专门喂极限配色与极限参数组合。

用途：验证「渲染管线 + 配方后处理」在**没见过的新配方**上是否仍然不出现
历史问题（死黑、整块刷黑、身体纯色、眼睛没对比、面罩上沿丢失等）。
100 款正式配方都是人工调过的，光看它们 0 问题不足以证明生成器泛化。

跑法：
    python tools/gen_stress_recipes.py          # 写 tools/stress_recipes.json
    flutter test tools/stress_check.dart        # 渲染到 build/stress_skins/ 并体检

覆盖的极端情况：
    纯白布料 / 纯黑布料 / 近白浅肤 + 青色眼 / 近黑发 + 浅肤 /
    visor 面罩 + 各种眉形 / crest 发冠 / 大面积外衣盖满 / 披风全配 /
    单色近似调色板 / 高明度整体配色 / 低明度整体配色
"""

import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))


def slug(name):
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


def _lum(hex_color):
    h = hex_color.lstrip("#")
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255


# ---------------------------------------------------------------- 自适应（与主脚本一致）

_DARK_FLOOR = 0.20
_DARK_KEYS = ("hair", "dark")


def _lighten(hex_color, amount):
    h = hex_color.lstrip("#")
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    r = int(min(255, r + (255 - r) * amount))
    g = int(min(255, g + (255 - g) * amount))
    b = int(min(255, b + (255 - b) * amount))
    return "#%02X%02X%02X" % (r, g, b)


def _darken(hex_color, amount):
    h = hex_color.lstrip("#")
    r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
    r = int(max(0, r * amount))
    g = int(max(0, g * amount))
    b = int(max(0, b * amount))
    return "#%02X%02X%02X" % (r, g, b)


def _resolve_pal(pal, value):
    """返回字面颜色：value 既可能是色名也可能是 #RRGGBB。"""
    if not isinstance(value, str) or not value:
        return None
    if value.startswith("#"):
        return value
    v = pal.get(value)
    if isinstance(v, str) and v.startswith("#"):
        return v
    return None


def ensure_dark_floor(pal):
    for key in _DARK_KEYS:
        cur = _resolve_pal(pal, key)
        if cur is None:
            continue
        for _ in range(6):
            if _lum(cur) >= _DARK_FLOOR:
                break
            cur = _lighten(cur, 0.30)
        pal[key] = cur


def ensure_eye_contrast(pal, hd):
    face = _resolve_pal(pal, hd.get("base", "skin")) or _resolve_pal(pal, "skin")
    if face is None:
        return
    face_l = _lum(face)
    cur = _resolve_pal(pal, hd.get("eye", "eye")) or _resolve_pal(pal, "eye")
    if cur is None:
        return
    for _ in range(6):
        if abs(_lum(cur) - face_l) >= 0.22:
            break
        cur = _darken(cur, 0.72) if face_l > 0.40 else _lighten(cur, 0.30)
    pal["eye"] = cur


def ensure_jaw_contrast(pal, hd):
    if hd.get("eyeStyle") == "visor":
        return
    face = _resolve_pal(pal, hd.get("base", "skin")) or _resolve_pal(pal, "skin")
    jaw = _resolve_pal(pal, hd.get("jaw", "skin")) or face
    if face is None or jaw is None:
        return
    if abs(_lum(face) - _lum(jaw)) >= 0.10:
        return
    hd["jaw"] = _darken(jaw, 0.72)


# ---------------------------------------------------------------- 构造辅助

def palette(base, dark, light, accent, accent2, eye, trim,
            skin, hair, cloth, glow=None):
    return {
        "base": base, "dark": dark, "light": light,
        "accent": accent, "accent2": accent2,
        "eye": eye, "glow": glow or accent, "trim": trim,
        "skin": skin, "hair": hair, "cloth": cloth,
    }


def head(base="skin", crest="none", crest_style="none", forehead_gem="none",
         eye_style="oval", eye="eye", jaw="skin", brow="hair",
         mouth="trim", mouth_style="line", blush="none", nose="none",
         scar="none", beard="none"):
    return {
        "base": base, "crest": crest, "crestStyle": crest_style,
        "foreheadGem": forehead_gem, "eyeStyle": eye_style, "eye": eye,
        "jaw": jaw, "brow": brow, "mouth": mouth, "mouthStyle": mouth_style,
        "blush": blush, "nose": nose, "scar": scar, "beard": beard,
    }


def torso(base="cloth", chest="accent", side="dark", inner="none",
          emblem="none", lower="dark", pattern="none",
          pattern_color="accent2", pattern_scale=2):
    return {
        "base": base, "chest": chest, "side": side, "inner": inner,
        "emblem": emblem, "lower": lower, "pattern": pattern,
        "patternColor": pattern_color, "patternScale": pattern_scale,
    }


def arms(base="cloth", shoulder="none", side="dark", wrist="accent",
         lower="dark", pattern="none", pattern_color="accent2",
         pattern_scale=2):
    return {
        "base": base, "shoulder": shoulder, "side": side, "wrist": wrist,
        "lower": lower, "pattern": pattern, "patternColor": pattern_color,
        "patternScale": pattern_scale,
    }


def legs(base="cloth", center="none", side="dark", boot="dark",
         trunks="none", belt="dark", pattern="none",
         pattern_color="accent2", pattern_scale=2):
    return {
        "base": base, "center": center, "side": side, "boot": boot,
        "trunks": trunks, "belt": belt, "pattern": pattern,
        "patternColor": pattern_color, "patternScale": pattern_scale,
    }


def outer(hat="none", hat_style="helmet", hat_trim="none", jacket="none",
          sleeves="none", pants="none", glasses="none",
          glasses_style="round", cuffs="none"):
    return {
        "hat": hat, "hatStyle": hat_style, "hatTrim": hat_trim,
        "jacket": jacket, "sleeves": sleeves, "pants": pants,
        "glasses": glasses, "glassesStyle": glasses_style, "cuffs": cuffs,
    }


def cape(enabled=False, base="accent", trim="dark", emblem="none",
         style="plain"):
    return {
        "enabled": enabled, "base": base, "trim": trim,
        "emblem": emblem, "style": style,
    }


def char(name, model, pal, hd, bd, ar, lg, ot, cp=None, noise=0.07):
    return {
        "file": slug(name) + ".png",
        "name": name,
        "model": model,
        "category": "stress-test",
        "recipe": {
            "name": name,
            "palette": pal, "head": hd, "body": bd, "arms": ar, "legs": lg,
            "outer": ot, "cape": cp or cape(), "shading": "ramp", "noise": noise,
        },
    }


S = []

# 1. 纯白布料 + 近白浅肤 + 青色眼（曾让色阶塌成一色 + 眼睛没对比）
S.append(char(
    "Blank Canvas Sentinel", "classic",
    palette("#FFFFFF", "#0A0A0A", "#FFFFFF", "#5AE0F0", "#FFFFFF",
            "#5AE0F0", "#101010", "#FFFDF5", "#1F1610", "#FFFFFF"),
    head(eye_style="oval", eye="eye", blush="#FFD5C8", mouth_style="smile"),
    torso(chest="#FFFFFF", side="#0A0A0A", lower="#0A0A0A", emblem="accent2"),
    arms(side="#0A0A0A", wrist="#FFFFFF", lower="#0A0A0A"),
    legs(side="#0A0A0A", boot="#0A0A0A", belt="#FFFFFF"),
    outer(jacket="#FFFFFF", sleeves="#FFFFFF"),
))

# 2. 纯黑布料 + 近黑发（死黑风险）
S.append(char(
    "Void Cloth Wanderer", "classic",
    palette("#0A0A0A", "#000000", "#1A1A1A", "#2A2A2A", "#000000",
            "#7A6A50", "#000000", "#E8D5C0", "#1F1610", "#0A0A0A"),
    head(eye_style="oval", eye="eye", brow="hair", mouth_style="line"),
    torso(chest="#1A1A1A", side="#000000", lower="#000000", emblem="light"),
    arms(side="#000000", wrist="#1A1A1A", lower="#000000"),
    legs(side="#000000", boot="#000000", belt="#1A1A1A"),
    outer(jacket="#0A0A0A", sleeves="#0A0A0A"),
))

# 3. 近白浅肤 + 青色眼 + 近黑发，visor 面罩（面罩上沿 + 眼对比双重风险）
S.append(char(
    "Halo Visor Operative", "slim",
    palette("#E8F4FF", "#14202C", "#FFFFFF", "#5AE0F0", "#9FE8F5",
            "#5AE0F0", "#0F1620", "#F6EFE4", "#160F0A", "#E8F4FF"),
    head(eye_style="visor", eye="eye", brow="hair", crest="none",
         mouth_style="line"),
    torso(chest="#FFFFFF", side="#14202C", lower="#14202C", emblem="accent2",
          pattern="stripeV", pattern_color="#5AE0F0"),
    arms(side="#14202C", wrist="#FFFFFF", lower="#14202C"),
    legs(side="#14202C", boot="#0F1620", belt="#FFFFFF"),
    outer(hat="#FFFFFF", hat_style="helmet", hat_trim="#5AE0F0",
          jacket="#FFFFFF", sleeves="#FFFFFF"),
))

# 4. 整体高明度配色（黄白粉，明度下限/色阶上限双向受挤）
S.append(char(
    "Sunbleach Courier", "slim",
    palette("#FFF7A8", "#C9B84A", "#FFFFFF", "#FFE066", "#FFF3D0",
            "#F2D060", "#B8A03A", "#FFF9EE", "#C9B84A", "#FFF7A8"),
    head(eye_style="oval", eye="eye", brow="hair", mouth_style="grin",
         blush="#FFD5C8"),
    torso(chest="#FFFFFF", side="#C9B84A", lower="#C9B84A", emblem="accent"),
    arms(side="#C9B84A", wrist="#FFFFFF", lower="#C9B84A"),
    legs(side="#C9B84A", boot="#B8A03A", belt="#FFFFFF"),
    outer(jacket="#FFE066", sleeves="#FFE066"),
))

# 5. 整体低明度配色（深蓝黑紫，明度下限大面积触发）
S.append(char(
    "Midnight Deepdiver", "classic",
    palette("#1A2238", "#080C16", "#2A3654", "#3A4A6C", "#121826",
            "#6E8AB0", "#0A0E18", "#7A6650", "#120E0A", "#1A2238"),
    head(eye_style="oval", eye="eye", brow="hair", beard="dark",
         mouth_style="line"),
    torso(chest="#2A3654", side="#080C16", lower="#080C16", emblem="accent"),
    arms(side="#080C16", wrist="#2A3654", lower="#080C16"),
    legs(side="#080C16", boot="#080C16", belt="#2A3654"),
    outer(jacket="#1A2238", sleeves="#1A2238"),
    cp=cape(enabled=True, base="#121826", trim="#0A0E18", emblem="accent"),
))

# 6. 单色近似调色板（全灰阶，色阶铺不开）
S.append(char(
    "Grayscale Drifter", "classic",
    palette("#808080", "#5A5A5A", "#A0A0A0", "#909090", "#B0B0B0",
            "#404040", "#303030", "#D8D8D8", "#4A4A4A", "#808080"),
    head(eye_style="oval", eye="eye", brow="hair", mouth_style="line"),
    torso(chest="#A0A0A0", side="#5A5A5A", lower="#5A5A5A", emblem="light"),
    arms(side="#5A5A5A", wrist="#A0A0A0", lower="#5A5A5A"),
    legs(side="#5A5A5A", boot="#303030", belt="#A0A0A0"),
    outer(jacket="#808080", sleeves="#808080"),
))

# 7. crest 发冠竖条 + 近黑发（区域均值被极端像素拉低的取样陷阱）
S.append(char(
    "Bladecrest Ronin", "slim",
    palette("#B03A2E", "#3A1010", "#E0604A", "#F5C518", "#7A2020",
            "#F5D060", "#2A0A0A", "#EFCDA8", "#1F1610", "#B03A2E"),
    head(eye_style="oval", eye="eye", crest="hair", crest_style="spike",
         brow="hair", mouth_style="line"),
    torso(chest="#7A2020", side="#3A1010", lower="#3A1010", emblem="accent",
          pattern="stripeV", pattern_color="#F5C518"),
    arms(side="#3A1010", wrist="#F5C518", lower="#3A1010"),
    legs(side="#3A1010", boot="#2A0A0A", belt="#F5C518"),
    outer(jacket="#B03A2E", sleeves="#B03A2E"),
    cp=cape(enabled=True, base="#B03A2E", trim="#2A0A0A", emblem="accent"),
))

# 8. 大面积外衣盖满（覆盖率上限 + 外层盖掉内层纹理）
S.append(char(
    "Fullplate Warden", "classic",
    palette("#4A5568", "#1A202C", "#718096", "#CBD5E0", "#2D3748",
            "#E2E8F0", "#0F141C", "#E8D5C0", "#2D3748", "#4A5568"),
    head(eye_style="oval", eye="eye", brow="hair", mouth_style="line"),
    torso(chest="#718096", side="#1A202C", lower="#1A202C", emblem="light",
          pattern="stripeH", pattern_color="#CBD5E0"),
    arms(base="#4A5568", side="#1A202C", wrist="#CBD5E0", lower="#1A202C"),
    legs(base="#4A5568", side="#1A202C", boot="#0F141C", belt="#CBD5E0"),
    outer(hat="#4A5568", hat_style="helmet", hat_trim="#CBD5E0",
          jacket="#4A5568", sleeves="#4A5568", pants="#4A5568",
          cuffs="#CBD5E0"),
    cp=cape(enabled=True, base="#4A5568", trim="#0F141C", emblem="accent"),
))

# 9. 极端对比配色（黑底亮绿眼，眼对比充足但整体可能死黑）
S.append(char(
    "Neon Grid Runner", "slim",
    palette("#101010", "#000000", "#202020", "#39FF14", "#101010",
            "#39FF14", "#000000", "#C0B0A0", "#101010", "#101010"),
    head(eye_style="visor", eye="eye", brow="none", mouth_style="line"),
    torso(chest="#202020", side="#000000", lower="#000000",
          emblem="accent", pattern="stripeV", pattern_color="#39FF14"),
    arms(side="#000000", wrist="#39FF14", lower="#000000"),
    legs(side="#000000", boot="#000000", belt="#39FF14"),
    outer(jacket="#101010", sleeves="#101010"),
))

# 10. 全 12 色同名引用（调色板自引用，验证 $ 解析与后处理不打架）
S.append(char(
    "Self Ref Tester", "classic",
    palette("base", "dark", "light", "accent", "accent2",
            "eye", "trim", "skin", "hair", "cloth"),
    head(eye_style="oval", eye="eye", brow="hair", jaw="dark",
         mouth_style="line"),
    torso(chest="light", side="dark", lower="dark", emblem="accent"),
    arms(side="dark", wrist="light", lower="dark"),
    legs(side="dark", boot="dark", belt="light"),
    outer(jacket="base", sleeves="base"),
))

# 11. 纯白披风 + 纯黑镶边
S.append(char(
    "Whiteshroud Herald", "classic",
    palette("#F0F0F0", "#101010", "#FFFFFF", "#D0C8B8", "#FFFFFF",
            "#D05040", "#101010", "#F6EFE4", "#F0F0F0", "#F0F0F0"),
    head(eye_style="oval", eye="eye", brow="hair", mouth_style="smile"),
    torso(chest="#FFFFFF", side="#101010", lower="#101010", emblem="accent"),
    arms(side="#101010", wrist="#FFFFFF", lower="#101010"),
    legs(side="#101010", boot="#101010", belt="#FFFFFF"),
    outer(jacket="#FFFFFF", sleeves="#FFFFFF"),
    cp=cape(enabled=True, base="#FFFFFF", trim="#101010", emblem="accent"),
))

# 12. 深胡子 + 浅肤 + 深眼（胡子/眉毛与脸部对比链）
S.append(char(
    "Bearded Frostseer", "classic",
    palette("#5B7C99", "#213448", "#8FB0CC", "#E8F0F8", "#3A5A78",
            "#213448", "#16202C", "#EFE0CE", "#D8D8D8", "#5B7C99"),
    head(eye_style="oval", eye="eye", brow="hair", beard="hair",
         mouth_style="line", nose="trim"),
    torso(chest="#8FB0CC", side="#213448", lower="#213448", emblem="light"),
    arms(side="#213448", wrist="#8FB0CC", lower="#213448"),
    legs(side="#213448", boot="#16202C", belt="#8FB0CC"),
    outer(jacket="#5B7C99", sleeves="#5B7C99", hat="#8FB0CC",
          hat_style="wizard", hat_trim="#E8F0F8"),
    cp=cape(enabled=True, base="#3A5A78", trim="#16202C", emblem="light"),
))

out_path = os.path.join(HERE, "stress_recipes.json")
for item in S:
    pal = item["recipe"]["palette"]
    hd = item["recipe"]["head"]
    if hd.get("eyeStyle") == "visor":
        hd["brow"] = "none"
    ensure_dark_floor(pal)
    if hd.get("eyeStyle") != "visor":
        ensure_eye_contrast(pal, hd)
    ensure_jaw_contrast(pal, hd)

names = [i["name"] for i in S]
assert len(names) == len(set(names)), "名称重复"
files = [i["file"] for i in S]
assert len(files) == len(set(files)), "文件名重复"

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(S, f, ensure_ascii=False, indent=2)
print("压力测试配方已写入 %s，共 %d 款" % (out_path, len(S)))
