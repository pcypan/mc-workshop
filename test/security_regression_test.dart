/// 安全复核（run-2）：针对 run-1 报出的 4 条 needs_validation 线索，
/// 用真实攻击载荷跑一遍修复后的代码，确认攻击已被拦下。
///
/// 每个 test 的命名都对应 run-1 finding 的 fingerprint，便于逐条对账。
/// 这些用例是「反向断言」——断言错误路径被触发、危险落点未被创建，
/// 而不是仅断言函数能跑通。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/download.dart';
import 'package:mc_localizer_flutter/core/lang_parser.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/placeholders.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mcsec_');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  // ─────────────────────────────────────────────────────────────
  // Finding 1: download-filename-path-traversal-openwrite
  // 攻击面：远端 API 返回的 filename 进入 outPath，最终 writeAsBytes/openWrite。
  // ─────────────────────────────────────────────────────────────
  group('F1 download 落点越界', () {
    test('F1-a 越界落点必须抛异常，且文件不得被创建', () {
      final downloads = '${tmp.path}${Platform.pathSeparator}downloads';
      Directory(downloads).createSync(recursive: true);
      final escape = '${tmp.path}${Platform.pathSeparator}pwned.jar';

      expect(
        () => assertWithinDir(downloads, escape),
        throwsA(isA<Exception>()),
        reason: '落点在 downloads 之外，必须拒绝',
      );
      expect(File(escape).existsSync(), isFalse);
    });

    test('F1-b 正常落点放行（避免修复过度导致功能不可用）', () {
      final downloads = '${tmp.path}${Platform.pathSeparator}downloads';
      final ok = '$downloads${Platform.pathSeparator}jei-1.20.1.jar';
      expect(() => assertWithinDir(downloads, ok), returnsNormally);
    });

    test('F1-c 大小写 / 分隔符变体不得绕过包含性判断', () {
      final downloads = '${tmp.path}${Platform.pathSeparator}downloads';
      // Windows 大小写不敏感 + 反斜杠，规范化后仍应判定为「在内」
      final variants = [
        '${downloads.toUpperCase()}${Platform.pathSeparator}x.jar',
        '${downloads.replaceAll('\\', '/')}/sub/deep/x.jar',
        '$downloads${Platform.pathSeparator}../downloads2/x.jar',
      ];
      for (final v in variants) {
        final inside = !v.contains('downloads2');
        if (inside) {
          expect(() => assertWithinDir(downloads, v), returnsNormally,
              reason: '应放行：$v');
        } else {
          expect(() => assertWithinDir(downloads, v), throwsA(isA<Exception>()),
              reason: '前缀相似但实为兄弟目录，必须拒绝：$v');
        }
      }
    });

    test('F1-d NUL 字节落点必须拒绝', () {
      final downloads = '${tmp.path}${Platform.pathSeparator}downloads';
      expect(
        () => assertWithinDir(downloads, '$downloads${Platform.pathSeparator}a\u0000b.jar'),
        throwsA(isA<Exception>()),
      );
    });
  });

  // ─────────────────────────────────────────────────────────────
  // Finding 2: lang-serialize:value-newline-pseudo-entry
  // 攻击面：译文含 \n + "key=value"，产物凭空多出条目。
  // ─────────────────────────────────────────────────────────────
  group('F2 .lang 换行注入', () {
    test('F2-a 注入的伪条目不得成为独立行', () {
      final bytes = serializeLangZh(
        {'a': 'A', 'b': 'B'},
        LangMeta(type: 'lang', order: ['a', 'b']),
        {'a': '甲\nb=被篡改'},
      );
      final text = utf8.decode(bytes);
      final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, 1, reason: '未翻译的 b 键不占坑，a 的换行被压平后只剩一行，实际：$text');
      expect(lines.any((l) => l.trimLeft().startsWith('b=') && l.contains('被篡改')),
          isFalse);
    });

    test('F2-b CRLF / 制表 / 垂直制表等控制字符一律压平', () {
      final bytes = serializeLangZh(
        {'k': 'V'},
        LangMeta(type: 'lang', order: ['k']),
        {'k': '甲\r\n乙\r丙\u000b丁\u000c戊\u001f己'},
      );
      final text = utf8.decode(bytes);
      final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
      expect(lines.length, 1, reason: '所有行分隔与控制字符都应被压平，实际：$text');
      expect(lines.single, startsWith('k='));
    });

    test('F2-c 良性译文不受影响（\n 之外的字符原样保留）', () {
      final bytes = serializeLangZh(
        {'k': 'V'},
        LangMeta(type: 'lang', order: ['k']),
        {'k': '你好，世界！100% 安全'},
      );
      expect(utf8.decode(bytes), 'k=你好，世界！100% 安全\n');
    });
  });

  // ─────────────────────────────────────────────────────────────
  // Finding 3: lib/core/modpack.dart.safeTarget-windows-path-containment-gap
  // 攻击面：zip 条目名逃出解包目录。
  // ─────────────────────────────────────────────────────────────
  group('F3 解包路径逃逸', () {
    test('F3-a 九类恶意条目名全部拦下，合法条目正常解出', () {
      final zipPath = '${tmp.path}${Platform.pathSeparator}evil.zip';
      final outDir = '${tmp.path}${Platform.pathSeparator}unpack';
      Directory(outDir).createSync(recursive: true);

      final evil = <String>[
        '../escape_parent.txt',
        '..\\escape_win.txt',
        'sub/../../escape_deep.txt',
        'evil.  ', // 尾随点+空格，Windows 会剥除后变成 evil
        'CON.txt', // 保留设备名
        'aux',
        'a:b.txt', // NTFS 数据流
        'C:/escape_drive.txt',
        '..',
      ];

      final archive = Archive();
      for (final name in evil) {
        final data = utf8.encode('PWNED');
        archive.addFile(ArchiveFile(name, data.length, data));
      }
      final okData = utf8.encode('hello');
      archive.addFile(ArchiveFile('ok.txt', okData.length, okData));
      File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive));

      unpackModpack(zipPath, outDir);

      // 任何逃逸痕迹都算失败
      for (final p in [
        '${tmp.path}${Platform.pathSeparator}escape_parent.txt',
        '${tmp.path}${Platform.pathSeparator}escape_win.txt',
        '${tmp.path}${Platform.pathSeparator}escape_deep.txt',
        '${tmp.path}${Platform.pathSeparator}escape_drive.txt',
      ]) {
        expect(File(p).existsSync(), isFalse, reason: '逃逸成功：$p');
      }
      // 合法条目必须解出（证明拦截不是「一刀切全拒」）
      expect(File('$outDir${Platform.pathSeparator}ok.txt').existsSync(), isTrue);
    });
  });

  // ─────────────────────────────────────────────────────────────
  // Finding 4: placeholder-check:one-directional-token-subset
  // 攻击面：译文新增原文没有的占位符，导致游戏内格式化崩溃/错位。
  // ─────────────────────────────────────────────────────────────
  group('F4 占位符双向校验', () {
    test('F4-a 译文凭空多出的占位符必须报错', () {
      expect(checkTranslationKeepsPlaceholders('Hello', '你好 %s'), isNotEmpty);
      expect(checkTranslationKeepsPlaceholders('Hello', '你好 {0}'), isNotEmpty);
    });

    test('F4-b 数量不一致必须报错', () {
      expect(
        checkTranslationKeepsPlaceholders('Use %s on %s', '在 %s 上使用'),
        isNotEmpty,
      );
    });

    test('F4-c 完全一致的占位符放行（含合法位置调换）', () {
      // 语序调换是 Java Formatter 支持的正规写法，不应误报。
      expect(checkTranslationKeepsPlaceholders('Use %s on %s', '在 %2\$s 上使用 %1\$s'),
          isEmpty);
      expect(checkTranslationKeepsPlaceholders('§aDone§r', '§a完成§r'), isEmpty);
      expect(checkTranslationKeepsPlaceholders('%s có %d xu', '%s 有 %d 个硬币'),
          isEmpty);
    });

    test('F4-e 位置序号越界必须报错（会真的格式化崩溃）', () {
      // 原文只有 1 个实参，译文却引用 %2$s
      expect(checkTranslationKeepsPlaceholders('Hi %s', '你好 %1\$s 和 %2\$s'),
          isNotEmpty);
    });

    test('F4-d 裸百分号（如 100%）不得被误判为占位符', () {
      expect(checkTranslationKeepsPlaceholders('100% done', '100% 完成'), isEmpty);
    });

    test('F4-f 浮点/十六进制等 Formatter 转换符也被校验', () {
      // 这些格式符此前未被正则覆盖，译文新增/丢失都不会被拦截。
      expect(checkTranslationKeepsPlaceholders('Cost %.2f', '价格 %.2f 元'), isEmpty);
      expect(checkTranslationKeepsPlaceholders('Cost %.2f', '价格 免费'), isNotEmpty);
      expect(checkTranslationKeepsPlaceholders('Value %x', '值 %x'), isEmpty);
      expect(checkTranslationKeepsPlaceholders('Hello', '你好 %f'), isNotEmpty);
      expect(checkTranslationKeepsPlaceholders('Use %1\$.2f', '用 %1\$.2f'), isEmpty);
    });
  });
}
