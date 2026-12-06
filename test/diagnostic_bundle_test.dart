/// 一键诊断包测试：脱敏必须彻底、zip 内容完整、失败路径不抛异常。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/diagnostics/diagnostic_bundle.dart';
import 'package:test/test.dart';

void main() {
  test('sanitizeConfigForDiagnostic 抹掉所有敏感键', () {
    final raw = <String, dynamic>{
      'openaiKey': 'sk-VERY-SECRET-123456',
      'extraApiKeys': 'sk-A,sk-B',
      'verifyApiKey': 'sk-VERIFY',
      'baiduAppid': '123456',
      'baiduSecret': 'baidu-secret',
      'deeplKey': 'deepl-secret',
      'myMemoryEmail': 'me@example.com',
      'openaiBase': 'https://api.example.com/v1',
      'workshopMcVersion': '1.20.4',
      'deeplFree': true,
      'apiKey': 'generic-key',
      'accessToken': 'token-value',
      'maxWorkers': 2,
    };
    final out = sanitizeConfigForDiagnostic(raw);
    final encoded = jsonEncode(out);
    for (final s in [
      'sk-VERY-SECRET-123456',
      'sk-A',
      'sk-B',
      'sk-VERIFY',
      'baidu-secret',
      'deepl-secret',
      'me@example.com',
      'generic-key',
      'token-value',
    ]) {
      expect(encoded.contains(s), isFalse, reason: '敏感值 $s 泄漏');
    }
    expect(out['openaiKey'], kDiagnosticRedacted);
    expect(out['apiKey'], kDiagnosticRedacted);
    expect(out['accessToken'], kDiagnosticRedacted);
    // 非敏感字段保留原值，便于排障。
    expect(out['workshopMcVersion'], '1.20.4');
    expect(out['maxWorkers'], 2);
    expect(out['deeplFree'], isTrue);
  });

  test('空敏感值保持为空，不误报为已配置', () {
    final out = sanitizeConfigForDiagnostic({
      'openaiKey': '',
      'deeplKey': '',
      'themeMode': 'dark',
    });
    expect(out['openaiKey'], '');
    expect(out['deeplKey'], '');
    expect(out['themeMode'], 'dark');
  });

  test('buildDiagnosticBundle 生成含脱敏配置与环境信息的 zip', () {
    final tmp = Directory.systemTemp.createTempSync('diag_bundle_test_');
    addTearDown(() => tmp.deleteSync(recursive: true));

    final cfg = AppConfig(dataDir: tmp.path);
    cfg.engine.apiKey = 'sk-SHOULD-NOT-APPEAR';
    cfg.engine.baseUrl = 'https://api.example.com/v1';
    cfg.workshopMcVersion = '1.20.4';
    expect(cfg.saveConfig(), isTrue);

    // 造一份假崩溃日志。
    final logDir = Directory('${tmp.path}${Platform.pathSeparator}logs')
      ..createSync(recursive: true);
    File('${logDir.path}${Platform.pathSeparator}crash_20260101_000000.txt')
        .writeAsStringSync('TEST_CRASH_STACK_TRACE');

    final result = buildDiagnosticBundle(
      cfg,
      options: DiagnosticBundleOptions(
        timestamp: '20260102_030405',
        recentLog: const ['line one', 'line two'],
      ),
    );
    expect(result.ok, isTrue, reason: result.message);
    expect(File(result.path).existsSync(), isTrue);
    expect(result.path, contains('MC汉化启动器_诊断包_20260102_030405.zip'));

    final archive = ZipDecoder().decodeBytes(File(result.path).readAsBytesSync());
    final names = archive.files.map((f) => f.name).toList();
    expect(names, contains('README.txt'));
    expect(names, contains('environment.txt'));
    expect(names, contains('config_脱敏.json'));
    expect(names, contains('instances.txt'));
    expect(names, contains('recent_log.txt'));
    expect(
      names.any((n) => n.startsWith('crash_logs/')),
      isTrue,
      reason: '应包含崩溃日志',
    );

    String read(String name) => utf8.decode(
          archive.files.firstWhere((f) => f.name == name).content as List<int>,
        );
    expect(read('config_脱敏.json').contains('sk-SHOULD-NOT-APPEAR'), isFalse);
    expect(read('config_脱敏.json').contains(kDiagnosticRedacted), isTrue);
    expect(read('recent_log.txt'), 'line one\nline two');
    expect(
      read('crash_logs/crash_20260101_000000.txt'),
      contains('TEST_CRASH_STACK_TRACE'),
    );
  });

  test('没有 config.json 或日志目录时也能生成包且不抛异常', () {
    final tmp = Directory.systemTemp.createTempSync('diag_bundle_empty_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final cfg = AppConfig(dataDir: tmp.path);
    final result = buildDiagnosticBundle(
      cfg,
      options: const DiagnosticBundleOptions(timestamp: '20260103_000000'),
    );
    expect(result.ok, isTrue, reason: result.message);
    final archive = ZipDecoder().decodeBytes(File(result.path).readAsBytesSync());
    expect(archive.files.map((f) => f.name), contains('config_脱敏.json'));
  });
}
