// ignore_for_file: avoid_print
// 探针：确认 Windows 上 RandomAccessFile.lockSync 冲突时的异常形态，
// 供 core/instance_guard.dart 的「锁占用」判据使用。
// 运行：dart run tool/instance_lock_probe.dart
import 'dart:io';

void main() {
  final dir = Directory.systemTemp.createTempSync('mcl_lock_probe_');
  final f = File('${dir.path}${Platform.pathSeparator}probe.lock');
  final a = f.openSync(mode: FileMode.write);
  a.lockSync(FileLock.exclusive);
  print('句柄 A 加锁成功');

  RandomAccessFile? b;
  try {
    b = f.openSync(mode: FileMode.write);
    print('句柄 B openSync 成功（共享模式允许）');
    try {
      b.lockSync(FileLock.exclusive);
      print('句柄 B 加锁成功：同进程不冲突');
      b.unlockSync();
    } catch (e) {
      print('句柄 B 冲突异常类型 = ${e.runtimeType}');
      print('  toString = $e');
      if (e is FileSystemException) {
        print('  message      = ${e.message}');
        print('  path         = ${e.path}');
        print('  osError      = ${e.osError}');
        print('  errorCode    = ${e.osError?.errorCode}');
        print('  errorMessage = ${e.osError?.message}');
      }
    }
  } catch (e) {
    print('句柄 B openSync 异常 = ${e.runtimeType} / $e');
  } finally {
    b?.closeSync();
  }

  try {
    final bad = File(
      '${dir.path}${Platform.pathSeparator}missing'
      '${Platform.pathSeparator}x.lock',
    );
    bad.openSync(mode: FileMode.write).closeSync();
    print('异常：不存在的父目录竟打开成功');
  } catch (e) {
    print('目录不存在 openSync = ${e.runtimeType}');
    if (e is FileSystemException) {
      print('  errorCode = ${e.osError?.errorCode} / ${e.osError?.message}');
    }
  }

  // 验证 FileMode.writeOnly：能否在不截断已有内容的前提下打开/创建文件。
  final w = File('${dir.path}${Platform.pathSeparator}write_only.lock');
  try {
    final r = w.openSync(mode: FileMode.writeOnly);
    print('writeOnly 打开新文件成功，长度 = ${w.lengthSync()}');
    r.setPositionSync(0);
    r.writeStringSync('pid=12345\n');
    r.closeSync();
    final r2 = w.openSync(mode: FileMode.writeOnly);
    print('writeOnly 再次打开后长度 = ${w.lengthSync()}（>0 表示未截断）');
    print('  现有内容 = ${w.readAsStringSync().trim()}');
    r2.closeSync();
  } catch (e) {
    print('writeOnly 失败 = ${e.runtimeType} / $e');
  }

  a.unlockSync();
  a.closeSync();
  dir.deleteSync(recursive: true);
}
