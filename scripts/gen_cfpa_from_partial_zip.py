#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从「下载不完整但已包含全部 lang 条目」的 GitHub 源包 zip 中提取并生成内置词库。

GitHub 源包 zip 的中央目录在尾部；若网络中断导致尾部缺失，zipfile 无法打开，
但前面已下载的 local file header + 压缩数据是完整的。本脚本扫描 local header
恢复出所有完整的 en_us.lang / zh_cn.lang，按 key 配对生成 {英文: 中文} 词库。

用法：
  python scripts/gen_cfpa_from_partial_zip.py <partial.zip> [output.dart]

生成结果写 lib/core/cfpa_builtin_glossary.dart，与 gen_cfpa_builtin.py 格式一致。
"""

import os
import re
import struct
import sys
import zlib
from collections import Counter, defaultdict

SOURCE_COMMIT = "80ab947d2d5818fa1f70c90532903ea3c6e97648"
SOURCE_DATE = "2026-11-12"

RE_FORMAT = re.compile(r"[§&][0-9a-fA-Fk-orK-OR]")
RE_PH = re.compile(
    r"%\d+\$?[sdf]|%[sdf]|%,\d+|\{\d+\}|\$\{[^}]+\}|\$[A-Za-z_]+\$|<[^>]{1,20}>"
)
RE_WS = re.compile(r"\s+")
RE_CN = re.compile(r"[\u4e00-\u9fff]")
# 仍残留占位符/格式符的词条直接丢弃，不进词库
RE_RESIDUE = re.compile(r"[§&][0-9a-fA-Fk-orK-OR]|%|\$\{|<\w+>|\*\*")


def clean(s):
    s = RE_FORMAT.sub("", s)
    s = RE_PH.sub("", s)
    s = RE_WS.sub(" ", s).strip()
    return s.strip(" .,:;!?，。！？：；、\"'").strip()


# 只保留「名称型」词条：方块/物品/附魔/流体/实体/材料/itemGroup 等。
# 这些 key 的 value 是短名称，适合做翻译预填词库；gui/tooltip/advancements
# 等 key 的 value 多为句子，会污染词库，故排除。
NAME_KEY_PREFIXES = (
    "tile.",
    "item.",
    "enchantment.",
    "fluid.",
    "entity.",
    "block.",
    "metaitem.",
    "material.",
    "itemGroup.",
)


def acceptable(en, zh, key=""):
    if key and not key.startswith(NAME_KEY_PREFIXES):
        return False
    if not en or not zh or en == zh:
        return False
    if len(en) > 40 or len(zh) > 20:
        return False
    # 英文词数 > 4 基本是句子/提示语，不是词条
    if len(en.split()) > 4:
        return False
    # 残留占位符/格式符/中文里夹英文缩写，丢弃
    if RE_RESIDUE.search(en) or RE_RESIDUE.search(zh):
        return False
    # 中文值应主要是汉字，夹带大量拉丁字母的多半是残句
    if len(re.findall(r"[A-Za-z]", zh)) > len(zh) / 2:
        return False
    if not RE_CN.search(zh):
        return False
    if not re.search(r"[A-Za-z\u4e00-\u9fff]", en):
        return False
    return True


def parse_lang(blob):
    try:
        # zip deflate 条目是 raw deflate，必须用 wbits=-15
        text = zlib.decompress(blob, -15).decode("utf-8", "replace")
    except Exception:
        return {}
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k, v = k.strip(), v.strip()
        if k and v:
            out[k] = v
    return out


def scan_zip(data):
    """扫描 local file header，返回 {path: raw_compressed_blob}。"""
    sig = b"PK\x03\x04"
    files = {}
    pos = 0
    count = 0
    while True:
        i = data.find(sig, pos)
        if i < 0:
            break
        try:
            method = struct.unpack_from("<H", data, i + 8)[0]
            csize = struct.unpack_from("<I", data, i + 18)[0]
            nlen, elen = struct.unpack_from("<HH", data, i + 26)
            name = data[i + 30 : i + 30 + nlen].decode("utf-8", "replace")
            ds = i + 30 + nlen + elen
            de = ds + csize
            if de > len(data):
                break  # 最后一个文件不完整
            if name.endswith(("en_us.lang", "zh_cn.lang")) and method == 8:
                files[name] = data[ds:de]
            pos = de
            count += 1
        except Exception:
            break
    return files, count


def dart_escape(s):
    return (
        s.replace("\\", "\\\\")
        .replace("'", "\\'")
        .replace("\n", "\\n")
        .replace("\r", "")
    )


def main():
    if len(sys.argv) < 2:
        print("usage: gen_cfpa_from_partial_zip.py <partial.zip> [output.dart]")
        sys.exit(2)
    zip_path = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else "lib/core/cfpa_builtin_glossary.dart"

    data = open(zip_path, "rb").read()
    files, count = scan_zip(data)
    print(f"local headers scanned: {count}")
    print(f"lang files recovered: {len(files)}")

    votes = defaultdict(Counter)
    pairs = 0
    for name, blob in files.items():
        if not name.endswith("zh_cn.lang"):
            continue
        en_name = name[: -len("zh_cn.lang")] + "en_us.lang"
        if en_name not in files:
            continue
        en_map = parse_lang(files[en_name])
        zh_map = parse_lang(blob)
        pairs += 1
        for k, en_raw in en_map.items():
            zh_raw = zh_map.get(k)
            if zh_raw is None:
                continue
            en, zh = clean(en_raw), clean(zh_raw)
            if acceptable(en, zh, k):
                votes[en][zh] += 1

    glossary = {}
    for en, counter in votes.items():
        glossary[en] = sorted(
            counter.items(), key=lambda kv: (-kv[1], len(kv[0]), kv[0])
        )[0][0]

    lines = [
        "/// CFPA 社区标准译名内置词库（随软件分发，开箱即用）。",
        "///",
        "/// 数据来源与合规（务必阅读）：",
        "/// - 来源：CFPAOrg/Minecraft-Mod-Language-Package",
        f"/// - 来源 commit：{SOURCE_COMMIT}（{SOURCE_DATE}）",
        "/// - 协议：CC BY-NC-SA 4.0",
        "///   https://creativecommons.org/licenses/by-nc-sa/4.0/",
        "/// - 本文件为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；",
        "///   本软件为免费非商业工具，未对数据收取任何费用。",
        "/// - 若本软件改为商业用途，必须移除本文件或另行取得 CFPA 授权。",
        "/// - 鸣谢：CFPA 项目全体译者与贡献者。",
        f"/// - 词条数：{len(glossary)}（由 scripts/gen_cfpa_from_partial_zip.py 从 {pairs} 组语言文件生成）",
        "///",
        "/// 合并优先级：基础内置词库 → 本表 → 用户词库（用户词库最高）。",
        "library;",
        "",
        "const Map<String, String> cfpaBuiltinGlossary = {",
    ]
    for en in sorted(glossary.keys(), key=lambda s: (s.lower(), s)):
        lines.append(f"  '{dart_escape(en)}': '{dart_escape(glossary[en])}',")
    lines.append("};")
    lines.append("")

    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    with open(out, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))

    print(f"en/zh lang pairs: {pairs}")
    print(f"final glossary entries: {len(glossary)}")
    print(f"output: {out} ({os.path.getsize(out)/1024:.1f} KB)")
    print("--- sample ---")
    for k in sorted(glossary.keys())[:12]:
        print(f"  {k!r} = {glossary[k]!r}")


if __name__ == "__main__":
    main()
