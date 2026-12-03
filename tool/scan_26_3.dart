/// 联机测试用：确认工坊的扫描器能识别刚下载的 26.3。
///
/// 用法：dart run tool/scan_26_3.dart [扫描起点]
library;

import 'package:mc_localizer_flutter/launcher/game_scanner.dart';

Future<void> main(List<String> args) async {
  final start = args.isNotEmpty ? args[0] : r'D:\MC 模组工坊';
  final entries = scanGameVersions(start);
  print('scan $start -> ${entries.length} 个实例');
  for (final e in entries.where((x) => x.id == '26.3')) {
    print('---');
    print('id=${e.id} title=${e.title}');
    print('root=${e.root}');
    print('mcVersion=${e.mcVersion} loader=${e.loader}');
    print('launchable=${e.launchable} mods=${e.modsCount} isolated=${e.isolated}');
  }
  if (!entries.any((x) => x.id == '26.3')) {
    print('!! 没有扫到 26.3');
  }
}
