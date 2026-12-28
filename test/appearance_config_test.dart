import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  test('顶栏默认强调蓝为亮蓝，且随强调色与深浅主题变化', () {
    final lightBlue = McColors.forAccent(Brightness.light, McAccent.blue);
    final darkBlue = McColors.forAccent(Brightness.dark, McAccent.blue);
    final purple = McColors.forAccent(Brightness.light, McAccent.purple);
    expect(lightBlue.topBarStart.b, greaterThan(lightBlue.topBarStart.r));
    expect(lightBlue.topBarStart.b, greaterThan(lightBlue.topBarStart.g));
    expect(lightBlue.topBarStart, isNot(lightBlue.topBarEnd));
    expect(lightBlue.topBarStart, isNot(purple.topBarStart));
    expect(lightBlue.topBarStart, isNot(darkBlue.topBarStart));
  });

  test('AppConfig 新配色字段默认值：底色 cool 冷灰 / 强调蓝 / 正文 auto', () {
    final cfg = AppConfig(dataDir: 'D:/tmp');
    expect(cfg.accentColor, 'blue');
    expect(cfg.surfaceColor, 'cool');
    expect(cfg.surfaceCustomHex, '');
    expect(cfg.textColor, 'auto');
  });

  test('全新安装（无 config.json）：加载后即为冷灰底 + 强调蓝', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_fresh');
    addTearDown(() => dir.delete(recursive: true));

    // 全新目录：不写任何 config.json，模拟首次安装启动。
    final cfg = AppConfig.loadFrom(dir.path);
    expect(cfg.accentColor, 'blue');
    expect(cfg.surfaceColor, 'cool');
    // 默认值经解析函数落到主题枚举，确认不是停留在字符串层。
    expect(mcAccentFromString(cfg.accentColor), McAccent.blue);
    expect(mcSurfaceToneFromString(cfg.surfaceColor), McSurfaceTone.cool);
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

  test('老配置缺少新字段时回退 cool 冷灰 / auto', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_legacy');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}config.json';
    await File(path).writeAsString('{"themeMode":"dark"}');

    final cfg = AppConfig.loadFrom(dir.path);
    expect(cfg.accentColor, 'blue');
    expect(cfg.surfaceColor, 'cool');
    expect(cfg.textColor, 'auto');
  });

  test('老配置显式 grass / natural 仍原样保留（零外观变化）', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_old_explicit');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}config.json';
    await File(path).writeAsString(
        '{"accentColor":"grass","surfaceColor":"natural"}');

    final cfg = AppConfig.loadFrom(dir.path);
    expect(cfg.accentColor, 'grass');
    expect(cfg.surfaceColor, 'natural');
  });

  test('老配置里显式的 natural 文字色迁移到 auto', () async {
    final dir = await Directory.systemTemp.createTemp('mc_appearance_migrate');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}config.json';
    await File(path).writeAsString('{"textColor":"natural"}');

    final cfg = AppConfig.loadFrom(dir.path);
    expect(cfg.textColor, 'auto');
  });

  test('LAN 地址方案默认 auto', () {
    expect(AppConfig(dataDir: 'D:/tmp').lanAddressMode, 'auto');
  });

  test('LAN 地址方案落盘读回，非法值归一到 auto', () async {
    final dir = await Directory.systemTemp.createTemp('mc_lan_mode');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}${Platform.pathSeparator}config.json';

    final cfg = AppConfig.loadFrom(dir.path);
    cfg.lanAddressMode = 'easytier';
    expect(cfg.saveConfig(), isTrue);
    expect(AppConfig.loadFrom(dir.path).lanAddressMode, 'easytier');

    await File(path).writeAsString('{"lanAddressMode":"nonsense"}');
    expect(AppConfig.loadFrom(dir.path).lanAddressMode, 'auto');
  });
}
