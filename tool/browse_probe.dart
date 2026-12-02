// 「点进去就有内容」的联网验证：空关键词是否能从两个平台拿到热门列表。
// 用法：dart run tool/browse_probe.dart [数量]
// 只读探针，不改任何配置或文件。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/mod_center.dart';

Future<void> main(List<String> args) async {
  final limit = args.isEmpty ? 5 : int.tryParse(args.first) ?? 5;
  for (final kind in [
    CenterKind.mod,
    CenterKind.modpack,
    CenterKind.resourcepack,
    CenterKind.shader,
  ]) {
    for (final platform in [
      CenterPlatform.modrinth,
      CenterPlatform.curseforge,
    ]) {
      final sw = Stopwatch()..start();
      try {
        final r = await searchCenter(
          '',
          kind: kind,
          platform: platform,
          sort: CenterSort.downloads,
          limit: limit,
        );
        sw.stop();
        stdout.writeln(
          '${kind.name}/${platform.name}: ${r.length} 条, '
          '${sw.elapsedMilliseconds}ms',
        );
        for (final it in r) {
          stdout.writeln(
            '   - ${it.title}  ↓${it.downloads}  '
            '${it.gameVersions.isEmpty ? '' : it.gameVersions.take(2).join('/')}',
          );
        }
      } catch (e) {
        sw.stop();
        stdout.writeln('${kind.name}/${platform.name}: 失败 $e');
      }
    }
  }
  exit(0);
}
