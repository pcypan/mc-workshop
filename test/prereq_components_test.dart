import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/prereq_components.dart';

void main() {
  group('detectMissingPrereq 前置组件识别', () {
    test('退出码 0xC0000135（缺 DLL）→ VC++ 64 位', () {
      final hint = detectMissingPrereq(0xC0000135, 'game exited');
      expect(hint, isNotNull);
      expect(hint!.component.id, 'vc_redist_x64');
      expect(hint.evidence, contains('0xC0000135'));
      expect(hint.component.url, startsWith('https://aka.ms/'));
      // 没有日志证据时不编造 DLL 名，只列需要安装的运行库安装包。
      expect(hint.matchedDlls, isEmpty);
      expect(hint.missingFiles, ['vc_redist.x64.exe']);
    });

    test('有符号负退出码也能识别（-1073741515）', () {
      final hint = detectMissingPrereq(-1073741515, '');
      expect(hint, isNotNull);
      expect(hint!.component.id, 'vc_redist_x64');
    });

    test('退出码 0xC000007B（位数混用）→ VC++ 并提示位数', () {
      final hint = detectMissingPrereq(0xC000007B, '');
      expect(hint!.component.id, 'vc_redist_x64');
      expect(hint.evidence, contains('32/64'));
    });

    test('日志出现 MSVCP140.dll → VC++（优先于退出码）', () {
      final hint = detectMissingPrereq(
        1,
        'The program can\'t start because MSVCP140.dll is missing',
      );
      expect(hint!.component.id, 'vc_redist_x64');
      expect(hint.evidence, contains('msvcp140.dll'));
      // 命中的 DLL 与安装包都列出来，供 UI 渲染成可点击的下载项。
      expect(hint.matchedDlls, ['msvcp140.dll']);
      expect(hint.missingFiles, contains('msvcp140.dll'));
      expect(hint.missingFiles, contains('vc_redist.x64.exe'));
    });

    test('日志出现 xinput1_3.dll → DirectX', () {
      final hint = detectMissingPrereq(1, 'xinput1_3.dll not found');
      expect(hint!.component.id, 'directx');
    });

    test('日志出现 api-ms-win-crt-runtime → VC++', () {
      final hint = detectMissingPrereq(1, 'api-ms-win-crt-runtime-l1-1-0.dll missing');
      expect(hint!.component.id, 'vc_redist_x64');
    });

    test('无特征的普通退出 → null', () {
      expect(detectMissingPrereq(1, 'some random log'), isNull);
      expect(detectMissingPrereq(0, ''), isNull);
    });

    test('退出码归类辅助函数', () {
      expect(isPrereqExitCode(0xC0000135), isTrue);
      expect(isPrereqExitCode(0xC000007B), isTrue);
      expect(isPrereqExitCode(0xC0000142), isTrue);
      expect(isPrereqExitCode(1), isFalse);
    });

    test('所有组件的下载页都是官方 HTTPS', () {
      for (final comp in kPrereqComponents) {
        expect(comp.url, startsWith('https://'), reason: comp.id);
        expect(comp.name, isNotEmpty);
        expect(comp.reason, isNotEmpty);
      }
    });
  });

  group('analyzeCrash 集成前置组件', () {
    test('缺 DLL 退出码 → headline 指明组件、prereq 非空、置顶 cause', () {
      final diag = analyzeCrash(exitCode: 0xC0000135, logTail: 'game quit');
      expect(diag.crashed, isTrue);
      expect(diag.headline, contains('缺少前置组件'));
      expect(diag.prereq, isNotNull);
      expect(diag.causes.first.title, contains('缺少前置组件'));
    });

    test('普通崩溃 prereq 为 null', () {
      final diag = analyzeCrash(
        exitCode: 1,
        logTail: 'java.lang.OutOfMemoryError: heap space',
      );
      expect(diag.prereq, isNull);
      expect(diag.headline, isNot(contains('缺少前置组件')));
    });

    test('诊断文本包含组件下载页', () {
      final diag = analyzeCrash(exitCode: 0xC0000135, logTail: '');
      final text = buildDiagnosticReport(diag, appVersion: '1.2');
      expect(text, contains('缺失前置组件'));
      expect(text, contains('官方下载页: https://'));
    });
  });
}
