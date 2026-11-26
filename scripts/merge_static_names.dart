/// 离线合并静态名称表 `resource_names.json`。
///
/// 静态表运行期只读，所有写入都在这个离线工具里完成。合并来源：
///   1. 内置 PCL WikiEntries（source=builtin，优先级最低）
///   2. MC百科爬取结果 `mcmod_names_import.json`（source=mcmod，优先级更高）
///
/// 合并规则完全复用 [ModNameTable.put]：中文按 user > mcmod > modrinth >
/// builtin 覆盖，身份字段只补空不抹掉；目标文件里已有的 user 来源记录受保护。
/// 同时写入 builtinWiki 版本号，避免软件下次启动又重导一遍内置数据。
///
/// 用法（需先关闭软件，避免运行期写入冲突）：
///   dart run scripts/merge_static_names.dart \
///       mcmod_names_import.json "D:/MC 模组工坊/userdata/resource_names.json"
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/wiki_entries_builtin.dart';

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln(
      '用法: dart run scripts/merge_static_names.dart <爬取JSON> <目标resource_names.json>',
    );
    exitCode = 2;
    return;
  }
  final importPath = args[0];
  final targetPath = args[1];

  final importFile = File(importPath);
  if (!importFile.existsSync()) {
    stderr.writeln('爬取结果不存在: $importPath');
    exitCode = 2;
    return;
  }

  // 目标不存在时 load 返回空表；已存在则保留其中所有记录（含 user 来源）。
  final table = ModNameTable.load(targetPath);
  final before = table.length;

  // ① 内置 WikiEntries 先写（低优先级，爬取数据随后覆盖中文）。
  var builtinAdded = 0;
  for (final entry in parseBuiltinWikiEntries().entries) {
    if (table.put(entry.key, entry.value)) builtinAdded++;
  }
  table.markBuiltinImported(kBuiltinWikiVersion);

  // ② MC百科爬取结果后写（mcmod > builtin）。
  final payload = jsonDecode(importFile.readAsStringSync());
  final rawRecords = payload is Map ? payload['records'] : null;
  if (rawRecords is! Map) {
    stderr.writeln('爬取结果格式错误：缺少 records 对象');
    exitCode = 2;
    return;
  }
  var crawlApplied = 0;
  for (final entry in rawRecords.entries) {
    final key = '${entry.key}';
    final value = entry.value;
    if (key.isEmpty || value is! Map) continue;
    if (table.put(
      key,
      ModNameRecord.fromJson(Map<String, dynamic>.from(value)),
    )) {
      crawlApplied++;
    }
  }

  // ③ 原子写出（先 .tmp 再 rename），格式与软件 toJson 完全一致。
  final out = File(targetPath);
  if (!out.parent.existsSync()) out.parent.createSync(recursive: true);
  final tmp = File('$targetPath.tmp');
  tmp.writeAsStringSync(jsonEncode(table.toJson()));
  if (out.existsSync()) out.deleteSync();
  tmp.renameSync(targetPath);

  stdout.writeln('合并完成: $targetPath');
  stdout.writeln(
    '记录数 $before → ${table.length}；内置新增 $builtinAdded，爬取应用 $crawlApplied；'
    'builtinWiki=$kBuiltinWikiVersion',
  );
}
