/// 一键诊断包：把排障所需的信息打成 zip，供用户反馈问题时直接发送。
///
/// 设计原则：
/// - 只收集排障真正需要的内容，且**必须先脱敏**：API Key / 密钥 / 邮箱
///   一律替换为占位符，绝不允许原样进入 zip（见 [sanitizeConfigForDiagnostic]）。
/// - 纯 Dart（dart:io / dart:convert + archive），不依赖 Flutter，便于单测。
/// - 所有外部输入（时间、目录、日志行）都可注入，测试不依赖真实机器状态。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import '../../launcher/instance.dart' show InstanceInfo, scanInstances;
import '../app_config.dart' show AppConfig, kAppVersionShort;
import '../install_integrity.dart' show kInstallWarnings;

/// 需要从诊断包中抹掉的敏感配置键（config.json 里的扁平键）。
/// 另有一批键按小写后缀匹配（key / secret / token），双重保险。
const Set<String> kDiagnosticSecretKeys = {
  'openaiKey',
  'extraApiKeys',
  'verifyApiKey',
  'baiduAppid',
  'baiduSecret',
  'deeplKey',
  'myMemoryEmail',
};

/// 脱敏后的占位符。
const String kDiagnosticRedacted = '(已隐藏)';

/// 把 config.json 解析出的 map 脱敏，返回可直接 jsonEncode 的新 map。
///
/// 命中规则：显式敏感键，或键名小写以 key/secret/token 结尾；空值保持空串
/// （空值本身不敏感，且有助于判断用户是否配置过该项）。
Map<String, dynamic> sanitizeConfigForDiagnostic(Map<String, dynamic> raw) {
  final out = <String, dynamic>{};
  for (final entry in raw.entries) {
    final k = entry.key;
    final lower = k.toLowerCase();
    final sensitive = kDiagnosticSecretKeys.contains(k) ||
        lower.endsWith('key') ||
        lower.endsWith('secret') ||
        lower.endsWith('token');
    final v = entry.value;
    if (!sensitive) {
      out[k] = v;
      continue;
    }
    if (v is String && v.isEmpty) {
      out[k] = '';
    } else if (v == null) {
      out[k] = null;
    } else {
      out[k] = kDiagnosticRedacted;
    }
  }
  return out;
}

class DiagnosticBundleOptions {
  /// 输出目录，默认 `<dataDir>/diagnostics`。
  final String? outputDir;

  /// 运行日志最近若干行（由主页面传入），可为空。
  final List<String> recentLog;

  /// 最多附带的崩溃日志文件数，默认 3。
  final int maxCrashLogs;

  /// 固定时间戳（格式 `YYYYMMDD_HHMMSS`），仅测试注入用。
  final String? timestamp;

  /// 显式的游戏目录；为空时从 launcher.json 读取。
  final String? minecraftDir;

  const DiagnosticBundleOptions({
    this.outputDir,
    this.recentLog = const [],
    this.maxCrashLogs = 3,
    this.timestamp,
    this.minecraftDir,
  });
}

class DiagnosticBundleResult {
  final bool ok;
  final String path;
  final String message;
  final int fileCount;
  final int sizeBytes;

  const DiagnosticBundleResult({
    required this.ok,
    required this.path,
    required this.message,
    this.fileCount = 0,
    this.sizeBytes = 0,
  });
}

String _stamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}_'
      '${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

void _addText(Archive archive, String name, String content) {
  archive.addFile(
    ArchiveFile.bytes(name, utf8.encode(content))
      ..lastModTime = DateTime.now().millisecondsSinceEpoch ~/ 1000,
  );
}

/// 读取 config.json 并脱敏；文件不存在或损坏时给出说明文本而非抛错。
String _configSection(AppConfig cfg) {
  final f = File(cfg.configPath);
  if (!f.existsSync()) return '{\n  "(说明)": "尚无 config.json"\n}';
  try {
    final decoded = jsonDecode(f.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      return '{\n  "(说明)": "config.json 顶层不是对象，已跳过"\n}';
    }
    return const JsonEncoder.withIndent('  ').convert(
      sanitizeConfigForDiagnostic(decoded),
    );
  } catch (e) {
    return '{\n  "(说明)": "config.json 解析失败：$e"\n}';
  }
}

