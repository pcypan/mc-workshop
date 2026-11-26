/// 配置备份与导入：换机/重装时把用户资产完整搬走。
///
/// 与 [diagnostic_bundle] 一样，配置备份也**不含任何明文密钥**：
/// API Key 自 v2.7 起存放在系统凭据库，config.json 只有占位符。
/// 兜底脱敏会清掉老配置残留的明文 Key，因此备份包可安全分享/网盘同步。
/// 换机恢复后需在设置页重新填一次 API Key（凭据库不可跨机器迁移）。
///
/// 安全约束：
/// - 白名单精确挑文件，绝不整目录打包（数据目录里还有缓存、游戏、日志、
///   体积很大的词库历史快照）。
/// - 导入只接受 `config/<白名单文件名>`，拒绝任何路径穿越；先全量校验，
///   再备份所有将被覆盖的文件，最后才写入，避免失败时留下半套配置。
/// - 纯 Dart（dart:io / dart:convert + archive），便于单测。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import '../api_key_placeholder.dart' show kKeyPlaceholder;
import '../app_config.dart' show AppConfig, kAppVersionShort;
import '../zip_path_guard.dart' show safeZipEntryName;

/// 兜底脱敏：正常运行时 config.json 的 Key 字段已是占位符（Key 在系统
/// 凭据库）。这里再扫一遍，防止老版本残留的明文 Key 被意外打进备份包。
/// 非 config.json 原样返回；解析失败也原样返回，不阻断备份。
List<int> _scrubConfigBytes(String name, List<int> bytes) {
  if (name != 'config.json') return bytes;
  try {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) return bytes;
    var changed = false;
    for (final k in const [
      'openaiKey',
      'extraApiKeys',
      'verifyApiKey',
      'baiduSecret',
      'deeplKey',
    ]) {
      final v = decoded[k];
      if (v is String && v.isNotEmpty && v != kKeyPlaceholder) {
        decoded[k] = kKeyPlaceholder;
        changed = true;
      }
    }
    if (!changed) return bytes;
    return utf8.encode(jsonEncode(decoded));
  } catch (_) {
    return bytes;
  }
}

/// 会进入备份包的文件白名单。都是"用户设置/积累的资产"，不含可重建的中间态。
const List<String> kConfigBackupFiles = [
  'config.json', // 主配置：导出时经 _scrubConfigBytes 脱敏，API Key 不写入备份
  'glossary.json', // 用户词库
  'launcher.json', // 游戏目录与 Java 配置
  'translation_memory.json', // 翻译记忆库
  'stats.json', // 使用统计
];

/// 备份包内统一使用的路径前缀。
const String kConfigBackupPrefix = 'config/';

/// 这些文件导入前必须是合法的 JSON 对象，防止把配置改坏导致程序无法启动。
const Set<String> kConfigBackupJsonObjects = {
  'config.json',
  'glossary.json',
  'launcher.json',
  'translation_memory.json',
  'stats.json',
};

/// 单文件 / 整包体积上限，防止压缩炸弹。
const int kConfigBackupMaxFileBytes = 50 * 1024 * 1024;
const int kConfigBackupMaxTotalBytes = 120 * 1024 * 1024;

String _stamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}_'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

void _addText(Archive archive, String name, String content) {
  archive.addFile(
    ArchiveFile(name, 0, utf8.encode(content))
      ..lastModTime = DateTime.now().millisecondsSinceEpoch ~/ 1000,
  );
}

class ConfigBackupOptions {
  /// 输出目录，默认 `<dataDir>/backups`。
  final String? outputDir;

  /// 指定完整输出路径（界面「另存为」用）；给出时忽略输出目录与文件名规则。
  final String? outputPath;

  /// 固定时间戳（格式 `YYYYMMDD_HHMMSS`），仅测试注入用。
  final String? timestamp;

  const ConfigBackupOptions({this.outputDir, this.outputPath, this.timestamp});
}

class ConfigBackupResult {
  final bool ok;
  final String path;
  final String message;
  final List<String> files;
  final int sizeBytes;

  const ConfigBackupResult({
    required this.ok,
    required this.path,
    required this.message,
    this.files = const [],
    this.sizeBytes = 0,
  });
}

