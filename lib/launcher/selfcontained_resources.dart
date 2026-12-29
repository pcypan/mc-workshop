part of 'selfcontained_modpack.dart';

/// 只复制「与加载器无关」的原版共享资源：`libraries/`、`assets/` 与
/// `versions/<mcVersion>/`（client.jar + 版本 json）。
///
/// 场景：本地已有同 MC 版本、但加载器小版本不同的实例。整棵复制会带进一个
/// 加载器不匹配的版本目录，所以这里只搬共享部分；之后 [installVanilla] 见到
/// 已存在的库与资源会直接跳过，不必把 3600 个原版资源再下一遍。
/// 返回复制的文件数；源目录不可读时返回 0，调用方继续走完整下载。
int copySharedVanillaRoot(String src, String dst, String mcVersion) {
  final sep = Platform.pathSeparator;
  var copied = 0;
  final jobs = <(String, String)>[
    ('$src${sep}libraries', '$dst${sep}libraries'),
    ('$src${sep}assets', '$dst${sep}assets'),
    if (mcVersion.trim().isNotEmpty)
      ('$src${sep}versions$sep$mcVersion', '$dst${sep}versions$sep$mcVersion'),
  ];
  for (final (s, d) in jobs) {
    final sd = Directory(s);
    if (!sd.existsSync()) continue;
    List<FileSystemEntity> entities;
    try {
      entities = sd.listSync(recursive: true);
    } catch (_) {
      continue;
    }
    for (final entity in entities) {
      if (entity is! File) continue;
      final rel = entity.path.substring(s.length);
      final of = File('$d$rel');
      try {
        // 同长度视为同一文件：maven 坐标里的文件不会同名不同内容。
        if (of.existsSync() && of.lengthSync() == entity.lengthSync()) continue;
        of.parent.createSync(recursive: true);
        of.writeAsBytesSync(entity.readAsBytesSync());
        copied++;
      } catch (_) {
        // 单文件被占用 / 无权限：跳过，后续 installVanilla 会补下。
      }
    }
  }
  return copied;
}

String _normalizeLoader(String loader) {
  final l = loader.trim().toLowerCase();
  if (l.isEmpty) return 'vanilla';
  if (l.contains('neo')) return 'neoforge';
  if (l.contains('forge')) return 'forge';
  if (l.contains('fabric')) return 'fabric';
  if (l.contains('quilt')) return 'quilt';
  return l;
}
