#!/usr/bin/env python3
"""把 PCL 的 WikiEntries.txt 转成项目内置的 Dart 译名对照数据。

用法：
    python scripts/gen_wiki_entries.py <WikiEntries.txt 路径>

输出：
    lib/core/wiki_entries_builtin.dart

源文件格式（每行一个条目，别名用 ¨ 分隔）：
    cfSlug@mrSlug|中文名 (English Name)
    slug|中文名*
末行是 PCL 自用的热度编码数据（无 |），会被忽略。
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "lib" / "core" / "wiki_entries_builtin.dart"

_NAME_RE = re.compile(r"^(.*?)\(([^()]*)\)")
_CJK = re.compile(r"[\u3400-\u9fff]")


def parse_entry(name: str) -> tuple[str, str]:
    """把显示名拆成 (中文名, 英文名)；`*` 结尾表示没有英文名。"""
    text = name.strip().rstrip("*").strip()
    m = _NAME_RE.match(text)
    if m:
        chinese = m.group(1).strip().rstrip("*").strip()
        english = m.group(2).strip()
    else:
        chinese, english = text, ""
    # 没有汉字的一律不要：英文名本身不需要翻译。
    if not _CJK.search(chinese) or chinese in {"*", "-"}:
        return "", ""
    return chinese, english


def dart_escape(s: str) -> str:
    return (
        s.replace("\\", "\\\\")
        .replace("'", "\\'")
        .replace("$", "\\$")
        .replace("\r", "")
        .replace("\n", "\\n")
    )


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: gen_wiki_entries.py <WikiEntries.txt>", file=sys.stderr)
        return 2
    src = Path(sys.argv[1])
    if not src.is_file():
        print(f"not found: {src}", file=sys.stderr)
        return 2

    # slug -> (中文, 英文)；同一 slug 保留第一条有中文的记录。
    records: dict[str, tuple[str, str]] = {}
    for line in src.read_text(encoding="utf-8").splitlines():
        if "|" not in line:
            continue  # 末行热度数据 / 无译名条目
        for segment in line.split("\xa8"):
            if "|" not in segment:
                continue
            raw_slug, raw_name = segment.split("|", 1)
            chinese, english = parse_entry(raw_name)
            if not chinese:
                continue
            slugs = [s.strip().lower() for s in raw_slug.split("@") if s.strip()]
            for slug in slugs:
                if slug not in records:
                    records[slug] = (chinese, english)

    ordered = sorted(records.items())
    lines = [f"{slug}|{zh}|{en}" for slug, (zh, en) in ordered]

    header = """/// 内置 Mod 中文译名对照表（离线可用）。
///
/// 数据来源：PCL2 项目公开分发的 `WikiEntries.txt` 中的 slug ↔ 中文名对照
/// （原始条目来自 MC百科）。这里只保留纯对照字段：slug、中文名、英文名；
/// PCL 自带的热度编码、别名权重等运行时数据一律不导入。
/// 生成脚本：`scripts/gen_wiki_entries.py`，请勿手工编辑本文件。
///
/// 合规提示：该对照数据仅用于检索归一化与名称显示，软件必须保持免费、
/// 非商业；商用前需另行取得数据权利人授权。
library;

import 'mod_names.dart'
    show ModNameRecord, kModNameSourceBuiltin;

/// 每行格式：`slug|中文名|英文名`（英文名可为空）。
/// 解析见本文件的 [parseBuiltinWikiEntries]。
const String kWikiEntriesRaw =
"""
    # 分块拼接，避免生成超长单行字面量。
    chunks = []
    for i in range(0, len(lines), 120):
        block = "\n".join(lines[i : i + 120]) + "\n"
        chunks.append("    '" + dart_escape(block) + "'")
    # Dart 相邻字符串字面量会自动拼接，不用 '+'（避免 lint 告警）。
    body = "\n".join(chunks) + ";\n"
    footer = """

/// 内置对照版本号。改动数据源或解析规则时 +1，触发已有用户重新导入。
const int kBuiltinWikiVersion = 1;

Map<String, ModNameRecord>? _parsedCache;

/// 解析 [kWikiEntriesRaw]，返回 `wiki:<slug> → 记录` 的映射。
///
/// 只做纯字符串处理，不触碰文件系统，便于单测与 isolate 调用。
/// 解析结果进程内缓存；返回的表只读，调用方不得修改。
Map<String, ModNameRecord> parseBuiltinWikiEntries() =>
    _parsedCache ??= _parseBuiltinWikiEntries();

Map<String, ModNameRecord> _parseBuiltinWikiEntries() {
  final out = <String, ModNameRecord>{};
  for (final line in kWikiEntriesRaw.split('\\n')) {
    if (line.isEmpty) continue;
    final parts = line.split('|');
    if (parts.length < 2) continue;
    final slug = parts[0].trim().toLowerCase();
    final chinese = parts[1].trim();
    final english = parts.length > 2 ? parts.sublist(2).join('|').trim() : '';
    if (slug.isEmpty || chinese.isEmpty) continue;
    out['wiki:$slug'] = ModNameRecord(
      english: english,
      chinese: chinese,
      slug: slug,
      source: kModNameSourceBuiltin,
    );
  }
  return out;
}
"""
    full = header + body + footer
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(full, encoding="utf-8")
    print(f"entries: {len(ordered)}  bytes: {OUT.stat().st_size}  -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
