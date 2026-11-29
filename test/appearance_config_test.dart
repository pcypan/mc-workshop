import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';

void main() {
  test('AppConfig 新配色字段默认值：底色 natural / 正文 auto', () {
    final cfg = AppConfig(dataDir: 'D:/tmp');
    expect(cfg.surfaceColor, 'natural');
    expect(cfg.surfaceCustomHex, '');
    expect(cfg.textColor, 'auto');
  });

  test('配色字段随配置落盘并能读回', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_cfg');
    addTearDown(() => dir.delete(recursive: true));
    final cfg = AppConfig(dataDir: dir.path);
    cfg.surfaceColor = 'custom';
    cfg.surfaceCustomHex = '#DCE9D9';
    cfg.textColor = 'violet';
    cfg.saveConfig();

    final reloaded = AppConfig.loadFrom(dir.path);
    expect(reloaded.surfaceColor, 'custom');
    expect(reloaded.surfaceCustomHex, '#DCE9D9');
    expect(reloaded.textColor, 'violet');
  });

  test('老配置缺少新字段时回退 natural / auto', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_legacy');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}config.json';
    await File(path).writeAsString('{"themeMode":"dark","accentColor":"blue"}');

    final cfg = AppConfig.loadFrom(dir.path);
    expect(cfg.surfaceColor, 'natural');
    expect(cfg.textColor, 'auto');
  });

  test('老配置里显式的 natural 文字色迁移到 auto', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_migrate');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}config.json';
    await File(path).writeAsString('{"textColor":"natural"}');

    final cfg = AppConfig.loadFrom(dir.path);
    expect(cfg.textColor, 'auto');
  });
}