/// 从 launcher.json 读取 minecraftDir（只读，不写回）。
String _readMinecraftDir(String dataDir) {
  try {
    final f = File('$dataDir${Platform.pathSeparator}launcher.json');
    if (!f.existsSync()) return '';
    final j = jsonDecode(f.readAsStringSync());
    if (j is Map) return (j['minecraftDir'] as String?) ?? '';
  } catch (_) {}
  return '';
}

String _instancesSection(String minecraftDir) {
  if (minecraftDir.isEmpty || !Directory(minecraftDir).existsSync()) {
    return '(未设置有效的 Minecraft 游戏目录，未收集实例信息)';
  }
  List<InstanceInfo> instances;
  try {
    instances = scanInstances(minecraftDir);
  } catch (e) {
    return '(扫描实例失败：$e)';
  }
  if (instances.isEmpty) return '(没有发现已安装的实例)';
  final b = StringBuffer()
    ..writeln('共 ${instances.length} 个实例：')
    ..writeln('实例 ID | 游戏版本 | 加载器 | 已启用 Mod | 已禁用 Mod');
  for (final i in instances) {
    b.writeln(
      '${i.id} | ${i.mcVersion} | ${i.loader}${i.loaderVersion.isEmpty ? '' : ' ${i.loaderVersion}'}'
      ' | ${i.modsEnabled} | ${i.modsDisabled}',
    );
  }
  return b.toString();
}

String _modsSection(String minecraftDir) {
  if (minecraftDir.isEmpty) return '(未设置游戏目录)';
  final modsDir = Directory('$minecraftDir${Platform.pathSeparator}mods');
  if (!modsDir.existsSync()) return '(没有 mods 目录)';
  try {
    final names = modsDir
        .listSync()
        .whereType<File>()
        .map((f) => f.path.split(Platform.pathSeparator).last)
        .where((n) => n.toLowerCase().endsWith('.jar') ||
            n.toLowerCase().endsWith('.disabled'))
        .toList()
      ..sort();
    if (names.isEmpty) return '(mods 目录为空)';
    final b = StringBuffer()..writeln('共 ${names.length} 个 jar：');
    for (final n in names.take(200)) {
      b.writeln(n);
    }
    if (names.length > 200) b.writeln('… 其余 ${names.length - 200} 个已省略');
    return b.toString();
  } catch (e) {
    return '(读取 mods 目录失败：$e)';
  }
}