/// 生成一个完整配置备份 zip。
///
/// 失败返回 `ok=false` 而不抛异常，调用方按 [message] 提示用户即可。
ConfigBackupResult exportConfigBackup(
  AppConfig cfg, {
  ConfigBackupOptions options = const ConfigBackupOptions(),
}) {
  try {
    final stamp = options.timestamp ?? _stamp(DateTime.now());
    final outDir =
        options.outputDir ?? '${cfg.dataDir}${Platform.pathSeparator}backups';
    final path =
        options.outputPath ??
        '$outDir${Platform.pathSeparator}'
            'MC模组工坊_配置备份_$stamp.zip';
    Directory(File(path).parent.path).createSync(recursive: true);

    final archive = Archive();
    final included = <String>[];
    var total = 0;
    for (final name in kConfigBackupFiles) {
      final f = File('${cfg.dataDir}${Platform.pathSeparator}$name');
      if (!f.existsSync()) continue;
      final bytes = f.readAsBytesSync();
      if (bytes.isEmpty) continue;
      if (bytes.length > kConfigBackupMaxFileBytes) continue;
      total += bytes.length;
      if (total > kConfigBackupMaxTotalBytes) break;
      // config.json 兜底脱敏（清残留明文 Key），其余文件原样写入。
      final safeBytes = _scrubConfigBytes(name, bytes);
      archive.addFile(
        ArchiveFile('$kConfigBackupPrefix$name', safeBytes.length, safeBytes)
          ..lastModTime = DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      included.add(name);
    }
    if (included.isEmpty) {
      return const ConfigBackupResult(
        ok: false,
        path: '',
        message: '没有找到可备份的配置文件',
      );
    }

    _addText(
      archive,
      'README.txt',
      'MC 模组工坊 · 配置备份\n'
          '========================\n'
          '版本: v$kAppVersionShort\n'
          '生成时间: $stamp\n'
          '文件: ${included.join(', ')}\n\n'
          '本包已脱敏：API Key 存放在系统凭据库，不随本包迁移，\n'
          '因此可以在自己的设备间安全传输。换机恢复后请在设置页重新填入 API Key。\n'
          '恢复方式：设置 → 诊断与日志 → 导入配置备份。\n'
          '换机后如游戏目录/Java 路径失效，请到游戏中心重新指定。\n',
    );

    final bytes = ZipEncoder().encode(archive);
    if (bytes == null || bytes.isEmpty) {
      return const ConfigBackupResult(
        ok: false,
        path: '',
        message: '备份失败：压缩数据为空',
      );
    }
    final target = File(path);
    final tmp = File('$path.tmp');
    tmp.writeAsBytesSync(bytes);
    if (target.existsSync()) target.deleteSync();
    tmp.renameSync(path);

    return ConfigBackupResult(
      ok: true,
      path: path,
      message:
          '配置备份已生成（${included.length} 个文件，'
          '${(bytes.length / 1024).toStringAsFixed(0)} KB）',
      files: included,
      sizeBytes: bytes.length,
    );
  } catch (e) {
    return ConfigBackupResult(ok: false, path: '', message: '生成配置备份失败：$e');
  }
}

/// 备份包里的一条记录。
class ConfigBackupEntry {
  final String name;
  final int size;

  /// 当前数据目录里是否已有同名文件（导入会覆盖它）。
  final bool overwrites;

  const ConfigBackupEntry({
    required this.name,
    required this.size,
    required this.overwrites,
  });
}

class ConfigImportPreview {
  final bool ok;
  final String message;
  final List<ConfigBackupEntry> entries;

  const ConfigImportPreview({
    required this.ok,
    required this.message,
    this.entries = const [],
  });
}

/// 从 zip 里取白名单文件的安全名字；任何可疑路径都返回 null。
String? safeConfigBackupName(String raw) => safeZipEntryName(
      raw,
      prefix: kConfigBackupPrefix,
      allowedNames: kConfigBackupFiles.toSet(),
    );

/// 校验文件内容：白名单里声明为 JSON 对象的文件必须真的能解析成对象。
bool _validContent(String name, List<int> bytes) {
  if (!kConfigBackupJsonObjects.contains(name)) return true;
  try {
    return jsonDecode(utf8.decode(bytes)) is Map<String, dynamic>;
  } catch (_) {
    return false;
  }
}

/// 读取备份包内容供用户确认。不写任何文件。
ConfigImportPreview inspectConfigBackup(String zipPath, String dataDir) {
  try {
    final archive = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
    final entries = <ConfigBackupEntry>[];
    final seen = <String>{};
    int total = 0;
    for (final f in archive.files) {
      final name = safeConfigBackupName(f.name);
      if (name == null) continue;
      if (!seen.add(name)) continue;
      final raw = f.content;
      if (raw is! List<int> || raw.isEmpty) continue;
      final bytes = raw;
      if (bytes.length > kConfigBackupMaxFileBytes) {
        return ConfigImportPreview(
          ok: false,
          message: '备份包里的 $name 超过单文件体积上限，已拒绝导入',
        );
      }
      total += bytes.length;
      if (total > kConfigBackupMaxTotalBytes) {
        return const ConfigImportPreview(
          ok: false,
          message: '备份包总体积超过上限，已拒绝导入',
        );
      }
      if (!_validContent(name, bytes)) {
        return ConfigImportPreview(
          ok: false,
          message: '备份包里的 $name 不是合法的 JSON 对象，已拒绝导入',
        );
      }
      entries.add(
        ConfigBackupEntry(
          name: name,
          size: bytes.length,
          overwrites: File('$dataDir${Platform.pathSeparator}$name')
              .existsSync(),
        ),
      );
    }
    if (entries.isEmpty) {
      return const ConfigImportPreview(
        ok: false,
        message: '备份包里没有可识别的配置文件（需要 config/ 前缀）',
      );
    }
    return ConfigImportPreview(ok: true, message: '备份包可导入', entries: entries);
  } catch (e) {
    return ConfigImportPreview(ok: false, message: '读取备份包失败：$e');
  }
}

class ConfigImportResult {
  final bool ok;
  final String message;
  final List<String> files;

  /// 覆盖前生成的备份文件列表，出问题时可据此回退。
  final List<String> backups;

  const ConfigImportResult({
    required this.ok,
    required this.message,
    this.files = const [],
    this.backups = const [],
  });
}

/// 导入配置备份。
///
/// 三阶段：① 全量校验 → ② 备份所有将被覆盖的文件 → ③ 统一写入。
/// 任何阶段失败都不会破坏用户的现有文件（最多留下 `.before_import_*` 备份）。
/// 导入后不热更新内存配置，需重启生效，避免运行中状态错乱。
ConfigImportResult importConfigBackup(
  String zipPath,
  AppConfig cfg, {
  String? timestamp,
}) {
  try {
    final preview = inspectConfigBackup(zipPath, cfg.dataDir);
    if (!preview.ok) {
      return ConfigImportResult(ok: false, message: preview.message);
    }
    final stamp = timestamp ?? _stamp(DateTime.now());
    final archive = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());

    // ① 全量校验，收集待写内容。
    final pending = <String, List<int>>{};
    for (final f in archive.files) {
      final name = safeConfigBackupName(f.name);
      if (name == null) continue;
      final raw = f.content;
      if (raw is! List<int> || raw.isEmpty || pending.containsKey(name)) {
        continue;
      }
      pending[name] = raw;
    }
    if (pending.isEmpty) {
      return const ConfigImportResult(ok: false, message: '备份包里没有可导入的文件');
    }

    // ② 先把所有会被覆盖的文件备份好，同时记录「原本是否存在」用于回滚。
    final backups = <String>[];
    final backupOf = <String, String?>{};
    for (final name in pending.keys) {
      final target = File('${cfg.dataDir}${Platform.pathSeparator}$name');
      if (!target.existsSync()) {
        backupOf[name] = null; // 原本不存在，回滚时删除
        continue;
      }
      final bak = File('${target.path}.before_import_$stamp');
      bak.writeAsBytesSync(target.readAsBytesSync());
      backups.add(bak.path);
      backupOf[name] = bak.path;
    }

    // ③ 统一写入；任一步失败都回滚到导入前状态，绝不留半套配置。
    final written = <String>[];
    try {
      for (final entry in pending.entries) {
        final target = File(
          '${cfg.dataDir}${Platform.pathSeparator}${entry.key}',
        );
        final tmp = File('${target.path}.tmp');
        tmp.writeAsBytesSync(entry.value);
        if (target.existsSync()) target.deleteSync();
        tmp.renameSync(target.path);
        written.add(entry.key);
      }
    } catch (e) {
      // 回滚：已写入的文件逐一还原；原本不存在的删除。
      final rolledBack = <String>[];
      for (final name in written) {
        try {
          final target = File('${cfg.dataDir}${Platform.pathSeparator}$name');
          final bakPath = backupOf[name];
          if (bakPath == null) {
            if (target.existsSync()) target.deleteSync();
          } else {
            final bak = File(bakPath);
            if (bak.existsSync()) {
              target.writeAsBytesSync(bak.readAsBytesSync());
            }
          }
          rolledBack.add(name);
        } catch (_) {
          // 单个回滚失败不阻断其余；至少尽力恢复大部分文件。
        }
      }
      return ConfigImportResult(
        ok: false,
        message: '导入配置失败，已回滚 ${rolledBack.length}/${written.length} 个文件：$e'
            '\n原文件仍可从 .before_import_$stamp 备份恢复。',
        files: written,
        backups: backups,
      );
    }

    return ConfigImportResult(
      ok: true,
      message:
          '已恢复 ${written.length} 个配置文件'
          '${backups.isEmpty ? '' : '（原文件已备份为 .before_import_$stamp）'}'
          '。请重启程序使配置生效。',
      files: written,
      backups: backups,
    );
  } catch (e) {
    return ConfigImportResult(ok: false, message: '导入配置失败：$e');
  }
}
