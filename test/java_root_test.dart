import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/java_root.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('java_root_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 建一个「占住路径的文件」，用来模拟同名位置不可当目录用。
  String fileAsDir(String name) {
    final p = '${tmp.path}${Platform.pathSeparator}$name';
    File(p).writeAsStringSync('x');
    return p;
  }

  group('isWritableDir', () {
    test('空路径与不可写位置都返回 false', () {
      expect(isWritableDir(''), isFalse);
      expect(isWritableDir('   '), isFalse);
      // 路径已被同名文件占用，建不了目录。
      expect(isWritableDir(fileAsDir('occupied')), isFalse);
    });

    test('正常临时目录可写，并且探针文件不会留下', () {
      final p = '${tmp.path}${Platform.pathSeparator}a${Platform.pathSeparator}b';
      expect(isWritableDir(p), isTrue);
      expect(Directory(p).existsSync(), isTrue);
      final leftovers = Directory(p)
          .listSync()
          .where((e) => e.path.contains('.write_probe_'))
          .toList();
      expect(leftovers, isEmpty, reason: '探针写完要删掉，不能留垃圾');
    });
  });

  group('javaRootCandidates', () {
    test('数据目录优先，其后是本机应用数据与临时目录', () {
      final roots = javaRootCandidates(
        dataDir: r'C:\data',
        env: {'LOCALAPPDATA': r'C:\Local', 'TEMP': r'C:\Temp'},
      ).map((e) => e.path).toList();
      expect(roots.first, 'C:\\data\\java');
      expect(roots, contains('C:\\Local\\MCWorkshop\\java'));
      expect(roots, contains('C:\\Temp\\MCWorkshop\\java'));
    });

    test('便携版排在数据目录之后，与数据目录相同时去重', () {
      final withExe = javaRootCandidates(
        dataDir: r'C:\data',
        exeDir: r'D:\game',
        env: const {},
      ).map((e) => e.path).toList();
      expect(withExe, ['C:\\data\\java', 'D:\\game\\userdata\\java']);

      final same = javaRootCandidates(
        dataDir: r'D:\game\userdata',
        exeDir: r'D:\game',
        env: const {},
      ).map((e) => e.path).toList();
      expect(same.where((p) => p == 'D:\\game\\userdata\\java').length, 1);
    });

    test('没有环境变量时只留数据目录，不产生空路径', () {
      final roots = javaRootCandidates(dataDir: r'C:\data', env: const {});
      expect(roots.map((e) => e.path), ['C:\\data\\java']);
      expect(roots.every((e) => !e.path.contains('${Platform.pathSeparator}java${Platform.pathSeparator}java')), isTrue);
    });
  });

  group('pickWritableJavaRoot', () {
    test('跳过被占用的候选，选到下一个可写的', () {
      final bad = fileAsDir('bad');
      final good = '${tmp.path}${Platform.pathSeparator}good';
      final pick = pickWritableJavaRoot([
        JavaRootCandidate(bad, '坏目录'),
        JavaRootCandidate(good, '好目录'),
      ]);
      expect(pick.ok, isTrue);
      expect(pick.chosen!.path, good);
      expect(pick.rejected.map((e) => e.path), [bad]);
    });

    test('全部不可写时返回空选择而不是抛异常', () {
      final a = fileAsDir('a');
      final b = fileAsDir('b');
      final pick = pickWritableJavaRoot([
        JavaRootCandidate(a, 'A'),
        JavaRootCandidate(b, 'B'),
      ]);
      expect(pick.chosen, isNull);
      expect(pick.rejected.length, 2);
    });

    test('优先用上次记住的根，且不重复列出', () {
      final preferred = '${tmp.path}${Platform.pathSeparator}chosen';
      final pick = pickWritableJavaRoot(
        [JavaRootCandidate(preferred, '候选')],
        preferred: preferred,
      );
      expect(pick.chosen!.path, preferred);
      expect(pick.rejected, isEmpty);
    });
  });

  group('安装根提示文件', () {
    test('写入后可读回，没有时返回 null', () {
      expect(readJavaRootHint(tmp.path), isNull);
      writeJavaRootHint(tmp.path, r'C:\Local\MCWorkshop\java');
      expect(readJavaRootHint(tmp.path), r'C:\Local\MCWorkshop\java');
      // 空值不覆盖、空目录不崩。
      writeJavaRootHint(tmp.path, '   ');
      expect(readJavaRootHint(tmp.path), r'C:\Local\MCWorkshop\java');
      expect(readJavaRootHint(''), isNull);
    });
  });

  test('不可写错误文案是人话，且带上试过的目录', () {
    final err = JavaInstallDirException([
      const JavaRootCandidate(r'C:\data\java', '应用数据目录'),
    ]);
    final msg = err.toString();
    expect(msg, contains('白名单'));
    expect(msg, contains('应用数据目录'));
    // 不能把裸的 PathAccessException 甩给用户。
    expect(msg.contains('PathAccessException'), isFalse);
  });
}
