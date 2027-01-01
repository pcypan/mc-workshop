import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/about_info.dart';

void main() {
  test('最后更新日期自动取最新更新日志日期', () {
    expect(kChangelog, isNotEmpty);
    expect(kLastUpdated, kChangelog.first.date);
    expect(kLastUpdated, isNot('2026-12-24'));
  });
}
