import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lan_direct_access.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lan_direct_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String mods() => '${tmp.path}${Platform.pathSeparator}mods';
  String config() =>
      '${tmp.path}${Platform.pathSeparator}config${Platform.pathSeparator}fancymenu';
  const takeover =
      'enable_customization: true\n'
      'customizable_menus:\n'
      '  - net.minecraft.client.gui.screens.multiplayer.JoinMultiplayerScreen\n';

  void writeConfig(String text) {
    Directory(config()).createSync(recursive: true);
    File('${config()}${Platform.pathSeparator}customizablemenus.txt')
        .writeAsStringSync(text);
  }

  test('空路径与不存在的 mods 目录不提示', () {
    expect(detectLanDirectHint('').shouldSuggestDirect, isFalse);
    expect(detectLanDirectHint('${tmp.path}\\nope').shouldSuggestDirect, isFalse);
  });

  test('没有 FancyMenu 的整合包不提示', () {
    Directory(mods()).createSync();
    File('${mods()}${Platform.pathSeparator}jei.jar').writeAsStringSync('');
    writeConfig(takeover);
    expect(detectLanDirectHint(mods()).shouldSuggestDirect, isFalse);
  });

  test('FancyMenu + 接管多人界面 → 提示走直连', () {
    Directory(mods()).createSync();
    File('${mods()}${Platform.pathSeparator}fancymenu_forge_3.8.1_MC_1.20.1.jar')
        .writeAsStringSync('');
    writeConfig(takeover);
    expect(detectLanDirectHint(mods()).shouldSuggestDirect, isTrue);
  });

  test('FancyMenu 但未接管多人界面 → 不提示', () {
    Directory(mods()).createSync();
    File('${mods()}${Platform.pathSeparator}fancymenu_forge_3.8.1.jar')
        .writeAsStringSync('');
    writeConfig('customizable_menus:\n  - net.minecraft.client.gui.TitleScreen\n');
    expect(detectLanDirectHint(mods()).shouldSuggestDirect, isFalse);
  });

  test('缺配置文件时不提示', () {
    Directory(mods()).createSync();
    File('${mods()}${Platform.pathSeparator}fancymenu_forge_3.8.1.jar')
        .writeAsStringSync('');
    expect(detectLanDirectHint(mods()).shouldSuggestDirect, isFalse);
  });

  test('配置读取失败时静默降级，不抛异常', () {
    Directory(mods()).createSync();
    File('${mods()}${Platform.pathSeparator}fancymenu_forge_3.8.1.jar')
        .writeAsStringSync('');
    writeConfig(takeover);
    // 把配置文件换成目录，readAsStringSync 会失败。
    final f = File('${config()}${Platform.pathSeparator}customizablemenus.txt');
    f.deleteSync();
    Directory(f.path).createSync();
    expect(detectLanDirectHint(mods()).shouldSuggestDirect, isFalse);
  });
}
