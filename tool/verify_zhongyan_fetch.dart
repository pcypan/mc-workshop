// 一次性预检：终焉整合包「补下阶段」能否正常走通（只分析、只抽样解析直链，不下载）。
// 用法：flutter test --no-pub tool/verify_zhongyan_fetch.dart
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';

void main() async {
  const zip = r'D:\xwechat_files\wxid_8o1vjsv40fut22_a38e\msg\file\2026-12\终焉决斗NW-客户端-0.9.2-fix..zip';
  const work = r'C:\Users\asus\WorkBuddy\2026-11-28-21-40-38\output\verify_zhongyan\work';

  stdout.writeln('=== 补下阶段预检（不下载） ===');
  stdout.writeln('整合包: $zip');
  final info = detectModpack(zip);
  stdout.writeln('识别: ok=${info.ok} ${info.kindLabel} · ${info.name}');
  stdout.writeln('MC=${info.mcVersion} · loader=${info.loader} · 声明Mod=${info.modCount}');
  if (!info.ok) {
    stdout.writeln('错误: ${info.error}');
    return;
  }

  final report = analyzeModpackResources(
    info: info,
    unpackDir: work,
    archivePath: zip,
  );
  stdout.writeln('依赖: ${report.dependencies.join(', ')}');
  stdout.writeln('本地jar=${report.localModCount} · 待补Mod=${report.mods.length} '
      '· 需解析直链=${report.needResolveCount} · optional=${report.optionalMods.length}');

  final sample = report.mods.take(5).toList();
  var ok = 0;
  for (final m in sample) {
    final link = await resolveCfModLink(m.projectId, m.fileId);
    if (link == null) {
      stdout.writeln('  解析失败: ${m.label}');
    } else {
      ok++;
      stdout.writeln('  OK: ${m.label} -> ${link.fileName} (${link.size} B)');
    }
  }
  stdout.writeln('直链抽样: $ok/${sample.length} 成功');
  stdout.writeln('=== 预检结束 ===');
}
