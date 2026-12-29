part of 'selfcontained_modpack.dart';

/// 把整棵游戏根从 [src] 复制到 [dst]。只复制启动必需的目录：
/// `versions/<id>`、libraries、assets；保留已有文件不覆盖（src/dst 可能有交集）。
/// 返回复制的文件数。
int copyGameRoot(String src, String dst, String instanceId) {
  var copied = 0;
  final sep = Platform.pathSeparator;
  // 继承型版本（Forge / NeoForge / Fabric）的客户端 jar、资源索引都放在
  // `inheritsFrom` 指向的父版本目录里，只搬加载器目录会装出一个缺原版
  // client.jar 的「半残实例」，随后又被判不就绪而重新下载。
  final versionIds = <String>[instanceId];
  var current = instanceId;
  for (var depth = 0; depth < 8; depth++) {
    final jf = File('$src${sep}versions$sep$current$sep$current.json');
    if (!jf.existsSync()) break;
    String parent = '';
    try {
      final j = jsonDecode(jf.readAsStringSync());
      if (j is Map) parent = '${j['inheritsFrom'] ?? ''}'.trim();
    } catch (_) {}
    if (parent.isEmpty || versionIds.contains(parent)) break;
    versionIds.add(parent);
    current = parent;
  }
  final jobs = <(String, String)>[
    for (final id in versionIds)
      ('$src$sep' 'versions$sep' '$id', '$dst$sep' 'versions$sep' '$id'),
    ('$src${sep}libraries', '$dst${sep}libraries'),
    ('$src${sep}assets', '$dst${sep}assets'),
  ];
  for (final (s, d) in jobs) {
    final sd = Directory(s);
    if (!sd.existsSync()) continue;
    for (final entity in sd.listSync(recursive: true)) {
      if (entity is! File) continue;
      final rel = entity.path.substring(s.length);
      final out = '$d$rel';
      final of = File(out);
      if (of.existsSync() && of.lengthSync() == entity.lengthSync()) continue;
      of.parent.createSync(recursive: true);
      of.writeAsBytesSync(entity.readAsBytesSync());
      copied++;
    }
  }
  return copied;
}

/// 把 zip 内自带的游戏根文件（versions/libraries/assets）解压到 [dst]。
///
/// 兼容三种前缀：
///   - `versions/...`（常规懒人包）
///   - `overrides/versions/...`
///   - `懒人包/.minecraft/versions/...`（PCL/HMCL 完整包）
/// 只解启动必需的三个目录；mods/config 等由 [installFullPackClientFiles]
/// 或 [installModpack] 处理。全程流式解码，避免整包读进内存。
int extractBundledGameRoot(String archivePath, String dst) {
  final input = InputFileStream(archivePath);
  try {
    final zip = decodeZipTolerant(input);
    var written = 0;
    for (final f in zip.files) {
      final n = f.name.replaceAll('\\', '/');
      if (n.endsWith('/')) continue;
      final low = n.toLowerCase();
      if (low.startsWith('server-overrides/') ||
          low.contains('/server-overrides/')) {
        continue;
      }
      var rel = n;
      if (low.startsWith('overrides/')) {
        rel = n.substring('overrides/'.length);
      } else if (low.startsWith('client-overrides/')) {
        rel = n.substring('client-overrides/'.length);
      }
      final parts = rel.split('/');
      // 找到 versions / libraries / assets 段，丢掉它前面的所有前缀
      // （顶层目录名、.minecraft、overrides 等）。
      var idx = -1;
      for (var i = 0; i < parts.length - 1; i++) {
        final p = parts[i].toLowerCase();
        if (p == 'versions' || p == 'libraries' || p == 'assets') {
          idx = i;
          break;
        }
      }
      if (idx < 0) continue;
      rel = parts.sublist(idx).join('/');
      final out = safeModpackTarget(dst, rel);
      if (out == null) throw Exception('整合包含非法文件路径：$rel');
      final bytes = f.content;
      final of = File(out);
      if (of.existsSync() && of.lengthSync() == bytes.length) continue;
      of.parent.createSync(recursive: true);
      of.writeAsBytesSync(bytes);
      written++;
    }
    return written;
  } finally {
    input.close();
  }
}

const Set<String> _kGameRootDirs = {'versions', 'libraries', 'assets'};
const Set<String> _kClientRootDirs = {
  'mods',
  'config',
  'resourcepacks',
  'shaderpacks',
  'saves',
  'options.txt',
  'optionsof.txt',
};

/// 完整包专用：把 `.minecraft/` 下的客户端文件（mods/config/资源包等）
/// 映射到目标游戏根。versions/libraries/assets 已由 [extractBundledGameRoot]
/// 写好，这里跳过，避免重复解压。
int installFullPackClientFiles(String archivePath, String dst) {
  final input = InputFileStream(archivePath);
  try {
    final zip = decodeZipTolerant(input);
    var written = 0;
    for (final f in zip.files) {
      final n = f.name.replaceAll('\\', '/');
      if (n.endsWith('/')) continue;
      final lower = n.toLowerCase();
      if (lower.startsWith('server-overrides/') ||
          lower.contains('/server-overrides/')) {
        continue;
      }
      final parts = n.split('/');
      var rel = n;
      final dotMc = parts.indexWhere((p) => p.toLowerCase() == '.minecraft');
      if (dotMc >= 0 && dotMc < parts.length - 1) {
        rel = parts.sublist(dotMc + 1).join('/');
      } else {
        final ov = parts.indexWhere((p) =>
            p.toLowerCase() == 'overrides' ||
            p.toLowerCase() == 'client-overrides');
        if (ov >= 0 && ov < parts.length - 1) {
          rel = parts.sublist(ov + 1).join('/');
        } else if (parts.length > 1 &&
            !_kClientRootDirs.contains(parts.first.toLowerCase()) &&
            !_kGameRootDirs.contains(parts.first.toLowerCase())) {
          // 顶层整合包目录名（如「沉浸战斗v4.1完整包/」）。
          rel = parts.sublist(1).join('/');
        }
      }
      final relParts = rel.split('/');
      final first = relParts.first.toLowerCase();
      if (_kGameRootDirs.contains(first)) {
        // `versions/<id>/mods|config|资源包…` 是「按版本隔离」的完整包：
        // 客户端文件就放在版本目录里。只跳过版本本体（json/jar/assets）与
        // 顶层 libraries/assets，不能把这一层也当游戏根整段丢掉——否则装完
        // 有 versions/assets/libraries，却一个 mod 都没有。
        final versionLocal = first == 'versions' &&
            relParts.length >= 4 &&
            _kClientRootDirs.contains(relParts[2].toLowerCase());
        if (!versionLocal) continue;
      }
      final out = safeModpackTarget(dst, rel);
      if (out == null) throw Exception('整合包含非法文件路径：$rel');
      final bytes = f.content;
      final of = File(out);
      if (of.existsSync() && of.lengthSync() == bytes.length) continue;
      of.parent.createSync(recursive: true);
      of.writeAsBytesSync(bytes);
      written++;
    }
    return written;
  } finally {
    input.close();
  }
}
