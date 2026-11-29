// 下载中心接入统一下载管理后的成败契约：失败必须抛，否则 Mod 更新会误删旧版。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/download_manager.dart';
import 'package:mc_localizer_flutter/launcher/download_registry.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart'
    show CenterFile, downloadCenterFile;
import 'package:test/test.dart';

late Directory _tmp;

void main() {
  setUp(() => _tmp = Directory.systemTemp.createTempSync('dcm_test_'));
  tearDown(() {
    if (_tmp.existsSync()) _tmp.deleteSync(recursive: true);
  });

  test('manager 模式下载失败会抛异常（保护调用方成功判定）', () async {
    final manager = DownloadManager(registry: DownloadRegistry.testing());
    final cf = CenterFile(
      name: 'missing.jar',
      url: 'http://127.0.0.1:1/missing.jar',
      size: 10,
    );
    expect(
      downloadCenterFile(cf, _tmp.path, manager: manager),
      throwsA(isA<Exception>()),
    );
  });

  test('manager 模式文件已存在且校验通过时不抛', () async {
    final manager = DownloadManager(registry: DownloadRegistry.testing());
    final p = '${_tmp.path}${Platform.pathSeparator}present.jar';
    File(p).writeAsStringSync('already here');
    final cf = CenterFile(
      name: 'present.jar',
      url: 'https://invalid.example/present.jar',
      size: 12,
    );
    final out = await downloadCenterFile(cf, _tmp.path, manager: manager);
    expect(out, p);
  });
}
