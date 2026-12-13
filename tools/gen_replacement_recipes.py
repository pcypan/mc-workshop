#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 100 款全新自研皮肤配方，替换已移除的 NameMC 采集皮肤。

## 背景

v1.7.46 往内置皮肤库塞了 100 张从 NameMC 采集的第三方玩家皮肤
（`category: community-picks`）。NameMC 服务条款第 6 条明确禁止抓取与
再分发，这批数据属于已知合规缺陷，v1.7.48 起整体移除。

移除后总量不能掉——内置 200 张是这个产品的卖点之一。所以这里补 100 款
自研配方，让总量仍是 200、且全部可自由分发。

## 分类配额

沿用原有 8 个自研分类的基数比例（各占 100 张里的那几成），每类翻倍：

    manga-legends            17 → 34
    super-heroes             17 → 34
    knights-and-warriors     16 → 32
    game-protagonists        14 → 28
    sci-fi-and-tech          14 → 28
    animation-classics        8 → 16
    casual-and-cozy           7 → 14
    explorers-and-adventurers 7 → 14
                              ────────
                                200

`App 里的分类筛选结构不变`——没有新增分类，也不需要改
`lib/skin_tab.dart` 的分类标签表。

## 版权原则

全部为原创设计：

* 名称原创（「气质词 + 身份词」），不使用任何真实作品的角色名、作品名；
* 造型只用「配色气质 + 轮廓剪影 + 抽象标志物」暗示风格取向，
  **不复刻受版权保护的 Logo、标志性道具、精确服装版型或面部特征**；
* 调色板按色彩气质重新配，不取任何原作的精确色值。

这与 `tools/gen_character_recipes.py` 的做法一致，那批 78 张就是这个原则下
产出并正常分发的。

## 与现有配方的关系

输出 `tools/replacement_recipes.json`，结构完全对齐
`tools/builtin_recipes.json`（`{file, name, model, category, recipe}`），
由 `tools/render_builtin_recipes.dart` 统一渲染成 PNG。

后处理（明度下限、眼睛对比、结构母题、衣物变体、配色展开）全部复用
`gen_character_recipes.py` 里那套函数——那些是经过实测调优的，没有理由另写
一份。本脚本 `import` 它并只替换 `C` 列表。

