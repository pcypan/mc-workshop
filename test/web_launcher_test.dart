import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/web_launcher.dart';

void main() {
  group('网页打开守卫（防止把本地路径当网页打开）', () {
    test('接受合法 http/https 地址', () {
      expect(isHttpUrl('https://www.mcmod.cn/modpack/123.html'), isTrue);
      expect(isHttpUrl('http://localhost:8080/path?a=1&b=2'), isTrue);
      expect(isHttpUrl('  HTTPS://WWW.MCMOD.CN/s?key=JEI  '), isTrue);
    });

    test('拒绝本地路径、空串与相对路径', () {
      expect(isHttpUrl(''), isFalse);
      expect(isHttpUrl('   '), isFalse);
      expect(isHttpUrl(r'C:\Users\asus\Downloads'), isFalse);
      expect(isHttpUrl('/home/user/downloads'), isFalse);
      expect(isHttpUrl('D:/mc_localizer/Output'), isFalse);
      expect(isHttpUrl('file:///C:/Users/asus/a.html'), isFalse);
      expect(isHttpUrl('./downloads'), isFalse);
    });

    test('非网页地址调用不抛异常', () {
      expect(() => openWebUrl(r'C:\Users\asus\Downloads'), returnsNormally);
    });
  });
}
