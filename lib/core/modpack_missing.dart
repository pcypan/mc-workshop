// Mod 扫描、缺失文件检测与索引哈希回写
// part of 同一 library：共享 modpack.dart 的 import 与私有符号，行为不变。
part of 'modpack.dart';

/// 扫描整合包目录内的 mod jar（优先 mods/ 目录）。
List<String> scanModpackMods(String root) {
  final modsDir = '$root${Platform.pathSeparator}mods';
  final base = Directory(modsDir).existsSync() ? modsDir : root;
  final jars = <String>[];
  if (!Directory(base).existsSync()) return jars;
  for (final ent in Directory(base).listSync(recursive: true)) {
    if (ent is File) {
      final name = ent.path.toLowerCase();
      if (name.endsWith('.jar') && !name.endsWith('.jar.backup')) {
        jars.add(ent.path);
      }
    }
  }
  jars.sort();
  return jars;
}

/// 索引里声明但本地不存在的文件，带齐下载所需信息。
/// 合并后的整合包中心用它直接补下 Mod（PCL 下载引擎多源 + 校验）。
class MissingModFile {
  final String path;
  final List<String> urls;
  final int size;
  final String? sha1;

  const MissingModFile({
    required this.path,
    required this.urls,
    this.size = 0,
    this.sha1,
  });
}

/// 与 [modpackMissingMods] 同样语义，但保留全部下载源 / 大小 / SHA1。
List<MissingModFile> modpackMissingFiles(
  String root,
  Map<String, dynamic>? index,
) {
  final missing = <MissingModFile>[];
  if (index == null) return missing;
  final files = index['files'];
  if (files is! List) return missing;
  for (final f in files) {
    if (f is! Map<String, dynamic>) continue;
    final rel = (f['path'] as String? ?? '').replaceAll('\\', '/');
    if (!rel.toLowerCase().endsWith('.jar')) continue;
    final target = safeModpackTarget(root, rel);
    if (target == null || File(target).existsSync()) continue;
    final dl = f['downloads'];
    final urls = dl is List
        ? dl.whereType<String>().toList()
        : <String>[];
    final hashes = f['hashes'];
    missing.add(
      MissingModFile(
        path: rel,
        urls: urls,
        size: (f['fileSize'] as num?)?.toInt() ?? 0,
        sha1: hashes is Map ? hashes['sha1'] as String? : null,
      ),
    );
  }
  return missing;
}

/// 索引里声明但本地不存在的 mod 文件。
/// 返回 [(path, url)]（仅 mrpack 有直链）；保留给旧调用方。
List<(String, String)> modpackMissingMods(
  String root,
  Map<String, dynamic>? index,
) =>
    modpackMissingFiles(root, index)
        .map((m) => (m.path, m.urls.isEmpty ? '' : m.urls.first))
        .toList();

/// 计算文件的 sha1 / sha512 与大小
(Map<String, String>, int) _hashFile(String path) {
  final bytes = File(path).readAsBytesSync();
  final sha1Hex = sha1.convert(bytes).toString();
  final sha512Hex = sha512.convert(bytes).toString();
  return ({'sha1': sha1Hex, 'sha512': sha512Hex}, bytes.length);
}

/// 按本地实际文件重算 modrinth.index.json 的 hashes / fileSize。
/// 返回 (index, updated, added)。
(Map<String, dynamic>?, int, int) updateMrpackIndex(
  String root,
  Map<String, dynamic>? index,
) {
  if (index == null) return (index, 0, 0);
  final files = index['files'] as List? ?? [];
  final known = <String, dynamic>{};
  for (final f in files) {
    if (f is Map<String, dynamic>) {
      known[(f['path'] as String? ?? '').replaceAll('\\', '/')] = f;
    }
  }
  var updated = 0, added = 0;
  for (final f in files) {
    if (f is! Map<String, dynamic>) continue;
    final p = (f['path'] as String? ?? '').replaceAll('\\', '/');
    final target = safeModpackTarget(root, p);
    if (target == null || !File(target).existsSync()) continue;
    final (hashes, size) = _hashFile(target);
    f['hashes'] = hashes;
    f['fileSize'] = size;
    updated++;
  }
  for (final jar in scanModpackMods(root)) {
    final rel = jar.replaceAll('\\', '/');
    final relNorm = rel.contains(root.replaceAll('\\', '/'))
        ? rel.substring(root.replaceAll('\\', '/').length + 1)
        : jar.split(RegExp(r'[\\/]')).last;
    if (known.containsKey(relNorm)) continue;
    final (hashes, size) = _hashFile(jar);
    files.add({
      'path': relNorm,
      'hashes': hashes,
      'env': {'client': 'required', 'server': 'required'},
      'downloads': <dynamic>[],
      'fileSize': size,
    });
    added++;
  }
  index['files'] = files;
  return (index, updated, added);
}
