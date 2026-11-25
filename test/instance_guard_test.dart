// 单实例守卫回归测试（豆包第五次复测优化版 P0-1 / P0-2）：
// ① 检测失败必须降级放行，绝不能让软件打不开；
// ② 真正的锁占用仍要拦住双开，不能把防双开一起弄丢；
// ③ 锁可显式释放，便于同一进程内多用例隔离。
import 'dart:io';

import 'package:mc_localizer_flutter/core/instance_guard.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    releaseInstanceLock();
    tmp = Directory.systemTemp.createTempSync('mcl_guard_test_');
  });

  tearDown(() {
    releaseInstanceLock();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) =>
      '${tmp.path}${Platform.pathSeparator}$name';

  test('正常情况下成功拿锁，返回 true', () {
    expect(acquireInstanceLock(lockFilePath: p('app.lock')), isTrue);
    expect(File(p('app.lock')).existsSync(), isTrue);
  });

  test('锁已被其它句柄占用时仍拦截双开，返回 false', () {
    final path = p('busy.lock');
    final holder = File(path).openSync(mode: FileMode.write);
    holder.lockSync(FileLock.exclusive);
    addTearDown(() {
      try {
        holder.unlockSync();
      } catch (_) {}
      holder.closeSync();
    });
    // Windows 实测此场景抛 FileSystemException / errno 33，
    // 必须被识别成「已有实例」而不是降级放行。
    expect(acquireInstanceLock(lockFilePath: path), isFalse);
  });

  test('父目录不存在（等效 %TEMP% 不可写）时降级放行', () {
    final path = '${p('missing')}${Platform.pathSeparator}app.lock';
    expect(acquireInstanceLock(lockFilePath: path), isTrue);
  });

  test('锁路径本身是目录时降级放行', () {
    final path = p('a_dir');
    Directory(path).createSync();
    expect(acquireInstanceLock(lockFilePath: path), isTrue);
  });

  test('降级放行不持有锁，后续拿锁不受影响', () {
    final bad = '${p('missing')}${Platform.pathSeparator}app.lock';
    expect(acquireInstanceLock(lockFilePath: bad), isTrue);
    expect(acquireInstanceLock(lockFilePath: p('good.lock')), isTrue);
  });

  test('显式释放后可重新拿同一把锁', () {
    final path = p('re.lock');
    expect(acquireInstanceLock(lockFilePath: path), isTrue);
    releaseInstanceLock();
    expect(acquireInstanceLock(lockFilePath: path), isTrue);
  });
}
