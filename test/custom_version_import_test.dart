/// 自定义版本导入：校验、目录约定、id 冲突、改名同步、不覆盖源文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/custom_version_import.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String root;
  late String jar;
  late String json;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('custom_version_import_test');
    root = '${tmp.path}${Platform.pathSeparator}.minecraft';
    Directory(root).createSync(recursive: true);
    jar = '${tmp.path}${Platform.pathSeparator}source.jar';
    json = '${tmp.path}${Platform.pathSeparator}source.json';
    File(jar).writeAsBytesSync([1, 2, 3]);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  void writeValidJson({String id = '1.20.1', String jarField = '1.20.1'}) {
    File(json).writeAsStringSync(jsonEncode({
      'id': id,
      'jar': jarField,
      'mainClass': 'net.minecraft.client.main.Main',
      'libraries': [],
      'arguments': {'game': [], 'jvm': []},
    }));
  }

  group('json 校验', () {
    test('合法 json 返回 id', () {
      writeValidJson();
      expect(inspectVersionJson(json), '1.20.1');
    });

    test('缺 libraries / 启动参数 → 拒绝', () {
      File(json).writeAsStringSync(jsonEncode({'id': 'x', 'mainClass': 'Main'}));
      expect(inspectVersionJson(json), isEmpty);
    });

    test('id 含路径分隔符 → 拒绝（防目录穿越）', () {
      writeValidJson(id: '../evil');
      expect(inspectVersionJson(json), isEmpty);
    });

    test('不是 json → 拒绝', () {
      File(json).writeAsStringSync('not json');
      expect(inspectVersionJson(json), isEmpty);
    });
  });

  group('导入', () {
    test('成功导入到 versions/<id>/<id>.jar + <id>.json', () {
      writeValidJson();
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: jar,
        jsonPath: json,
      );
      expect(r.ok, isTrue, reason: r.message);
      final sep = Platform.pathSeparator;
      expect(File('$root${sep}versions${sep}1.20.1${sep}1.20.1.jar').existsSync(), isTrue);
      expect(File('$root${sep}versions${sep}1.20.1${sep}1.20.1.json').existsSync(), isTrue);
    });

    test('不改动源文件', () {
      writeValidJson();
      importCustomVersion(minecraftDir: root, jarPath: jar, jsonPath: json);
      expect(File(jar).readAsBytesSync(), [1, 2, 3]);
      expect(File(json).existsSync(), isTrue);
    });

    test('同名版本已存在 → 默认拒绝，不覆盖', () {
      writeValidJson();
      final sep = Platform.pathSeparator;
      final existing = Directory('$root${sep}versions${sep}1.20.1')
        ..createSync(recursive: true);
      final existingJar = File('${existing.path}${sep}1.20.1.jar');
      existingJar.writeAsBytesSync([9, 9]);
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: jar,
        jsonPath: json,
      );
      expect(r.ok, isFalse);
      expect(r.message, contains('已存在'));
      expect(existingJar.readAsBytesSync(), [9, 9]);
    });

    test('allowReplace 时覆盖同名文件', () {
      writeValidJson();
      final sep = Platform.pathSeparator;
      final existing = Directory('$root${sep}versions${sep}1.20.1')
        ..createSync(recursive: true);
      File('${existing.path}${sep}1.20.1.jar').writeAsBytesSync([9, 9]);
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: jar,
        jsonPath: json,
        allowReplace: true,
      );
      expect(r.ok, isTrue, reason: r.message);
      expect(File('${existing.path}${sep}1.20.1.jar').readAsBytesSync(), [1, 2, 3]);
    });

    test('改名导入时同步改写 json 的 id 与自指 jar 字段', () {
      writeValidJson(id: 'orig', jarField: 'orig');
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: jar,
        jsonPath: json,
        preferredId: 'renamed',
      );
      expect(r.ok, isTrue, reason: r.message);
      final sep = Platform.pathSeparator;
      final j = jsonDecode(
        File('$root${sep}versions${sep}renamed${sep}renamed.json')
            .readAsStringSync(),
      ) as Map;
      expect(j['id'], 'renamed');
      expect(j['jar'], 'renamed');
    });

    test('改名时若 jar 指向父版本，不误改', () {
      writeValidJson(id: 'fabric-loader', jarField: '1.20.1');
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: jar,
        jsonPath: json,
        preferredId: 'my-fabric',
      );
      expect(r.ok, isTrue, reason: r.message);
      final sep = Platform.pathSeparator;
      final j = jsonDecode(
        File('$root${sep}versions${sep}my-fabric${sep}my-fabric.json')
            .readAsStringSync(),
      ) as Map;
      expect(j['jar'], '1.20.1');
    });

    test('jar 不存在 → 失败', () {
      writeValidJson();
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: '${tmp.path}${Platform.pathSeparator}nope.jar',
        jsonPath: json,
      );
      expect(r.ok, isFalse);
      expect(r.message, contains('不存在'));
    });
  });
}
