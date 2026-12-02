/// 版本一致性回归：防止界面角标 / 更新检查仍停留在旧硬编码版本。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/about_info.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';

void main() {
  test('内置版本常量与 pubspec.yaml 一致', () {
    final text = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)', multiLine: true)
        .firstMatch(text);
    expect(match, isNotNull, reason: 'pubspec.yaml 缺少 version');
    expect(kAppVersionShort, match!.group(1));
  });

  test('关于页更新日志首条即当前版本', () {
    expect(kChangelog.first.version, kAppVersionShort);
  });
}
