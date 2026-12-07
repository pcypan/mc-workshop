// 安装完整性自检：覆盖安装留下的「半套文件」必须在启动前拦住。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/install_integrity.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  final sep = Platform.pathSeparator;

  setUp(() => root = Directory.systemTemp.createTempSync('install_integ'));
  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  String dataPath([String name = '']) =>
      '${root.path}${sep}data${name.isEmpty ? '' : '$sep$name'}';

  String markerPath() => dataPath(kBuildInfoFile);

  String? check({String version = '1.7.34'}) =>
      checkInstallIntegrity(appVersion: version, exeDir: root.path);

  void writeAppSo({int bytes = kMinAppSoBytes + 1024}) {
    final f = File(dataPath('app.so'));
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(List<int>.filled(bytes, 0));
  }

  void writeMarker(String version) => writeBuildInfo(dataPath(), version);

  test('缺少 data 目录时提示文件不完整', () {
    expect(check(), contains('data 目录'));
  });

  test('缺少 data/app.so 时提示覆盖安装没替换成功', () {
    Directory(dataPath()).createSync(recursive: true);
    final reason = check();
    expect(reason, contains('app.so'));
    expect(reason, contains('重新运行安装包'));
  });

  test('app.so 明显过小时视为写了一半', () {
    writeAppSo(bytes: 4096);
    expect(check(), contains('不完整'));
  });

  test('icudtl.dat 过小也拦下', () {
    writeAppSo();
    File(dataPath('icudtl.dat')).writeAsBytesSync(List<int>.filled(1024, 0));
    expect(check(), contains('icudtl.dat'));
  });

  test('构建标记与 exe 版本不一致时点名两个版本', () {
    writeAppSo();
    writeMarker('1.7.33');
    final reason = check(version: '1.7.34');
    expect(reason, contains('1.7.34'));
    expect(reason, contains('1.7.33'));
  });

  test('标记一致时放行', () {
    writeAppSo();
    writeMarker('1.7.34');
    expect(check(version: '1.7.34'), isNull);
  });

  test('标记缺失（旧版本升级上来）时放行，不因为没标记就拦启动', () {
    writeAppSo();
    expect(check(version: '1.7.34'), isNull);
  });

  test('标记损坏时按缺失处理', () {
    writeAppSo();
    File(markerPath()).writeAsStringSync('{ 不是 json');
    expect(check(version: '1.7.34'), isNull);
  });

  test('writeBuildInfo 写出的内容能被自检读回', () {
    writeAppSo();
    writeMarker('1.7.34');
    final decoded =
        jsonDecode(File(markerPath()).readAsStringSync()) as Map<String, dynamic>;
    expect(decoded['app'], '1.7.34');
    expect(decoded['channel'], 'release');
    expect(check(version: '1.7.34'), isNull);
  });
}
