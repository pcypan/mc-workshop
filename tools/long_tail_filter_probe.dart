// 逐个字符串验证插件文案过滤器（颜色码 / 变量 / 列表项）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/server_plugin_l10n.dart';

void writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  const probes = [
    'You do not have permission to do that',
    '&cYou do not have permission to do that',
    'Welcome back, %player%!',
    '&aWelcome back, %player%!',
    'Please wait {time} seconds',
    'Starter kit',
    '&7Right-click to claim',
    'Teleport home',
    'A friendly server',
  ];
  for (final p in probes) {
    stdout.writeln('${looksLikeServerPluginText(p) ? 'Y' : '.'} "$p"');
  }

  stdout.writeln('\n=== 全新鲜 jar 抽取 ===');
  final jar = 'build${Platform.pathSeparator}lt_probe${Platform.pathSeparator}Probe2.jar';
  writeJar(jar, {
    'plugin.yml': utf8.encode('name: Probe\nmain: a.b.C\ncommands:\n  home:\n'
        '    description: Teleport home\n'),
    'messages.yml': utf8.encode('''
no-permission: "&cYou do not have permission to do that"
welcome: "&aWelcome back, %player%!"
cooldown: "Please wait {time} seconds"
kits:
  - "Starter kit"
  - "&7Right-click to claim"
'''),
  });
  final scan = scanServerPluginJar(jar);
  stdout.writeln('texts=${scan.scan.texts.length}');
  for (final t in scan.scan.texts) {
    stdout.writeln('  · ${t.file}:${t.line} ${t.path} = "${t.source}"');
  }
}
