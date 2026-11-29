// 备份模式开关（PCL 的 xxx.jar.disabled）端到端测试：
// 配置往返、repackJar / repackJarAsync 两种模式、同名避让、还原兼容、流程透传。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:test/test.dart';

void main() {
  const langEntry = 'assets/demo/lang/en_us.json';
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('backup_mode_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  String makeJar(String name) {
    final path = p(name);
    final ar = Archive()
      ..addFile(
        ArchiveFile.bytes(langEntry, utf8.encode('{"a":"Hello","b":"World"}')),
      );
    File(path).writeAsBytesSync(ZipEncoder().encode(ar));
    return path;
  }

  Future<(Map<String, String>, List<String>)> emptyBackend(
    Map<String, String> flat,
  ) async =>
      (<String, String>{}, <String>[]);

  group('AppConfig 备份模式', () {
    test('saveConfig → loadFrom 往返保持 disable', () {
      final cfg = AppConfig(dataDir: tmp.path)..backupMode = 'disable';
      cfg.saveConfig();

      final data = jsonDecode(
        File(cfg.configPath).readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(data['backupMode'], 'disable');
      expect(AppConfig.loadFrom(tmp.path).backupMode, 'disable');
    });

    test('老 config.json 无 backupMode 字段时默认 copy', () {
      File(p('config.json')).writeAsStringSync('{"themeMode":"dark"}');
      final cfg = AppConfig.loadFrom(tmp.path);
      expect(cfg.backupMode, 'copy');
      expect(cfg.themeMode, 'dark'); // 其它字段不受影响
    });

    test('getter 映射到打包层枚举', () {
      final cfg = AppConfig(dataDir: tmp.path);
      expect(cfg.jarBackupMode, JarBackupMode.copyDisabled);
      cfg.backupMode = 'disable';
      expect(cfg.jarBackupMode, JarBackupMode.disableOriginal);
      cfg.backupMode = '未知值';
      expect(cfg.jarBackupMode, JarBackupMode.copyDisabled); // 坏值安全回退
    });
  });

  group('repackJar 备份模式', () {
    test('默认 copyDisabled：生成 .jar.disabled，原 jar 保留且内容一致', () {
      final jar = makeJar('copy.jar');
      final orig = File(jar).readAsBytesSync();

      final r = repackJar(jar, langEntry, utf8.encode('{"a":"你好"}'));

      expect(r.backupPath, p('copy.jar.disabled'));
      expect(r.backupWarning, isNull);
      expect(File(jar).existsSync(), isTrue, reason: '原版仍启用');
      expect(File(r.backupPath!).readAsBytesSync(), orig);
      expect(File(r.outPath).existsSync(), isTrue);
      expect(File(p('copy.jar.backup')).existsSync(), isFalse);
    });

    test('disableOriginal：原 jar 被重命名，不额外复制', () {
      final jar = makeJar('disable.jar');
      final orig = File(jar).readAsBytesSync();

      final r = repackJar(
        jar,
        langEntry,
        utf8.encode('{"a":"你好"}'),
        backupMode: JarBackupMode.disableOriginal,
      );

      expect(r.backupPath, p('disable.jar.disabled'));
      expect(File(jar).existsSync(), isFalse, reason: '原版已禁用');
      expect(File(r.backupPath!).readAsBytesSync(), orig);
      expect(File(r.outPath).existsSync(), isTrue);
      // 只有一份原版文件，没有多余副本
      expect(File(p('disable.jar.disabled')).existsSync(), isTrue);
      expect(File(p('disable_zh_cn.jar')).existsSync(), isTrue);
      expect(File(p('disable.jar.disabled.1')).existsSync(), isFalse);
      expect(File(p('disable.jar.backup')).existsSync(), isFalse);
    });

    test('inPlace：汉化产物占用原文件名，原版另存 .disabled', () {
      final jar = makeJar('inplace.jar');
      final orig = File(jar).readAsBytesSync();

      final r = repackJar(
        jar,
        langEntry,
        utf8.encode('{"a":"你好","b":"世界"}'),
        inPlace: true,
      );

      // 输出路径 = 原路径（不带 _zh_cn），内容是汉化后的。
      expect(r.outPath, jar);
      expect(File(p('inplace_zh_cn.jar')).existsSync(), isFalse);
      expect(utf8.decode(readEntry(jar, 'assets/demo/lang/zh_cn.json')),
          contains('你好'));
      // 原版保存在 .disabled，字节与原文件一致。
      expect(r.backupPath, p('inplace.jar.disabled'));
      expect(File(r.backupPath!).readAsBytesSync(), orig);
    });

    test('inPlace + noBackup/none：不产生 .disabled，仍就地写汉化', () {
      for (final useNone in [true, false]) {
        final jar = makeJar('inplace_none_$useNone.jar');
        final r = repackJar(
          jar,
          langEntry,
          utf8.encode('{"a":"你好"}'),
          inPlace: true,
          backupMode: useNone ? JarBackupMode.none : null,
          noBackup: !useNone,
        );
        expect(r.outPath, jar);
        expect(r.backupPath, isNull);
        expect(File('$jar.disabled').existsSync(), isFalse);
        expect(utf8.decode(readEntry(jar, 'assets/demo/lang/zh_cn.json')),
            contains('你好'));
      }
    });

    test('inPlace + disableOriginal 归一为 .disabled 单份备份', () {
      final jar = makeJar('inplace_disable.jar');
      final orig = File(jar).readAsBytesSync();
      // 预置一份 .disabled，确认不会避让出 .disabled.1
      File('$jar.disabled').writeAsBytesSync(orig);
      final r = repackJar(
        jar,
        langEntry,
        utf8.encode('{"a":"你好"}'),
        inPlace: true,
        backupMode: JarBackupMode.disableOriginal,
      );
      expect(r.backupPath, '$jar.disabled');
      expect(File('$jar.disabled.1').existsSync(), isFalse);
      expect(File(jar).readAsBytesSync(), isNot(equals(orig)));
    });

    test('noBackup 与显式 none 都不产生备份、不动原版', () {
      for (final useNamed in [true, false]) {
        final jar = makeJar('none_$useNamed.jar');
        final r = useNamed
            ? repackJar(
                jar,
                langEntry,
                utf8.encode('{"a":"你好"}'),
                backupMode: JarBackupMode.none,
              )
            : repackJar(
                jar,
                langEntry,
                utf8.encode('{"a":"你好"}'),
                noBackup: true,
              );
        expect(r.backupPath, isNull);
        expect(File(jar).existsSync(), isTrue);
        expect(File('$jar.disabled').existsSync(), isFalse);
        expect(File('$jar.backup').existsSync(), isFalse);
      }
    });

    test('已有 .disabled 时 copy 复用、绝不覆盖', () {
      final jar = makeJar('keep.jar');
      File(p('keep.jar.disabled')).writeAsBytesSync([9, 9, 9]);

      final r = repackJar(jar, langEntry, utf8.encode('{"a":"你好"}'));

      expect(r.backupPath, p('keep.jar.disabled'));
      expect(File(p('keep.jar.disabled')).readAsBytesSync(), [9, 9, 9]);
      expect(File(p('keep.jar.disabled.1')).existsSync(), isFalse);
    });

    test('已有 .disabled 时 disable 避让成 .disabled.1，不覆盖', () {
      final jar = makeJar('avoid.jar');
      final orig = File(jar).readAsBytesSync();
      File(p('avoid.jar.disabled')).writeAsBytesSync([9, 9, 9]);

      final r = repackJar(
        jar,
        langEntry,
        utf8.encode('{"a":"你好"}'),
        backupMode: JarBackupMode.disableOriginal,
      );

      expect(r.backupPath, p('avoid.jar.disabled.1'));
      expect(File(p('avoid.jar.disabled')).readAsBytesSync(), [9, 9, 9]);
      expect(File(r.backupPath!).readAsBytesSync(), orig);
      expect(File(jar).existsSync(), isFalse);
    });
  });

  group('repackJarAsync（isolate 路径）备份模式一致', () {
    test('copyDisabled', () async {
      final jar = makeJar('async_copy.jar');
      final orig = File(jar).readAsBytesSync();

      final r = await repackJarAsync(
        jar,
        langEntry,
        utf8.encode('{"a":"你好"}'),
        backupMode: JarBackupMode.copyDisabled,
      );

      expect(r.backupPath, p('async_copy.jar.disabled'));
      expect(File(jar).existsSync(), isTrue);
      expect(File(r.backupPath!).readAsBytesSync(), orig);
    });

    test('disableOriginal', () async {
      final jar = makeJar('async_disable.jar');
      final orig = File(jar).readAsBytesSync();

      final r = await repackJarAsync(
        jar,
        langEntry,
        utf8.encode('{"a":"你好"}'),
        backupMode: JarBackupMode.disableOriginal,
      );

      expect(r.backupPath, p('async_disable.jar.disabled'));
      expect(File(jar).existsSync(), isFalse);
      expect(File(r.backupPath!).readAsBytesSync(), orig);
      expect(File(r.outPath).existsSync(), isTrue);
    });
  });

  group('restoreBackup 兼容新旧后缀', () {
    test('优先 PCL 格式 .disabled', () {
      final jar = p('demo.jar');
      File(jar).writeAsBytesSync([1]);
      File('$jar.disabled').writeAsBytesSync([9]);
      File('$jar.backup').writeAsBytesSync([7]);

      final (ok, _) = restoreBackup(jar);
      expect(ok, isTrue);
      expect(File(jar).readAsBytesSync(), [9]);
      // 新语义：备份被移动消耗，不再保留。
      expect(File('$jar.disabled').existsSync(), isFalse);
    });

    test('只有旧版 .backup 时仍能还原，备份被移动消耗', () {
      final jar = p('demo.jar');
      File(jar).writeAsBytesSync([1]);
      File('$jar.backup').writeAsBytesSync([7]);

      final (ok, _) = restoreBackup(jar);
      expect(ok, isTrue);
      expect(File(jar).readAsBytesSync(), [7]);
      expect(File('$jar.backup').existsSync(), isFalse);
    });

    test('两者都没有 → 失败并列出两个候选', () {
      final jar = p('demo.jar');
      File(jar).writeAsBytesSync([1]);

      final (ok, msg) = restoreBackup(jar);
      expect(ok, isFalse);
      expect(msg, contains('demo.jar.disabled'));
      expect(msg, contains('demo.jar.backup'));
      expect(File(jar).readAsBytesSync(), [1]);
    });
  });

  group('repackJar 自造自认闭环', () {
    test('disable 模式避让出的 .disabled.1 能被还原侧识别并还回当前原版', () {
      final jar = makeJar('loop.jar');
      final orig = File(jar).readAsBytesSync();
      // 上次翻译留下的旧备份，时间明显更早
      final old = p('loop.jar.disabled');
      File(old).writeAsBytesSync([9, 9, 9]);
      File(old).setLastModifiedSync(DateTime(2026, 1, 1));

      final r = repackJar(
        jar,
        langEntry,
        utf8.encode('{"a":"你好"}'),
        backupMode: JarBackupMode.disableOriginal,
      );
      expect(r.backupPath, p('loop.jar.disabled.1'));
      expect(File(jar).existsSync(), isFalse, reason: '原版已被禁用');

      // 还原侧必须认出自己刚造出来的名字，且优先选当前原版而非旧备份
      expect(hasBackup(jar), isTrue);
      expect(backupCandidates(jar).first, p('loop.jar.disabled.1'));
      final (ok, msg) = restoreBackup(jar);
      expect(ok, isTrue, reason: msg);
      expect(File(jar).readAsBytesSync(), orig);
      expect(msg, contains('loop.jar.disabled.1'));
      expect(File(old).readAsBytesSync(), [9, 9, 9], reason: '旧备份不动');
    });
  });

  group('localizeSingleJar 透传模式', () {
    test('默认 copy：原版保留 + .disabled 备份', () async {
      final jar = makeJar('flow_copy.jar');
      final r = await localizeSingleJar(jar, backend: emptyBackend);

      expect(r.backupPath, p('flow_copy.jar.disabled'));
      expect(File(jar).existsSync(), isTrue);
      expect(File(r.outPath).existsSync(), isTrue);
    });

    test('disable：原版被禁用，产物仍生成且无备份警告', () async {
      final jar = makeJar('flow_disable.jar');
      final r = await localizeSingleJar(
        jar,
        backend: emptyBackend,
        backupMode: JarBackupMode.disableOriginal,
      );

      expect(r.backupPath, p('flow_disable.jar.disabled'));
      expect(File(jar).existsSync(), isFalse);
      expect(File(r.outPath).existsSync(), isTrue);
      expect(r.warnings1, isEmpty);
    });
  });

  group('与「应用汉化」链路的交互', () {
    test('copy 模式已有 .disabled 时，应用汉化避让保留两份原版不丢数据', () {
      makeJar('apply.jar');
      File(p('apply_zh_cn.jar')).writeAsBytesSync([2, 2]); // 汉化产物
      File(p('apply.jar.disabled')).writeAsBytesSync([9, 9]); // 翻译时的备份

      final (ok, msg) = applyLocalizedInPlace(p('apply_zh_cn.jar'));

      expect(ok, isTrue, reason: msg);
      expect(File(p('apply.jar')).existsSync(), isFalse);
      expect(
        File(p('apply.jar.disabled')).readAsBytesSync(),
        isNotEmpty,
        reason: '当前原版被禁用为 .disabled',
      );
      expect(File(p('apply.jar.disabled.1')).readAsBytesSync(), [9, 9]);
      expect(File(p('apply_zh_cn.jar')).readAsBytesSync(), [2, 2]);
    });

    test('disable 模式下应用汉化识别为「原版已禁用」并跳过重复操作', () {
      final jar = makeJar('applied.jar');
      // 模拟翻译即禁用：原 jar 只剩 .disabled + 汉化产物
      File(p('applied.jar.disabled'))
          .writeAsBytesSync(File(jar).readAsBytesSync());
      File(jar).deleteSync();
      File(p('applied_zh_cn.jar')).writeAsBytesSync([2, 2]);

      expect(
        originalJarState(p('applied_zh_cn.jar')),
        OriginalJarState.disabled,
      );
      final (ok, msg) = applyLocalizedInPlace(p('applied_zh_cn.jar'));
      expect(ok, isTrue, reason: msg);
      expect(File(p('applied.jar')).existsSync(), isFalse);
    });
  });
}
