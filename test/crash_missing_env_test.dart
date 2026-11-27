// 崩溃诊断：把缺失的运行环境说清楚，并给出可点击的下载目标。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';

void main() {
  group('extractMissingModIds 提取缺失前置', () {
    test('Forge mandatory dependencies 段提取 modId', () {
      const text = '''
Missing or unsupported mandatory dependencies:
    Mod ID: 'architectury', Requested by: 'botania', Test range: [9.0,)
''';
      expect(extractMissingModIds(text), contains('architectury'));
    });

    test('Fabric requires 写法提取 modId', () {
      const text = "Mod 'sodium-extra' requires 'sodium' version >=0.5";
      expect(extractMissingModIds(text), contains('sodium'));
    });

    test('平台自带 ID 不算缺失前置', () {
      const text = '''
Missing or unsupported mandatory dependencies:
    Mod ID: 'minecraft', Requested by: 'foo', Test range: [1.20,)
''';
      expect(extractMissingModIds(text), isEmpty);
    });

    test('无缺失声明时返回空列表', () {
      expect(extractMissingModIds('java.lang.OutOfMemoryError: heap space'), isEmpty);
    });
  });

  test('诊断文本列出需要下载的文件与前置模组', () {
    final diag = analyzeCrash(
      exitCode: 1,
      logTail: "MSVCP140.dll is missing\n"
          "Missing or unsupported mandatory dependencies:\n"
          "    Mod ID: 'architectury', Requested by: 'foo', Test range: [9.0,)\n",
    );
    final text = buildDiagnosticReport(diag, appVersion: '1.0');
    expect(text, contains('需要下载的文件'));
    expect(text, contains('msvcp140.dll'));
    expect(text, contains('vc_redist.x64.exe'));
    expect(text, contains('缺失的前置模组: architectury'));
    expect(text, contains('资源下载'));
  });
}
