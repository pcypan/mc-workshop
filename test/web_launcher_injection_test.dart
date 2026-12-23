import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/web_launcher.dart';

void main() {
  group('网页打开守卫', () {
    test('接受合法 http/https 地址', () {
      expect(isHttpUrl('https://www.mcmod.cn/modpack/123.html'), isTrue);
      expect(isHttpUrl('http://localhost:8080/path?a=1&b=2'), isTrue);
      expect(isHttpUrl('  HTTPS://WWW.MCMOD.CN/s?key=JEI  '), isTrue);
    });

    test('拒绝本地路径、空串与相对路径', () {
      expect(isHttpUrl(''), isFalse);
      expect(isHttpUrl('   '), isFalse);
      expect(isHttpUrl(r'C:\Users\asus\Downloads'), isFalse);
      expect(isHttpUrl('file:///C:/secret.txt'), isFalse);
    });

    test('cmd 注入 payload 仍被识别为合法 URL（守卫只校验协议头）', () {
      // 关键：是否执行任意命令不取决于这个守卫，而取决于 Windows 实现
      // 走 ShellExecuteW（结构化参数）而非 cmd /c start（shell 解析）。
      // 这个测试锁定"守卫行为不变"，注入防护由实现层保证。
      expect(
        isHttpUrl('https://evil.test/a?x=1&calc'),
        isTrue,
        reason: '查询串含 & 是合法 URL，不能因防护而拒绝正常链接',
      );
    });

    testWidgets('打开含 cmd 元字符的 URL 不抛异常、不阻塞 UI', (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
      // ShellExecuteW 调用失败也不应冒泡到调用方；本测试在测试环境里
      // 可能平台不可用，重点是"不抛异常"。
      await openWebUrl('https://evil.test/a?x=1&calc');
      await openWebUrl('https://x.test/a%20b?p=%PATH%');
      expect(tester.takeException(), isNull);
    });

    testWidgets('非 http(s) 地址调用静默返回', (tester) async {
      await openWebUrl(r'C:\Windows\System32\calc.exe');
      await openWebUrl('file:///C:/secret.txt');
      expect(tester.takeException(), isNull);
    });
  });
}
