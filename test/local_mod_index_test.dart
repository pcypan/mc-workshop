/// 本地 Mod 索引回归测试：汉化页与整合包安装共用的判定口径。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('mod_index_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  File put(String rel, List<int> bytes) {
    final f = File('${tmp.path}${Platform.pathSeparator}$rel');
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes);
    return f;
  }

  group('LocalModIndex', () {
    test('按完整文件名命中，大小写不敏感', () {
      put('mods/jei-1.20.1.jar', [1, 2, 3]);
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.find('mods/jei-1.20.1.jar'), isNotNull);
      expect(index.find('mods/JEI-1.20.1.JAR'), isNotNull);
      expect(index.count, 1);
    });

    test('文件名只差加载器段也视为同一个 Mod（身份键）', () {
      put('mods/jei-1.20.1-15.2.0.27.jar', [1, 2, 3]);
      final index = LocalModIndex.scan([tmp.path]);
      // 清单里写的是带 forge 段的名字，本地没有完全同名的文件。
      expect(index.find('mods/jei-1.20.1-forge-15.2.0.27.jar'), isNotNull);
    });

    test('版本段不同不会被误判成同一个 Mod', () {
      put('mods/jei-1.20.1-15.2.0.27.jar', [1, 2, 3]);
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.find('mods/jei-1.20.1-16.0.0.1.jar'), isNull);
    });

    test('按 CurseForge slug（文件名首段）命中', () {
      put('mods/jei-1.20.1-15.2.0.27.jar', [1, 2, 3]);
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.find('mods/unknown.jar', slug: 'jei'), isNotNull);
      // create 与 createaddition 不能互相误判。
      expect(index.find('mods/unknown.jar', slug: 'create'), isNull);
    });

    test('acceptResized=false 时要求大小一致（清单校验口径）', () {
      put('mods/a.jar', [1, 2, 3]);
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.find('mods/a.jar', size: 3, acceptResized: false), isNotNull);
      expect(index.find('mods/a.jar', size: 9, acceptResized: false), isNull);
      // 默认可接受大小变化：汉化改写过的 jar 仍要复用。
      expect(index.find('mods/a.jar', size: 9), isNotNull);
    });

    test('顶层文件夹与 .minecraft 结构都能扫到', () {
      put('包名/mods/a.jar', [1]);
      put('.minecraft/mods/b.jar', [2]);
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.find('mods/a.jar'), isNotNull);
      expect(index.find('mods/b.jar'), isNotNull);
    });

    test('传入 mods 目录本身也能扫描（安装目标直接给 mods）', () {
      final dir = Directory('${tmp.path}${Platform.pathSeparator}mods')
        ..createSync(recursive: true);
      File('${dir.path}${Platform.pathSeparator}a.jar').writeAsBytesSync([1]);
      final index = LocalModIndex.scan([dir.path]);
      expect(index.find('mods/a.jar'), isNotNull);
    });

    test('.disabled 的 jar 不参与复用', () {
      put('mods/a.jar.disabled', [1]);
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.isEmpty, isTrue);
    });

    test('按 jar 内 modId 命中（文件名被改成中文时的兜底）', () {
      final meta = jsonEncode({'id': 'createaddition', 'version': '1.0'});
      final jar = Archive()
        ..addFile(ArchiveFile(
          'fabric.mod.json',
          utf8.encode(meta).length,
          utf8.encode(meta),
        ));
      put('mods/机械动力附属.jar', ZipEncoder().encode(jar));
      final index = LocalModIndex.scan([tmp.path]);
      expect(index.findByModId('createaddition'), isNotNull);
      expect(index.findByModId('create'), isNull);
    });
  });
}
