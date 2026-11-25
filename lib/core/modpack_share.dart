/// 整合包分享与增量更新（纯 Dart）。
///
/// 分享包 = mrpack 风格 zip：
///   - `modrinth.index.json`：标准索引，files 留空（文件都在 overrides 里），
///     因此能被本工具与 Modrinth 系启动器直接识别安装。
///   - `mcworkshop-share.json`：本工具私有清单，记录每个 mod 的 sha1/大小，
///     用于增量差异比对。
///   - `overrides/mods/*.jar`（可选 `overrides/config/`）：实际文件。
///
/// 增量更新：对比「本地清单」与「分享包清单」，产出新增/移除/变更列表；
/// 应用时只从 zip 里解出新增与变更的 jar，不碰其他文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

import 'zip_path_guard.dart' show isSafeRelativeZipPath;

import 'modpack.dart' show mrpackIndex, safeModpackTarget;

const String shareManifestName = 'mcworkshop-share.json';

/// 一个 mod 文件的指纹（相对路径 + sha1 + 大小）。
class ModFingerprint {
  const ModFingerprint({
    required this.path,
    required this.sha1,
    required this.size,
  });

  final String path; // 相对 mods 目录的路径，如 'jei.jar' 或 'fabric/xxx.jar'
  final String sha1;
  final int size;

  Map<String, dynamic> toJson() => {
        'path': path,
        'sha1': sha1,
        'size': size,
      };

  factory ModFingerprint.fromJson(Map<String, dynamic> j) => ModFingerprint(
        path: '${j['path'] ?? ''}',
        sha1: '${j['sha1'] ?? ''}',
        size: (j['size'] as num?)?.toInt() ?? 0,
      );
}

/// 分享包清单。
class ShareManifest {
  const ShareManifest({
    required this.name,
    required this.packVersion,
    required this.mcVersion,
    required this.loader,
    required this.createdAt,
    required this.files,
    this.description = '',
  });

  final String name;
  final String packVersion;
  final String mcVersion;
  final String loader;
  final String createdAt;
  final String description;
  final List<ModFingerprint> files;

  Map<String, dynamic> toJson() => {
        'format': 1,
        'name': name,
        'packVersion': packVersion,
        'mcVersion': mcVersion,
        'loader': loader,
        'createdAt': createdAt,
        'description': description,
        'files': files.map((f) => f.toJson()).toList(),
      };

  factory ShareManifest.fromJson(Map<String, dynamic> j) => ShareManifest(
        name: '${j['name'] ?? '共享整合包'}',
        packVersion: '${j['packVersion'] ?? '1.0.0'}',
        mcVersion: '${j['mcVersion'] ?? ''}',
        loader: '${j['loader'] ?? ''}',
        createdAt: '${j['createdAt'] ?? ''}',
        description: '${j['description'] ?? ''}',
        files: (j['files'] as List? ?? [])
            .whereType<Map>()
            .map((m) => ModFingerprint.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
      );
}

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

String _sha1File(String path) {
  final bytes = File(path).readAsBytesSync();
  return sha1.convert(bytes).toString();
}

String _nowStamp() {
  final t = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// 扫描 mods 目录生成清单（只收 .jar 与 .jar.disabled，跳过子目录外的杂项）。
ShareManifest buildShareManifest(
  String modsDir, {
  String name = '共享整合包',
  String packVersion = '1.0.0',
  String mcVersion = '',
  String loader = '',
  String description = '',
}) {
  final files = <ModFingerprint>[];
  final dir = Directory(modsDir);
  if (dir.existsSync()) {
    for (final e in dir.listSync(recursive: true)) {
      if (e is! File) continue;
      final lower = e.path.toLowerCase();
      if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled')) continue;
      final rel = e.path
          .substring(modsDir.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), '');
      try {
        files.add(ModFingerprint(
          path: rel,
          sha1: _sha1File(e.path),
          size: e.lengthSync(),
        ));
      } catch (_) {
        // 单个文件被占用：跳过，不阻断打包。
      }
    }
  }
  files.sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
  return ShareManifest(
    name: name,
    packVersion: packVersion,
    mcVersion: mcVersion,
    loader: loader,
    createdAt: _nowStamp(),
    description: description,
    files: files,
  );
}

class ShareExportResult {
  const ShareExportResult({required this.ok, required this.message, this.path = ''});
  final bool ok;
  final String message;
  final String path;
}

/// 把游戏实例（mods + 可选 config）导出为可分享的 mrpack zip。
ShareExportResult exportSharePack(
  String minecraftDir,
  String outPath, {
  String name = '共享整合包',
  String packVersion = '1.0.0',
  String mcVersion = '',
  String loader = '',
  bool includeConfig = false,
}) {
  try {
    final modsDir = _join(minecraftDir, 'mods');
    final manifest = buildShareManifest(
      modsDir,
      name: name,
      packVersion: packVersion,
      mcVersion: mcVersion,
      loader: loader,
      description: '由 MC 模组工坊导出',
    );
    if (manifest.files.isEmpty) {
      return const ShareExportResult(ok: false, message: 'mods 目录没有可分享的 .jar');
    }

    final archive = Archive();

    // 1) 私有清单（增量比对用）
    final manifestBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest.toJson()),
    );
    archive.addFile(ArchiveFile(shareManifestName, manifestBytes.length, manifestBytes));

