/// Modrinth 上传包导出（纯 Dart，逻辑与网络解耦）。
///
/// 与 `modpack_share.dart` 的「分享包」区别：
/// - 分享包：`files: []`，所有 jar 进 `overrides/mods/`，适合本工具/好友间传阅。
/// - 上传包：`files[]` 带 `hashes` / `fileSize` / `downloads`，托管在 Modrinth 的
///   mod 直接走 URL 下载（不放进 zip），未托管/汉化过的 jar 留在 overrides。
///   这才是能上传到 Modrinth 的合规 mrpack。
///
/// 网络查询不在本文件里做：调用方先把托管映射 [hosted] 查好传进来，
/// 本文件只负责按映射把索引和 zip 结构拼对，便于纯 Dart 单测。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' show sha1;

import 'modpack.dart' show mrpackIndex;
import 'modpack_share.dart'
    show ModFingerprint, ShareExportResult, ShareManifest, shareManifestName;
import 'modrinth_hash_lookup.dart' show ModrinthIdentity;
import 'zip_path_guard.dart' show isSafeRelativeZipPath;

/// 一个 mod 在 Modrinth 的托管信息。
/// [sha512] / [sha1] 至少有一个；[downloads] 为空时该文件仍进 overrides。
class HostedMod {
  const HostedMod({
    required this.fileName,
    required this.downloads,
    this.sha1 = '',
    this.sha512 = '',
    this.fileSize = 0,
  });

  /// 相对 mods 目录的路径，如 'jei.jar' 或 'sub/foo.jar'。
  final String fileName;
  /// Modrinth 官方下载链接（可带多个镜像）。
  final List<String> downloads;
  final String sha1;
  final String sha512;
  final int fileSize;

  bool get hasDownload => downloads.isNotEmpty;
}

/// 导出模式。
enum ModpackExportMode {
  /// 分享包：files 空，所有 jar 进 overrides（本工具私有清单）。
  share,
  /// Modrinth 上传包：托管 mod 走 downloads，未托管进 overrides。
  modrinth,
}

/// 配置驱动的导出参数。
class ModpackExportConfig {
  const ModpackExportConfig({
    required this.sourceInstanceDir,
    required this.outputPath,
    required this.name,
    required this.packVersion,
    required this.mcVersion,
    required this.loader,
    this.mode = ModpackExportMode.share,
    this.includeConfig = false,
    this.hosted = const {},
    this.description = '',
  });

  final String sourceInstanceDir;
  final String outputPath;
  final String name;
  final String packVersion;
  final String mcVersion;
  final String loader;
  final ModpackExportMode mode;
  final bool includeConfig;
  /// key = 相对 mods 路径（规范化小写）；value = Modrinth 托管信息。
  final Map<String, HostedMod> hosted;
  final String description;
}

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

String _sha1(List<int> bytes) => sha1.convert(bytes).toString();

/// 把「本地 mod 相对路径 → sha1」与 Modrinth 哈希反查结果合成 hosted 映射。
///
/// [localSha1] key 为相对 mods 目录的路径（正斜杠），value 为本地文件 sha1。
/// [identities] 为 `lookupModrinthVersions` 的返回（sha1 → 身份）。
/// 只有反查到下载链接的 mod 才会进入映射；未命中/汉化改过哈希的留 overrides。
Map<String, HostedMod> buildHostedMap({
  required Map<String, String> localSha1,
  required Map<String, ModrinthIdentity> identities,
}) {
  final out = <String, HostedMod>{};
  localSha1.forEach((rel, sha1) {
    final id = identities[sha1.toLowerCase()];
    if (id == null || !id.hasDownload) return;
    final fileName = rel.replaceAll('\\', '/');
    out[fileName.toLowerCase()] = HostedMod(
      fileName: fileName,
      downloads: [id.downloadUrl],
      sha1: sha1,
      sha512: id.sha512,
      fileSize: id.fileSize,
    );
  });
  return out;
}

Map<String, String> _dependencies(String loader) {
  final l = loader.toLowerCase();
  return <String, String>{
    'minecraft': '*',
    if (l.contains('neo')) 'neoforge': '*',
    if (!l.contains('neo') && l.contains('forge')) 'forge': '*',
    if (l.contains('fabric')) 'fabric-loader': '*',
    if (l.contains('quilt')) 'quilt-loader': '*',
  };
}

