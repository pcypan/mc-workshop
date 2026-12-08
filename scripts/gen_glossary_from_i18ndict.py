#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 VM汉化组 i18n-Dict-Extender 的 Dict-Mini.json 提取简体词条，生成内置词库 asset。

数据来源与合规（务必阅读）：
- 来源：VM-Chinese-translate-group/i18n-Dict-Extender（GitHub）
- 数据协议：CC BY-NC-SA 4.0（README 声明：社区翻译内容遵循 CC BY-NC-SA 4.0）
  https://creativecommons.org/licenses/by-nc-sa/4.0/
- 原始数据源自 CFPA Minecraft 模组简体中文翻译项目及 i18n-dict。
- 本表为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；
  本软件为免费非商业工具，未对数据收取任何费用。
- 若本软件改为商业用途，必须移除 assets/i18ndict_builtin_glossary.json 并另行取得授权。
- 鸣谢：VM汉化组、CFPA 团队及全体译者。

合并策略（用户要求）：
- 优先级：用户词库 > i18n-dict > MC1.7.10 补全 > CFPA > 基础内置。
- Dict-Mini.json 是 {英文原文: [译名1, 译名2, ...]} 结构，译名按出现频次降序。
- 本脚本仅保留 CFPA 与 MC1.7.10 都没有的 key，取首个译名（标准译文）；
- 重叠 key 里译文不同的不覆盖现有（CFPA 优先），避免劣化已有翻译。

用法：
  python scripts/gen_glossary_from_i18ndict.py <dict_mini.json> [output.json]

输出：紧凑 JSON {英文key: 中文译名}，并打印统计。
"""

import json
import os
import re
import sys

RE_CN = re.compile(r"[\u4e00-\u9fff]")
RE_FORMAT = re.compile(r"[§&][0-9a-fA-Fk-orK-OR]")
RE_PH = re.compile(
    r"%\d+\$?[sdf]|%[sdf]|%,\d+|\{\d+\}|\$\{[^}]+\}|\$[A-Za-z_]+\$|<[^>]{1,20}>"
)
RE_WS = re.compile(r"\s+")
# 残留占位符/格式符的词条直接丢弃，不进词库（与 CFPA 脚本同标准）
RE_RESIDUE = re.compile(r"[§&][0-9a-fA-Fk-orK-OR]|%|\$\{|<\w+>|\*\*")
# i18n-dict 的 key 是英文短语原文（可含空格、括号、撇号），与 .lang key 不同。
# 允许空白/括号/撇号/斜杠/逗号/句点，但排除格式符、占位符与不可打印字符。
RE_KEY_OK = re.compile(r"^[A-Za-z0-9_.:\- ()'/,&]{1,160}$")


def clean_value(s: str) -> str:
    s = RE_FORMAT.sub("", s)
    s = RE_PH.sub("", s)
    s = RE_WS.sub(" ", s).strip()
    return s.strip(" .,:;!?，。！？：；、\"'").strip()


def load_existing_keys() -> set:
    """收集已有词库的 key，作为过滤基准（基础内置 + CFPA + MC1.7.10）。"""
    base = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    keys: set = set()
    # 基础内置词库是 Dart 源码 const Map，脚本从源码提取 key。
    builtin_dart = os.path.join(base, "lib", "core", "builtin_glossary.dart")
    if os.path.isfile(builtin_dart):
        src = open(builtin_dart, encoding="utf-8").read()
        found = re.findall(r'^\s*"([^"]+)"\s*:', src, re.M)
        keys.update(found)
        print(f"[info] 基础内置词库 {len(found)} 个 key 作为过滤基准")
    for name in ("cfpa_builtin_glossary.json", "mc1710_builtin_glossary.json"):
        p = os.path.join(base, "assets", name)
        if os.path.isfile(p):
            d = json.load(open(p, encoding="utf-8"))
            keys.update(d.keys())
            print(f"[info] {name} {len(d)} 个 key 作为过滤基准")
    return keys


def main() -> None:
    if len(sys.argv) < 2:
        print("用法: gen_glossary_from_i18ndict.py <dict_mini.json> [output.json]")
        sys.exit(1)
    src = sys.argv[1].strip().strip('"').strip("'")
    out_path = (
        sys.argv[2].strip()
        if len(sys.argv) > 2
        else os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "assets", "i18ndict_builtin_glossary.json",
        )
    )

    existing = load_existing_keys()

    with open(src, encoding="utf-8") as fh:
        mini = json.load(fh)
    print(f"[info] Dict-Mini 总条目 {len(mini)}")

    merged: dict = {}
    for key, vals in mini.items():
        if not isinstance(key, str) or not RE_KEY_OK.match(key):
            continue
        key = RE_WS.sub(" ", key).strip()  # 归一化 key 空白（首尾/连续）
        if not key or key in existing:
            continue  # 清洗后为空或 CFPA/MC1.7.10 已有，跳过
        if not vals:
            continue
        # 取首个译名（频次最高的标准译文）
        cv = clean_value(vals[0] if isinstance(vals, list) else str(vals))
        if not cv or not RE_CN.search(cv):
            continue
        if RE_RESIDUE.search(cv):
            continue
        merged[key] = cv

    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as fh:
        json.dump(merged, fh, ensure_ascii=False, separators=(",", ":"))
    print(f"[ok] 写入 {out_path}")
    print(f"     原始 {len(mini)} -> 过滤已有 key + 无中文/残渣后保留 {len(merged)} 条")


if __name__ == "__main__":
    main()
