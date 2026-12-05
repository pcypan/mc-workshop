// 启动更新判定逻辑：开关、版本比较、忽略版本。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart' show UpdateInfo;
import 'package:mc_localizer_flutter/core/update_prompt.dart';

void main() {
  final newer = UpdateInfo(version: '1.7.16', notes: '新版本');
  final same = UpdateInfo(version: '1.7.15');

  test('自动检查关闭时不提示', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: false,
      currentVersion: '1.7.15',
      ignoredVersion: '',
      info: newer,
    );
    expect(d.shouldPrompt, isFalse);
    expect(d.reason, contains('关闭'));
  });

  test('已是最新（info 为空）不提示', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: true,
      currentVersion: '1.7.15',
      ignoredVersion: '',
      info: null,
    );
    expect(d.shouldPrompt, isFalse);
    expect(d.reason, contains('最新'));
  });

  test('远端版本不比本机新时不提示（防御 version.json 回退）', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: true,
      currentVersion: '1.7.15',
      ignoredVersion: '',
      info: same,
    );
    expect(d.shouldPrompt, isFalse);
  });

  test('用户忽略过该版本则不提示', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: true,
      currentVersion: '1.7.15',
      ignoredVersion: '1.7.16',
      info: newer,
    );
    expect(d.shouldPrompt, isFalse);
    expect(d.reason, contains('不再提醒'));
  });

  test('忽略记录带 v 前缀也能匹配', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: true,
      currentVersion: '1.7.15',
      ignoredVersion: 'v1.7.16',
      info: newer,
    );
    expect(d.shouldPrompt, isFalse);
  });

  test('忽略旧版本不影响新版本提示', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: true,
      currentVersion: '1.7.15',
      ignoredVersion: '1.7.16',
      info: UpdateInfo(version: '1.7.17'),
    );
    expect(d.shouldPrompt, isTrue);
  });

  test('发现新版且未忽略时提示', () {
    final d = decideStartupUpdatePrompt(
      autoCheckEnabled: true,
      currentVersion: '1.7.15',
      ignoredVersion: '',
      info: newer,
    );
    expect(d.shouldPrompt, isTrue);
  });
}
