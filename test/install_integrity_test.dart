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

  test('构建标记与 exe 版本跨大版本不一致时点名两个版本', () {
    writeAppSo();
    writeMarker('1.7.33');
    // 1.7.33 vs 1.8.0 跨大版本 → 仍然拦
    final reason = check(version: '1.8.0');
    expect(reason, isNotNull);
    expect(reason, contains('1.8.0'));
    expect(reason, contains('1.7.33'));
    expect(reason, contains('跨大版本'));
  });

  test('同一大版本内的标记陈旧只警告、不阻断启动', () {
    writeAppSo();
    writeMarker('1.7.40');
    final warnings = <String>[];
    final reason = checkInstallIntegrity(
      appVersion: '1.7.44',
      exeDir: root.path,
      warn: warnings.add,
    );
    // 这是本次修复的核心：文件体积检查通过时，1.7.40 → 1.7.44 属于标记陈旧
    // （改了版本号没走完整打包流程、手动换 exe 等），不该拦启动。
    expect(reason, isNull);
    expect(warnings, hasLength(1));
    expect(warnings.single, contains('1.7.44'));
    expect(warnings.single, contains('1.7.40'));
    expect(warnings.single, contains('标记陈旧'));
  });

  test('同大版本标签陈旧但不传 warn 时完全静默', () {
    writeAppSo();
    writeMarker('1.7.40');
    expect(check(version: '1.7.44'), isNull);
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

  // ── checkBuildCoherence：版本字符串查不出来的真损坏 ──────────────────
  //
  // 覆盖安装只换了一半文件时，app.so 与 flutter_assets 可能来自两次不同构建，
  // 但两边「版本号字符串」还是同一个（app.so 里根本没版本号）。这时靠文件
  // 修改时间的落差来判定。

  void writeAssets({required Duration offset}) {
    final d = Directory(dataPath('flutter_assets'));
    d.createSync(recursive: true);
    final f = File('${d.path}${sep}FontManifest.json');
    f.writeAsStringSync('{}');
    f.setLastModifiedSync(DateTime.now().add(offset));
  }

  test('app.so 与 flutter_assets 时间接近时视为同一次构建', () {
    writeAppSo();
    writeAssets(offset: Duration.zero);
    File(dataPath('app.so')).setLastModifiedSync(DateTime.now());
    expect(checkBuildCoherence(exeDir: root.path), isNull);
  });

  test('app.so 与 flutter_assets 相差过大时报「两次不同构建」', () {
    writeAppSo();
    // assets 比 app.so 新 30 分钟，模拟「只换了资源没换 app.so」
    File(dataPath('app.so')).setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 30)));
    writeAssets(offset: Duration.zero);
    final reason = checkBuildCoherence(exeDir: root.path);
    expect(reason, isNotNull);
    expect(reason, contains('两次不同的构建'));
    expect(reason, contains('app.so'));
  });

  test('flutter_assets 缺失时不判定为不一致', () {
    writeAppSo();
    expect(checkBuildCoherence(exeDir: root.path), isNull);
  });
}
