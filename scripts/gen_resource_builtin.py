#!/usr/bin/env python3
"""把合并后的静态名称表固化为随软件分发的 Dart 内置数据。

用法：
    python scripts/gen_resource_builtin.py <合并后的 resource_names.json>

输出：
    lib/core/resource_names_builtin.dart

输入通常由两步生成：
    1. dart run scripts/merge_static_names.dart mcmod_names_import.json <目标 resource_names.json>
       （把内置 WikiEntries 与 MC百科全量爬取结果合并）
    2. 本脚本把该合并结果固化为 Dart 常量，随安装包分发给所有用户。

紧凑行格式（字段里若有 tab/换行会先换成空格，避免切分歧义）：
    key\\tenglish\\tchinese\\tslug\\tprojectId\\tsource

字段取舍：modId / originalSha1 在合并表里恒为空，省略；updatedAt 用 0，
运行时由 ModNameTable.put 填当前时间。source 保留原值（builtin / mcmod），
让来源优先级与在线查询、用户手动译名继续按既有规则协作。
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "lib" / "core" / "resource_names_builtin.dart"


def dart_literal(text: str) -> str:
    """把已拼好的原始文本转成 Dart 单引号字符串内容（只做一次转义）。"""
    return (
        text.replace("\\", "\\\\")
        .replace("'", "\\'")
        .replace("$", "\\$")
        .replace("\t", "\\t")
        .replace("\r", "")
        .replace("\n", "\\n")
    )


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: gen_resource_builtin.py <merged resource_names.json>", file=sys.stderr)
        return 2
    src = Path(sys.argv[1])
    if not src.is_file():
        print(f"not found: {src}", file=sys.stderr)
        return 2

    payload = json.loads(src.read_text(encoding="utf-8"))
    records = payload.get("records") if isinstance(payload, dict) else None
    if not isinstance(records, dict):
        print("格式错误：缺少 records 对象", file=sys.stderr)
        return 2

    lines = []
    for key, value in records.items():
        if not isinstance(value, dict) or not key:
            continue
        fields = [
            str(key),
            str(value.get("english") or ""),
            str(value.get("chinese") or ""),
            str(value.get("slug") or ""),
            str(value.get("projectId") or ""),
            str(value.get("source") or "builtin"),
        ]
        # 字段内部不允许出现分隔符，先清洗；此时先不做 Dart 转义。
        cleaned = [f.replace("\t", " ").replace("\n", " ").replace("\r", "") for f in fields]
        lines.append("\t".join(cleaned))

    lines.sort()
    header = """/// 内置资源名称对照表（PCL WikiEntries + MC百科全量爬取数据）。
///
/// 由合并后的 `resource_names.json` 通过 `scripts/gen_resource_builtin.py`
/// 固化生成，随软件分发，让新用户首次启动即拥有完整中文译名，无需再跑离线脚本。
/// 运行时首次导入到 `userdata/resource_names.json`，之后静态表只读。
/// 请勿手工编辑本文件。
///
/// 合规提示：MC百科对照数据来自 CC BY-NC-SA 4.0 资源，软件必须保持免费、
/// 非商业、同协议共享并署名；商用前需另行取得数据权利人授权。
library;

import 'mod_names.dart' show ModNameRecord, kModNameSourceBuiltin;

/// 每行格式：`key\\tenglish\\tchinese\\tslug\\tprojectId\\tsource`。
/// 解析见本文件的 [parseBuiltinResourceNames]。
const String kBuiltinResourceNamesRaw =
"""
    chunks = []
    for i in range(0, len(lines), 120):
        block = "\n".join(lines[i : i + 120]) + "\n"
        chunks.append("    '" + dart_literal(block) + "'")
    body = "\n".join(chunks) + ";\n"
    footer = r"""
/// 内置对照版本号。改动数据源或解析规则时 +1，触发已有用户重新导入补全数据。
/// 从 2 起（1 是旧版仅 WikiEntries 的版本号）。
const int kBuiltinResourceVersion = 2;

Map<String, ModNameRecord>? _parsedCache;

/// 解析内置对照数据，返回 `key → 记录` 的映射。
/// 纯字符串处理，不触碰文件系统；结果进程内缓存，调用方不得修改。
Map<String, ModNameRecord> parseBuiltinResourceNames() =>
    _parsedCache ??= _parseBuiltinResourceNames();

Map<String, ModNameRecord> _parseBuiltinResourceNames() {
  final out = <String, ModNameRecord>{};
  for (final line in kBuiltinResourceNamesRaw.split('\n')) {
    if (line.isEmpty) continue;
    final parts = line.split('\t');
    if (parts.length < 6) continue;
    final key = parts[0].trim();
    final chinese = parts[2].trim();
    if (key.isEmpty || chinese.isEmpty) continue;
    out[key] = ModNameRecord(
      english: parts[1].trim(),
      chinese: chinese,
      slug: parts[3].trim(),
      projectId: parts[4].trim(),
      source: parts[5].trim().isEmpty ? kModNameSourceBuiltin : parts[5].trim(),
    );
  }
  return out;
}
"""
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(header + body + footer, encoding="utf-8")
    print(f"entries: {len(lines)}  bytes: {OUT.stat().st_size}  -> {OUT}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
