#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""重建 assets/builtin_skins/manifest.json。

以三份配方 JSON 为唯一数据源，加上走 canonical 模板的奥特曼四款，
生成与磁盘 PNG 严格对应的清单。

## 为什么要有这个脚本

manifest.json 是 App 读取内置皮肤库的入口。手工维护必然会漂移：
删掉目录里的 PNG 但忘删清单条目，启动时就报
`Unable to load asset: assets/builtin_skins/xxx.png`（测试
builtin_skin_test 就是抓这个的）。本脚本从配方推导清单，并做双向校验：

* 清单里每一条都必须有对应 PNG（缺文件 → 报错退出）；
* 磁盘上每张皮肤本体 PNG 都必须在清单里（漏登记 → 报错退出）。

## 用法

    python tools/build_skin_manifest.py
"""

import glob
import json
import os
import re
import sys

SKIN_DIR = "assets/builtin_skins"
RECIPE_FILES = [
    "tools/builtin_recipes.json",
    "tools/demo_recipes.json",
    "tools/character_recipes.json",
    # 100 张替换皮肤（2026-12-12 起替代原 NameMC 社区热门那 100 张）。
    # 必须排在 character_recipes 之后：它复用同一个生成器与后处理管线，
    # 但文件名是独立命名的，顺序只影响同名冲突时谁被保留。
    "tools/replacement_recipes.json",
    # 50 条日常题材新角色（2026-12-13）。来历：内置 100 条的原始描述只有
    # 64 个模板、最重复的 5 条一字不差、"戴帽子"几乎每条都有，导致"大部分
    # 皮肤大同小异"。这批全部重写描述，30 条（街头/校园/工装/手艺/运动/
    # 都市）+ 20 条（手作/田园/城市服务/舞台），描述 50/50 唯一、0 条戴帽子。
    "tools/daily_recipes.json",
]
# 社区热门：原为从 NameMC 全时热搜榜抓取的真实玩家皮肤。
#
# 2026-12-12 已按用户决定整体删除（版权与可商用性考量），改由
# assets/builtin_skins 里的 100 张自研替换皮肤承担同类视觉位。
# 这里保留常量是为了：若以后重新引入外部来源，只需恢复这个文件即可，
# 不必再改脚本结构。文件不存在时下面会整段跳过。
COMMUNITY_PICKS = "tools/community_picks.json"

# 走 canonical 模板、不在任何 JSON 配方里的皮肤。
# 文件名 -> (显示名, 模型, 分类, 来源)
CANONICAL = {
    "ultraman-tiga.png": ("迪迦奥特曼 Ultraman Tiga", "classic",
                          "sci-fi-and-tech"),
    "ultraman-zero.png": ("赛罗奥特曼 Ultraman Zero", "classic",
                          "sci-fi-and-tech"),
    "ultraman-taro.png": ("泰罗奥特曼 Ultraman Taro", "classic",
                          "sci-fi-and-tech"),
    "ultraman-classic.png": ("初代奥特曼 Ultraman", "classic",
                             "sci-fi-and-tech"),
}


def slug(name):
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")


# 分类归一化。
#
# App 只认 lib/skin_tab.dart 里那张分类表，未知分类会把英文原始串直接
# 显示给用户。demo_recipes.json 里早期写的是短名 fantasy / sci-fi，
# 这里统一归到 App 认识的正式分类，避免界面上冒出 "fantasy" 这种字样。
CATEGORY_ALIAS = {
    "fantasy": "sci-fi-and-tech",
    "sci-fi": "sci-fi-and-tech",
    "sci-fi-and-tech": "sci-fi-and-tech",
    "casual-and-cozy": "casual-and-cozy",
    "explorers-and-adventurers": "explorers-and-adventurers",
    "knights-and-warriors": "knights-and-warriors",
    "manga-legends": "manga-legends",
    "super-heroes": "super-heroes",
    "game-protagonists": "game-protagonists",
    "animation-classics": "animation-classics",
    # ---- 50 条新日常题材的细分分类归并 ----
    #
    # 生成时按题材分了 10 个子类（街头/校园/工装/田园/舞台……），它们能让
    # 配方文件自解释，但 App 只认上面那 8 个大类：`_builtinCategoryLabel`
    # 用 `switch` 的 `_ => cat` 兜底，未知分类会把英文原始串直接显示给用户。
    #
    # 为什么不给 UI 加 10 个标签：这 10 类本质都在「日常休闲」之下，细分名
    # 对用户没有可行动价值，加进筛选条只会让 chip 从 8 个变成 17 个，反而
    # 更难找。归并后用户仍能按「日常休闲」一次筛到全部 50 条。
    "street-and-trend": "casual-and-cozy",
    "sports-and-outdoor": "casual-and-cozy",
    "school-uniform": "casual-and-cozy",
    "workwear-and-trades": "casual-and-cozy",
    "service-and-craft": "casual-and-cozy",
    "urban-professional": "casual-and-cozy",
    "craft-and-artisan": "casual-and-cozy",
    "rural-and-farm": "casual-and-cozy",
    "urban-service": "casual-and-cozy",
    "stage-and-performance": "casual-and-cozy",
}


def main():
    os.chdir(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

    entries = []
    seen_files = set()

    for path in RECIPE_FILES:
        if not os.path.exists(path):
            print(f"跳过（不存在）：{path}")
            continue
        data = json.load(open(path, encoding="utf-8"))
        for item in data:
            file = item["file"]
            if file in seen_files:
                print(f"警告：{file} 在多份配方里重复，保留第一次出现的")
                continue
            seen_files.add(file)

            rc = item["recipe"]
            raw_cat = item.get("category", "casual-and-cozy")
            entry = {
                "file": file,
                "name": item.get("name") or rc.get("name") or file,
                "model": item.get("model", "classic"),
                "category": CATEGORY_ALIAS.get(raw_cat, raw_cat),
                "source": "MC 汉化启动器",
                "credit": "原创设计，由内置皮肤生成器绘制",
            }
            cape = rc.get("cape") or {}
            if cape.get("enabled") is True:
                cape_file = file.replace(".png", "_cape.png")
                if os.path.exists(os.path.join(SKIN_DIR, cape_file)):
                    entry["cape"] = cape_file
                else:
                    print(f"警告：{file} 配方声明了披风但缺 {cape_file}")

            entries.append(entry)

    # 奥特曼：canonical 模板
    for file, (name, model, cat) in CANONICAL.items():
        if not os.path.exists(os.path.join(SKIN_DIR, file)):
            print(f"警告：缺 {file}，跳过")
            continue
        entries.append({
            "file": file,
            "name": name,
            "model": model,
            "category": cat,
            "source": "MC 汉化启动器",
            "credit": "原创设计，由内置皮肤生成器绘制"
                       "（形象与名称版权归圆谷制作，粉丝向示例）",
        })
        seen_files.add(file)

    # 社区热门（NameMC 抓取，无配方，条目字段已齐）
    if os.path.exists(COMMUNITY_PICKS):
        for item in json.load(open(COMMUNITY_PICKS, encoding="utf-8")):
            file = item["file"]
            if file in seen_files:
                print(f"警告：{file} 与配方重复，保留配方条目")
                continue
            seen_files.add(file)
            entries.append({
                "file": file,
                "name": item["name"],
                "model": item.get("model", "classic"),
                "category": item.get("category", "community-picks"),
                "source": item.get("source", "NameMC"),
                "credit": item.get("credit", ""),
            })

    entries.sort(key=lambda e: (e["category"], e["name"]))

    # ---- 双向校验 ----
    on_disk = set()
    cape_on_disk = set()
    for p in glob.glob(os.path.join(SKIN_DIR, "*.png")):
        base = os.path.basename(p)
        if base.endswith("_cape.png"):
            cape_on_disk.add(base)
            continue
        on_disk.add(base)

    missing_file = [e["file"] for e in entries
                    if not os.path.exists(os.path.join(SKIN_DIR, e["file"]))]
    unlisted = sorted(on_disk - seen_files)

    # 披风孤儿：磁盘上有 _cape.png，但没有任何条目登记它。
    #
    # v1.7.48 之前这段是直接 continue 跳过披风的，理由是「披风由配方决定，
    # 不由清单决定」。后果是配方后来把 cape.enabled 关掉的皮肤，其历史披风
    # PNG 会一直躺在目录里、被打进安装包、却不出现在任何下载清单里——
    # nova-captain_cape.png 与 stormhammer-herald_cape.png 就是这么待了两天
    # （磁盘 90 张 vs 清单 88 条）。孤儿披风不是无害的：它让「338 个文件」
    # 这类对外口径对不上，也容易被误当成某张皮肤真的带披风。
    cape_listed = {e["cape"] for e in entries if e.get("cape")}
    cape_orphan = sorted(cape_on_disk - cape_listed)

    ok = True
    if missing_file:
        ok = False
        print(f"\n错误：清单里有 {len(missing_file)} 条缺 PNG：")
        for f in missing_file:
            print("  ", f)
    if unlisted:
        ok = False
        print(f"\n错误：磁盘上有 {len(unlisted)} 张 PNG 未登记：")
        for f in unlisted:
            print("  ", f)
    if cape_orphan:
        ok = False
        print(f"\n错误：磁盘上有 {len(cape_orphan)} 张披风 PNG 无人认领"
              f"（对应皮肤配方已关掉披风）：")
        for f in cape_orphan:
            print("  ", f)
        print("  处理方式：删除该 PNG，或把对应配方 cape.enabled 改回 true 后重绘。")
    if not ok:
        print("\n清单未写入。请先修正上述不一致。")
        return 1

    out = os.path.join(SKIN_DIR, "manifest.json")
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(entries, f, ensure_ascii=False, indent=2)
        f.write("\n")

    from collections import Counter
    print(f"清单已写入 {out}")
    print(f"  共 {len(entries)} 条，其中带披风 "
          f"{sum(1 for e in entries if 'cape' in e)} 条")
    for k, v in sorted(Counter(e["category"] for e in entries).items()):
        print(f"  {k:28s} {v} 款")
    return 0


if __name__ == "__main__":
    sys.exit(main())
