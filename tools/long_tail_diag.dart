// 诊断：goety 手册为何 0 条、插件 YAML 哪些行没被识别。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/patchouli_books.dart';
import 'package:mc_localizer_flutter/core/server_plugin_l10n.dart';

void writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

Future<void> main() async {
  final sep = Platform.pathSeparator;

  stdout.writeln('=== goety 手册结构 ===');
  const big = r'D:\MCWorkshop\ProbeInstall\mods\goety-2.5.36.1.jar';
  if (File(big).existsSync()) {
    final scan = scanPatchouliBooks(big);
    stdout.writeln('  bookIds=${scan.bookIds}');
    stdout.writeln('  files=${scan.files.length} totalTexts=${scan.totalTexts} '
        'pending=${scan.pendingTexts}');
    for (final f in scan.files.take(6)) {
      stdout.writeln('  · ${f.entryName}  spans=${f.spans.length} '
          'hasZh=${f.hasZhEntry}');
      if (f.spans.isNotEmpty) {
        for (final s in f.spans.take(3)) {
          stdout.writeln('      [${s.field}] ${s.location} = "${s.source}"');
        }
      }
    }
    // 看一个文件的原始 JSON 片段，判断文本到底放在哪
    final archive = ZipDecoder().decodeBytes(File(big).readAsBytesSync());
    for (final f in archive) {
      if (!f.isFile) continue;
      if (!f.name.contains('/en_us/') || !f.name.endsWith('.json')) continue;
      final text = utf8.decode(f.content as List<int>, allowMalformed: true);
      stdout.writeln('  --- ${f.name} (${text.length} 字符) ---');
      stdout.writeln(text.length > 700 ? text.substring(0, 700) : text);
      break;
    }
  }

  stdout.writeln('\n=== 插件 YAML 逐行识别 ===');
  final pluginJar = 'build${sep}lt_probe${sep}ProbePlugin.jar';
  if (!File(pluginJar).existsSync()) {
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
    });
  }
  final js = scanServerPluginJar(pluginJar);
  stdout.writeln('  文件: ${js.files.keys.toList()}');
  stdout.writeln('  scanned=${js.files.length} texts=${js.scan.texts.length}');
  for (final t in js.scan.texts) {
    stdout.writeln('  · [${t.file}] ${t.path} = "${t.source}"');
  }
  final raw = js.files['messages.yml'] ?? '';
  for (final line in const LineSplitter().convert(raw)) {
    if (line.trim().isEmpty) continue;
    final idx = line.indexOf(':');
    final val = idx >= 0 ? line.substring(idx + 1).trim() : '';
    if (val.isEmpty) continue;
    final unq = val.replaceAll(RegExp(r'^["\x27]|["\x27]$'), '');
    stdout.writeln('  ? "${val.length > 40 ? '${val.substring(0, 40)}…' : val}" '
        '→ looksLike=${looksLikeServerPluginText(unq)}');
  }
}