/// 生成诊断包 zip，返回落盘结果与文件路径。
///
/// 生成失败返回 [DiagnosticBundleResult] 的 `ok=false`，不抛异常，
/// 调用方据 message 提示用户即可。
DiagnosticBundleResult buildDiagnosticBundle(
  AppConfig cfg, {
  DiagnosticBundleOptions options = const DiagnosticBundleOptions(),
}) {
  try {
    final stamp = options.timestamp ?? _stamp(DateTime.now());
    final outDir = options.outputDir ??
        '${cfg.dataDir}${Platform.pathSeparator}diagnostics';
    Directory(outDir).createSync(recursive: true);
    final path = '$outDir${Platform.pathSeparator}'
        'MC汉化启动器_诊断包_$stamp.zip';

    final mcDir = options.minecraftDir ?? _readMinecraftDir(cfg.dataDir);
    final archive = Archive();
    _addText(
      archive,
      'README.txt',
      'MC 汉化启动器 · 诊断包\n'
      '========================\n'
      '生成时间: $stamp\n'
      '本包用于反馈问题时提供给开发者。\n'
      '- config.json 中的 API Key / 密钥 / 邮箱已脱敏为 "$kDiagnosticRedacted"。\n'
      '- 崩溃日志取最近 ${options.maxCrashLogs} 份；运行日志取最近 ${options.recentLog.length} 行。\n'
      '- 实例与 Mod 清单仅含文件名，不含存档内容。\n'
      '如发现任何未脱敏的私人信息，请在发送前手动删除对应文件。\n',
    );
    _addText(
      archive,
      'environment.txt',
      '===== 运行环境 =====\n'
      '程序版本: v$kAppVersionShort\n'
      '生成时间: $stamp\n'
      '操作系统: ${Platform.operatingSystem} ${Platform.operatingSystemVersion}\n'
      '数据目录: ${cfg.dataDir}\n'
      '游戏目录: ${mcDir.isEmpty ? '(未设置)' : mcDir}\n'
      '翻译后端: ${cfg.backend.name}\n'
      '当前崩溃日志: ${_currentCrashLogName(cfg)}\n'
      // 启动自检的「不一致但未拦」条目。写进诊断包而不是弹窗，用户无感，
      // 但排查闪退时能立刻确认「当时 exe 与 data 标记对不对得上」。
      '${kInstallWarnings.isEmpty ? '' : '安装自检提示:\n${kInstallWarnings.map((w) => '  - $w').join('\n')}\n'}',
    );
    _addText(archive, 'config_脱敏.json', _configSection(cfg));
    _addText(archive, 'instances.txt', _instancesSection(mcDir));
    _addText(archive, 'mods.txt', _modsSection(mcDir));
    if (options.recentLog.isNotEmpty) {
      _addText(archive, 'recent_log.txt', options.recentLog.join('\n'));
    }
    // 翻译诊断三件套：失败条目 / 结构化日志 / 任务进度快照。
    // 只在文件存在时附带，老用户与测试环境的行为不变。
    _addFileIfExists(
      archive,
      '${cfg.dataDir}${Platform.pathSeparator}failed_translations.json',
      'failed_translations.json',
    );
    _addFileIfExists(
      archive,
      '${cfg.dataDir}${Platform.pathSeparator}translate_log.jsonl',
      'translate_log.jsonl',
    );
    _addFileIfExists(
      archive,
      '${cfg.dataDir}${Platform.pathSeparator}task_progress.json',
      'task_progress.json',
    );

    final logDir = Directory('${cfg.dataDir}${Platform.pathSeparator}logs');
    var crashCount = 0;
    if (logDir.existsSync()) {
      final logs = logDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.txt'))
          .toList()
        ..sort((a, b) =>
            b.statSync().modified.compareTo(a.statSync().modified));
      for (final f in logs.take(options.maxCrashLogs)) {
        try {
          _addText(
            archive,
            'crash_logs/${f.path.split(Platform.pathSeparator).last}',
            f.readAsStringSync(),
          );
          crashCount++;
        } catch (_) {}
      }
    }

    final bytes = ZipEncoder().encode(archive);
    if (bytes.isEmpty) {
      return DiagnosticBundleResult(
        ok: false,
        path: '',
        message: '打包失败：压缩数据为空',
      );
    }
    final target = File(path);
    final tmp = File('$path.tmp');
    tmp.writeAsBytesSync(bytes);
    if (target.existsSync()) target.deleteSync();
    tmp.renameSync(path);

    return DiagnosticBundleResult(
      ok: true,
      path: path,
      message: '诊断包已生成：${target.path.split(Platform.pathSeparator).last}'
          '（${archive.files.length} 个文件，含 $crashCount 份崩溃日志）',
      fileCount: archive.files.length,
      sizeBytes: bytes.length,
    );
  } catch (e) {
    return DiagnosticBundleResult(
      ok: false,
      path: '',
      message: '生成诊断包失败：$e',
    );
  }
}

void _addFileIfExists(Archive archive, String sourcePath, String archiveName) {
  try {
    final f = File(sourcePath);
    if (!f.existsSync()) return;
    _addText(archive, archiveName, f.readAsStringSync());
  } catch (_) {}
}

String _currentCrashLogName(AppConfig cfg) {
  try {
    final dir = Directory('${cfg.dataDir}${Platform.pathSeparator}logs');
    if (!dir.existsSync()) return '(无)';
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.txt'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    return files.isEmpty
        ? '(无)'
        : files.first.path.split(Platform.pathSeparator).last;
  } catch (_) {
    return '(无)';
  }
}
