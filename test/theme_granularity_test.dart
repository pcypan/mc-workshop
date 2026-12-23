// 主题粒度：字号缩放 / 卡片圆角的配置往返与主题构建参数。
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:test/test.dart';

double _radius(ShapeBorder? shape) {
  final border = shape as RoundedRectangleBorder;
  final radius = border.borderRadius;
  return radius is BorderRadius ? radius.topLeft.x : -1;
}

void main() {
  test('buildMcTheme：圆角参数改变 Card / Dialog 的 shape', () {
    final sharp = buildMcTheme(Brightness.dark, cardRadius: 6);
    final round = buildMcTheme(Brightness.dark, cardRadius: 20);
    expect(_radius(sharp.cardTheme.shape), 6);
    expect(_radius(round.cardTheme.shape), 20);
    expect(_radius(sharp.dialogTheme.shape), 6);
  });

  test('buildMcTheme：强调色切换只改主色系，中性色不变', () {
    final green = buildMcTheme(Brightness.dark);
    final blue = buildMcTheme(Brightness.dark, accent: McAccent.blue);
    expect(green.colorScheme.primary, isNot(blue.colorScheme.primary));
    expect(green.colorScheme.surface, blue.colorScheme.surface);
    expect(green.colorScheme.onSurface, blue.colorScheme.onSurface);
  });

  test('AppConfig：字号 / 圆角持久化并 clamp 越界值', () {
    final dir = Directory.systemTemp.createTempSync('theme_cfg_test_');
    try {
      final cfg = AppConfig(dataDir: dir.path);
      cfg.uiTextScale = 1.2;
      cfg.uiCardRadius = 18;
      expect(cfg.saveConfig(), isTrue);

      final loaded = AppConfig.loadFrom(dir.path);
      expect(loaded.uiTextScale, closeTo(1.2, 0.001));
      expect(loaded.uiCardRadius, closeTo(18, 0.001));

      // 手工写入越界值，读取时应当被夹回安全区间。
      final rawPath = loaded.configPath;
      final raw = jsonDecode(File(rawPath).readAsStringSync())
          as Map<String, dynamic>;
      raw['uiTextScale'] = 9.0;
      raw['uiCardRadius'] = -3;
      File(rawPath).writeAsStringSync(jsonEncode(raw));
      final clamped = AppConfig.loadFrom(dir.path);
      expect(clamped.uiTextScale, 1.3);
      expect(clamped.uiCardRadius, 6);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
