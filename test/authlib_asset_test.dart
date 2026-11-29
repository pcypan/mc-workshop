import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/authlib_asset.dart';

void main() {
  test('parseAuthlibLatest 解析 BMCLAPI 元数据', () {
    final body = jsonEncode({
      'build_number': 56,
      'version': '1.2.8',
      'checksums': {'sha256': 'abc123'},
    });
    final a = parseAuthlibLatest(body);
    expect(a.version, '1.2.8');
    expect(a.build, 56);
    expect(a.sha256, 'abc123');
    expect(a.fileName, 'authlib-injector-1.2.8.jar');
    expect(a.urls.first, contains('bmclapi2.bangbang93.com'));
  });

  test('parseAuthlibLatest 拒绝不完整元数据', () {
    expect(() => parseAuthlibLatest('{}'), throwsFormatException);
  });

  test('buildAuthlibAgentArg 含 apiRoot 且处理空格路径', () {
    expect(
      buildAuthlibAgentArg(r'C:\tools\authlib.jar', 'http://127.0.0.1:1234'),
      '-javaagent:C:\\tools\\authlib.jar=http://127.0.0.1:1234',
    );
    expect(
      buildAuthlibAgentArg(r'C:\my tools\authlib.jar', 'http://localhost:1'),
      '-javaagent:"C:\\my tools\\authlib.jar"=http://localhost:1',
    );
  });

  test('fallbackArtifact 哈希是 64 位十六进制', () {
    final a = fallbackArtifact();
    expect(a.sha256.length, 64);
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(a.sha256), true);
  });
}