    // 2) 标准 mrpack 索引：files 留空，让安装器全部走 overrides 复制。
    final deps = <String, String>{
      if (mcVersion.isNotEmpty) 'minecraft': mcVersion,
      if (loader.toLowerCase().contains('forge') && !loader.toLowerCase().contains('neo')) 'forge': '*',
      if (loader.toLowerCase().contains('neo')) 'neoforge': '*',
      if (loader.toLowerCase().contains('fabric')) 'fabric-loader': '*',
      if (loader.toLowerCase().contains('quilt')) 'quilt-loader': '*',
    };
    final idx = <String, dynamic>{
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': packVersion,
      'name': name,
      'summary': manifest.description,
      'files': <dynamic>[],
      'dependencies': deps,
    };
    final idxBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(idx));
    archive.addFile(ArchiveFile(mrpackIndex, idxBytes.length, idxBytes));

    // 3) 覆盖层：mods/*.jar
    for (final f in manifest.files) {
      final src = _join(modsDir, f.path.replaceAll('/', Platform.pathSeparator));
      if (!File(src).existsSync()) continue;
      final bytes = File(src).readAsBytesSync();
      final entryName = 'overrides/mods/${f.path}';
      archive.addFile(ArchiveFile(entryName, bytes.length, bytes));
    }

    // 4) 可选 config
    if (includeConfig) {
      final configDir = Directory(_join(minecraftDir, 'config'));
      if (configDir.existsSync()) {
        for (final e in configDir.listSync(recursive: true)) {
          if (e is! File) continue;
          final rel = e.path
              .substring(configDir.path.length)
              .replaceAll('\\', '/')
              .replaceAll(RegExp(r'^/'), '');
          final bytes = e.readAsBytesSync();
          archive.addFile(ArchiveFile('overrides/config/$rel', bytes.length, bytes));
        }
      }
    }

    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) return const ShareExportResult(ok: false, message: '压缩失败');
    File(outPath).parent.createSync(recursive: true);
    File(outPath).writeAsBytesSync(encoded);
    return ShareExportResult(
      ok: true,
      message: '已导出「$name」：${manifest.files.length} 个 mod，'
          '${(encoded.length / 1024 / 1024).toStringAsFixed(1)} MB',
      path: outPath,
    );
  } catch (e) {
    return ShareExportResult(ok: false, message: '导出失败：$e');
  }
}

/// 读取分享包里的私有清单。
ShareManifest? readShareManifest(String zipPath) {
  try {
    final archive = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
    for (final f in archive.files) {
      if (f.name == shareManifestName || f.name.endsWith('/$shareManifestName')) {
        final j = jsonDecode(utf8.decode(f.content as List<int>));
        if (j is Map<String, dynamic>) return ShareManifest.fromJson(j);
      }
    }
  } catch (_) {
    // 非分享包 / 损坏：返回 null 由 UI 提示。
  }
  return null;
}

