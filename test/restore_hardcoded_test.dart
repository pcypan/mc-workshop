// 硬编码写回备份（.jar.disabled）的还原兼容性与「应用汉化」冲突防御测试。
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  setUp(
    () => tmp = Directory.systemTemp.createTempSync('restore_hardcoded_test'),
  );
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  void makeJar({
    required List<int> current,
    List<int>? disabled,
    List<int>? backup,
  }) {
    File(p('demo.jar')).writeAsBytesSync(current);
    if (disabled != null) {
      File(p('demo.jar.disabled')).writeAsBytesSync(disabled);
    }
    if (backup != null) File(p('demo.jar.backup')).writeAsBytesSync(backup);
  }

  test('优先从 xxx.jar.disabled 还原', () {
    makeJar(current: [1], disabled: [9], backup: [7]);
    final (ok, msg) = restoreHardcodedBackup(p('demo.jar'));

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).readAsBytesSync(), [9]);
    expect(msg, contains('demo.jar.disabled'));
  });

  test('兼容旧版 xxx.jar.backup', () {
    makeJar(current: [1], backup: [7]);
    final (ok, msg) = restoreHardcodedBackup(p('demo.jar'));

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).readAsBytesSync(), [7]);
    expect(msg, contains('demo.jar.backup'));
  });

  test('两种备份都没有时返回失败且列出候选', () {
    makeJar(current: [1]);
    final (ok, msg) = restoreHardcodedBackup(p('demo.jar'));

    expect(ok, isFalse);
    expect(msg, contains('未找到备份文件'));
    expect(msg, contains('demo.jar.disabled'));
    expect(msg, contains('demo.jar.backup'));
    expect(File(p('demo.jar')).readAsBytesSync(), [1]);
  });

  test('通用 restoreBackup 优先 PCL 格式 .disabled', () {
    makeJar(current: [1], disabled: [9], backup: [7]);
    final (ok, msg) = restoreBackup(p('demo.jar'));

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).readAsBytesSync(), [9]);
    expect(msg, contains('demo.jar.disabled'));
  });

  test('通用 restoreBackup 只有旧版 .backup 时仍能还原', () {
    makeJar(current: [1], backup: [7]);
    final (ok, msg) = restoreBackup(p('demo.jar'));

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).readAsBytesSync(), [7]);
    expect(msg, contains('demo.jar.backup'));
  });

  test('硬编码还原也认识同名避让生成的 .jar.disabled.N', () {
    makeJar(current: [1]);
    File(p('demo.jar.disabled.2')).writeAsBytesSync([8]);

    final (ok, msg) = restoreHardcodedBackup(p('demo.jar'));

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).readAsBytesSync(), [8]);
    expect(msg, contains('demo.jar.disabled.2'));
    // 新语义：备份被移动消耗，不再保留。
    expect(File(p('demo.jar.disabled.2')).existsSync(), isFalse);
  });

  test('应用汉化时先挪开已有 .disabled，避免覆盖硬编码原版备份', () {
    final zh = p('demo_zh_cn.jar');
    File(zh).writeAsBytesSync([2, 2]);
    File(p('demo.jar')).writeAsBytesSync([1, 1]); // 硬编码改写后的当前 jar
    File(p('demo.jar.disabled')).writeAsBytesSync([9, 9]); // 未修改的原版备份

    final (ok, msg) = installToModsDir(zh, tmp.path);

    expect(ok, isTrue, reason: msg);
    expect(File(p('demo.jar')).existsSync(), isFalse);
    // 新的 .disabled 是刚才那个启用的 jar；旧备份被保留，不丢数据
    expect(File(p('demo.jar.disabled')).readAsBytesSync(), [1, 1]);
    expect(File(p('demo.jar.disabled.1')).readAsBytesSync(), [9, 9]);
    expect(File(zh).readAsBytesSync(), [2, 2]);
  });
}
