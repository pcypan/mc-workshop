// 「原目录应用汉化」测试：输出默认落在原 jar 同目录，应用只禁用/删除原版。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  setUp(
    () => tmp = Directory.systemTemp.createTempSync('apply_localized_test'),
  );
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 造出「原版 + 汉化输出」同目录的场景，返回汉化文件路径。
  String makePair({bool withOriginal = true}) {
    final zh = p('demo_zh_cn.jar');
    File(zh).writeAsBytesSync(const [1, 2, 3, 4]);
    if (withOriginal) File(p('demo.jar')).writeAsBytesSync(const [9, 9]);
    return zh;
  }

  test('repackJar 不传 outDir 时输出到原 jar 同目录', () {
    final src = p('mod.jar');
    final ar = Archive()
      ..addFile(
        ArchiveFile(
          'assets/x/lang/en_us.json',
          0,
          utf8.encode('{"a":"Hello"}'),
        ),
      );
    File(src).writeAsBytesSync(ZipEncoder().encode(ar)!);

    final r = repackJar(
      src,
      'assets/x/lang/en_us.json',
      utf8.encode('{"a":"你好"}'),
    );
    expect(File(r.outPath).parent.path, File(src).parent.path);
    expect(r.outPath, endsWith('mod_zh_cn.jar'));
    expect(File(r.outPath).existsSync(), isTrue);
  });

  test('originalJarExists 只看原版，不把汉化文件自己算作冲突', () {
    final zh = makePair();
    expect(originalJarExists(zh), isTrue);

    File(p('demo.jar')).deleteSync();
    File(p('demo.jar.disabled')).writeAsBytesSync(const [9, 9]);
    expect(originalJarExists(zh), isTrue, reason: '已禁用的原版也应识别');

    File(p('demo.jar.disabled')).deleteSync();
    expect(originalJarExists(zh), isFalse);

    final plain = p('demo.jar');
    File(plain).writeAsBytesSync(const [7]);
    expect(originalJarExists(plain), isFalse, reason: '非 _zh_cn 文件无原版概念');
  });

  test('applyLocalizedInPlace 默认把原版重命名为 .disabled，汉化文件不动', () {
    final zh = makePair();
    final (ok, msg) = applyLocalizedInPlace(zh);

    expect(ok, isTrue, reason: msg);
    expect(File(zh).existsSync(), isTrue);
    expect(File(zh).readAsBytesSync(), [1, 2, 3, 4]);
    expect(File(p('demo.jar')).existsSync(), isFalse);
    expect(File(p('demo.jar.disabled')).existsSync(), isTrue);
    expect(File(p('demo.jar.disabled')).readAsBytesSync(), [9, 9]);
    expect(msg, contains('.disabled'));
  });

  test('applyLocalizedInPlace removeOriginal=true 只删原版、保留 .disabled 备份', () {
    final zh = makePair();
    // 模拟翻译时 copy 模式已经生成的原版备份
    File(p('demo.jar.disabled')).writeAsBytesSync(const [7, 7]);
    final (ok, msg) = applyLocalizedInPlace(zh, removeOriginal: true);

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).existsSync(), isFalse);
    expect(File(p('demo.jar.disabled')).existsSync(), isTrue);
    expect(
      File(p('demo.jar.disabled')).readAsBytesSync(),
      [7, 7],
      reason: '备份必须逐字节不变',
    );
    expect(File(zh).readAsBytesSync(), [1, 2, 3, 4]);
    expect(msg, contains('备份保留'));
  });

  test('removeOriginal=true 且无备份时只删原版、不凭空生成 .disabled', () {
    final zh = makePair();
    final (ok, msg) = applyLocalizedInPlace(zh, removeOriginal: true);

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).existsSync(), isFalse);
    expect(File(p('demo.jar.disabled')).existsSync(), isFalse);
    expect(File(zh).readAsBytesSync(), [1, 2, 3, 4]);
  });

  test('applyLocalizedInPlace 原版已禁用时不重复禁用', () {
    final zh = makePair();
    File(p('demo.jar')).renameSync(p('demo.jar.disabled'));

    final (ok, msg) = applyLocalizedInPlace(zh);
    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar.disabled')).existsSync(), isTrue);
    expect(File(zh).readAsBytesSync(), [1, 2, 3, 4]);
  });

  test('applyLocalizedInPlace 同目录无原版时返回成功', () {
    final zh = makePair(withOriginal: false);
    final (ok, msg) = applyLocalizedInPlace(zh);
    expect(ok, isTrue, reason: msg);
    expect(msg, contains('原目录'));
    expect(File(zh).existsSync(), isTrue);
  });

  test('applyLocalizedInPlace 拒绝非 _zh_cn 文件与不存在的路径', () {
    final plain = p('demo.jar');
    File(plain).writeAsBytesSync(const [7]);
    final (ok1, msg1) = applyLocalizedInPlace(plain);
    expect(ok1, isFalse);
    expect(msg1, contains('请先完成汉化'));

    final (ok2, msg2) = applyLocalizedInPlace(p('missing_zh_cn.jar'));
    expect(ok2, isFalse);
    expect(msg2, contains('不存在'));
  });

  test('installToModsDir 源文件已在目标目录时不复制/不删除自己', () {
    final zh = makePair();
    final (ok, msg) = installToModsDir(zh, tmp.path);

    expect(ok, isTrue, reason: msg);
    expect(File(zh).readAsBytesSync(), [1, 2, 3, 4]);
    expect(File(p('demo.jar')).existsSync(), isFalse);
    expect(File(p('demo.jar.disabled')).existsSync(), isTrue);
    expect(msg, contains('.disabled'));
  });

  test('installToModsDir 跨目录复制旧行为不变', () {
    final zh = makePair();
    final mods = Directory(p('mods'))..createSync(recursive: true);
    final (ok, msg) = installToModsDir(zh, mods.path);

    expect(ok, isTrue, reason: msg);
    expect(
      File('${mods.path}${Platform.pathSeparator}demo_zh_cn.jar').existsSync(),
      isTrue,
    );
    expect(File(zh).existsSync(), isTrue, reason: '源文件不应被移动');
  });

  test('闭环：原目录输出 → 应用汉化 → 原版禁用且汉化 jar 仍可读', () {
    final src = p('demo.jar');
    final ar = Archive()
      ..addFile(
        ArchiveFile(
          'assets/x/lang/en_us.json',
          0,
          utf8.encode('{"a":"Hello"}'),
        ),
      );
    File(src).writeAsBytesSync(ZipEncoder().encode(ar)!);

    final repacked = repackJar(
      src,
      'assets/x/lang/en_us.json',
      utf8.encode('{"a":"你好"}'),
    );
    expect(File(repacked.outPath).parent.path, tmp.path);
    expect(originalJarExists(repacked.outPath), isTrue);

    final (ok, msg) = applyLocalizedInPlace(repacked.outPath);
    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).existsSync(), isFalse);
    expect(File(p('demo.jar.disabled')).existsSync(), isTrue);
    expect(
      utf8.decode(readEntry(repacked.outPath, 'assets/x/lang/zh_cn.json')),
      contains('你好'),
    );
  });

  /// 造出指定 stem 的「原版 + 汉化输出」，返回汉化文件路径。
  String makeNamed(
    String stem, {
    bool withOriginal = true,
    bool originalDisabled = false,
  }) {
    final zh = p('${stem}_zh_cn.jar');
    File(zh).writeAsBytesSync(const [1, 2, 3, 4]);
    if (withOriginal) {
      final original = originalDisabled
          ? p('$stem.jar.disabled')
          : p('$stem.jar');
      File(original).writeAsBytesSync(const [9, 9]);
    }
    return zh;
  }

  group('批量禁用原版', () {
    test('originalJarState 四态判定', () {
      final a = makeNamed('alpha');
      final b = makeNamed('beta', originalDisabled: true);
      final c = makeNamed('gamma', withOriginal: false);
      expect(originalJarState(a), OriginalJarState.enabled);
      expect(originalJarState(b), OriginalJarState.disabled);
      expect(originalJarState(c), OriginalJarState.none);
      expect(originalJarState(p('plain.jar')), OriginalJarState.invalid);
      expect(
        originalJarState(p('missing_zh_cn.jar')),
        OriginalJarState.invalid,
      );
    });

    test('一次把整批原版全部禁用为 .disabled', () {
      final paths = [makeNamed('alpha'), makeNamed('beta'), makeNamed('gamma')];
      final r = applyLocalizedBatch(paths);

      expect(r.total, 3);
      expect(r.changed, 3);
      expect(r.failed, 0);
      for (final stem in ['alpha', 'beta', 'gamma']) {
        expect(File(p('$stem.jar')).existsSync(), isFalse);
        expect(File(p('$stem.jar.disabled')).existsSync(), isTrue);
        expect(File(p('${stem}_zh_cn.jar')).readAsBytesSync(), [
          1,
          2,
          3,
          4,
        ], reason: '汉化文件本身不能被改动');
      }
    });

    test('removeOriginal=true 整批只删启用原版、备份逐字节保留', () {
      final paths = [makeNamed('alpha'), makeNamed('beta')];
      // 翻译时 copy 模式生成的原版备份
      for (final stem in ['alpha', 'beta']) {
        File(p('$stem.jar.disabled')).writeAsBytesSync(const [7, 7]);
      }
      final r = applyLocalizedBatch(paths, removeOriginal: true);

      expect(r.changed, 2);
      expect(r.failed, 0);
      for (final stem in ['alpha', 'beta']) {
        expect(File(p('$stem.jar')).existsSync(), isFalse);
        expect(File(p('$stem.jar.disabled')).existsSync(), isTrue);
        expect(File(p('$stem.jar.disabled')).readAsBytesSync(), [7, 7]);
        expect(File(p('${stem}_zh_cn.jar')).existsSync(), isTrue);
      }
    });

    test('removeOriginal=true 只有 .disabled 时（翻译即禁用）不误删备份', () {
      final zh = makeNamed('solo', withOriginal: false);
      File(p('solo.jar.disabled')).writeAsBytesSync(const [9, 9]);
      final r = applyLocalizedBatch([zh], removeOriginal: true);

      expect(r.changed, 0, reason: '没有启用的原版，不应算作改动');
      expect(r.failed, 0);
      expect(File(p('solo.jar.disabled')).readAsBytesSync(), [9, 9]);
      expect(r.items.single.msg, contains('备份保留'));
    });

    test('混合状态：只改动启用的原版，失败项不影响其余', () {
      final a = makeNamed('alpha'); // 待禁用
      final b = makeNamed('beta', originalDisabled: true); // 已禁用
      final c = makeNamed('gamma', withOriginal: false); // 无原版
      final d = p('delta_zh_cn.jar'); // 汉化文件不存在
      final r = applyLocalizedBatch([a, b, c, d]);

      expect(r.total, 4);
      expect(r.changed, 1);
      expect(r.failed, 1);
      expect(r.succeeded, 3);
      expect(File(p('alpha.jar.disabled')).existsSync(), isTrue);
      expect(File(p('beta.jar.disabled')).existsSync(), isTrue);
      expect(File(p('gamma.jar')).existsSync(), isFalse);
      expect(r.items.last.ok, isFalse);
      expect(r.items.last.msg, contains('不存在'));
    });

    test('重复运行幂等，第二次不重复禁用', () {
      final a = makeNamed('alpha');
      expect(applyLocalizedBatch([a]).changed, 1);
      final again = applyLocalizedBatch([a]);
      expect(again.changed, 0);
      expect(again.failed, 0);
      expect(File(p('alpha.jar.disabled')).readAsBytesSync(), [9, 9]);
      expect(File(p('alpha_zh_cn.jar')).readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('重复路径自动去重', () {
      final a = makeNamed('alpha');
      final r = applyLocalizedBatch([a, a, a]);
      expect(r.total, 1);
      expect(r.changed, 1);
    });
  });
}
