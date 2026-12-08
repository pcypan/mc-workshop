#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 M3MEMonster/MC1.7.10-Localization 提取简体词条，生成内置词库 asset。

数据来源与合规（务必阅读）：
- 来源：M3MEMonster/MC1.7.10-Localization（GitHub，@M3MEMonster）
- 协议：CC BY-NC-SA 4.0（仓库 README 声明）
  https://creativecommons.org/licenses/by-nc-sa/4.0/
- 本表为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；
  本软件为免费非商业工具，未对数据收取任何费用。
- 若本软件改为商业用途，必须移除 assets/mc1710_builtin_glossary.json 并另行取得授权。
- 鸣谢：M3MEMonster 及该仓库全体译者。

合并策略（用户要求）：
- CFPA 词库（assets/cfpa_builtin_glossary.json）优先；
- 本脚本仅保留 CFPA 中没有的 key，作为 1.7.10 老整合包的补全层；
- 运行期优先级：用户词库 > MC1.7.10 补全 > CFPA > 基础内置。

用法：
  python scripts/gen_glossary_from_mc1710.py <repo_dir> [output.json]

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

# 与 CFPA 脚本一致的 key 清洗：只留字母数字下划线点，避免把带格式的 key 塞进词库
RE_KEY_OK = re.compile(r"^[A-Za-z0-9_.:\-]{1,120}$")


def clean_value(s: str) -> str:
    s = RE_FORMAT.sub("", s)
    s = RE_PH.sub("", s)
    s = RE_WS.sub(" ", s).strip()
    return s.strip(" .,:;!?，。！？：；、\"'").strip()


def parse_lang(path: str) -> dict:
    out = {}
    try:
        raw = open(path, encoding="utf-8-sig", errors="replace").read()
    except OSError:
        return out
    for line in raw.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, val = line.partition("=")
        key = key.strip()
        val = val.strip()
        if not RE_KEY_OK.match(key):
            continue
        if not val:
            continue
        out[key] = val
    return out


def main() -> None:
    if len(sys.argv) < 2:
        print("用法: gen_glossary_from_mc1710.py <repo_dir> [output.json]")
        sys.exit(1)
    repo = sys.argv[1].strip().strip('"').strip("'")
    out_path = (
        sys.argv[2].strip()
        if len(sys.argv) > 2
        else os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
            "assets", "mc1710_builtin_glossary.json",
        )
    )

    cfpa_path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                             "assets", "cfpa_builtin_glossary.json")
    cfpa_keys = set()
    if os.path.isfile(cfpa_path):
        cfpa_keys = set(json.load(open(cfpa_path, encoding="utf-8")).keys())
        print(f"[info] CFPA 词库 {len(cfpa_keys)} 个 key 作为过滤基准")

    lang_files = []
    for root, _dirs, files in os.walk(repo):
        for fn in files:
            if fn.lower().endswith(".lang"):
                lang_files.append(os.path.join(root, fn))
    print(f"[info] 发现 {len(lang_files)} 个 lang 文件")

    merged: dict = {}
    raw_total = 0
    for f in lang_files:
        for key, val in parse_lang(f).items():
            raw_total += 1
            if key in cfpa_keys:
                continue  # CFPA 已有，跳过
            cv = clean_value(val)
            if not cv or not RE_CN.search(cv):
                continue  # 无中文内容，跳过
            if RE_RESIDUE.search(cv):
                continue  # 残留占位符，跳过
            # 后写覆盖（同 key 多模组共用时取后一个，等价于并入时覆盖）
            merged[key] = cv

    os.makedirs(os.path.dirname(out_path), exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as fh:
        json.dump(merged, fh, ensure_ascii=False, separators=(",", ":"))
    print(f"[ok] 写入 {out_path}")
    print(f"     原始词条 {raw_total} -> 过滤 CFPA 已有 + 无中文/残渣后保留 {len(merged)} 条")


if __name__ == "__main__":
    main()
