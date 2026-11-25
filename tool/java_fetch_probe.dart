// Java 运行时下载探针：把 Temurin JDK 21 装到软件数据目录，供启动器使用。
//
// 用法：dart run tool/java_fetch_probe.dart [大版本，默认21]
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/java_installer.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';

Future<void> main(List<String> args) async {
  final major = args.isEmpty ? 21 : (int.tryParse(args[0]) ?? 21);
  final appData = Platform.environment['APPDATA']!;
  final dataDir = '$appData\\com.example\\mc_localizer_flutter';
  final target = '$dataDir\\java';
  stdout.writeln('目标目录：$target');

  final started = DateTime.now();
  var lastPct = -1;
  final r = await downloadJava(
    major,
    target,
    onProgress: (p) {
      final pct = (p.ratio * 100).floor();
      if (pct != lastPct && pct % 10 == 0) {
        lastPct = pct;
        stdout.writeln('${p.stage}: ${p.message} ($pct%)');
      }
    },
  );
  stdout.writeln('完成：${r.javaExe}');
  stdout.writeln('版本：${r.version}');
  stdout.writeln('耗时：${DateTime.now().difference(started).inSeconds}s');

  final all = await findJavaRuntimes(extraRoots: [target]);
  for (final j in all) {
    stdout.writeln('- ${j.label} | major=${j.major} | ${j.source} | ${j.path}');
  }
  final ok = all.any((j) => j.path == r.javaExe && j.major == major);
  stdout.writeln(ok ? '探测校验：通过' : '探测校验：失败（启动器可能找不到它）');
  exit(ok ? 0 : 1);
}
