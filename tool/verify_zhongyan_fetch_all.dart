// 一次性验证：终焉整合包补下阶段的全量 CurseForge 直链解析（只解析，不下载）。
// 用法：flutter test --no-pub tool/verify_zhongyan_fetch_all.dart
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';

Future<void> main() async {
  const zip = r'D:\xwechat_files\wxid_8o1vjsv40fut22_a38e\msg\file\2026-12\终焉决斗NW-客户端-0.9.2-fix..zip';
  const work = r'C:\Users\asus\WorkBuddy\2026-11-28-21-40-38\output\verify_zhongyan\work';
  const concurrency = 6;

  stdout.writeln('=== 补下阶段 · 全量直链解析（不下载） ===');
  final info = detectModpack(zip);
  if (!info.ok) {
    stdout.writeln('识别失败: ${info.error}');
    return;
  }
  final report = analyzeModpackResources(
    info: info,
    unpackDir: work,
    archivePath: zip,
  );
  final mods = report.mods;
  stdout.writeln('包: ${info.name} · ${info.mcVersion} ${info.loader}');
  stdout.writeln('待解析: ${mods.length} 个 Mod（并发 $concurrency）');

  final results = List<CfModLink?>.filled(mods.length, null);
  final sw = Stopwatch()..start();
  var done = 0;
  for (var start = 0; start < mods.length; start += concurrency) {
    final end = (start + concurrency < mods.length)
        ? start + concurrency
        : mods.length;
    final batch = <Future<void>>[];
    for (var i = start; i < end; i++) {
      final idx = i;
      batch.add(() async {
        results[idx] = await resolveCfModLink(
          mods[idx].projectId,
          mods[idx].fileId,
        );
        done++;
        if (done % 20 == 0 || done == mods.length) {
          stdout.writeln('进度: $done/${mods.length}');
        }
      }());
    }
    await Future.wait(batch);
  }
  sw.stop();

  final failed = <int>[];
  var totalBytes = 0;
  for (var i = 0; i < results.length; i++) {
    final link = results[i];
    if (link == null) {
      failed.add(i);
    } else {
      totalBytes += link.size;
    }
  }
  stdout.writeln('=== 结果 ===');
  stdout.writeln('成功: ${mods.length - failed.length}/${mods.length}');
  stdout.writeln('失败: ${failed.length}');
  stdout.writeln('总下载量: ${(totalBytes / 1024 / 1024).toStringAsFixed(1)} MiB');
  stdout.writeln('耗时: ${sw.elapsed.inSeconds}s');
  for (final i in failed.take(30)) {
    final m = mods[i];
    stdout.writeln('  失败: ${m.label} (pid=${m.projectId}, fid=${m.fileId})');
  }
  if (failed.length > 30) {
    stdout.writeln('  ...另有 ${failed.length - 30} 个失败未列出');
  }
  stdout.writeln('=== 验证结束 ===');
}
