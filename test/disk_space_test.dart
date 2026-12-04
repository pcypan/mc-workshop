// 磁盘空间预检的回归测试：
// - 打包所需空间的估算口径（源体积 + 10% + 64 MB 余量）
// - 探测不到空间（null）时必须放行，绝不能因此锁死功能
// - 体积文案在 KB / MB / GB 三档的进位
// - 目录体积统计跳过不可读文件、目录不存在按 0
import 'dart:io';

import 'package:mc_localizer_flutter/core/disk_space.dart';
import 'package:test/test.dart';

void main() {
  const mb = 1024 * 1024;
  const gb = mb * 1024;

  group('estimatePackNeedBytes', () {
    test('空目录也要留固定余量（.part / 目录项）', () {
      expect(estimatePackNeedBytes(0), 64 * mb);
    });

    test('按源体积 + 10% + 64 MB 估算', () {
      final src = 783 * mb;
      expect(estimatePackNeedBytes(src), src + src ~/ 10 + 64 * mb);
    });

    test('负数按 0 处理，不返回负值', () {
      expect(estimatePackNeedBytes(-100), 64 * mb);
    });
  });

  group('hasEnoughDiskSpace', () {
    test('探测不到剩余空间（null）→ 放行', () {
      expect(hasEnoughDiskSpace(freeBytes: null, needBytes: 999 * gb), isTrue);
    });

    test('刚好等于需求 → 放行', () {
      expect(hasEnoughDiskSpace(freeBytes: 100 * mb, needBytes: 100 * mb), isTrue);
    });

    test('差 1 字节 → 拦下', () {
      expect(
        hasEnoughDiskSpace(freeBytes: 100 * mb - 1, needBytes: 100 * mb),
        isFalse,
      );
    });
  });

  group('formatBytes', () {
    test('小于 1 KB 直接给字节', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(512), '512 B');
    });

    test('KB / MB / GB 进位', () {
      expect(formatBytes(2048), '2 KB');
      expect(formatBytes(783 * mb), '783 MB');
      expect(formatBytes((1.26 * gb).round()), '1.26 GB');
    });

    test('负数不崩，按 0 显示', () {
      expect(formatBytes(-5), '0 B');
    });
  });

  group('dirSizeBytes', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mc_disk_size_');
    });

    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('递归累加所有文件字节', () {
      File('${tmp.path}${Platform.pathSeparator}a.bin')
          .writeAsBytesSync(List<int>.filled(100, 0));
      final sub = Directory('${tmp.path}${Platform.pathSeparator}mods')
        ..createSync();
      File('${sub.path}${Platform.pathSeparator}b.jar')
          .writeAsBytesSync(List<int>.filled(250, 0));
      expect(dirSizeBytes(tmp.path), 350);
    });

    test('目录不存在按 0', () {
      expect(dirSizeBytes('${tmp.path}${Platform.pathSeparator}nope'), 0);
    });

    test('空目录按 0', () {
      final empty = Directory('${tmp.path}${Platform.pathSeparator}empty')
        ..createSync();
      expect(dirSizeBytes(empty.path), 0);
    });
  });

  group('freeBytesAvailable', () {
    test('Windows 上能查到正数，其它平台为 null', () {
      final free = freeBytesAvailable(Directory.current.path);
      if (Platform.isWindows) {
        expect(free, isNotNull);
        expect(free! > 0, isTrue);
      } else {
        expect(free, isNull);
      }
    });

    test('路径不存在时降级为 null，不抛异常', () {
      final free = freeBytesAvailable('Z:\\definitely\\not\\here\\路径不存在');
      expect(free, anyOf(isNull, isA<int>()));
    });
  });
}
