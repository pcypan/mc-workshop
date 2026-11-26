/// Mod 身份锁定服务：在翻译前（原版哈希仍有效时）批量反查项目身份并落表。
///
/// 流程：算原版 SHA1 → 批量查 Modrinth（project id + 英文 title）→ 用英文
/// title 反查 MC百科中文 → 按文件名写入 resource_names.json。翻译后哈希失效，
/// 但文件名不变，界面改按文件名/modId 查表即可稳定显示中文译名。
///
/// 设计原则：任何一步失败都只影响该条/该批，绝不阻断翻译主流程。
/// 纯 Dart + 可注入依赖，便于脱离 UI 单测。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../launcher/center_zh_names.dart' show lookupModZhNames;
import 'mod_names.dart';
import 'modrinth_hash_lookup.dart' show lookupModrinthVersions;

/// 批量算文件 SHA1：单文件读失败跳过。在独立 isolate 执行，避免卡 UI。
Future<Map<String, String>> sha1Files(
  Iterable<String> paths, {
  int concurrencyHint = 0,
}) =>
    Isolate.run(() {
      final out = <String, String>{};
      for (final p in paths) {
        try {
          out[p] = sha1.convert(File(p).readAsBytesSync()).toString();
        } catch (_) {
          // 文件占用 / 不存在：跳过，不影响其余。
        }
      }
      return out;
    });

/// 翻译前锁定身份的结果统计。
class CaptureIdentityResult {
  final int scanned; // 成功算出哈希的 jar 数
  final int identified; // Modrinth 命中项目 id 的 jar 数
  final int withChinese; // 拿到中文名的 jar 数
  final int written; // 写入映射表的记录数
  const CaptureIdentityResult({
    this.scanned = 0,
    this.identified = 0,
    this.withChinese = 0,
    this.written = 0,
  });

  @override
  String toString() =>
      '扫描 $scanned · 识别 $identified · 中文 $withChinese · 写表 $written';
}

/// 翻译前对 [jarPaths] 批量锁定身份并写入 [tablePath]。
///
/// [hasher] 可注入以便测试（默认 [sha1Files]）；[zhLookup] 同理（默认
/// [lookupModZhNames]，带会话缓存、低并发、限量）。
Future<CaptureIdentityResult> captureModIdentitiesBeforeTranslation(
  Iterable<String> jarPaths, {
  required String tablePath,
  Future<Map<String, String>> Function(Iterable<String>)? hasher,
  Future<Map<String, String>> Function(Iterable<String>)? zhLookup,
  int zhLimit = 24,
}) async {
  final paths = jarPaths.toList();
  if (paths.isEmpty) return const CaptureIdentityResult();

  late final Map<String, String> hashes;
  try {
    hashes = await (hasher ?? sha1Files)(paths);
  } catch (_) {
    return const CaptureIdentityResult();
  }
  if (hashes.isEmpty) return const CaptureIdentityResult();

  // 批量查 Modrinth（单次 POST），拿 project id + 英文 title。
  final identities = await lookupModrinthVersions(
    hashes.values,
    fetchTitles: true,
  );
  if (identities.isEmpty) {
    return CaptureIdentityResult(scanned: hashes.length);
  }

  // 用英文 title 反查中文（限量、失败静默）。
  final englishNames = <String>{};
  for (final id in identities.values) {
    if (id.english.isNotEmpty) englishNames.add(id.english);
  }
  Map<String, String> zh = const {};
  if (englishNames.isNotEmpty) {
    try {
      zh = await (zhLookup ?? lookupModZhNames)(
        englishNames.take(zhLimit),
      );
    } catch (_) {
      zh = const {};
    }
  }

  final table = ModNameTable.load(tablePath);
  var identified = 0;
  var withChinese = 0;
  final now = DateTime.now().millisecondsSinceEpoch;
  for (final entry in hashes.entries) {
    final id = identities[entry.value.toLowerCase()];
    if (id == null) continue;
    identified++;
    final zhName = zh[id.english] ?? '';
    if (zhName.isNotEmpty) withChinese++;
    final fileName = entry.key.split(RegExp(r'[\\/]')).last;
    table.put(
      fileName,
      ModNameRecord(
        english: id.english,
        chinese: zhName,
        projectId: id.projectId,
        originalSha1: entry.value,
        source: zhName.isNotEmpty
            ? kModNameSourceMcmod
            : kModNameSourceModrinth,
        updatedAt: now,
      ),
    );
  }
  final written = table.isEmpty ? 0 : (table.save(tablePath) ? table.length : 0);
  return CaptureIdentityResult(
    scanned: hashes.length,
    identified: identified,
    withChinese: withChinese,
    written: written,
  );
}
