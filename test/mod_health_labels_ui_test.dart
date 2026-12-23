// Mod 健康诊断：每条问题标注实例名称与 mod 文件名的 UI 回归。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/mod_health_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SizedBox.expand(child: child)),
    );

InstanceInfo _instance(String id, String mcVersion, String loader) => InstanceInfo(
      id: id,
      dir: '/tmp/$id',
      jsonPath: '',
      mcVersion: mcVersion,
      loader: loader,
      loaderVersion: '',
      type: 'release',
      javaMajor: 17,
      hasClientJar: true,
      hasAssetIndex: true,
      missingLibraries: 0,
      totalLibraries: 0,
      modsEnabled: 1,
      modsDisabled: 0,
      sizeBytes: 0,
      lastModified: null,
      isolatedMods: false,
    );

void main() {
  test('标注文本：无文件时只有实例行', () {
    expect(modIssueContextLabels('ATM10', ''), ['实例：ATM10']);
  });

  test('标注文本：有文件时两行齐全，文件名原文保留', () {
    expect(
      modIssueContextLabels('ATM10', 'fabric-api-0.91.0+1.20.4.jar'),
      ['实例：ATM10', 'mod 文件：fabric-api-0.91.0+1.20.4.jar'],
    );
  });

  testWidgets('每条问题都显示实例名与 mod 文件名', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('mod_health_labels');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final modsDir = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync();
    // 造一个 Fabric mod，声明一个不存在的前置 -> 体检产出「缺前置」问题。
    final archive = Archive();
    final json = utf8.encode(jsonEncode({
      'id': 'demomod',
      'name': 'Demo Mod',
      'version': '1.0.0',
      'depends': {'missinglib': '>=1.0'},
    }));
    archive.addFile(ArchiveFile('fabric.mod.json', json.length, json));
    final bytes = ZipEncoder().encode(archive);
    File('${modsDir.path}${Platform.pathSeparator}demo-mod-1.0.0.jar')
        .writeAsBytesSync(bytes);

    await tester.pumpWidget(_wrap(ModHealthTab(
      minecraftDir: tmp.path,
      instance: _instance('ATM10 整合包', '1.20.4', 'Fabric'),
      onLog: (_) {},
      onWarn: (_) {},
      autoScan: false,
    )));
    await tester.pumpAndSettle();

    // 手动触发体检（走真实 isolate + 读 jar）。
    await tester.runAsync(() async {
      await tester.state<ModHealthTabState>(find.byType(ModHealthTab)).scan();
    });
    await tester.pumpAndSettle();

    // 页头实例标注 + 每条记录的两行标注。
    expect(find.textContaining('实例：ATM10 整合包'), findsWidgets);
    expect(find.text('mod 文件：demo-mod-1.0.0.jar'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