/// 两份清单的差异。
class ShareDiff {
  const ShareDiff({
    required this.added,
    required this.removed,
    required this.changed,
    required this.unchanged,
  });

  final List<ModFingerprint> added;
  final List<ModFingerprint> removed;
  final List<ModFingerprint> changed;
  final List<ModFingerprint> unchanged;

  int get totalChanges => added.length + removed.length + changed.length;
  bool get isEmpty => totalChanges == 0;
}

/// 以「目标清单」为准，对比本地清单。
ShareDiff diffManifests(ShareManifest local, ShareManifest target) {
  final localByPath = {for (final f in local.files) f.path: f};
  final targetByPath = {for (final f in target.files) f.path: f};
  final added = <ModFingerprint>[];
  final removed = <ModFingerprint>[];
  final changed = <ModFingerprint>[];
  final unchanged = <ModFingerprint>[];

  for (final f in target.files) {
    final cur = localByPath[f.path];
    if (cur == null) {
      added.add(f);
    } else if (cur.sha1 != f.sha1 || cur.size != f.size) {
      changed.add(f);
    } else {
      unchanged.add(f);
    }
  }
  for (final f in local.files) {
    if (!targetByPath.containsKey(f.path)) removed.add(f);
  }
  return ShareDiff(added: added, removed: removed, changed: changed, unchanged: unchanged);
}

class ShareApplyResult {
  const ShareApplyResult({
    required this.ok,
    required this.message,
    this.installed = 0,
    this.skipped = 0,
  });

  final bool ok;
  final String message;
  final int installed;
  final int skipped;
}

/// 从分享包应用增量：只解出 added + changed 的 jar 到 mods 目录。
///
/// removed 项不会自动删除本地文件——UI 会单独提示用户手动处理，避免误删。
ShareApplyResult applyShareIncrement(
  String zipPath,
  String modsDir,
  ShareDiff diff, {
  bool includeConfig = false,
}) {
  try {
    final wanted = <String, ModFingerprint>{
      for (final f in [...diff.added, ...diff.changed]) f.path: f,
    };
    if (wanted.isEmpty) {
      return const ShareApplyResult(ok: true, message: '没有需要更新的 mod', installed: 0);
    }
    final archive = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
    Directory(modsDir).createSync(recursive: true);
    var installed = 0;
    var skipped = 0;
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      // 统一 zip-slip 口径：反斜杠、盘符、.. 一律拒绝，不再各模块各写一份。
      if (!isSafeRelativeZipPath(entry.name)) {
        skipped++;
        continue;
      }
      String rel = '';
      if (entry.name.startsWith('overrides/mods/')) {
        rel = entry.name.substring('overrides/mods/'.length);
      } else if (includeConfig && entry.name.startsWith('overrides/config/')) {
        rel = entry.name.substring('overrides/config/'.length);
      }
      if (rel.isEmpty) continue;
      final target = safeModpackTarget(modsDir, rel);
      if (target == null) {
        skipped++;
        continue;
      }
      if (!wanted.containsKey(rel) && !rel.contains('/')) {
        // config 文件不在 wanted 里，但 includeConfig 时允许覆盖。
        if (!(includeConfig && entry.name.startsWith('overrides/config/'))) {
          continue;
        }
      }
      if (sha1.convert(entry.content as List<int>).toString() !=
          (wanted[rel]?.sha1 ?? '')) {
        // sha1 不符（config 文件不在 wanted 里时跳过校验）。
        if (wanted.containsKey(rel)) {
          skipped++;
          continue;
        }
      }
      final out = File(target);
      out.parent.createSync(recursive: true);
      out.writeAsBytesSync(entry.content as List<int>);
      installed++;
    }
    return ShareApplyResult(
      ok: true,
      message: '增量更新完成：安装 $installed 个文件'
          '${skipped > 0 ? '，跳过 $skipped 个（校验不符）' : ''}',
      installed: installed,
      skipped: skipped,
    );
  } catch (e) {
    return ShareApplyResult(ok: false, message: '增量更新失败：$e');
  }
}
