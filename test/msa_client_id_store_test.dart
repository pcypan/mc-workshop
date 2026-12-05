// 微软应用 ID 的落盘往返：用户自填一次后要能跨重启保留，
// 否则每次开启动器都要重新粘贴。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:test/test.dart';

void main() {
  test('msaClientId 与正版账号类型一起落盘并读回', () {
    final dir = Directory.systemTemp.createTempSync('msa_client_id_');
    addTearDown(() => dir.deleteSync(recursive: true));

    final store = LauncherStore.load(dir.path);
    store.msaClientId = '11111111-2222-3333-4444-555555555555';
    store.accountType = kAccountMicrosoft;
    store.save();

    final back = LauncherStore.load(dir.path);
    expect(back.msaClientId, '11111111-2222-3333-4444-555555555555');
    expect(back.accountType, kAccountMicrosoft);
  });

  test('旧 launcher.json 没有 msaClientId 时读成空串', () {
    final dir = Directory.systemTemp.createTempSync('msa_client_id_legacy_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}${Platform.pathSeparator}launcher.json')
        .writeAsStringSync('{"username":"Steve","accountType":"offline"}');

    final store = LauncherStore.load(dir.path);
    expect(store.msaClientId, isEmpty);
    expect(store.accountType, kAccountOffline);
  });
}
