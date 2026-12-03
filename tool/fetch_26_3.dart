/// 联机测试用：用工坊自己的下载器装一个纯净 26.3 到指定游戏根。
///
/// 用法：dart run tool/fetch_26_3.dart [目标目录] [版本id]
/// 默认目标 `D:\MC 模组工坊\.minecraft`，默认版本 26.3。
library;

import 'dart:io';

import 'package:mc_localizer_flutter/launcher/downloader.dart';

Future<void> main(List<String> args) async {
  final target = args.isNotEmpty ? args[0] : r'D:\MC 模组工坊\.minecraft';
  final versionId = args.length > 1 ? args[1] : '26.3';
  final src = const DownloadSource(useMirror: true);

  print('[1/3] 拉取版本清单…');
  final list = await fetchVersionManifest(src);
  final v = list.firstWhere(
    (x) => x.id == versionId,
    orElse: () => throw StateError('清单里没有 $versionId'),
  );
  print('找到 ${v.id}（${v.type}，${v.releaseTime}）');
  print('[2/3] 安装到 $target');

  var lastLine = '';
  final started = DateTime.now();
  await installVanilla(
    target,
    v,
    src,
    onProgress: (p) {
      final line = '${p.stage} ${p.done}/${p.total}  ${p.message}';
      if (line != lastLine) {
        lastLine = line;
        // 只打印阶段变化与非资源细粒度进度，避免刷屏。
        if (!p.stage.contains('资源') || p.done == p.total || p.done % 200 == 0) {
          print(line);
        }
      }
    },
  );
  final sec = DateTime.now().difference(started).inSeconds;
  print('[3/3] 完成，用时 ${sec}s');

  final dir = Directory('$target${Platform.pathSeparator}versions'
      '${Platform.pathSeparator}$versionId');
  print('版本目录存在：${dir.existsSync()}');
  for (final f in dir.listSync()) {
    print('  ${f.path.split(Platform.pathSeparator).last}');
  }
}
