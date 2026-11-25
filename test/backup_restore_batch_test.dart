// 批量还原备份：路径去重、新旧后缀兼容、跳过/失败统计、与删除原版的闭环。
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  setUp(
    () => tmp = Directory.systemTemp.createTempSync('restore_batch_test'),
  );
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 造出「原 jar + 汉化产物」同目录的场景，返回原 jar 路径。
  String makeJar(String stem, {List<int> bytes = const [1, 2, 3]}) {
    final jar = p('$stem.jar');
    File(jar).writeAsBytesSync(bytes);
    File(p('${stem}_zh_cn.jar')).writeAsBytesSync(const [7, 7]);
    return jar;
  }

  group('hasBackup', () {
    test('两种后缀都能识别，无备份返回 false', () {
      final a = makeJar('alpha');
      expect(hasBackup(a), isFalse);

      File(p('alpha.jar.disabled')).writeAsBytesSync(const [9]);
      expect(hasBackup(a), isTrue);
      File(p('alpha.jar.disabled')).deleteSync();
      expect(hasBackup(a), isFalse);

      final b = makeJar('beta');
      File(p('beta.jar.backup')).writeAsBytesSync(const [8]);
      expect(hasBackup(b), isTrue);
    });
  });

  group('restoreBackupBatch', () {
    test('整批还原：新旧后缀都支持，备份被移回消耗，汉化产物不删', () {
      final a = makeJar('alpha');
      final b = makeJar('beta');
      File(p('alpha.jar.disabled')).writeAsBytesSync(const [9, 9]);
      File(p('beta.jar.backup')).writeAsBytesSync(const [8, 8]);

      final r = restoreBackupBatch([a, b]);

      expect(r.total, 2);
      expect(r.restored, 2);
      expect(r.skipped, 0);
      expect(r.failed, 0);
      expect(r.succeeded, 2);
      expect(File(a).readAsBytesSync(), [9, 9]);
      expect(File(b).readAsBytesSync(), [8, 8]);
      expect(
        File(p('alpha.jar.disabled')).existsSync(),
        isFalse,
        reason: '新语义：备份被移动消耗，不再保留',
      );
      expect(File(p('beta.jar.backup')).existsSync(), isFalse);
      expect(
        File(p('alpha_zh_cn.jar')).readAsBytesSync(),
        [7, 7],
        reason: '汉化产物不改动',
      );
      expect(r.items.first.msg, contains('alpha.jar.disabled'));
      expect(r.items.last.msg, contains('beta.jar.backup'));
    });

    test('无备份的项跳过、不算失败，且原文件不被改动', () {
      final a = makeJar('alpha');
      final b = makeJar('beta');
      File(p('alpha.jar.disabled')).writeAsBytesSync(const [9]);

      final r = restoreBackupBatch([a, b]);

      expect(r.total, 2);
      expect(r.restored, 1);
      expect(r.skipped, 1);
      expect(r.failed, 0);
      expect(r.succeeded, 2);
      expect(File(b).readAsBytesSync(), [1, 2, 3]);
      expect(r.items.last.skipped, isTrue);
      expect(r.items.last.ok, isTrue);
      expect(r.items.last.msg, contains('无备份'));
    });

    test('重复路径自动去重', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled')).writeAsBytesSync(const [9]);

      final r = restoreBackupBatch([a, a, a]);

      expect(r.total, 1);
      expect(r.restored, 1);
    });

    test('两种备份同时存在时优先 .disabled', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled')).writeAsBytesSync(const [9]);
      File(p('alpha.jar.backup')).writeAsBytesSync(const [8]);

      final r = restoreBackupBatch([a]);

      expect(File(a).readAsBytesSync(), [9]);
      expect(r.items.single.msg, contains('.disabled'));
    });

    test('单项异常不影响其余项', () {
      // 原 jar 位置被目录占用：备份存在，但覆盖写回必然抛错
      // （注意不能用「备份路径是目录」来造错，File.existsSync 对目录返回 false，
      //   那种情况会被正确识别为「无备份」而跳过。）
      final bad = p('bad.jar');
      Directory(bad).createSync();
      File(p('bad.jar.disabled')).writeAsBytesSync(const [9]);
      final good = makeJar('good');
      File(p('good.jar.disabled')).writeAsBytesSync(const [9]);

      final r = restoreBackupBatch([bad, good]);

      expect(r.total, 2);
      expect(r.failed, 1);
      expect(r.restored, 1);
      expect(File(good).readAsBytesSync(), [9]);
      expect(r.items.first.msg, contains('还原失败'));
    });

    test('空列表返回空结果', () {
      final r = restoreBackupBatch(const <String>[]);
      expect(r.total, 0);
      expect(r.restored, 0);
      expect(r.skipped, 0);
      expect(r.failed, 0);
    });
  });

  group('与「勾选删除原版」的闭环', () {
    test('删除原版后批量还原能把原版找回来，字节一致', () {
      final a = makeJar('alpha');
      final original = File(a).readAsBytesSync();
      File(p('alpha.jar.disabled')).writeAsBytesSync(original);

      // 模拟上一轮：勾选「删除原版」只删 xxx.jar，备份保留
      final (applied, applyMsg) =
          applyLocalizedInPlace(p('alpha_zh_cn.jar'), removeOriginal: true);
      expect(applied, isTrue, reason: applyMsg);
      expect(File(a).existsSync(), isFalse);
      expect(File(p('alpha.jar.disabled')).existsSync(), isTrue);

      final r = restoreBackupBatch([a]);

      expect(r.restored, 1);
      expect(r.failed, 0);
      expect(File(a).readAsBytesSync(), original);
      expect(
        File(p('alpha.jar.disabled')).existsSync(),
        isFalse,
        reason: '新语义：备份被移动消耗，还原后不再保留',
      );
      expect(File(p('alpha_zh_cn.jar')).existsSync(), isTrue);
    });
  });

  // 禁用模式（以及应用汉化时的避让）会造出 xxx.jar.disabled.N。
  // 还原侧必须认识这些自己造出来的名字，否则用户只能手动改名。
  group('序号备份 .disabled.N', () {
    DateTime t(int minute) => DateTime(2026, 1, 1, 0, minute);

    void touch(String name, DateTime time) =>
        File(p(name)).setLastModifiedSync(time);

    String fileName(String path) =>
        path.replaceAll('\\', '/').split('/').last;

    test('只有 .disabled.1 时 hasBackup 与 restoreBackup 都能识别', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled.1')).writeAsBytesSync(const [9, 9]);

      expect(hasBackup(a), isTrue);
      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [9, 9]);
      expect(msg, contains('alpha.jar.disabled.1'));
      expect(
        File(p('alpha.jar.disabled.1')).existsSync(),
        isFalse,
        reason: '新语义：备份被移动消耗，不再保留',
      );
      expect(
        File(p('alpha_zh_cn.jar')).readAsBytesSync(),
        [7, 7],
        reason: '汉化产物不改动',
      );
    });

    test('中间序号缺失（只有 .disabled.3）也能还原', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled.3')).writeAsBytesSync(const [3]);

      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [3]);
      expect(msg, contains('alpha.jar.disabled.3'));
    });

    test('多个序号按「最近修改」优先，而不是按序号大小', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled.1')).writeAsBytesSync(const [1]);
      File(p('alpha.jar.disabled.9')).writeAsBytesSync(const [9]);
      touch('alpha.jar.disabled.1', t(5)); // 序号小但更新
      touch('alpha.jar.disabled.9', t(1));

      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [1]);
      expect(msg, contains('alpha.jar.disabled.1'));
    });

    test('时间戳相同时按数字序号降序（.10 优先于 .2 / .1）', () {
      final a = makeJar('alpha');
      for (final name in [
        'alpha.jar.disabled.1',
        'alpha.jar.disabled.2',
        'alpha.jar.disabled.10',
      ]) {
        File(p(name)).writeAsBytesSync(const [0]);
        touch(name, t(0));
      }
      File(p('alpha.jar.disabled.10')).writeAsBytesSync(const [10]);
      touch('alpha.jar.disabled.10', t(0));

      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [10]);
      expect(msg, contains('alpha.jar.disabled.10'));
    });

    test('.disabled 家族整体优先于更「新」的旧版 .backup', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled')).writeAsBytesSync(const [9]);
      File(p('alpha.jar.backup')).writeAsBytesSync(const [8]);
      touch('alpha.jar.disabled', t(1));
      touch('alpha.jar.backup', t(9));

      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [9]);
      expect(msg, contains('alpha.jar.disabled'));
    });

    test('.disabled.N 优先于旧版 .backup', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.disabled.2')).writeAsBytesSync(const [5]);
      File(p('alpha.jar.backup')).writeAsBytesSync(const [8]);

      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [5]);
      expect(msg, contains('alpha.jar.disabled.2'));
    });

    test('兼容 .backup.N（旧版格式的序号备份）', () {
      final a = makeJar('alpha');
      File(p('alpha.jar.backup.2')).writeAsBytesSync(const [7]);

      final (ok, msg) = restoreBackup(a);
      expect(ok, isTrue, reason: msg);
      expect(File(a).readAsBytesSync(), [7]);
      expect(msg, contains('alpha.jar.backup.2'));
    });

    test('backupCandidates 的完整优先级顺序', () {
      final a = makeJar('alpha');
      for (final name in [
        'alpha.jar.disabled',
        'alpha.jar.disabled.2',
        'alpha.jar.disabled.10',
        'alpha.jar.backup',
        'alpha.jar.backup.2',
      ]) {
        File(p(name)).writeAsBytesSync(const [0]);
        touch(name, t(0));
      }

      expect(
        backupCandidates(a).map(fileName).toList(),
        [
          'alpha.jar.disabled.10',
          'alpha.jar.disabled.2',
          'alpha.jar.disabled',
          'alpha.jar.backup.2',
          'alpha.jar.backup',
        ],
      );
    });

    test('相似文件名、同名目录都不会被误认为备份', () {
      final a = makeJar('alpha');
      for (final name in [
        'alpha.jar.disabled.bak',
        'alpha.jar.disabled.1.txt',
        'alpha.jar.disabled.x',
        'alpha.jar2.disabled.1',
        'alpha_other.jar.disabled.1',
      ]) {
        File(p(name)).writeAsBytesSync(const [9]);
      }
      Directory(p('alpha.jar.disabled.3')).createSync(); // 目录不是文件

      expect(hasBackup(a), isFalse);
      final (ok, msg) = restoreBackup(a);
      expect(ok, isFalse);
      expect(msg, contains('未找到备份文件'));
      expect(msg, contains('alpha.jar.disabled'));
      expect(msg, contains('alpha.jar.backup'));
      expect(File(a).readAsBytesSync(), [1, 2, 3], reason: '原文件未被改动');

      expect(isDisabledModFileName('alpha.jar.disabled.1'), isTrue);
      expect(isDisabledModFileName('alpha.jar.disabled.bak'), isFalse);
      expect(isDisabledModFileName('alpha.jar.disabled.1.txt'), isFalse);
    });

    test('批量还原把只有序号备份的项计入并还原', () {
      final a = makeJar('alpha');
      final b = makeJar('beta');
      File(p('alpha.jar.disabled.2')).writeAsBytesSync(const [5]);

      final r = restoreBackupBatch([a, b]);

      expect(r.total, 2);
      expect(r.restored, 1);
      expect(r.skipped, 1);
      expect(r.failed, 0);
      expect(r.succeeded, 2);
      expect(File(a).readAsBytesSync(), [5]);
      expect(File(b).readAsBytesSync(), [1, 2, 3]);
      expect(r.items.first.msg, contains('alpha.jar.disabled.2'));
      expect(r.items.last.skipped, isTrue);
    });

    test('只有 .disabled.N 时原版状态与冲突检测仍自洽', () {
      final a = makeJar('alpha');
      File(a).deleteSync();
      File(p('alpha.jar.disabled.1')).writeAsBytesSync(const [9]);
      final zh = p('alpha_zh_cn.jar');

      expect(originalJarExists(zh), isTrue);
      expect(originalJarState(zh), OriginalJarState.disabled);
      expect(modsTargetExists(zh, tmp.path), isTrue);
      expect(hasBackup(a), isTrue);
    });
  });
}
