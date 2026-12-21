// 长尾链路的两个压力点探针：
//   1) 大手册 jar（goety 363 个手册文件）的扫描 / 翻译 / 写回耗时；
//   2) 服务器插件 YAML 的文案识别率（颜色码、变量、列表、多行）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/long_tail_jar.dart';

void writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

Future<void> main() async {
  final sep = Platform.pathSeparator;
  final root = Directory('build${sep}lt_probe')..createSync(recursive: true);

  stdout.writeln('=== 1. 大手册 jar（goety 363 个文件）===');
  const big = r'D:\MCWorkshop\ProbeInstall\mods\goety-2.5.36.1.jar';
  if (File(big).existsSync()) {
    final copy = '${root.path}${sep}goety.jar';
    File(copy).writeAsBytesSync(File(big).readAsBytesSync());
    var t = Stopwatch()..start();
    final scan = scanJarLongTail(copy);
    final scanMs = t.elapsedMilliseconds;
    t = Stopwatch()..start();
    final tr = await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '中：$v')), const <String>[]),
      glossary: const {},
    );
    final trMs = t.elapsedMilliseconds;
    t = Stopwatch()..start();
    final ap = applyJarLongTail(scan, writePatchouliIntoJar: true);
    final applyMs = t.elapsedMilliseconds;
    final sizeBefore = File(big).lengthSync();
    final sizeAfter = File(copy).lengthSync();
    stdout.writeln('  扫描 ${scanMs}ms · 翻译 ${trMs}ms · 写回 ${applyMs}ms');
    stdout.writeln('  手册 ${scan.patchouliFiles} 个文件 / 译文 ${tr.appliedTexts} 条 / '
        '拒绝 ${tr.rejectedTexts} 条');
    stdout.writeln('  体积 ${(sizeBefore / 1024).round()}KB → ${(sizeAfter / 1024).round()}KB');
    stdout.writeln('  warnings: ${ap.warnings.take(3).join(' | ')}');
    // 二次运行应判为「已汉化」
    final again = scanJarLongTail(copy);
    stdout.writeln('  二次扫描 hasPending=${again.hasPending}'
        '（应为 false，避免重复机翻）');
  } else {
    stdout.writeln('  样本不存在，跳过');
  }

  stdout.writeln('\n=== 2. 插件 YAML 识别率 ===');
  final pluginJar = '${root.path}${sep}ProbePlugin.jar';
  writeJar(pluginJar, {
    'plugin.yml': utf8.encode('name: Probe\nmain: a.b.C\ncommands:\n  home:\n'
        '    description: Teleport home\n'),
    'messages.yml': utf8.encode('''
prefix: "&8[&aProbe&8] "
no-permission: "&cYou do not have permission to do that"
welcome: "&aWelcome back, %player%!"
cooldown: "Please wait {time} seconds"
kits:
  - "Starter kit"
  - "Premium kit unlocked"
  - "&7Right-click to claim"
errors:
  unknown-command: "Unknown command. Try /help"
  not-enough-money: "You need %amount% coins"
'''),
    'config.yml': utf8.encode('''
settings:
  max-homes: 5
  allow-flight: false
  motd: "A friendly server"
'''),
  });
  final s = scanJarLongTail(pluginJar);
  stdout.writeln('  识别 ${s.pluginTexts} 条 / 待译 ${s.pluginPending} 条');
  final tr = await translateJarLongTail(
    s,
    (flat) async => (flat.map((k, v) => MapEntry(k, '中：$v')), const <String>[]),
    glossary: const {},
  );
  stdout.writeln('  回填 ${tr.appliedTexts} 条 / 拒绝 ${tr.rejectedTexts} 条');
  applyJarLongTail(s, writePatchouliIntoJar: false);
  final archive = ZipDecoder().decodeBytes(File(pluginJar).readAsBytesSync());
  for (final f in archive) {
    if (!f.isFile) continue;
    if (f.name != 'messages.yml' && f.name != 'plugin.yml') continue;
    stdout.writeln('  --- ${f.name} ---');
    stdout.writeln(utf8.decode(f.content as List<int>));
  }

  stdout.writeln('\n=== 3. 插件 jar 无 plugin.yml 时的误判检查 ===');
  final modJar = '${root.path}${sep}NormalMod.jar';
  writeJar(modJar, {
    'fabric.mod.json': utf8.encode('{"id":"x"}'),
    'assets/x/lang/en_us.json': utf8.encode('{"a":"A"}'),
    'config/default.yml': utf8.encode('some-key: "Some text"'),
  });
  final m = scanJarLongTail(modJar);
  stdout.writeln('  hasPlugin=${m.hasPlugin}（应为 false）· isEmpty=${m.isEmpty}（应为 true）');
}
