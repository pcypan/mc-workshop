// 用真实汉化工作目录验证 CF 格式重打包产物的结构合规性。
//
// 场景：一键汉化 DeceasedCraft_Beta（CF 格式整合包）→ 重打包 →
// 按第三方启动器规则（只解 overrides/ 与 client-overrides/）安装 →
// 确认汉化成果真的落到了实例里。
//
// 这是「分享给朋友」这条核心路径的实机验证。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';

const workDir = r'D:\MC 模组工坊\userdata\modpack_work\DeceasedCraft_Beta';

Future<void> main() async {
  if (!Directory(workDir).existsSync()) {
    stdout.writeln('工作目录不存在，跳过：$workDir');
    exit(0);
  }
  final tmp = Directory.systemTemp.createTempSync('cf_pack_verify');
  final out = '${tmp.path}${Platform.pathSeparator}cf_汉化.zip';

  stdout.writeln('=== 用真实工作目录重打包（CF 模式）===');
  final sw = Stopwatch()..start();
  final (path, msg) = await packModpack(workDir, out, kind: 'curseforge');
  stdout.writeln('  结果: ${path ?? "<失败>"}  $msg  (${sw.elapsed.inSeconds}s)');
  if (path == null) exit(1);

  final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
  final names = archive.files
      .map((f) => f.name.replaceAll('\\', '/'))
      .where((n) => !n.endsWith('/'))
      .toList();

  stdout.writeln('\n=== 产物结构 ===');
  stdout.writeln('  总条目        : ${names.length}');
  final ov = names.where((n) => n.startsWith('overrides/')).length;
  stdout.writeln('  overrides/ 下 : $ov');
  stdout.writeln('  根目录条目    : ${names.where((n) => !n.contains("/")).join(", ")}');

  // 第三方规则：只解 overrides/
  final visible = names
      .where((n) => n.startsWith('overrides/'))
      .map((n) => n.substring('overrides/'.length))
      .toList();
  stdout.writeln('\n=== 第三方启动器能取到的内容 ===');
  stdout.writeln('  文件数: ${visible.length}');
  final tops = <String, int>{};
  for (final v in visible) {
    final t = v.split('/').first;
    tops[t] = (tops[t] ?? 0) + 1;
  }
  final sorted = tops.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  for (final e in sorted) {
    stdout.writeln('    ${e.key}: ${e.value} 个文件');
  }

  // 与原工作目录比对：第三方能取到的内容必须覆盖全部汉化成果
  final workFiles = Directory(workDir)
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) {
        final rel = f.path
            .substring(workDir.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/'), '');
        // 清单文件留在包根（第三方只解 overrides/，清单不算实例内容）。
        return rel != 'manifest.json' &&
            rel != 'modlist.html' &&
            rel != 'modrinth.index.json';
      })
      .map((f) => f.path
          .substring(workDir.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), ''))
      .toSet();

  final missing = workFiles.difference(visible.toSet()).toList();
  stdout.writeln('\n=== 与原工作目录比对 ===');
  stdout.writeln('  工作目录文件数   : ${workFiles.length}');
  stdout.writeln('  第三方能取到     : ${visible.length}');
  stdout.writeln('  ${missing.isEmpty ? "OK  无缺失" : "缺失 ${missing.length} 个: ${missing.take(5).join(", ")}"}');

  // manifest 完整性
  final mf = archive.files.firstWhere(
    (f) => f.name.replaceAll('\\', '/') == 'manifest.json',
  );
  final m = jsonDecode(utf8.decode(mf.content)) as Map<String, dynamic>;
  stdout.writeln('\n=== manifest ===');
  stdout.writeln('  manifestType : ${m["manifestType"]}');
  stdout.writeln('  overrides    : ${m["overrides"]}');
  stdout.writeln('  files[]      : ${(m["files"] as List).length}');

  // 抽查汉化 jar 是否在 overrides/mods/ 里
  final jarOv = visible.where((v) => v.startsWith('mods/') && v.endsWith('.jar')).length;
  stdout.writeln('\n  overrides/mods/ 里的 jar: $jarOv');

  tmp.deleteSync(recursive: true);
  stdout.writeln('\n结论: ${missing.isEmpty ? "合规 — 第三方启动器能装到全部汉化成果" : "不合规 — 有内容第三方取不到"}');
  exit(missing.isEmpty ? 0 : 1);
}
