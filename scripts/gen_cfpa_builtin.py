#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 CFPA 仓库源码生成「内置标准词库」Dart 文件（可复现）。

数据来源：CFPAOrg/Minecraft-Mod-Language-Package
协议：CC BY-NC-SA 4.0（https://creativecommons.org/licenses/by-nc-sa/4.0/）
唯一来源 commit：见 SOURCE_COMMIT。生成时把该值写进 Dart 文件头便于溯源。

用法：
  python scripts/gen_cfpa_builtin.py <解压后的 CFPA 仓库根目录> [输出 dart 路径]

处理逻辑：
  遍历 projects/assets/**/lang/{en_us,zh_cn}.lang，按 key 配对「英文原文→中文」。
  精炼：去掉注释/格式符/占位符，丢弃过长句（不适合做词库）、无中文、英中相同的条目。
  去重：同一英文原文多个译名时，取出现次数最多者（标准译名通常是共识）；平局取最短。
  输出：const Map<String, String> cfpaBuiltinGlossary = {...}。

注意：本脚本只做数据转换，词条版权归 CFPA 社区，使用时必须遵守署名/非商业/相同方式共享。
"""

import os
import re
import sys
from collections import Counter, defaultdict

SOURCE_COMMIT = "80ab947d2d5818fa1f70c90532903ea3c6e97648"
SOURCE_DATE = "2026-11-12"
SOURCE_URL = "https://github.com/CFPAOrg/Minecraft-Mod-Language-Package"

# 语言文件里的占位符 / 格式符，清理掉避免污染词库
RE_FORMAT = re.compile(r"§.")
RE_PLACEHOLDER = re.compile(
    r"%\d+\$?[sdf]|%[sdf]|\{\d+\}|\$\{[^}]+\}|<[^>]{1,20}>"
)
RE_WS = re.compile(r"\s+")
RE_CN = re.compile(r"[\u4e00-\u9fff]")

# 超过这个长度的英文/中文视为句子而非词条，不进词库
MAX_EN_LEN = 80
MAX_ZH_LEN = 60


def parse_lang(path):
    """解析 .lang：返回 {key: value}；跳过注释与空行。"""
    out = {}
    try:
        with open(path, "r", encoding="utf-8-sig", errors="replace") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                k = k.strip()
                v = v.strip()
                if k and v:
                    out[k] = v
    except OSError:
        pass
    return out


def clean(s):
    s = RE_FORMAT.sub("", s)
    s = RE_PLACEHOLDER.sub("", s)
    s = RE_WS.sub(" ", s).strip()
    # 去掉首尾标点残留
    s = s.strip(" .,:;!?，。！？：；、")
    return s.strip()


def acceptable(en, zh):
    if not en or not zh or en == zh:
        return False
    if len(en) > MAX_EN_LEN or len(zh) > MAX_ZH_LEN:
        return False
    if not RE_CN.search(zh):
        return False
    if not RE_CN.search(en) and not re.search(r"[A-Za-z]", en):
        return False
    # 纯数字/纯符号不算词条
    if not re.search(r"[A-Za-z\u4e00-\u9fff]", en):
        return False
    return True


def collect(root):
    """遍历仓库，返回按英文归集的中文译名计数。"""
    assets = os.path.join(root, "projects", "assets")
    zh_votes = defaultdict(Counter)
    paired = 0
    files = 0
    for dirpath, _dirs, names in os.walk(assets):
        name_set = set(names)
        if "en_us.lang" not in name_set or "zh_cn.lang" not in name_set:
            continue
        files += 1
        en_map = parse_lang(os.path.join(dirpath, "en_us.lang"))
        zh_map = parse_lang(os.path.join(dirpath, "zh_cn.lang"))
        for key, en_raw in en_map.items():
            zh_raw = zh_map.get(key)
            if zh_raw is None:
                continue
            paired += 1
            en = clean(en_raw)
            zh = clean(zh_raw)
            if not acceptable(en, zh):
                continue
            zh_votes[en][zh] += 1
    return zh_votes, files, paired


def dart_escape(s):
    return (
        s.replace("\\", "\\\\")
        .replace("'", "\\'")
        .replace("\n", "\\n")
        .replace("\r", "")
    )


def main():
    if len(sys.argv) < 2:
        print("usage: gen_cfpa_builtin.py <cfpa-repo-root> [output.dart]")
        sys.exit(2)
    root = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else "lib/core/cfpa_builtin_glossary.dart"

    votes, files, paired = collect(root)
    # 同一英文取票数最高；平局取最短（更可能是标准短译名）
    glossary = {}
    for en, counter in votes.items():
        best = sorted(counter.items(), key=lambda kv: (-kv[1], len(kv[0]), kv[0]))[0][0]
        glossary[en] = best

    lines = []
    lines.append("/// CFPA 社区标准译名内置词库（随软件分发，开箱即用）。")
    lines.append("///")
    lines.append("/// 数据来源与合规（务必阅读）：")
    lines.append("/// - 来源：CFPAOrg/Minecraft-Mod-Language-Package")
    lines.append(f"/// - 来源 commit：{SOURCE_COMMIT}（{SOURCE_DATE}）")
    lines.append("/// - 协议：CC BY-NC-SA 4.0")
    lines.append("///   https://creativecommons.org/licenses/by-nc-sa/4.0/")
    lines.append("/// - 本文件为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；")
    lines.append("///   本软件为免费非商业工具，未对数据收取任何费用。")
    lines.append("/// - 若本软件改为商业用途，必须移除本文件或另行取得 CFPA 授权。")
    lines.append("/// - 鸣谢：CFPA 项目全体译者与贡献者。")
    lines.append(f"/// - 词条数：{len(glossary)}（由 scripts/gen_cfpa_builtin.py 从 {files} 组语言文件生成）")
    lines.append("///")
    lines.append("/// 合并优先级：基础内置词库 → 本表 → 用户词库（用户词库最高）。")
    lines.append("library;")
    lines.append("")
    lines.append("const Map<String, String> cfpaBuiltinGlossary = {")
    for en in sorted(glossary.keys(), key=lambda s: (s.lower(), s)):
        lines.append(f"  '{dart_escape(en)}': '{dart_escape(glossary[en])}',")
    lines.append("};")
    lines.append("")

    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))

    size_kb = os.path.getsize(out) / 1024
    print(f"lang file pairs: {files}")
    print(f"en/zh key pairs: {paired}")
    print(f"final glossary entries: {len(glossary)}")
    print(f"output: {out} ({size_kb:.1f} KB)")


if __name__ == "__main__":
    main()