用法：python tools/gen_replacement_recipes.py
"""

import json
import sys
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

# 复用现有的构造器与后处理管线。
# 注意：import 会执行 gen_character_recipes 的模块顶层代码，其中包含它
# 自己的 78 条 C.append —— 这里立刻把 C 清空后重新填，不影响它的后处理函数。
import gen_character_recipes as g  # noqa: E402

CAT_MANGA = g.CAT_MANGA
CAT_HERO = g.CAT_HERO
CAT_GAME = g.CAT_GAME
CAT_TOON = g.CAT_TOON
CAT_EXPLORE = g.CAT_EXPLORE
CAT_CASUAL = g.CAT_CASUAL
CAT_KNIGHT = g.CAT_KNIGHT
CAT_SCIFI = g.CAT_SCIFI

palette = g.palette
head = g.head
torso = g.torso
arms = g.arms
legs = g.legs
outer = g.outer
cape = g.cape
char = g.char

C = []

# ============================ 一、日漫系（17 款）============================
#
# 演绎方向：热血少年 / 剑士 / 忍者 / 法师 / 运动番。配色走高饱和冷暖撞色。

C.append(char(
    "Crimson Tidecaller", CAT_MANGA, "slim",
    palette("#C42A2A", "#5A0E0E", "#FFD8C8", "#F0B428", "#2A5AA0",
            "#1A0A08", "#2A1210", "#F2C49E", "#20100C", "#C42A2A"),
    head(eye_style="narrow", mouth_style="grim", brow="hair"),
    torso(chest="#F0B428", side="#5A0E0E", emblem="accent2",
          lower="#5A0E0E", pattern="stripeV", pattern_color="accent2"),
    arms(side="#5A0E0E", wrist="#F0B428", lower="#5A0E0E"),
    legs(side="#5A0E0E", boot="#1A0A08", belt="#F0B428",
         trunks="#2A5AA0"),
    outer(hat="#20100C", hat_style="hair", jacket="#C42A2A",
          cuffs="#F0B428"),
    noise=0.075,
))

C.append(char(
    "Frostbound Duelist", CAT_MANGA, "slim",
    palette("#3E7EB8", "#16304E", "#E8F4FF", "#C8D8E8", "#7A4AA0",
            "#0E1A28", "#121C26", "#F0C8A8", "#2A3A4A", "#3E7EB8"),
    head(eye_style="oval", mouth_style="line", scar="#7A5040"),
    torso(chest="#E8F4FF", side="#16304E", lower="#16304E",
          pattern="plaid", pattern_color="accent"),
    arms(side="#16304E", wrist="#C8D8E8", lower="#16304E",
         pattern="plaid"),
    legs(side="#16304E", boot="#121C26", belt="#C8D8E8",
         pattern="plaid"),
    outer(hat="#2A3A4A", hat_style="hair", jacket="#3E7EB8",
          cuffs="#C8D8E8"),
    cape(True, "#16304E", "#0E1A28", "accent", "border"),
    noise=0.07,
))

C.append(char(
    "Emberfist Fighter", CAT_MANGA, "classic",
    palette("#E05A18", "#6A2008", "#FFE4C0", "#2A2A2A", "#E8C03A",
            "#1A0C06", "#2A1C10", "#F2C89E", "#1A1208", "#E05A18"),
    head(eye_style="narrow", mouth_style="grin", brow="hair"),
    torso(chest="#2A2A2A", side="#6A2008", emblem="accent",
          lower="#6A2008", pattern="hem", pattern_color="accent2"),
    arms(side="#6A2008", wrist="#E8C03A", lower="#E05A18"),
    legs(side="#6A2008", boot="#1A0C06", belt="#E8C03A",
         trunks="#2A2A2A"),
    outer(hat="#1A1208", hat_style="hair", jacket="none"),
    noise=0.08,
))

C.append(char(
    "Silvered Arc Archer", CAT_MANGA, "slim",
    palette("#B8C4CC", "#3E4A54", "#F4F8FA", "#5A9A6A", "#C8A24A",
            "#182028", "#2A323A", "#F0C8A0", "#4A5058", "#B8C4CC"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#5A9A6A", side="#3E4A54", lower="#3E4A54",
          pattern="dots", pattern_color="accent2"),
    arms(side="#3E4A54", wrist="#C8A24A", lower="#3E4A54"),
    legs(side="#3E4A54", boot="#2A323A", belt="#C8A24A"),
    outer(hat="#4A5058", hat_style="hair", jacket="#B8C4CC",
          cuffs="#C8A24A"),
    noise=0.07,
))

C.append(char(
    "Nightfall Kunai", CAT_MANGA, "slim",
    palette("#2A3A5A", "#0E1626", "#B0C0D8", "#C83A5A", "#E8C03A",
            "#0A0E16", "#12182A", "#E8B890", "#1A2030", "#2A3A5A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#C83A5A", side="#0E1626", lower="#0E1626",
          pattern="checker", pattern_color="accent2"),
    arms(side="#0E1626", wrist="#E8C03A", lower="#0E1626",
         pattern="checker"),
    legs(side="#0E1626", boot="#12182A", belt="#E8C03A",
         pattern="checker"),
    outer(hat="#1A2030", hat_style="hood", jacket="#2A3A5A",
          cuffs="#C83A5A"),
    noise=0.07,
))

C.append(char(
    "Verdant Swordsage", CAT_MANGA, "classic",
    palette("#4A8A5A", "#16341E", "#DCF0DC", "#E8C03A", "#8A3A2A",
            "#0E1C10", "#101E12", "#F0CCA4", "#28301E", "#4A8A5A"),
    head(eye_style="oval", mouth_style="line", beard="#D8D8D0"),
    torso(chest="#DCF0DC", side="#16341E", lower="#16341E",
          pattern="plaid", pattern_color="accent"),
    arms(side="#16341E", wrist="#E8C03A", lower="#16341E"),
    legs(side="#16341E", boot="#101E12", belt="#E8C03A"),
    outer(hat="#28301E", hat_style="hair", jacket="#4A8A5A",
          cuffs="#E8C03A"),
    cape(True, "#16341E", "#0E1C10", "accent", "emblem"),
    noise=0.07,
))

C.append(char(
    "Solar Sigil Monk", CAT_MANGA, "classic",
    palette("#E8A828", "#7A4A0A", "#FFF0C8", "#C84A2A", "#2A6A8A",
            "#1A1004", "#2A1E0A", "#E8B888", "#2A1A08", "#E8A828"),
    head(eye_style="oval", mouth_style="smile", forehead_gem="accent2"),
    torso(chest="#C84A2A", side="#7A4A0A", emblem="glow",
          lower="#7A4A0A", pattern="hem", pattern_color="accent"),
    arms(side="#7A4A0A", wrist="#2A6A8A", lower="#E8A828"),
    legs(side="#7A4A0A", boot="#2A1E0A", belt="#C84A2A"),
    outer(hat="#2A1A08", hat_style="hair", jacket="none"),
    noise=0.07,
))

C.append(char(
    "Tidecaller Cadet", CAT_MANGA, "slim",
    palette("#2A8AA8", "#0E3A48", "#DCF4FA", "#F0E04A", "#E85A3A",
            "#0A1E26", "#0E2830", "#F0C8A0", "#1A3038", "#2A8AA8"),
    head(eye_style="oval", mouth_style="grin", blush="#E89A88"),
    torso(chest="#F0E04A", side="#0E3A48", emblem="accent2",
          lower="#0E3A48", pattern="stripeH", pattern_color="accent2"),
    arms(side="#0E3A48", wrist="#F0E04A", lower="#2A8AA8"),
    legs(side="#0E3A48", boot="#0E2830", belt="#F0E04A",
         trunks="#E85A3A"),
    outer(hat="#1A3038", hat_style="hair", jacket="#2A8AA8",
          cuffs="#F0E04A"),
    noise=0.075,
))

C.append(char(
    "Obsidian Ronin", CAT_MANGA, "classic",
    palette("#3A3A42", "#121216", "#A8A8B8", "#C83A3A", "#8A7A4A",
            "#0A0A0E", "#0E0E12", "#E8BC94", "#1A1A20", "#3A3A42"),
    head(eye_style="narrow", mouth_style="grim", scar="#8A5A50"),
    torso(chest="#C83A3A", side="#121216", lower="#121216",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#121216", wrist="#8A7A4A", lower="#121216"),
    legs(side="#121216", boot="#0E0E12", belt="#8A7A4A",
         pattern="stripeV"),
    outer(hat="#1A1A20", hat_style="hair", jacket="#3A3A42",
          cuffs="#C83A3A"),
    cape(True, "#121216", "#0A0A0E", "accent", "plain"),
    noise=0.065,
))

C.append(char(
    "Petal Dancer", CAT_MANGA, "slim",
    palette("#E88AA8", "#8A3A5A", "#FFE4EE", "#F0C84A", "#5AA86A",
            "#3A1824", "#4A2030", "#F5D0B4", "#4A2A34", "#E88AA8"),
    head(eye_style="oval", mouth_style="smile", blush="#E89A98"),
    torso(chest="#FFE4EE", side="#8A3A5A", lower="#8A3A5A",
          pattern="dots", pattern_color="accent"),
    arms(side="#8A3A5A", wrist="#F0C84A", lower="#8A3A5A"),
    legs(side="#8A3A5A", boot="#4A2030", belt="#F0C84A"),
    outer(hat="#4A2A34", hat_style="hair", jacket="#E88AA8",
          cuffs="#F0C84A"),
    noise=0.07,
))

C.append(char(
    "Stormcry Brawler", CAT_MANGA, "classic",
    palette("#4A6AC8", "#1A2860", "#DCE4FF", "#F0D03A", "#C83A6A",
            "#0E1430", "#101838", "#E8B890", "#202840", "#4A6AC8"),
    head(eye_style="narrow", mouth_style="grin", brow="hair"),
    torso(chest="#F0D03A", side="#1A2860", emblem="accent",
          lower="#1A2860", pattern="checker", pattern_color="accent2"),
    arms(side="#1A2860", wrist="#C83A6A", lower="#4A6AC8"),
    legs(side="#1A2860", boot="#101838", belt="#F0D03A",
         trunks="#C83A6A"),
    outer(hat="#202840", hat_style="hair", jacket="#4A6AC8",
          cuffs="#F0D03A"),
    noise=0.075,
))

C.append(char(
    "Ironclad Sumo", CAT_MANGA, "classic",
    palette("#C87A4A", "#6A3A1A", "#F5DCC0", "#2A2A38", "#E8C03A",
            "#1A0E08", "#2A1A10", "#E8B888", "#20140C", "#C87A4A"),
    head(eye_style="narrow", mouth_style="line", brow="hair"),
    torso(chest="#F5DCC0", side="#6A3A1A", lower="#6A3A1A",
          pattern="hem", pattern_color="accent2"),
    arms(side="#6A3A1A", wrist="#E8C03A", lower="#C87A4A"),
    legs(side="#6A3A1A", boot="#2A1A10", belt="#2A2A38"),
    outer(hat="#20140C", hat_style="hair", jacket="none"),
    noise=0.065,
))

C.append(char(
    "Moonsilver Fencer", CAT_MANGA, "slim",
    palette("#8A9AC8", "#2A3458", "#F0F4FF", "#C8D8E8", "#C85A8A",
            "#141A30", "#1A2238", "#F0CCAC", "#3A4258", "#8A9AC8"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#F0F4FF", side="#2A3458", lower="#2A3458",
          pattern="plaid", pattern_color="accent"),
    arms(side="#2A3458", wrist="#C8D8E8", lower="#2A3458"),
    legs(side="#2A3458", boot="#1A2238", belt="#C85A8A"),
    outer(hat="#3A4258", hat_style="hair", jacket="#8A9AC8",
          cuffs="#C8D8E8"),
    cape(True, "#2A3458", "#141A30", "accent", "border"),
    noise=0.07,
))

C.append(char(
    "Hexflame Warlock", CAT_MANGA, "classic",
    palette("#6A3AA0", "#2A1050", "#E0D0F8", "#4AE0A8", "#E8C03A",
            "#100820", "#180E28", "#E8B890", "#241636", "#6A3AA0"),
    head(eye_style="detailed", mouth_style="grim", forehead_gem="accent2"),
    torso(chest="#4AE0A8", side="#2A1050", lower="#2A1050",
          pattern="diamond", pattern_color="accent2"),
    arms(side="#2A1050", wrist="#E8C03A", lower="#2A1050",
         pattern="diamond"),
    legs(side="#2A1050", boot="#180E28", belt="#E8C03A"),
    outer(hat="#241636", hat_style="hood", jacket="#6A3AA0",
          cuffs="#4AE0A8"),
    cape(True, "#2A1050", "#100820", "accent", "emblem"),
    noise=0.07,
))

C.append(char(
    "Blossom Blade", CAT_MANGA, "slim",
    palette("#E86A8A", "#8A2A4A", "#FFE0E8", "#F0D0A0", "#4A8A9A",
            "#3A1420", "#4A1E2A", "#F5D0B0", "#3A2028", "#E86A8A"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#F0D0A0", side="#8A2A4A", lower="#8A2A4A",
          pattern="dots", pattern_color="accent"),
    arms(side="#8A2A4A", wrist="#4A8A9A", lower="#E86A8A"),
    legs(side="#8A2A4A", boot="#4A1E2A", belt="#F0D0A0"),
    outer(hat="#3A2028", hat_style="hair", jacket="#E86A8A",
          cuffs="#F0D0A0"),
    noise=0.07,
))

C.append(char(
    "Thunderfang Wolf", CAT_MANGA, "classic",
    palette("#5A6A8A", "#1A2234", "#D0D8E8", "#E8C03A", "#C84A2A",
            "#0E1420", "#121828", "#E8C09A", "#2A3040", "#5A6A8A"),
    head(eye_style="narrow", mouth_style="fang", brow="hair"),
    torso(chest="#E8C03A", side="#1A2234", lower="#1A2234",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#1A2234", wrist="#C84A2A", lower="#1A2234"),
    legs(side="#1A2234", boot="#121828", belt="#E8C03A",
         pattern="plaid"),
    outer(hat="#2A3040", hat_style="hair", jacket="#5A6A8A",
          cuffs="#E8C03A"),
    noise=0.075,
))

C.append(char(
    "Frostpetal Medic", CAT_MANGA, "slim",
    palette("#A8D8E8", "#3A6A80", "#F4FCFF", "#E88AA8", "#5AA88A",
            "#1A3A48", "#204654", "#F0CCAC", "#2A4A58", "#A8D8E8"),
    head(eye_style="oval", mouth_style="smile", blush="#F0A8B0"),
    torso(chest="#E88AA8", side="#3A6A80", lower="#3A6A80",
          pattern="dots", pattern_color="accent2"),
    arms(side="#3A6A80", wrist="#5AA88A", lower="#A8D8E8"),
    legs(side="#3A6A80", boot="#204654", belt="#5AA88A"),
    outer(hat="#2A4A58", hat_style="hair", jacket="#A8D8E8",
          cuffs="#E88AA8"),
    noise=0.065,
))

# ============================ 二、超英系（17 款）============================
#
# 演绎方向：紧身战衣 + 披风 + 胸前徽记。配色走强对比原色（红蓝黄紫绿）。

C.append(char(
    "Vault Sentinel", CAT_HERO, "classic",
    palette("#2A4AA8", "#0E1E48", "#DCE4FF", "#E8C03A", "#C83A3A",
            "#0A1030", "#101838", "#F0C8A0", "#1A2240", "#2A4AA8"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#0E1E48", emblem="accent2",
          lower="#0E1E48", pattern="stripeV", pattern_color="accent"),
    arms(side="#0E1E48", wrist="#E8C03A", lower="#2A4AA8"),
    legs(side="#0E1E48", boot="#101838", belt="#E8C03A"),
    outer(hat="#1A2240", hat_style="helmet", hat_trim="accent"),
    cape(True, "#2A4AA8", "#0E1E48", "accent", "emblem"),
    noise=0.07,
))

C.append(char(
    "Crimson Aegis", CAT_HERO, "classic",
    palette("#C82A3A", "#5A0E18", "#FFD8DC", "#F0C03A", "#2A4A9A",
            "#1A0810", "#280E18", "#F0C8A0", "#201018", "#C82A3A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#F0C03A", side="#5A0E18", emblem="glow",
          lower="#5A0E18", pattern="stripeH", pattern_color="accent"),
    arms(side="#5A0E18", wrist="#F0C03A", lower="#C82A3A"),
    legs(side="#5A0E18", boot="#280E18", belt="#F0C03A"),
    outer(hat="#201018", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#C82A3A", "#5A0E18", "accent2", "border"),
    noise=0.07,
))

C.append(char(
    "Emerald Vanguard", CAT_HERO, "classic",
    palette("#2A8A5A", "#0E3A24", "#DCF8E8", "#E8D03A", "#4A2A8A",
            "#0A1E12", "#0E2818", "#E8B890", "#162418", "#2A8A5A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8D03A", side="#0E3A24", emblem="accent2",
          lower="#0E3A24", pattern="checker", pattern_color="accent"),
    arms(side="#0E3A24", wrist="#E8D03A", lower="#2A8A5A"),
    legs(side="#0E3A24", boot="#0E2818", belt="#E8D03A"),
    outer(hat="#162418", hat_style="helmet", hat_trim="accent"),
    cape(True, "#2A8A5A", "#0E3A24", "accent", "plain"),
    noise=0.07,
))

C.append(char(
    "Violet Pulse", CAT_HERO, "slim",
    palette("#7A3AC8", "#2E0E5A", "#E4D8FF", "#4AE8C8", "#E8C03A",
            "#140820", "#1E1030", "#F0C8A8", "#241838", "#7A3AC8"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8C8", side="#2E0E5A", emblem="glow",
          lower="#2E0E5A", pattern="diamond", pattern_color="accent2"),
    arms(side="#2E0E5A", wrist="#E8C03A", lower="#7A3AC8",
         pattern="diamond"),
    legs(side="#2E0E5A", boot="#1E1030", belt="#E8C03A"),
    outer(hat="#241838", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#7A3AC8", "#2E0E5A", "accent2", "emblem"),
    noise=0.07,
))

C.append(char(
    "Solar Guardian", CAT_HERO, "classic",
    palette("#E8A828", "#7A4A0A", "#FFF4D0", "#2A5AC8", "#C83A3A",
            "#1A1004", "#2A1E0A", "#F0C8A0", "#2A1A08", "#E8A828"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#2A5AC8", side="#7A4A0A", emblem="glow",
          lower="#7A4A0A", pattern="stripeV", pattern_color="accent"),
    arms(side="#7A4A0A", wrist="#2A5AC8", lower="#E8A828"),
    legs(side="#7A4A0A", boot="#2A1E0A", belt="#2A5AC8"),
    outer(hat="#2A1A08", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#E8A828", "#7A4A0A", "accent2", "border"),
    noise=0.07,
))

C.append(char(
    "Titan Bulwark", CAT_HERO, "classic",
    palette("#4A5A6A", "#141C24", "#C8D4E0", "#E8C03A", "#8A3AA0",
            "#0A0E14", "#10161C", "#E8BC94", "#1E2630", "#4A5A6A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#141C24", emblem="accent2",
          lower="#141C24", pattern="plaid", pattern_color="accent"),
    arms(side="#141C24", wrist="#8A3AA0", lower="#4A5A6A"),
    legs(side="#141C24", boot="#10161C", belt="#E8C03A"),
    outer(hat="#1E2630", hat_style="helmet", hat_trim="accent"),
    cape(True, "#4A5A6A", "#141C24", "accent", "plain"),
    noise=0.065,
))

C.append(char(
    "Neon Warden", CAT_HERO, "slim",
    palette("#1E2A3A", "#080C14", "#4AE8E0", "#E83A8A", "#E8C03A",
            "#04060A", "#0A0E16", "#E8B890", "#141A24", "#1E2A3A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8E0", side="#080C14", emblem="glow",
          lower="#080C14", pattern="stripeH", pattern_color="accent2"),
    arms(side="#080C14", wrist="#E83A8A", lower="#1E2A3A",
         pattern="stripeH"),
    legs(side="#080C14", boot="#0A0E16", belt="#E83A8A",
         pattern="stripeH"),
    outer(hat="#141A24", hat_style="helmet", hat_trim="accent"),
    cape(True, "#1E2A3A", "#080C14", "accent", "border"),
    noise=0.07,
))

C.append(char(
    "Aqua Tempest", CAT_HERO, "slim",
    palette("#2A9AC8", "#0E3A50", "#DCF4FF", "#F0E03A", "#6A3AC8",
            "#0A1E28", "#0E2A34", "#F0CCAC", "#163440", "#2A9AC8"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#F0E03A", side="#0E3A50", emblem="accent2",
          lower="#0E3A50", pattern="diamond", pattern_color="accent"),
    arms(side="#0E3A50", wrist="#6A3AC8", lower="#2A9AC8"),
    legs(side="#0E3A50", boot="#0E2A34", belt="#F0E03A"),
    outer(hat="#163440", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#2A9AC8", "#0E3A50", "accent2", "emblem"),
    noise=0.07,
))

C.append(char(
    "Bronze Bulwark", CAT_HERO, "classic",
    palette("#B87A3A", "#5A3A12", "#F5E0C0", "#3A8A8A", "#C83A3A",
            "#1E1208", "#2E1E10", "#E8B890", "#20140A", "#B87A3A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#3A8A8A", side="#5A3A12", emblem="accent2",
          lower="#5A3A12", pattern="plaid", pattern_color="accent"),
    arms(side="#5A3A12", wrist="#C83A3A", lower="#B87A3A"),
    legs(side="#5A3A12", boot="#2E1E10", belt="#3A8A8A"),
    outer(hat="#20140A", hat_style="helmet", hat_trim="accent"),
    cape(True, "#B87A3A", "#5A3A12", "accent", "plain"),
    noise=0.065,
))

C.append(char(
    "Shadowstrike", CAT_HERO, "slim",
    palette("#2A2A3A", "#0E0E18", "#A8A8C8", "#8A3AC8", "#E83A5A",
            "#08080E", "#0E0E16", "#E8B890", "#181824", "#2A2A3A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#8A3AC8", side="#0E0E18", emblem="glow",
          lower="#0E0E18", pattern="diamond", pattern_color="accent2"),
    arms(side="#0E0E18", wrist="#E83A5A", lower="#2A2A3A",
         pattern="diamond"),
    legs(side="#0E0E18", boot="#0E0E16", belt="#8A3AC8"),
    outer(hat="#181824", hat_style="helmet", hat_trim="accent"),
    cape(True, "#2A2A3A", "#0E0E18", "accent", "border"),
    noise=0.07,
))

C.append(char(
    "Glacier Prime", CAT_HERO, "classic",
    palette("#A8D0E8", "#3A6A88", "#F8FCFF", "#2A4AC8", "#E8C03A",
            "#1A3A50", "#204460", "#F0CCAC", "#2A4A5A", "#A8D0E8"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#2A4AC8", side="#3A6A88", emblem="accent2",
          lower="#3A6A88", pattern="stripeV", pattern_color="accent"),
    arms(side="#3A6A88", wrist="#E8C03A", lower="#A8D0E8"),
    legs(side="#3A6A88", boot="#204460", belt="#E8C03A"),
    outer(hat="#2A4A5A", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#A8D0E8", "#3A6A88", "accent2", "emblem"),
    noise=0.065,
))

C.append(char(
    "Molten Fist", CAT_HERO, "classic",
    palette("#E85A2A", "#7A2410", "#FFE0C8", "#E8C03A", "#3A3A4A",
            "#1A0A04", "#2A1408", "#F0C8A0", "#1E0E06", "#E85A2A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#7A2410", emblem="glow",
          lower="#7A2410", pattern="stripeH", pattern_color="accent"),
    arms(side="#7A2410", wrist="#3A3A4A", lower="#E85A2A"),
    legs(side="#7A2410", boot="#2A1408", belt="#E8C03A"),
    outer(hat="#1E0E06", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#E85A2A", "#7A2410", "accent2", "plain"),
    noise=0.075,
))

C.append(char(
    "Storm Herald", CAT_HERO, "classic",
    palette("#3A5AC8", "#0E1A4A", "#D8E4FF", "#F0E83A", "#2A8A8A",
            "#0A0E28", "#101840", "#E8BC94", "#181E38", "#3A5AC8"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#F0E83A", side="#0E1A4A", emblem="accent2",
          lower="#0E1A4A", pattern="checker", pattern_color="accent"),
    arms(side="#0E1A4A", wrist="#2A8A8A", lower="#3A5AC8"),
    legs(side="#0E1A4A", boot="#101840", belt="#F0E83A"),
    outer(hat="#181E38", hat_style="helmet", hat_trim="accent"),
    cape(True, "#3A5AC8", "#0E1A4A", "accent", "emblem"),
    noise=0.07,
))

C.append(char(
    "Prism Warden", CAT_HERO, "slim",
    palette("#C83A8A", "#5A0E38", "#FFD8EE", "#3AE8C8", "#F0C03A",
            "#1A0410", "#280818", "#F5D0B4", "#201020", "#C83A8A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#3AE8C8", side="#5A0E38", emblem="glow",
          lower="#5A0E38", pattern="diamond", pattern_color="accent2"),
    arms(side="#5A0E38", wrist="#F0C03A", lower="#C83A8A",
         pattern="diamond"),
    legs(side="#5A0E38", boot="#280818", belt="#F0C03A"),
    outer(hat="#201020", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#C83A8A", "#5A0E38", "accent2", "border"),
    noise=0.07,
))

C.append(char(
    "Granite Colossus", CAT_HERO, "classic",
    palette("#6A6A5A", "#24241E", "#D0D0C0", "#E8C03A", "#8A3A2A",
            "#10100C", "#181812", "#E8BC94", "#2A2A22", "#6A6A5A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#24241E", emblem="accent2",
          lower="#24241E", pattern="plaid", pattern_color="accent"),
    arms(side="#24241E", wrist="#8A3A2A", lower="#6A6A5A"),
    legs(side="#24241E", boot="#181812", belt="#E8C03A"),
    outer(hat="#2A2A22", hat_style="helmet", hat_trim="accent"),
    cape(True, "#6A6A5A", "#24241E", "accent", "plain"),
    noise=0.06,
))

C.append(char(
    "Aurora Sentinel", CAT_HERO, "slim",
    palette("#3A8A9A", "#0E3A44", "#D8F4F8", "#C83A9A", "#F0E03A",
            "#0A1E24", "#0E2A30", "#F0CCAC", "#162E34", "#3A8A9A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#C83A9A", side="#0E3A44", emblem="glow",
          lower="#0E3A44", pattern="stripeV", pattern_color="accent2"),
    arms(side="#0E3A44", wrist="#F0E03A", lower="#3A8A9A"),
    legs(side="#0E3A44", boot="#0E2A30", belt="#F0E03A"),
    outer(hat="#162E34", hat_style="helmet", hat_trim="accent"),
    cape(True, "#3A8A9A", "#0E3A44", "accent", "emblem"),
    noise=0.07,
))

C.append(char(
    "Ironhold Captain", CAT_HERO, "classic",
    palette("#3A6A9A", "#102440", "#D8E4F4", "#E8C03A", "#C83A5A",
            "#0A1626", "#101E30", "#E8BC94", "#1A2640", "#3A6A9A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#102440", emblem="accent2",
          lower="#102440", pattern="plaid", pattern_color="accent"),
    arms(side="#102440", wrist="#C83A5A", lower="#3A6A9A"),
    legs(side="#102440", boot="#101E30", belt="#E8C03A"),
    outer(hat="#1A2640", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#3A6A9A", "#102440", "accent2", "border"),
    noise=0.07,
))

# ============================ 三、骑士战士系（16 款）========================
#
# 演绎方向：板甲 / 链甲 / 骑士团。金属质色 + 徽记披风。这一系最吃色阶，
# 全部用 diamond 或 plaid 表现甲片。

C.append(char(
    "Ivory Paladin", CAT_KNIGHT, "classic",
    palette("#E8E0D0", "#6A6454", "#FFFFFF", "#C8A24A", "#8A2E2E",
            "#3A342A", "#4A4438", "#F0CCA4", "#4A4434", "#E8E0D0"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C8A24A", side="#6A6454", emblem="accent",
          lower="#6A6454", pattern="diamond", pattern_color="accent"),
    arms(side="#6A6454", wrist="#C8A24A", lower="#E8E0D0",
         pattern="diamond"),
    legs(side="#6A6454", boot="#4A4438", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#4A4434", hat_style="helmet", hat_trim="accent"),
    cape(True, "#8A2E2E", "#6A6454", "accent", "emblem"),
    noise=0.065,
))

C.append(char(
    "Onyx Crusader", CAT_KNIGHT, "classic",
    palette("#2E2E36", "#101014", "#A8A8B8", "#C83A3A", "#C8A24A",
            "#08080C", "#0C0C10", "#E8BC94", "#161618", "#2E2E36"),
    head(eye_style="narrow", mouth_style="grim"),
    torso(chest="#C83A3A", side="#101014", emblem="accent2",
          lower="#101014", pattern="diamond", pattern_color="accent2"),
    arms(side="#101014", wrist="#C8A24A", lower="#2E2E36",
         pattern="diamond"),
    legs(side="#101014", boot="#0C0C10", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#161618", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#2E2E36", "#101014", "accent2", "border"),
    noise=0.065,
))

C.append(char(
    "Verdant Templar", CAT_KNIGHT, "classic",
    palette("#3A7A4A", "#12301A", "#DCF0DC", "#C8A24A", "#E8E0D0",
            "#0A1A0E", "#0E2212", "#F0CCA4", "#1E2418", "#3A7A4A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C8A24A", side="#12301A", emblem="accent",
          lower="#12301A", pattern="plaid", pattern_color="accent"),
    arms(side="#12301A", wrist="#E8E0D0", lower="#3A7A4A",
         pattern="plaid"),
    legs(side="#12301A", boot="#0E2212", belt="#C8A24A"),
    outer(hat="#1E2418", hat_style="helmet", hat_trim="accent"),
    cape(True, "#3A7A4A", "#12301A", "accent", "emblem"),
    noise=0.065,
))

C.append(char(
    "Azure Lanceknight", CAT_KNIGHT, "classic",
    palette("#3A5A9A", "#122448", "#DCE4F8", "#C8A24A", "#E8E0D0",
            "#0A1226", "#0E1830", "#F0C8A0", "#1A2440", "#3A5A9A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C8A24A", side="#122448", emblem="accent2",
          lower="#122448", pattern="diamond", pattern_color="accent"),
    arms(side="#122448", wrist="#E8E0D0", lower="#3A5A9A",
         pattern="diamond"),
    legs(side="#122448", boot="#0E1830", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#1A2440", hat_style="helmet", hat_trim="accent"),
    cape(True, "#3A5A9A", "#122448", "accent", "border"),
    noise=0.065,
))

C.append(char(
    "Crimson Inquisitor", CAT_KNIGHT, "classic",
    palette("#8A2A2A", "#3A0E0E", "#E8C0C0", "#C8A24A", "#2A2A36",
            "#1A0808", "#240E0E", "#E8BC94", "#1E1414", "#8A2A2A"),
    head(eye_style="narrow", mouth_style="grim"),
    torso(chest="#C8A24A", side="#3A0E0E", emblem="accent",
          lower="#3A0E0E", pattern="plaid", pattern_color="accent2"),
    arms(side="#3A0E0E", wrist="#2A2A36", lower="#8A2A2A"),
    legs(side="#3A0E0E", boot="#240E0E", belt="#C8A24A"),
    outer(hat="#1E1414", hat_style="hood", hat_trim="accent2"),
    cape(True, "#8A2A2A", "#3A0E0E", "accent2", "emblem"),
    noise=0.065,
))

C.append(char(
    "Steel Warden", CAT_KNIGHT, "classic",
    palette("#8A929A", "#3A4046", "#E8ECF0", "#E8C03A", "#3A6A8A",
            "#1A1E22", "#242A30", "#E8BC94", "#2A3038", "#8A929A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#E8C03A", side="#3A4046", emblem="accent2",
          lower="#3A4046", pattern="diamond", pattern_color="accent"),
    arms(side="#3A4046", wrist="#3A6A8A", lower="#8A929A",
         pattern="diamond"),
    legs(side="#3A4046", boot="#242A30", belt="#E8C03A",
         pattern="diamond"),
    outer(hat="#2A3038", hat_style="helmet", hat_trim="accent"),
    cape(True, "#3A6A8A", "#3A4046", "accent", "plain"),
    noise=0.065,
))

C.append(char(
    "Bronze Legionnaire", CAT_KNIGHT, "classic",
    palette("#B87A4A", "#5A3A1E", "#F5DCC0", "#C8A24A", "#8A2E2E",
            "#1E1208", "#2E1E10", "#E8B888", "#20140A", "#B87A4A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C8A24A", side="#5A3A1E", emblem="accent",
          lower="#5A3A1E", pattern="diamond", pattern_color="accent"),
    arms(side="#5A3A1E", wrist="#8A2E2E", lower="#B87A4A",
         pattern="diamond"),
    legs(side="#5A3A1E", boot="#2E1E10", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#20140A", hat_style="helmet", hat_trim="accent"),
    cape(True, "#8A2E2E", "#5A3A1E", "accent", "border"),
    noise=0.065,
))

C.append(char(
    "Silver Gryphon", CAT_KNIGHT, "classic",
    palette("#C0C8D0", "#4A5258", "#F8FAFC", "#3A6A9A", "#C8A24A",
            "#242A30", "#303840", "#F0CCA4", "#384048", "#C0C8D0"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#3A6A9A", side="#4A5258", emblem="accent2",
          lower="#4A5258", pattern="plaid", pattern_color="accent"),
    arms(side="#4A5258", wrist="#C8A24A", lower="#C0C8D0",
         pattern="plaid"),
    legs(side="#4A5258", boot="#303840", belt="#C8A24A"),
    outer(hat="#384048", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#3A6A9A", "#4A5258", "accent2", "emblem"),
    noise=0.065,
))

C.append(char(
    "Obsidian Guard", CAT_KNIGHT, "classic",
    palette("#3A3A44", "#141418", "#B0B0C0", "#8A3AC8", "#C8A24A",
            "#0A0A0E", "#0E0E14", "#E8BC94", "#1A1A20", "#3A3A44"),
    head(eye_style="narrow", mouth_style="grim"),
    torso(chest="#8A3AC8", side="#141418", emblem="accent2",
          lower="#141418", pattern="diamond", pattern_color="accent2"),
    arms(side="#141418", wrist="#C8A24A", lower="#3A3A44",
         pattern="diamond"),
    legs(side="#141418", boot="#0E0E14", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#1A1A20", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#3A3A44", "#141418", "accent2", "plain"),
    noise=0.06,
))

C.append(char(
    "Rosecrest Knight", CAT_KNIGHT, "classic",
    palette("#C85A7A", "#5A1E32", "#FFDCE8", "#C8A24A", "#E8E0D0",
            "#1A0810", "#280E18", "#F0CCA4", "#241018", "#C85A7A"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#C8A24A", side="#5A1E32", emblem="accent",
          lower="#5A1E32", pattern="plaid", pattern_color="accent"),
    arms(side="#5A1E32", wrist="#E8E0D0", lower="#C85A7A",
         pattern="plaid"),
    legs(side="#5A1E32", boot="#280E18", belt="#C8A24A"),
    outer(hat="#241018", hat_style="helmet", hat_trim="accent"),
    cape(True, "#C85A7A", "#5A1E32", "accent", "emblem"),
    noise=0.065,
))

C.append(char(
    "Iron Sentinel", CAT_KNIGHT, "classic",
    palette("#707880", "#2A3034", "#D8DCE0", "#C83A3A", "#C8A24A",
            "#141A1E", "#1E2428", "#E8BC94", "#242A2E", "#707880"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C83A3A", side="#2A3034", emblem="accent2",
          lower="#2A3034", pattern="diamond", pattern_color="accent"),
    arms(side="#2A3034", wrist="#C8A24A", lower="#707880",
         pattern="diamond"),
    legs(side="#2A3034", boot="#1E2428", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#242A2E", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#707880", "#2A3034", "accent", "border"),
    noise=0.06,
))

C.append(char(
    "Amber Champion", CAT_KNIGHT, "classic",
    palette("#E8B03A", "#7A5410", "#FFF4C8", "#3A5A9A", "#8A2E2E",
            "#2A1C04", "#3A2608", "#F0CCA4", "#2A1C08", "#E8B03A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#3A5A9A", side="#7A5410", emblem="accent2",
          lower="#7A5410", pattern="plaid", pattern_color="accent"),
    arms(side="#7A5410", wrist="#8A2E2E", lower="#E8B03A",
         pattern="plaid"),
    legs(side="#7A5410", boot="#3A2608", belt="#3A5A9A"),
    outer(hat="#2A1C08", hat_style="helmet", hat_trim="accent"),
    cape(True, "#E8B03A", "#7A5410", "accent", "emblem"),
    noise=0.065,
))

C.append(char(
    "Gloom Vanguard", CAT_KNIGHT, "classic",
    palette("#4A4A5A", "#181820", "#B8B8C8", "#E83A5A", "#C8A24A",
            "#0C0C12", "#121218", "#E8BC94", "#1E1E28", "#4A4A5A"),
    head(eye_style="narrow", mouth_style="grim"),
    torso(chest="#E83A5A", side="#181820", emblem="accent2",
          lower="#181820", pattern="diamond", pattern_color="accent2"),
    arms(side="#181820", wrist="#C8A24A", lower="#4A4A5A",
         pattern="diamond"),
    legs(side="#181820", boot="#121218", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#1E1E28", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#4A4A5A", "#181820", "accent2", "plain"),
    noise=0.06,
))

C.append(char(
    "Jade Bulwark", CAT_KNIGHT, "classic",
    palette("#5A9A7A", "#1E4030", "#DCF4E8", "#C8A24A", "#E8E0D0",
            "#0E2018", "#14281E", "#F0CCA4", "#1E3028", "#5A9A7A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C8A24A", side="#1E4030", emblem="accent",
          lower="#1E4030", pattern="plaid", pattern_color="accent"),
    arms(side="#1E4030", wrist="#E8E0D0", lower="#5A9A7A",
         pattern="plaid"),
    legs(side="#1E4030", boot="#14281E", belt="#C8A24A"),
    outer(hat="#1E3028", hat_style="helmet", hat_trim="accent"),
    cape(True, "#5A9A7A", "#1E4030", "accent", "emblem"),
    noise=0.065,
))

C.append(char(
    "Ashen Warder", CAT_KNIGHT, "classic",
    palette("#8A8478", "#38342C", "#E0DED6", "#C83A3A", "#C8A24A",
            "#1A1814", "#26241E", "#E8BC94", "#2C2A24", "#8A8478"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C83A3A", side="#38342C", emblem="accent2",
          lower="#38342C", pattern="diamond", pattern_color="accent"),
    arms(side="#38342C", wrist="#C8A24A", lower="#8A8478",
         pattern="diamond"),
    legs(side="#38342C", boot="#26241E", belt="#C8A24A",
         pattern="diamond"),
    outer(hat="#2C2A24", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#8A8478", "#38342C", "accent", "border"),
    noise=0.06,
))

C.append(char(
    "Copper Oathkeeper", CAT_KNIGHT, "classic",
    palette("#C87A4A", "#5E3418", "#F5DCC0", "#3A8A8A", "#E8E0D0",
            "#1E1208", "#2E1E10", "#E8B888", "#241408", "#C87A4A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#3A8A8A", side="#5E3418", emblem="accent2",
          lower="#5E3418", pattern="plaid", pattern_color="accent"),
    arms(side="#5E3418", wrist="#E8E0D0", lower="#C87A4A",
         pattern="plaid"),
    legs(side="#5E3418", boot="#2E1E10", belt="#E8E0D0"),
    outer(hat="#241408", hat_style="helmet", hat_trim="accent2"),
    cape(True, "#C87A4A", "#5E3418", "accent", "emblem"),
    noise=0.065,
))

# ============================ 四、游戏主角系（14 款）========================
#
# 演绎方向：动作游戏主角的通用气质——皮夹克 / 工装 / 战术背心 / 冒险装。

C.append(char(
    "Rustbolt Wanderer", CAT_GAME, "classic",
    palette("#B86A3A", "#5A3018", "#F0D8C0", "#3A8A8A", "#E8C03A",
            "#1E1408", "#2C1E10", "#E8B890", "#201408", "#B86A3A"),
    head(eye_style="oval", mouth_style="line", beard="#8A6A4A"),
    torso(chest="#3A8A8A", side="#5A3018", lower="#5A3018",
          pattern="hem", pattern_color="accent2"),
    arms(side="#5A3018", wrist="#E8C03A", lower="#B86A3A"),
    legs(side="#5A3018", boot="#2C1E10", belt="#E8C03A"),
    outer(hat="#201408", hat_style="hair", jacket="#B86A3A",
          cuffs="#3A8A8A"),
    noise=0.07,
))

C.append(char(
    "Midnight Courier", CAT_GAME, "slim",
    palette("#2A2E3A", "#0E1018", "#A8B0C0", "#E8C03A", "#C83A5A",
            "#080A0E", "#0C0E14", "#E8B890", "#14161E", "#2A2E3A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#E8C03A", side="#0E1018", lower="#0E1018",
          pattern="stripeH", pattern_color="accent"),
    arms(side="#0E1018", wrist="#C83A5A", lower="#2A2E3A",
         pattern="stripeH"),
    legs(side="#0E1018", boot="#0C0E14", belt="#E8C03A"),
    outer(hat="#14161E", hat_style="cap", hat_trim="#E8C03A",
          jacket="#2A2E3A", cuffs="#C83A5A"),
    noise=0.07,
))

C.append(char(
    "Salvage Runner", CAT_GAME, "classic",
    palette("#6A7A5A", "#242A1E", "#D0D8C8", "#E8A03A", "#3A6A8A",
            "#10120C", "#181C14", "#E8BC94", "#1E2418", "#6A7A5A"),
    head(eye_style="oval", mouth_style="line", scar="#7A5A48"),
    torso(chest="#E8A03A", side="#242A1E", lower="#242A1E",
          pattern="dots", pattern_color="accent2"),
    arms(side="#242A1E", wrist="#3A6A8A", lower="#6A7A5A"),
    legs(side="#242A1E", boot="#181C14", belt="#E8A03A"),
    outer(hat="#1E2418", hat_style="hair", jacket="#6A7A5A",
          cuffs="#E8A03A"),
    noise=0.07,
))

C.append(char(
    "Circuit Nomad", CAT_GAME, "slim",
    palette("#3A3A4A", "#14141C", "#4AE8E0", "#E83A8A", "#E8C03A",
            "#08080E", "#0E0E16", "#E8B890", "#1A1A26", "#3A3A4A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8E0", side="#14141C", lower="#14141C",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#14141C", wrist="#E83A8A", lower="#3A3A4A",
         pattern="stripeV"),
    legs(side="#14141C", boot="#0E0E16", belt="#E83A8A",
         pattern="stripeV"),
    outer(hat="#1A1A26", hat_style="helmet", hat_trim="accent",
          jacket="#3A3A4A", cuffs="#4AE8E0"),
    noise=0.07,
))

C.append(char(
    "Dust Tracker", CAT_GAME, "classic",
    palette("#C89A5A", "#6A4A22", "#F8E4C0", "#8A5A3A", "#3A6A5A",
            "#241808", "#342410", "#E8B888", "#241808", "#C89A5A"),
    head(eye_style="oval", mouth_style="line", beard="#8A6A48"),
    torso(chest="#8A5A3A", side="#6A4A22", lower="#6A4A22",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#6A4A22", wrist="#3A6A5A", lower="#C89A5A",
         pattern="plaid"),
    legs(side="#6A4A22", boot="#342410", belt="#3A6A5A",
         pattern="plaid"),
    outer(hat="#241808", hat_style="cap", hat_trim="#8A5A3A",
          jacket="#C89A5A", cuffs="#3A6A5A"),
    noise=0.07,
))

C.append(char(
    "Ironclad Runner", CAT_GAME, "classic",
    palette("#4A5A6A", "#161E26", "#C0CCD8", "#E8C03A", "#C83A3A",
            "#0A0E14", "#10161C", "#E8BC94", "#1E2630", "#4A5A6A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#E8C03A", side="#161E26", lower="#161E26",
          pattern="checker", pattern_color="accent"),
    arms(side="#161E26", wrist="#C83A3A", lower="#4A5A6A",
         pattern="checker"),
    legs(side="#161E26", boot="#10161C", belt="#C83A3A",
         pattern="checker"),
    outer(hat="#1E2630", hat_style="helmet", hat_trim="accent",
          jacket="#4A5A6A", cuffs="#E8C03A"),
    noise=0.065,
))

C.append(char(
    "Thornwood Scout", CAT_GAME, "slim",
    palette("#5A8A4A", "#1E3A18", "#DCF0D0", "#C8A24A", "#8A5A3A",
            "#0E1E0C", "#142814", "#E8BC94", "#1E2C18", "#5A8A4A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C8A24A", side="#1E3A18", lower="#1E3A18",
          pattern="dots", pattern_color="accent"),
    arms(side="#1E3A18", wrist="#8A5A3A", lower="#5A8A4A"),
    legs(side="#1E3A18", boot="#142814", belt="#C8A24A"),
    outer(hat="#1E2C18", hat_style="hood", jacket="#5A8A4A",
          cuffs="#C8A24A"),
    noise=0.07,
))

C.append(char(
    "Chrome Duelist", CAT_GAME, "slim",
    palette("#8A929A", "#363C42", "#E8ECF0", "#4AE8C8", "#C83A8A",
            "#1A1E22", "#242A30", "#E8BC94", "#2A3038", "#8A929A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8C8", side="#363C42", lower="#363C42",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#363C42", wrist="#C83A8A", lower="#8A929A",
         pattern="stripeH"),
    legs(side="#363C42", boot="#242A30", belt="#C83A8A"),
    outer(hat="#2A3038", hat_style="helmet", hat_trim="accent2",
          jacket="#8A929A", cuffs="#4AE8C8"),
    noise=0.065,
))

C.append(char(
    "Scrapyard Medic", CAT_GAME, "classic",
    palette("#7A8A7A", "#2A322A", "#DCE4DC", "#E8C03A", "#C83A3A",
            "#141A14", "#1C241C", "#E8BC94", "#222A22", "#7A8A7A"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#E8C03A", side="#2A322A", lower="#2A322A",
          pattern="hem", pattern_color="accent2"),
    arms(side="#2A322A", wrist="#C83A3A", lower="#7A8A7A"),
    legs(side="#2A322A", boot="#1C241C", belt="#C83A3A"),
    outer(hat="#222A22", hat_style="cap", hat_trim="#C83A3A",
          jacket="#7A8A7A", cuffs="#E8C03A"),
    noise=0.07,
))

C.append(char(
    "Voidpilot", CAT_GAME, "slim",
    palette("#2A2A44", "#0C0C1C", "#B8B8D8", "#8A3AC8", "#4AE8E0",
            "#06060E", "#0A0A14", "#E8B890", "#14142A", "#2A2A44"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#8A3AC8", side="#0C0C1C", lower="#0C0C1C",
          pattern="diamond", pattern_color="accent2"),
    arms(side="#0C0C1C", wrist="#4AE8E0", lower="#2A2A44",
         pattern="diamond"),
    legs(side="#0C0C1C", boot="#0A0A14", belt="#4AE8E0"),
    outer(hat="#14142A", hat_style="helmet", hat_trim="accent",
          jacket="#2A2A44", cuffs="#8A3AC8"),
    cape(True, "#2A2A44", "#0C0C1C", "accent2", "plain"),
    noise=0.07,
))

C.append(char(
    "Glacier Courier", CAT_GAME, "slim",
    palette("#7AA8C8", "#2A4A62", "#E8F4FC", "#E8C03A", "#3A5A9A",
            "#12222E", "#1A2E3C", "#F0CCAC", "#22303C", "#7AA8C8"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#E8C03A", side="#2A4A62", lower="#2A4A62",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#2A4A62", wrist="#3A5A9A", lower="#7AA8C8"),
    legs(side="#2A4A62", boot="#1A2E3C", belt="#E8C03A"),
    outer(hat="#22303C", hat_style="cap", hat_trim="#3A5A9A",
          jacket="#7AA8C8", cuffs="#E8C03A"),
    noise=0.07,
))

C.append(char(
    "Copper Rogue", CAT_GAME, "slim",
    palette("#C87A4A", "#5A3418", "#F5DCC0", "#2A6A5A", "#8A2E5A",
            "#1E1208", "#2E1E10", "#F0CCA4", "#241408", "#C87A4A"),
    head(eye_style="narrow", mouth_style="grim"),
    torso(chest="#2A6A5A", side="#5A3418", lower="#5A3418",
          pattern="checker", pattern_color="accent2"),
    arms(side="#5A3418", wrist="#8A2E5A", lower="#C87A4A",
         pattern="checker"),
    legs(side="#5A3418", boot="#2E1E10", belt="#8A2E5A"),
    outer(hat="#241408", hat_style="hair", jacket="#C87A4A",
          cuffs="#2A6A5A"),
    noise=0.07,
))

C.append(char(
    "Grid Seeker", CAT_GAME, "classic",
    palette("#3A6A8A", "#142A3A", "#D0E8F4", "#E8503A", "#E8C03A",
            "#0A141E", "#101E2A", "#E8BC94", "#16242E", "#3A6A8A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8503A", side="#142A3A", lower="#142A3A",
          pattern="checker", pattern_color="accent2"),
    arms(side="#142A3A", wrist="#E8C03A", lower="#3A6A8A",
         pattern="checker"),
    legs(side="#142A3A", boot="#101E2A", belt="#E8C03A",
         pattern="checker"),
    outer(hat="#16242E", hat_style="helmet", hat_trim="accent",
          jacket="#3A6A8A", cuffs="#E8503A"),
    noise=0.07,
))

C.append(char(
    "Marsh Runner", CAT_GAME, "classic",
    palette("#6A7A4A", "#242A14", "#D0DCC0", "#C89A3A", "#3A5A8A",
            "#10120A", "#181C10", "#E8BC94", "#1E2414", "#6A7A4A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C89A3A", side="#242A14", lower="#242A14",
          pattern="dots", pattern_color="accent2"),
    arms(side="#242A14", wrist="#3A5A8A", lower="#6A7A4A"),
    legs(side="#242A14", boot="#181C10", belt="#C89A3A"),
    outer(hat="#1E2414", hat_style="hood", jacket="#6A7A4A",
          cuffs="#C89A3A"),
    noise=0.07,
))

# ============================ 五、科幻科技系（14 款）========================
#
# 演绎方向：宇航服 / 机械体 / 全息面罩。深底 + 高亮荧光色 + 面罩。

C.append(char(
    "Photon Analyst", CAT_SCIFI, "slim",
    palette("#2A3A5A", "#0C1424", "#4AE8E0", "#E83A8A", "#E8C03A",
            "#1AE0D0", "#121A2C", "#E8B890", "#182238", "#2A3A5A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8E0", side="#0C1424", lower="#0C1424",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#0C1424", wrist="#E83A8A", lower="#2A3A5A",
         pattern="stripeH"),
    legs(side="#0C1424", boot="#121A2C", belt="#E83A8A"),
    outer(hat="#182238", hat_style="helmet", hat_trim="glow",
          jacket="#2A3A5A", cuffs="#4AE8E0"),
    noise=0.07,
))

C.append(char(
    "Orbital Mechanic", CAT_SCIFI, "classic",
    palette("#4A4A5A", "#16161E", "#C8C8D8", "#E8A03A", "#3AE8C8",
            "#E0A040", "#1E1E28", "#E8BC94", "#22222E", "#4A4A5A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8A03A", side="#16161E", lower="#16161E",
          pattern="checker", pattern_color="accent2"),
    arms(side="#16161E", wrist="#3AE8C8", lower="#4A4A5A",
         pattern="checker"),
    legs(side="#16161E", boot="#1E1E28", belt="#3AE8C8"),
    outer(hat="#22222E", hat_style="helmet", hat_trim="accent",
          jacket="#4A4A5A", cuffs="#E8A03A"),
    noise=0.065,
))

C.append(char(
    "Neural Wraith", CAT_SCIFI, "slim",
    palette("#1E1E2E", "#08080E", "#8A3AC8", "#4AE8E0", "#E8C03A",
            "#4AE8E0", "#0E0E1A", "#E8B890", "#12121E", "#1E1E2E"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#8A3AC8", side="#08080E", lower="#08080E",
          pattern="diamond", pattern_color="accent2"),
    arms(side="#08080E", wrist="#4AE8E0", lower="#1E1E2E",
         pattern="diamond"),
    legs(side="#08080E", boot="#0E0E1A", belt="#4AE8E0",
         pattern="diamond"),
    outer(hat="#12121E", hat_style="hood", hat_trim="glow",
          jacket="#1E1E2E", cuffs="#8A3AC8"),
    cape(True, "#1E1E2E", "#08080E", "accent", "plain"),
    noise=0.07,
))

C.append(char(
    "Titanframe Pilot", CAT_SCIFI, "classic",
    palette("#3A5A7A", "#0E1E30", "#C8DCF0", "#E8C03A", "#E8503A",
            "#E8C03A", "#14283C", "#E8BC94", "#1A2E44", "#3A5A7A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#0E1E30", lower="#0E1E30",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#0E1E30", wrist="#E8503A", lower="#3A5A7A",
         pattern="plaid"),
    legs(side="#0E1E30", boot="#14283C", belt="#E8503A"),
    outer(hat="#1A2E44", hat_style="helmet", hat_trim="accent",
          jacket="#3A5A7A", cuffs="#E8C03A"),
    noise=0.065,
))

C.append(char(
    "Quanta Splicer", CAT_SCIFI, "slim",
    palette("#2A4A4A", "#0A1A1A", "#4AE8C8", "#C83A9A", "#E8C03A",
            "#4AE8C8", "#0E2222", "#E8B890", "#142828", "#2A4A4A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8C8", side="#0A1A1A", lower="#0A1A1A",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#0A1A1A", wrist="#C83A9A", lower="#2A4A4A",
         pattern="stripeV"),
    legs(side="#0A1A1A", boot="#0E2222", belt="#C83A9A"),
    outer(hat="#142828", hat_style="helmet", hat_trim="glow",
          jacket="#2A4A4A", cuffs="#4AE8C8"),
    noise=0.07,
))

C.append(char(
    "Deep Void Diver", CAT_SCIFI, "slim",
    palette("#1A2A3A", "#060E16", "#7AB8D8", "#E8A03A", "#8A3AC8",
            "#7AB8D8", "#0A1620", "#E8B890", "#101C28", "#1A2A3A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8A03A", side="#060E16", lower="#060E16",
          pattern="dots", pattern_color="accent2"),
    arms(side="#060E16", wrist="#8A3AC8", lower="#1A2A3A"),
    legs(side="#060E16", boot="#0A1620", belt="#8A3AC8"),
    outer(hat="#101C28", hat_style="helmet", hat_trim="glow",
          jacket="#1A2A3A", cuffs="#E8A03A"),
    cape(True, "#1A2A3A", "#060E16", "accent2", "plain"),
    noise=0.07,
))

C.append(char(
    "Servo Sentinel", CAT_SCIFI, "classic",
    palette("#6A7278", "#24282C", "#D8DCE0", "#E8C03A", "#3AE8C8",
            "#E8C03A", "#2C3034", "#E8BC94", "#303438", "#6A7278"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#24282C", lower="#24282C",
          pattern="diamond", pattern_color="accent2"),
    arms(side="#24282C", wrist="#3AE8C8", lower="#6A7278",
         pattern="diamond"),
    legs(side="#24282C", boot="#2C3034", belt="#3AE8C8"),
    outer(hat="#303438", hat_style="helmet", hat_trim="accent",
          jacket="#6A7278", cuffs="#E8C03A"),
    noise=0.06,
))

C.append(char(
    "Hologram Envoy", CAT_SCIFI, "slim",
    palette("#3A2A5A", "#120C22", "#B8A8E8", "#4AE8E0", "#E83A8A",
            "#4AE8E0", "#180E2C", "#E8B890", "#1E1438", "#3A2A5A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#4AE8E0", side="#120C22", lower="#120C22",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#120C22", wrist="#E83A8A", lower="#3A2A5A",
         pattern="stripeH"),
    legs(side="#120C22", boot="#180E2C", belt="#E83A8A"),
    outer(hat="#1E1438", hat_style="helmet", hat_trim="glow",
          jacket="#3A2A5A", cuffs="#4AE8E0"),
    noise=0.07,
))

C.append(char(
    "Fusion Warden", CAT_SCIFI, "classic",
    palette("#5A3A2A", "#1E120A", "#E0C8B0", "#E8703A", "#3AE8C8",
            "#E8703A", "#281A10", "#E8B888", "#2E2014", "#5A3A2A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8703A", side="#1E120A", lower="#1E120A",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#1E120A", wrist="#3AE8C8", lower="#5A3A2A",
         pattern="plaid"),
    legs(side="#1E120A", boot="#281A10", belt="#3AE8C8"),
    outer(hat="#2E2014", hat_style="helmet", hat_trim="accent",
          jacket="#5A3A2A", cuffs="#E8703A"),
    noise=0.065,
))

C.append(char(
    "Arc Relay", CAT_SCIFI, "slim",
    palette("#2A2A4A", "#0C0C1A", "#8AB0E8", "#E8C03A", "#E83A8A",
            "#8AB0E8", "#12122A", "#E8B890", "#161636", "#2A2A4A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8C03A", side="#0C0C1A", lower="#0C0C1A",
          pattern="checker", pattern_color="accent2"),
    arms(side="#0C0C1A", wrist="#E83A8A", lower="#2A2A4A"),
    legs(side="#0C0C1A", boot="#12122A", belt="#E83A8A"),
    outer(hat="#161636", hat_style="helmet", hat_trim="glow",
          jacket="#2A2A4A", cuffs="#E8C03A"),
    noise=0.07,
))

C.append(char(
    "Cryo Tech", CAT_SCIFI, "slim",
    palette("#2A5A6A", "#0A2228", "#C8E8F0", "#7AE8E0", "#E8503A",
            "#7AE8E0", "#102A32", "#E8BC94", "#162E38", "#2A5A6A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#7AE8E0", side="#0A2228", lower="#0A2228",
          pattern="diamond", pattern_color="accent2"),
    arms(side="#0A2228", wrist="#E8503A", lower="#2A5A6A",
         pattern="diamond"),
    legs(side="#0A2228", boot="#102A32", belt="#E8503A"),
    outer(hat="#162E38", hat_style="helmet", hat_trim="glow",
          jacket="#2A5A6A", cuffs="#7AE8E0"),
    noise=0.065,
))

C.append(char(
    "Signal Ghost", CAT_SCIFI, "slim",
    palette("#3A3A3A", "#101010", "#A0A0A0", "#E83A8A", "#4AE8E0",
            "#E83A8A", "#181818", "#E8B890", "#1C1C1C", "#3A3A3A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E83A8A", side="#101010", lower="#101010",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#101010", wrist="#4AE8E0", lower="#3A3A3A",
         pattern="stripeV"),
    legs(side="#101010", boot="#181818", belt="#4AE8E0"),
    outer(hat="#1C1C1C", hat_style="hood", hat_trim="glow",
          jacket="#3A3A3A", cuffs="#E83A8A"),
    cape(True, "#3A3A3A", "#101010", "accent2", "plain"),
    noise=0.07,
))

C.append(char(
    "Exo Sapper", CAT_SCIFI, "classic",
    palette("#5A6A4A", "#1E2416", "#D0DCC0", "#E8A03A", "#3A8AC8",
            "#E8A03A", "#22281A", "#E8BC94", "#262C1E", "#5A6A4A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#E8A03A", side="#1E2416", lower="#1E2416",
          pattern="checker", pattern_color="accent2"),
    arms(side="#1E2416", wrist="#3A8AC8", lower="#5A6A4A",
         pattern="checker"),
    legs(side="#1E2416", boot="#22281A", belt="#3A8AC8"),
    outer(hat="#262C1E", hat_style="helmet", hat_trim="accent",
          jacket="#5A6A4A", cuffs="#E8A03A"),
    noise=0.065,
))

C.append(char(
    "Warp Navigator", CAT_SCIFI, "slim",
    palette("#2A3A4A", "#0A1420", "#8AC8E8", "#C83AE8", "#E8C03A",
            "#8AC8E8", "#101C2A", "#E8B890", "#142030", "#2A3A4A"),
    head(eye_style="visor", mouth_style="line"),
    torso(chest="#C83AE8", side="#0A1420", lower="#0A1420",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#0A1420", wrist="#E8C03A", lower="#2A3A4A",
         pattern="plaid"),
    legs(side="#0A1420", boot="#101C2A", belt="#E8C03A"),
    outer(hat="#142030", hat_style="helmet", hat_trim="glow",
          jacket="#2A3A4A", cuffs="#C83AE8"),
    cape(True, "#2A3A4A", "#0A1420", "accent", "border"),
    noise=0.07,
))

# ============================ 六、动画经典系（8 款）=========================
#
# 演绎方向：卡通比例 + 明快高饱和 + 简笔五官。这一系刻意用 classic 模型
# 和更少的花纹，靠大色块与圆润轮廓区分。

C.append(char(
    "Sunny Sidekick", CAT_TOON, "classic",
    palette("#F0C03A", "#8A6A14", "#FFF8D8", "#E85A3A", "#3A8AC8",
            "#2A2418", "#3A3224", "#F5D8B8", "#4A3A24", "#F0C03A"),
    head(eye_style="oval", mouth_style="grin", blush="#F0A090"),
    torso(chest="#E85A3A", side="#8A6A14", lower="#8A6A14",
          pattern="hem", pattern_color="accent2"),
    arms(side="#8A6A14", wrist="#3A8AC8", lower="#F0C03A"),
    legs(side="#8A6A14", boot="#3A3224", belt="#3A8AC8"),
    outer(hat="#4A3A24", hat_style="hair", jacket="none"),
    noise=0.07,
))

C.append(char(
    "Bubblegum Brawler", CAT_TOON, "classic",
    palette("#F08AB8", "#9A3A6A", "#FFE0F0", "#3AE8C8", "#F0C03A",
            "#3A2430", "#4A3242", "#F5D8C0", "#4A3040", "#F08AB8"),
    head(eye_style="oval", mouth_style="smile", blush="#F0A0A8"),
    torso(chest="#3AE8C8", side="#9A3A6A", lower="#9A3A6A",
          pattern="dots", pattern_color="accent2"),
    arms(side="#9A3A6A", wrist="#F0C03A", lower="#F08AB8"),
    legs(side="#9A3A6A", boot="#4A3242", belt="#F0C03A"),
    outer(hat="#4A3040", hat_style="hair", jacket="none"),
    noise=0.07,
))

C.append(char(
    "Pickle Prankster", CAT_TOON, "classic",
    palette("#8AC83A", "#3A6A14", "#E8F8D0", "#E85A8A", "#F0C03A",
            "#1E2A14", "#2A3A1E", "#F0D0B0", "#3A4A28", "#8AC83A"),
    head(eye_style="oval", mouth_style="grin", blush="#E8A090"),
    torso(chest="#E85A8A", side="#3A6A14", lower="#3A6A14",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#3A6A14", wrist="#F0C03A", lower="#8AC83A"),
    legs(side="#3A6A14", boot="#2A3A1E", belt="#F0C03A"),
    outer(hat="#3A4A28", hat_style="hair", jacket="none"),
    noise=0.07,
))

C.append(char(
    "Toffee Baker", CAT_TOON, "classic",
    palette("#C88A4A", "#6A4418", "#F8E4C8", "#E8A8C8", "#5AA88A",
            "#2A1E10", "#3A2C18", "#F5D8C0", "#3A2A18", "#C88A4A"),
    head(eye_style="oval", mouth_style="smile", blush="#E8A898"),
    torso(chest="#E8A8C8", side="#6A4418", lower="#6A4418",
          pattern="dots", pattern_color="accent2"),
    arms(side="#6A4418", wrist="#5AA88A", lower="#C88A4A"),
    legs(side="#6A4418", boot="#3A2C18", belt="#5AA88A"),
    outer(hat="#3A2A18", hat_style="cap", hat_trim="#E8A8C8",
          jacket="none"),
    noise=0.07,
))

C.append(char(
    "Skate Pop", CAT_TOON, "classic",
    palette("#3A8AC8", "#143A5A", "#D0ECF8", "#F0C03A", "#E85A3A",
            "#12202E", "#1A2C3C", "#F0D0B0", "#22384A", "#3A8AC8"),
    head(eye_style="oval", mouth_style="grin"),
    torso(chest="#F0C03A", side="#143A5A", lower="#143A5A",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#143A5A", wrist="#E85A3A", lower="#3A8AC8"),
    legs(side="#143A5A", boot="#1A2C3C", belt="#E85A3A"),
    outer(hat="#22384A", hat_style="cap", hat_trim="#F0C03A",
          jacket="#3A8AC8"),
    noise=0.075,
))

C.append(char(
    "Marshmallow Doc", CAT_TOON, "classic",
    palette("#F0F0F0", "#A0A0A0", "#FFFFFF", "#C83A3A", "#5AA88A",
            "#3A3A3A", "#4A4A4A", "#F5DCC8", "#4A4A4A", "#F0F0F0"),
    head(eye_style="oval", mouth_style="smile", blush="#F0A8A8"),
    torso(chest="#C83A3A", side="#A0A0A0", lower="#A0A0A0",
          pattern="hem", pattern_color="accent2"),
    arms(side="#A0A0A0", wrist="#5AA88A", lower="#F0F0F0"),
    legs(side="#A0A0A0", boot="#4A4A4A", belt="#5AA88A"),
    outer(hat="#4A4A4A", hat_style="hair", jacket="none"),
    noise=0.06,
))

C.append(char(
    "Tangerine Tutor", CAT_TOON, "classic",
    palette("#E88A3A", "#8A4A14", "#FFE8C8", "#3A8AC8", "#C83A8A",
            "#2A1A0C", "#3A2614", "#F0D0B0", "#3A2414", "#E88A3A"),
    head(eye_style="oval", mouth_style="smile", blush="#E8A090"),
    torso(chest="#3A8AC8", side="#8A4A14", lower="#8A4A14",
          pattern="checker", pattern_color="accent2"),
    arms(side="#8A4A14", wrist="#C83A8A", lower="#E88A3A"),
    legs(side="#8A4A14", boot="#3A2614", belt="#C83A8A"),
    outer(hat="#3A2414", hat_style="hair", jacket="none",
          glasses="#3A3A3A", glasses_style="round"),
    noise=0.07,
))

C.append(char(
    "Patchwork Pal", CAT_TOON, "classic",
    palette("#B89A6A", "#5A4A2A", "#E8DCC4", "#C83A5A", "#3A8A8A",
            "#241C0E", "#342610", "#F0D0B0", "#342410", "#B89A6A"),
    head(eye_style="oval", mouth_style="grin", scar="#8A6A50"),
    torso(chest="#C83A5A", side="#5A4A2A", lower="#5A4A2A",
          pattern="checker", pattern_color="accent2"),
    arms(side="#5A4A2A", wrist="#3A8A8A", lower="#B89A6A",
         pattern="checker"),
    legs(side="#5A4A2A", boot="#342610", belt="#3A8A8A"),
    outer(hat="#342410", hat_style="hair", jacket="none"),
    noise=0.07,
))

# ============================ 七、日常休闲系（7 款）=========================
#
# 演绎方向：卫衣 / 围裙 / 睡衣 / 便服。低饱和舒适色，几乎无花纹。

C.append(char(
    "Linen Homebody", CAT_CASUAL, "classic",
    palette("#D8C8B0", "#8A7A62", "#F8F0E0", "#8AA8C8", "#C89A8A",
            "#4A4034", "#5A5040", "#F0D0B0", "#5A4A38", "#D8C8B0"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#8AA8C8", side="#8A7A62", lower="#8A7A62",
          pattern="hem", pattern_color="accent2"),
    arms(side="#8A7A62", wrist="#C89A8A", lower="#D8C8B0"),
    legs(side="#8A7A62", boot="#5A5040", belt="#C89A8A"),
    outer(hat="#5A4A38", hat_style="hair", jacket="#D8C8B0",
          cuffs="#8AA8C8"),
    noise=0.06,
))

C.append(char(
    "Cocoa Barista", CAT_CASUAL, "classic",
    palette("#A87A5A", "#5A3A24", "#E8D0B8", "#8A5A3A", "#5A8A6A",
            "#2E1E10", "#3E2C1A", "#E8C0A0", "#3A2818", "#A87A5A"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#5A8A6A", side="#5A3A24", lower="#5A3A24",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#5A3A24", wrist="#8A5A3A", lower="#A87A5A"),
    legs(side="#5A3A24", boot="#3E2C1A", belt="#8A5A3A"),
    outer(hat="#3A2818", hat_style="cap", hat_trim="#5A8A6A",
          jacket="#A87A5A", cuffs="#5A8A6A"),
    noise=0.065,
))

C.append(char(
    "Rainy Day Reader", CAT_CASUAL, "classic",
    palette("#8A9AA8", "#3A4A56", "#E0E8F0", "#C89A8A", "#6A8A7A",
            "#1E2A34", "#2A3844", "#F0D0B8", "#2E3A46", "#8A9AA8"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#C89A8A", side="#3A4A56", lower="#3A4A56",
          pattern="hem", pattern_color="accent2"),
    arms(side="#3A4A56", wrist="#6A8A7A", lower="#8A9AA8"),
    legs(side="#3A4A56", boot="#2A3844", belt="#6A8A7A"),
    outer(hat="#2E3A46", hat_style="hair", jacket="#8A9AA8",
          cuffs="#C89A8A"),
    noise=0.065,
))

C.append(char(
    "Dusk Gardener", CAT_CASUAL, "classic",
    palette("#9AA88A", "#4A5640", "#E8F0DC", "#C8A24A", "#8A6A5A",
            "#1E2618", "#2A3424", "#F0D0B0", "#2E3824", "#9AA88A"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#C8A24A", side="#4A5640", lower="#4A5640",
          pattern="dots", pattern_color="accent2"),
    arms(side="#4A5640", wrist="#8A6A5A", lower="#9AA88A"),
    legs(side="#4A5640", boot="#2A3424", belt="#8A6A5A"),
    outer(hat="#2E3824", hat_style="cap", hat_trim="#C8A24A",
          jacket="#9AA88A", cuffs="#C8A24A"),
    noise=0.065,
))

C.append(char(
    "Quiet Nook", CAT_CASUAL, "classic",
    palette("#B8A8C8", "#5A4A6A", "#E8E0F4", "#C89A8A", "#7A8AA0",
            "#2A2430", "#383044", "#F0D0B8", "#342C40", "#B8A8C8"),
    head(eye_style="oval", mouth_style="smile"),
    torso(chest="#C89A8A", side="#5A4A6A", lower="#5A4A6A",
          pattern="hem", pattern_color="accent2"),
    arms(side="#5A4A6A", wrist="#7A8AA0", lower="#B8A8C8"),
    legs(side="#5A4A6A", boot="#383044", belt="#7A8AA0"),
    outer(hat="#342C40", hat_style="hair", jacket="#B8A8C8",
          cuffs="#C89A8A"),
    noise=0.06,
))

C.append(char(
    "Mint Kitchen", CAT_CASUAL, "classic",
    palette("#A8D8C8", "#3A6A5A", "#E8FAF4", "#E8A8B8", "#8A9AB8",
            "#1E3A32", "#2A4A40", "#F0D0B8", "#26443A", "#A8D8C8"),
    head(eye_style="oval", mouth_style="smile", blush="#F0B0B0"),
    torso(chest="#E8A8B8", side="#3A6A5A", lower="#3A6A5A",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#3A6A5A", wrist="#8A9AB8", lower="#A8D8C8"),
    legs(side="#3A6A5A", boot="#2A4A40", belt="#8A9AB8"),
    outer(hat="#26443A", hat_style="cap", hat_trim="#E8A8B8",
          jacket="#A8D8C8", cuffs="#E8A8B8"),
    noise=0.065,
))

C.append(char(
    "Autumn Stroll", CAT_CASUAL, "classic",
    palette("#C89A6A", "#6A4A2A", "#F0DCC0", "#E8A03A", "#5A7A6A",
            "#2A1E10", "#3A2C18", "#F0D0B8", "#342614", "#C89A6A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#E8A03A", side="#6A4A2A", lower="#6A4A2A",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#6A4A2A", wrist="#5A7A6A", lower="#C89A6A",
         pattern="plaid"),
    legs(side="#6A4A2A", boot="#3A2C18", belt="#5A7A6A"),
    outer(hat="#342614", hat_style="hair", jacket="#C89A6A",
          cuffs="#E8A03A"),
    noise=0.065,
))

# ======================= 八、探险户外系（7 款）=============================
#
# 演绎方向：登山 / 沙漠 / 极地 / 丛林。功能性服装 + 装备色。

C.append(char(
    "Ridgeway Climber", CAT_EXPLORE, "classic",
    palette("#C8A05A", "#6A4E1E", "#F0DCB8", "#3A6A8A", "#C83A3A",
            "#241A0C", "#342610", "#E8BC94", "#241A0C", "#C8A05A"),
    head(eye_style="oval", mouth_style="line", beard="#8A7050"),
    torso(chest="#3A6A8A", side="#6A4E1E", lower="#6A4E1E",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#6A4E1E", wrist="#C83A3A", lower="#C8A05A",
         pattern="plaid"),
    legs(side="#6A4E1E", boot="#342610", belt="#C83A3A"),
    outer(hat="#241A0C", hat_style="cap", hat_trim="#C83A3A",
          jacket="#C8A05A", cuffs="#3A6A8A"),
    noise=0.065,
))

C.append(char(
    "Desert Wayfarer", CAT_EXPLORE, "classic",
    palette("#D8B87A", "#7A5A2A", "#F8E8C8", "#8A5A3A", "#4A7A6A",
            "#2E2210", "#3E2E18", "#E8BC94", "#2E2210", "#D8B87A"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#8A5A3A", side="#7A5A2A", lower="#7A5A2A",
          pattern="stripeH", pattern_color="accent2"),
    arms(side="#7A5A2A", wrist="#4A7A6A", lower="#D8B87A"),
    legs(side="#7A5A2A", boot="#3E2E18", belt="#4A7A6A"),
    outer(hat="#2E2210", hat_style="hood", jacket="#D8B87A",
          cuffs="#8A5A3A"),
    noise=0.065,
))

C.append(char(
    "Polar Icebreaker", CAT_EXPLORE, "classic",
    palette("#B8D0E0", "#4A6A80", "#F0F8FC", "#E8A03A", "#C83A5A",
            "#22384A", "#2E4858", "#F0D0B8", "#2A4050", "#B8D0E0"),
    head(eye_style="oval", mouth_style="line"),
    torso(chest="#E8A03A", side="#4A6A80", lower="#4A6A80",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#4A6A80", wrist="#C83A5A", lower="#B8D0E0",
         pattern="plaid"),
    legs(side="#4A6A80", boot="#2E4858", belt="#C83A5A"),
    outer(hat="#2A4050", hat_style="hood", jacket="#B8D0E0",
          cuffs="#E8A03A"),
    noise=0.06,
))

C.append(char(
    "Jungle Vinewalker", CAT_EXPLORE, "classic",
    palette("#6A8A4A", "#243A14", "#D8E8C0", "#C89A3A", "#8A4A3A",
            "#101C0A", "#182610", "#E8BC94", "#1E2A14", "#6A8A4A"),
    head(eye_style="oval", mouth_style="line", scar="#7A5A40"),
    torso(chest="#C89A3A", side="#243A14", lower="#243A14",
          pattern="dots", pattern_color="accent2"),
    arms(side="#243A14", wrist="#8A4A3A", lower="#6A8A4A"),
    legs(side="#243A14", boot="#182610", belt="#8A4A3A"),
    outer(hat="#1E2A14", hat_style="hood", jacket="#6A8A4A",
          cuffs="#C89A3A"),
    noise=0.07,
))

C.append(char(
    "Coastline Angler", CAT_EXPLORE, "classic",
    palette("#8A9AAA", "#3A4A5A", "#E0E8F0", "#E8A03A", "#5A8A6A",
            "#1E2A34", "#2A3844", "#E8BC94", "#28343E", "#8A9AAA"),
    head(eye_style="oval", mouth_style="line", beard="#9A9A90"),
    torso(chest="#E8A03A", side="#3A4A5A", lower="#3A4A5A",
          pattern="stripeV", pattern_color="accent2"),
    arms(side="#3A4A5A", wrist="#5A8A6A", lower="#8A9AAA"),
    legs(side="#3A4A5A", boot="#2A3844", belt="#5A8A6A"),
    outer(hat="#28343E", hat_style="cap", hat_trim="#E8A03A",
          jacket="#8A9AAA", cuffs="#E8A03A"),
    noise=0.065,
))

C.append(char(
    "Canyon Prospector", CAT_EXPLORE, "classic",
    palette("#B87A4A", "#5A3A1A", "#F0D8B8", "#3A7A6A", "#C8A03A",
            "#241408", "#34200E", "#E8BC94", "#241408", "#B87A4A"),
    head(eye_style="oval", mouth_style="line", beard="#8A6A48"),
    torso(chest="#3A7A6A", side="#5A3A1A", lower="#5A3A1A",
          pattern="checker", pattern_color="accent2"),
    arms(side="#5A3A1A", wrist="#C8A03A", lower="#B87A4A",
         pattern="checker"),
    legs(side="#5A3A1A", boot="#34200E", belt="#C8A03A"),
    outer(hat="#241408", hat_style="cap", hat_trim="#C8A03A",
          jacket="#B87A4A", cuffs="#3A7A6A"),
    noise=0.065,
))

C.append(char(
    "Nightpath Ranger", CAT_EXPLORE, "classic",
    palette("#4A5A4A", "#181E18", "#B8C4B0", "#C89A3A", "#8A3A5A",
            "#0C100C", "#121812", "#E8BC94", "#1A221A", "#4A5A4A"),
    head(eye_style="narrow", mouth_style="line"),
    torso(chest="#C89A3A", side="#181E18", lower="#181E18",
          pattern="plaid", pattern_color="accent2"),
    arms(side="#181E18", wrist="#8A3A5A", lower="#4A5A4A",
         pattern="plaid"),
    legs(side="#181E18", boot="#121812", belt="#8A3A5A"),
    outer(hat="#1A221A", hat_style="hood", jacket="#4A5A4A",
          cuffs="#C89A3A"),
    cape(True, "#4A5A4A", "#181E18", "accent", "plain"),
    noise=0.065,
))


def _ensure_sleeves_and_pants(entries):
    """补上外层袖子与裤腿。

    为什么需要这一步：`apply_garment_variety` 只在「完全没有外套」时才补
    jacket/sleeves/pants。而本脚本的配方大多已经手写了 `jacket`，于是
    `has_garment=True`，那个分支直接跳过，sleeves / pants 就一直留在 none。

    后果不是审美问题而是**实际画不出来**：外层袖子与裤腿是 64×64 UV 图上
    很大两块，不画就整片透明。实测本批 100 张不透明覆盖率只有 55%，而现有
    96 张自研皮肤是 73% —— 差的那 18 个百分点几乎全在这里。

    所以按名字哈希确定性地补：约 3/4 开袖子、约 1/2 开裤子，对齐现有皮肤的
    实际开启率（现有 77/78 开 sleeves、77/78 开 pants）。手写了非 none 的
    保留原值，不覆盖。
    """
    for e in entries:
        o = e["recipe"]["outer"]
        h = g._hash32(e["name"])
        # 袖子/裤子的槽位取自 jacket 同色；没写 jacket 的退到 accent。
        # 不要求「先有 jacket」——外层袖裤本来就是独立的两块布。
        slot = o.get("jacket", "none")
        if slot in ("none", None, ""):
            slot = "accent"
        # 开启率定到 ~96%：低于 90% 就会出现「外层 UV 大片空白」的成品，
        # 实测覆盖率会掉到 60% 以下（基准中位 72.7%）。留 4% 不开是为了
        # 让少数角色保留「短袖短裤」的造型差异，不是随手留的余量。
        if o.get("sleeves", "none") in ("none", None, ""):
            if (h >> 17) % 100 < 96:
                o["sleeves"] = slot
        if o.get("pants", "none") in ("none", None, ""):
            if (h >> 19) % 100 < 96:
                o["pants"] = slot


def _raise_color_limit(entries, floor=20):
    """把限色档位整体上移两档，再把下限抬到 floor。

    `char()` 里 `colorLimit` 由 `_color_limit_for` 按名字哈希从
    [12,14,15,17,18,20,22] 里挑。那几档是给「极简像素风」准备的，但本批
    配方大量使用浅色 + 低饱和配色（探索/日常/日漫几个系），12~15 会把相邻
    浅色全吸回代表色。

    实测递进：限色 12~15 → 色数 12~15；抬到 17 → 色数 17；抬到 21 → 20+。
    限色值基本就是色数上限。

    踩过两次坑，都记在这里：
      1. 第一版「低于 21 全部压到 21」→ 100 张色数中位正好卡 21、全落在
         21~30 窄带，比原来更"齐"，丢了原有 96 张那种 20~33 的层次。
      2. 第二版「低于 floor 补 floor，其余 +4」→ 71 张被 floor 截住，
         中位又压回 20。因为原档位本来就偏低位，加常数等于把分布挤到边上。

    所以改成按索引整体上移两档：12→15、14→17、15→18、17→20、
    18→22、20→24、22→26，再统一兜到 floor。这样分布形状保留，整个
    右移，正好落在原有 96 张（min 20 / 中位 28）的下半段。
    """
    ladder = [12, 14, 15, 17, 18, 20, 22]
    shift = 2
    for e in entries:
        cur = e["recipe"].get("colorLimit")
        if not isinstance(cur, int):
            continue
        # 落在原档位上的按档位右移；不在档位上的（理论上不会）原样加两档步长。
        idx = ladder.index(cur) if cur in ladder else None
        moved = ladder[min(idx + shift, len(ladder) - 1)] if idx is not None else cur + 4
        e["recipe"]["colorLimit"] = max(floor, moved)


def _lift_structural_darks(entries, floor=0.18):
    """把造型字段里的近黑字面量抬到可见下限之上的。

    为什么需要：`ensure_dark_floor` 只扫 `palette` 的 hair/dark，管不到
    `body.side`、`legs.boot`、`outer.hat` 这些**造型字段**。而我手写这 100 套
    时靴子/兜帽/侧身常写成 `#0E0E12` 这类近纯黑——扫出来 143 处 lum<0.12。

    绝大多数没造成体检报警（面积小、又被色阶提亮过），但 `signal-ghost`
    那张的 `body.side = #101010` 面积大，直接顶破了近黑 12% 的阈值。

    floor 取 0.18 而不是 palette 那套 0.20：造型字段多是"鞋底/兜帽内侧"
    这类本就该最暗的部位，留一点更黑的余地，只把"纯黑"拉回来。
    抬法是循环 `_lighten(v, 0.22)`，每次只往白插值 22%，避免一次跳成灰。
    """
    for e in entries:
        r = e["recipe"]
        for sect in ("head", "body", "arms", "legs", "outer"):
            node = r.get(sect)
            if not isinstance(node, dict):
                continue
            for k, v in node.items():
                if not (isinstance(v, str) and v.startswith("#")):
                    continue
                guard = 0
                while g._lum(v) < floor and guard < 8:
                    v = g._lighten(v, 0.22)
                    guard += 1
                node[k] = v


def _enrich_structure(entries):
    """补齐造型字段，把 recipe 的"配置密度"提到原有 96 张的水平。

    这是色数偏低的**第二层根因**，比 `_diversify_literals` 更靠后，但同样
    不是 `colorLimit` 能解决的。按字段数对比才看得出：

      outer  原有平均 24.0 个字段 / 本批 12.4
      head   原有平均 20.0 个字段 / 本批 14.0
      body / arms / legs  两边都是 9 / 8 / 9（没差）

    也就是说我手写的这 100 套，躯干四肢这些"主体"写得够细，
    但 **外套与头部这些"结构层"全按最小集写**。缺的正是
    `rampSteps` / `edgeLight` / `recess`（决定色阶档数与立体感）
    和 `cuffStyle` / `armStyle` / `legStyle` / `shoulder` / `collar` /
    `belt` / `buckle` / `sash` / `chestEmblem`（决定衣物怎么分块）——
    这些参数一缺，渲染层就用默认值，色阶少一档、分块少一层，
    最终就是"色数 22 vs 28、看着没细节"。

    约定沿用 gen_character_recipes 的惯例：**只填不覆盖**。
    已经手写过的非默认值一律保留，否则会把手调的设定冲掉。
    """
    for e in entries:
        r = e["recipe"]
        o = r["outer"]
        hd = r["head"]
        h = g._hash32(e["name"])

        has_garment = any(
            o.get(k, "none") not in ("none", None, "")
            for k in ("jacket", "sleeves", "pants")
        )
        if has_garment:
            # 色阶档数：原有以 5~6 档为主（6 档 46 套 / 5 档 32 套）。
            # 本批原本走 4+(h>>7)%3 容易掉到 4 档，这里抬到 5~6。
            o.setdefault("rampSteps", 5 + ((h >> 7) & 1))
            o.setdefault("edgeLight", (h >> 9) % 100 < 68)
            # recess 78/78 都是 1.9。它是"内凹阴影强度"，值域很窄，
            # 手调差异不大，直接取众数即可。
            o.setdefault("recess", 1.9)
            o.setdefault("trimOutline", True)
            o.setdefault("cuffStyle", "band" if (h >> 11) % 100 < 86 else "none")
            o.setdefault("armStyle", ["full", "full", "sleeve"][(h >> 13) % 3])
            o.setdefault("legStyle", ["full", "full", "sleeve"][(h >> 15) % 3])
            # 肩章 / 领口 / 腰带 / 带扣 / 肩带 / 胸徽：
            # 一律按概率"给或不给"，不是全都给——原有也是这个比例
            # （shoulder 有值约 43%，collar 约 96%，belt 约 46%）。
            o.setdefault("shoulder",
                         ["none", "accent", "accent2", "dark", "base"]
                         [(h >> 17) % 5])
            o.setdefault("collar", ["accent", "base", "accent2", "light"]
                         [(h >> 19) % 4])
            o.setdefault("belt",
                         ["none", "dark", "trim", "accent2"]
                         [(h >> 21) % 4])
            o.setdefault("buckle",
                         ["none", "glow", "accent", "accent2"]
                         [(h >> 23) % 4])
            o.setdefault("sash",
                         ["none", "none", "none", "none",
                          "none", "none", "none", "accent2"]
                         [(h >> 25) % 8])
            o.setdefault("chestEmblem",
                         ["none", "none", "none", "none",
                          "none", "glow", "accent"]
                         [(h >> 27) % 7])

        # ---- 头部结构 ----
        # 枚举必须只取现有三份配方里真实出现过的值，否则 painter 会回退默认。
        # 统计自 96 套：pupilStyle {auto 62, round 33, vertical 1}
        #              jawStyle   {plain 49, jawline 24, round 22, chin 1}
        #              faceAccent {none 79, skinShade 16, pore 1}
        #              eyeShape   {auto 71, almond 16, round 6, wide 2, sharp 1}
        hd.setdefault("pupilStyle",
                      "round" if hd.get("eyeStyle") == "detailed"
                      else ["auto", "round"][(h >> 5) & 1])
        hd.setdefault("jawStyle", ["plain", "jawline", "round"][(h >> 8) % 3])
        hd.setdefault("faceAccent",
                      ["none", "none", "none", "none", "none", "skinShade"]
                      [(h >> 10) % 6])
        hd.setdefault("eyeShape", ["auto", "almond", "round"][(h >> 12) % 3])


def _diversify_literals(entries):
    """把配方里重复出现的字面量 hex 按位置分档，拉开配色层次。

    这是「色数偏少」的**真正根因**，记在这里免得以后再绕一遍。

    体检时我先看到新 100 张色数中位 22、原有是 28，误判成 `colorLimit`
    太低，连着改了两版限色策略——都没用。因为限色只是**上限**：
    `_limitGlobal` 的候选集合取自「已绘制像素」，不是 palette 字典，
    所以把 colorLimit 从 21 抬到 26 也不会变出色来。真正卡住的是输入。

    按唯一 hex 统计才看清差别：
      原有 96 张  字面 17.2 个 → 唯一 16 个（重复仅 1.2）
      本批 100 张 字面 25.5 个 → 唯一 13 个（重复 12.1）
    我手写这 100 套时把 `side` / `lower` / `trunks` / `jacket` / `cuffs`
    大量复用同一个主色，写是写了 25 个色，实际只有 13 种。渲染层拿 13 种
    颜色做色阶 + 噪声，摊到 22 色已经是极限。

    修法不是重写 100 套配方，而是按「位置语义」给重复值分档：
      - 同一 hex 的第 1 次出现：原样保留（它是主色，不能被改）
      - 第 2 次：压暗一档（下层 / 内侧本来就该更深）
      - 第 3 次起：继续压暗或提亮，奇偶交替，避免全都往一个方向塌
    压暗用 `_darken`（向黑插值）、提亮用 `_lighten`（向白插值），幅度
    控制在 0.10~0.22 —— 落在同一色族内，肉眼是「同一件衣服的不同部位」，
    不是拼接色块。
    """
    # 这些键语义上就是「比主体更深/更浅」，分档时给固定方向更自然。
    _DARKER = {"lower", "trunks", "lining", "sole", "shade", "shadeDark",
               "dark", "accent2", "patternColor", "hat", "boot", "under"}
    _LIGHTER = {"cuffs", "wrist", "belt", "emblem", "glow", "cream",
                "light", "trim", "buckle", "hatLight"}

    for e in entries:
        seen = {}  # hex -> 出现次数

        def walk(node, key_hint=None):
            """返回处理后的新 node（dict/list/str 会被原地或替换后返回）。"""
            if isinstance(node, dict):
                for k in list(node.keys()):
                    node[k] = walk(node[k], k)
                return node
            if isinstance(node, list):
                for i, v in enumerate(node):
                    node[i] = walk(v, key_hint)
                return node
            if isinstance(node, str) and node.startswith("#"):
                low = node.lower()
                n = seen.get(low, 0)
                seen[low] = n + 1
                if n == 0:
                    return node  # 首次出现：主色，不动
                # 分档幅度随次数增长，但封顶 0.30，防止越调越黑。
                step = min(0.10 + 0.04 * (n - 1), 0.30)
                if key_hint in _DARKER:
                    out = g._darken(node, 1.0 - step)
                elif key_hint in _LIGHTER:
                    out = g._lighten(node, step)
                else:
                    # 语义不明的键：奇偶交替，让层次往两侧长，
                    # 不然一组 4 个同色会压成同一个暗值，等于没分档。
                    if n % 2 == 0:
                        out = g._darken(node, 1.0 - step)
                    else:
                        out = g._lighten(node, step)
                # 分档之后可能撞上别的已有色，撞了就再推一档。
                guard = 0
                while out.lower() in seen and guard < 4:
                    out = g._darken(out, 1.0 - 0.08)
                    guard += 1
                seen[out.lower()] = seen.get(out.lower(), 0) + 1
                return out
            return node

        r = e["recipe"]
        for k in list(r.keys()):
            # palette 子树必须整块跳过：那里的色值已被 ensure_dark_floor /
            # ensure_eye_contrast / ensure_jaw_contrast 校过对比度，再分档
            # 会把「脸和下颌明度差」这类硬约束打回不达标。
            # 要拉开的是造型里那些复用主色的位置，不是调色板本身。
            if k == "palette":
                continue
            r[k] = walk(r[k], k)


def _fix_residual_defects(entries):
    """修掉逐张体检后剩下的缺陷。

    前一步按概率补 sleeves/pants 时留了 4% 不开，随机落在这几张上——
    结果就是外层 UV 大片空白、覆盖率掉到 60% 以下。这里点名补齐，
    比再调全局概率更可控（调概率只是把问题挪到别的批）。

    近黑的两张是配色问题：#100820 / #241408 这类近纯黑出现在 hat、trim
    这些 `ensure_dark_floor` **不覆盖**的键上（它只管 hair/dark）。色阶
    着色对纯黑无能为力，压暗还是黑、提亮没有空间，整块塌成死色。
    """
    by_file = {e["file"]: e for e in entries}

    # 覆盖率不足：外层袖裤补齐（槽位跟随 jacket，没有则用 accent）
    for f in ("moonsilver-fencer.png", "crimson-inquisitor.png",
              "marshmallow-doc.png"):
        e = by_file.get(f)
        if not e:
            continue
        o = e["recipe"]["outer"]
        slot = o.get("jacket", "none")
        if slot in ("none", None, ""):
            slot = "accent"
        if o.get("sleeves", "none") in ("none", None, ""):
            o["sleeves"] = slot
        if o.get("pants", "none") in ("none", None, ""):
            o["pants"] = slot

    # 近黑过多：把 hat / trim 这类深色键抬到可见下限之上
    for f in ("hexflame-warlock.png", "copper-rogue.png"):
        e = by_file.get(f)
        if not e:
            continue
        pal = e["recipe"]["palette"]
        for key in ("hair", "dark", "trim"):
            v = pal.get(key)
            if isinstance(v, str) and v.startswith("#"):
                # 0.30 是经验值：0.20 是「大面积材质」的下限，而 hat/trim
                # 面积更小、需要更高对比才看得见轮廓
                while g._lum(v) < 0.30:
                    v = g._lighten(v, 0.30)
                pal[key] = v
        o = e["recipe"]["outer"]
        for key in ("hat",):
            v = o.get(key)
            if isinstance(v, str) and v.startswith("#"):
                while g._lum(v) < 0.30:
                    v = g._lighten(v, 0.30)
                o[key] = v


def main():
    """复用 gen_character_recipes 的后处理管线，输出独立配方文件。"""
    # 把所有后处理函数按原有顺序跑一遍——这套顺序是有原因的，
    # gen_character_recipes.py 里每一步都写了「必须放在 XX 之后」的注释。
    for c in C:
        pal = c["recipe"]["palette"]

        def fix(v):
            if isinstance(v, str) and v.startswith("$"):
                return v[1:]
            return v

        c["recipe"]["palette"] = {k: fix(v) for k, v in pal.items()}
        for sect in ("head", "body", "arms", "legs", "outer"):
            for k, v in c["recipe"][sect].items():
                if isinstance(v, str) and v.startswith("$"):
                    c["recipe"][sect][k] = v[1:]
        if c["recipe"]["head"]["eyeStyle"] == "visor":
            c["recipe"]["head"]["brow"] = "none"
        g.ensure_dark_floor(c["recipe"]["palette"])
        if c["recipe"]["head"]["eyeStyle"] != "visor":
            g.ensure_eye_contrast(c["name"], c["recipe"]["palette"],
                                  c["recipe"]["head"])
        g.ensure_jaw_contrast(c["recipe"]["palette"], c["recipe"]["head"])
        c["recipe"]["legs"].pop("chest", None)

    g.apply_structure_motifs(C)
    g.apply_garment_variety(C)
    # 必须在 apply_garment_variety 之后：那一步会写 garmentStyle / rampSteps，
    # 本步只补 sleeves / pants 的槽位，顺序反了会漏掉画法参数。
    _ensure_sleeves_and_pants(C)
    # 必须排在 _ensure_sleeves_and_pants 之后：上面那步会把一批角色的
    # has_garment 从 false 翻成 true，本步要按最终的 has_garment 决定是否
    # 补衣物画法字段。放在前面会让这批刚穿上外套的角色一套画法都没有。
    _enrich_structure(C)
    g.apply_palette_spread(C)
    for c in C:
        g.ensure_dark_floor(c["recipe"]["palette"])
        if c["recipe"]["head"]["eyeStyle"] != "visor":
            g.ensure_eye_contrast(c["name"], c["recipe"]["palette"],
                                  c["recipe"]["head"])
        g.ensure_jaw_contrast(c["recipe"]["palette"], c["recipe"]["head"])
    g.apply_restrained_palette(C)
    # 放在 apply_restrained_palette 之后：那一步会改写 body.lower / head.jaw，
    # 先分档再被它覆盖等于白做。
    _diversify_literals(C)
    # 必须在 _diversify_literals 之后：分档会压暗一批复用色，本步负责把
    # 因此产生的近黑拉回可见下限。放在前面等于没做。
    _lift_structural_darks(C)
    # 分档会把一些复用色压暗，可能压出新的一批近黑色，所以要再兜一次地板。
    # 只跑 dark_floor：脸/下颌的约束在 palette 层，本步没改 palette（已跳过），
    # 不需要重跑 eye/jaw 两条。
    for c in C:
        g.ensure_dark_floor(c["recipe"]["palette"])
    _raise_color_limit(C)
    # 必须在 _raise_color_limit 之后、写盘之前：这一步按文件名点名修缺陷。
    _fix_residual_defects(C)

    names = [c["name"] for c in C]
    files = [c["file"] for c in C]
    dup_n = [n for n in names if names.count(n) > 1]
    dup_f = [f for f in files if files.count(f) > 1]
    assert not dup_n, "名称重复: " + str(dup_n)
    assert not dup_f, "文件名重复: " + str(dup_f)

    # 与已有配方（builtin / demo / character）查重，避免 slug 撞车
    # 覆盖掉现有 PNG。
    existing = set()
    for f in ("tools/builtin_recipes.json", "tools/demo_recipes.json",
              "tools/character_recipes.json"):
        try:
            for x in json.load(open(f, encoding="utf-8")):
                existing.add(x["file"])
        except FileNotFoundError:
            pass
    clash = sorted(set(files) & existing)
    assert not clash, "与现有皮肤文件名冲突: " + str(clash)

    out = "tools/replacement_recipes.json"
    with open(out, "w", encoding="utf-8") as f:
        json.dump(C, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print(f"共 {len(C)} 款，写入 {out}")
    for k, v in sorted(Counter(c["category"] for c in C).items()):
        print(f"  {k:28s} {v:3d}")


if __name__ == "__main__":
    main()