/// 配置驱动导出。返回复用 [ShareExportResult] 以保持 UI 调用口径一致。
ShareExportResult exportModpack(ModpackExportConfig cfg) {
  try {
    final modsDir = _join(cfg.sourceInstanceDir, 'mods');
    final dir = Directory(modsDir);
    if (!dir.existsSync()) {
      return const ShareExportResult(ok: false, message: '找不到 mods 目录');
    }

    final archive = Archive();
    final files = <Map<String, dynamic>>[];
    final fingerprints = <ModFingerprint>[];
    var hostedCount = 0;
    var unhostedCount = 0;

    for (final e in dir.listSync(recursive: true)) {
      if (e is! File) continue;
      final lower = e.path.toLowerCase();
      if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled')) continue;
      final rel = e.path
          .substring(modsDir.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), '');
      // zip-slip 防御：相对路径必须先过安全校验。
      if (!isSafeRelativeZipPath(rel)) continue;

      final bytes = e.readAsBytesSync();
      final h1 = _sha1(bytes);
      final hosted = cfg.mode == ModpackExportMode.modrinth
          ? cfg.hosted[rel.toLowerCase()]
          : null;

      if (hosted != null && hosted.hasDownload) {
        // 托管 mod：写进 files[]，不塞进 zip。
        files.add({
          'path': 'mods/$rel',
          'hashes': {
            'sha1': hosted.sha1.isNotEmpty ? hosted.sha1 : h1,
            'sha512': hosted.sha512,
          }..removeWhere((k, v) => v.isEmpty),
          'fileSize': hosted.fileSize > 0 ? hosted.fileSize : bytes.length,
          'downloads': hosted.downloads,
        });
        hostedCount++;
      } else {
        // 未托管 / 汉化改过哈希的 mod：进 overrides。
        archive.addFile(
          ArchiveFile('overrides/mods/$rel', bytes.length, bytes),
        );
        unhostedCount++;
        // 分享模式记录指纹，供好友间增量对比。
        if (cfg.mode == ModpackExportMode.share) {
          fingerprints.add(ModFingerprint(path: rel, sha1: h1, size: bytes.length));
        }
      }
    }

    if (hostedCount == 0 && unhostedCount == 0) {
      return const ShareExportResult(ok: false, message: 'mods 目录没有可导出的 .jar');
    }

    final idx = <String, dynamic>{
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': cfg.packVersion,
      'name': cfg.name,
      'summary': cfg.description,
      'files': files,
      'dependencies': _dependencies(cfg.loader),
    };
    final idxBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(idx));
    archive.addFile(ArchiveFile(mrpackIndex, idxBytes.length, idxBytes));

    // 分享模式写私有清单（增量对比用）；上传模式不写，保持上传包干净。
    if (cfg.mode == ModpackExportMode.share) {
      final manifest = ShareManifest(
        name: cfg.name,
        packVersion: cfg.packVersion,
        mcVersion: cfg.mcVersion,
        loader: cfg.loader,
        createdAt: DateTime.now().toIso8601String(),
        description: cfg.description,
        files: fingerprints,
      );
      final mBytes = utf8.encode(
        const JsonEncoder.withIndent('  ').convert(manifest.toJson()),
      );
      archive.addFile(
        ArchiveFile(shareManifestName, mBytes.length, mBytes),
      );
    }

    if (cfg.includeConfig) {
      final configDir = Directory(_join(cfg.sourceInstanceDir, 'config'));
      if (configDir.existsSync()) {
        for (final e in configDir.listSync(recursive: true)) {
          if (e is! File) continue;
          final rel = e.path
              .substring(configDir.path.length)
              .replaceAll('\\', '/')
              .replaceAll(RegExp(r'^/'), '');
          if (!isSafeRelativeZipPath(rel)) continue;
          final bytes = e.readAsBytesSync();
          archive.addFile(
            ArchiveFile('overrides/config/$rel', bytes.length, bytes),
          );
        }
      }
    }

    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) {
      return const ShareExportResult(ok: false, message: '压缩失败');
    }
    File(cfg.outputPath).parent.createSync(recursive: true);
    File(cfg.outputPath).writeAsBytesSync(encoded);

    final modeLabel = cfg.mode == ModpackExportMode.modrinth
        ? '上传包（托管 $hostedCount / 内置 $unhostedCount）'
        : '分享包（$unhostedCount 个 mod）';
    return ShareExportResult(
      ok: true,
      message: '已导出 $modeLabel：${(encoded.length / 1024 / 1024).toStringAsFixed(1)} MB',
      path: cfg.outputPath,
    );
  } catch (e) {
    return ShareExportResult(ok: false, message: '导出失败：$e');
  }
}
