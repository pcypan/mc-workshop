// 部署后的安装体自检：不启动 GUI，直接用 App 里的完整性检查跑一遍。
//
// 跑法：$env:DIR="D:\MCWorkshop"; $env:VER="1.10.17"
//       flutter test --no-pub tools\deploy_check.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/install_integrity.dart';

void main() {
  test('安装体自检', () {
    final dir = Platform.environment['DIR'] ?? r'D:\MCWorkshop';
    final ver = Platform.environment['VER'] ?? '1.10.17';
    final warns = <String>[];
    final bad = checkInstallIntegrity(
      appVersion: ver,
      exeDir: dir,
      warn: warns.add,
    );
    // ignore: avoid_print
    print('dir=$dir ver=$ver');
    // ignore: avoid_print
    print(bad == null ? '自检通过' : '自检失败：$bad');
    // ignore: avoid_print
    print('warn=${warns.isEmpty ? '无' : warns.join(' | ')}');

    // 关键资产必须真的躺在安装体里，否则界面会点了没反应。
    for (final p in [
      r'data\flutter_assets\assets\direct_ir\erlang-shen.json',
      r'data\flutter_assets\assets\direct_ir\sun-wukong.json',
      r'data\flutter_assets\assets\skinview3d\preview.html',
      r'data\flutter_assets\assets\builtin_skins\ultraman-tiga.png',
    ]) {
      final f = File('$dir\\$p');
      // ignore: avoid_print
      print('${f.existsSync() ? 'OK ' : '缺失'} $p ${f.existsSync() ? f.lengthSync() : 0}');
    }
    expect(bad, isNull);
  });
}
