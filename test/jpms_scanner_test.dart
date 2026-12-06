/// JPMS 扫描器回归：验证按 jar 内条目定位内嵌 net/minecraft 类的文件。
library;

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/jpms_scanner.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('jpms_scan_test_');
  });

  tearDown(() {
    // Windows CI 上刚写出的 jar 偶尔还被 Defender 扫着，删目录会抛
    // PathAccessException(errno 32)；重试几次即可，别让清理失败把整轮测试判红。
    for (var i = 0; i < 6; i++) {
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        sleep(const Duration(milliseconds: 120));
      }
    }
  });

  void writeJar(String name, List<String> entries) {
    final archive = Archive();
    for (final e in entries) {
      archive.addFile(ArchiveFile.bytes(e, const [1, 2, 3]));
    }
    File('${dir.path}${Platform.pathSeparator}$name')
        .writeAsBytesSync(ZipEncoder().encode(archive));
  }

  group('扫描内嵌游戏类', () {
    test('找出 net/minecraft 类并计数，样例条目有上限', () {
      writeJar('bad-mod-1.20.1.jar', [
        'fabric.mod.json',
        'net/minecraft/client/Minecraft.class',
        'net/minecraft/client/main/Game.class',
        'net/minecraft/world/Level.class',
        'assets/badmod/lang/zh_cn.json',
      ]);
      writeJar('good-mod.jar', [
        'fabric.mod.json',
        'net/badmod/BadMod.class',
        'assets/goodmod/lang/zh_cn.json',
      ]);

      final suspects = scanJpmsSuspects(dir.path, sampleLimit: 2);
      expect(suspects.length, 1);
      expect(suspects.first.fileName, 'bad-mod-1.20.1.jar');
      expect(suspects.first.minecraftClassCount, 3);
      expect(suspects.first.sampleClasses.length, 2);
      expect(suspects.first.summary, contains('内嵌 3 个'));
    });

    test('module-info 与模块名匹配加权，排在内嵌类之前', () {
      writeJar('zh-pack-1.20.1.jar', [
        'net/minecraft/client/Minecraft.class',
      ]);
      writeJar('citadel-1.20_1.jar', [
        'module-info.class',
        'net/minecraft/client/Minecraft.class',
        'fabric.mod.json',
      ]);

      final suspects = scanJpmsSuspects(
        dir.path,
        moduleHints: const ['citadel_1.20_1'],
      );
      expect(suspects.length, 2);
      expect(suspects.first.fileName, 'citadel-1.20_1.jar');
      expect(suspects.first.moduleNameMatch, isTrue);
      expect(suspects.first.hasModuleInfo, isTrue);
      expect(suspects.first.summary, contains('模块名与日志匹配'));
    });

    test('干净的 mod 不进结果；disabled 的 jar 也检查', () {
      writeJar('clean.jar', ['fabric.mod.json', 'net/clean/Clean.class']);
      writeJar('modular-clean.jar', ['module-info.class', 'fabric.mod.json']);
      writeJar('disabled-bad.jar.disabled', [
        'net/minecraft/client/Minecraft.class',
      ]);
      final suspects = scanJpmsSuspects(dir.path);
      expect(suspects.length, 1);
      expect(suspects.first.disabled, isTrue);
      expect(suspects.first.summary, contains('已禁用'));
    });

    test('坏 jar 与空目录不抛异常', () {
      File('${dir.path}${Platform.pathSeparator}broken.jar')
          .writeAsBytesSync([1, 2, 3, 4]);
      expect(scanJpmsSuspects(dir.path), isEmpty);
      expect(
        scanJpmsSuspects('${dir.path}${Platform.pathSeparator}不存在'),
        isEmpty,
      );
    });
  });

  group('JPMS 日志模块名提取', () {
    test('取 exports package 前面的模块名，排除 minecraft', () {
      final log = 'Exception in thread "main" java.lang.module.ResolutionException: '
          'Module minecraft contains package net.minecraft.client, '
          'module xxx_1.20_1 exports package net.minecraft.client to minecraft';
      expect(extractJpmsModules(log), ['xxx_1.20_1']);
    });

    test('只有 contains package 时也能提取', () {
      final log = 'java.lang.module.ResolutionException: '
          'Module weird_mod contains package net.minecraft.client';
      expect(extractJpmsModules(log), ['weird_mod']);
    });

    test('普通崩溃日志不误提取', () {
      expect(extractJpmsModules('java.lang.NullPointerException'), isEmpty);
    });
  });
}
