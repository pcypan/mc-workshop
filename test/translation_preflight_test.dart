import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lang_parser.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/translation_preflight.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';

LocalizationPrep _fakePrep({
  int baseFlatCount = 5,
  int baseTranslations = 0,
  int prefilledCount = 0,
  Map<String, String> remaining = const {},
}) {
  return LocalizationPrep(
    jarPath: 'mod.jar',
    sourceEntry: 'assets/mod/lang/en_us.json',
    meta: LangMeta(type: 'json'),
    baseFlat: {
      for (var i = 0; i < baseFlatCount; i++) 'k$i': 'Source $i',
    },
    baseTranslations: {
      for (var i = 0; i < baseTranslations; i++) 'k$i': '译文 $i',
    },
    prefilled: {
      for (var i = baseTranslations;
          i < baseTranslations + prefilledCount;
          i++)
        'k$i': '预填 $i',
    },
    remaining: remaining,
  );
}

void main() {
  group('PreflightItem', () {
    test('fullyLocalized / canSkip 判定', () {
      const full = PreflightItem(
        name: 'a', path: 'a', totalKeys: 10,
        existingZh: 10, prefilled: 0, cacheHits: 0, needTranslate: 0,
      );
      expect(full.fullyLocalized, isTrue);
      expect(full.canSkip, isTrue);

      const partial = PreflightItem(
        name: 'b', path: 'b', totalKeys: 10,
        existingZh: 4, prefilled: 2, cacheHits: 3, needTranslate: 1,
      );
      expect(partial.fullyLocalized, isFalse);
      expect(partial.canSkip, isFalse);
    });
  });

  group('buildPreflightReport', () {
    test('统计自带中文/缓存命中/需联网', () {
      // 造一个 prep：baseFlat 5 条，其中 2 条已有中文（baseTranslations），
      // 1 条词库预填，remaining 2 条（一条缓存命中，一条需联网）。
      final entry = WorkshopEntry('mod.jar');
      // 因 LocalizationPrep 构造复杂，这里用一个最小实现注入。
      entry.prep = _fakePrep(
        baseFlatCount: 5,
        baseTranslations: 2,
        prefilledCount: 1,
        remaining: const {'k4': 'Diamond', 'k5': 'Emerald'},
      );
      entry
        ..totalKeys = 5
        ..existingKeys = 2
        ..prefilledKeys = 1
        ..remainingKeys = 2;

      final report = buildPreflightReport(
        [entry],
        cacheHas: (src) => src == 'Diamond',
      );
      expect(report.totalKeys, 5);
      expect(report.cacheHits, 1);
      expect(report.needTranslate, 1);
      expect(report.prefilled, 1);
      expect(report.estimatedTokens, 12);
      // 5 条里 1 条需联网 → 离线覆盖 80% / 联网 20%
      expect(report.offlinePercent, 80);
      expect(report.onlinePercent, 20);
    });

    test('未选中条目不计入', () {
      final entry = WorkshopEntry('mod.jar')..selected = false;
      entry.prep = _fakePrep();
      final report = buildPreflightReport([entry], cacheHas: (_) => false);
      expect(report.items, isEmpty);
      expect(report.totalKeys, 0);
    });

    test('全自带中文的 Mod 计为可跳过', () {
      final entry = WorkshopEntry('mod.jar');
      entry.prep = _fakePrep(
        baseFlatCount: 3,
        baseTranslations: 3,
        remaining: const {},
      );
      entry
        ..totalKeys = 3
        ..existingKeys = 3;
      final report = buildPreflightReport([entry], cacheHas: (_) => false);
      expect(report.skipCount, 1);
      expect(report.needTranslate, 0);
      expect(report.offlinePercent, 100);
      expect(report.onlinePercent, 0);
    });

    test('空报告离线覆盖率为 0，不抛除零异常', () {
      final report = buildPreflightReport([], cacheHas: (_) => false);
      expect(report.totalKeys, 0);
      expect(report.offlinePercent, 0);
      expect(report.onlinePercent, 100);
    });
  });
}
