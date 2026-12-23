// 正版登录界面的两条关键表现：
// 1) 没填识别码时回退到内置的微软公共应用，按钮可直接点（不再禁用），
//    配置卡默认收起，避免把「启动器识别码」误认成账号密码框；
// 2) 填了自己的应用 ID 后只留掩码一行，走设备码提示。
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart'
    show resetHttpClientFactory, setHttpClientFactoryForTesting;
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher/msa_auth.dart';
import 'package:mc_localizer_flutter/launcher_settings_panel.dart'
    show AccountSection;
import 'package:mc_localizer_flutter/ui/theme.dart';

MsaSession _msaSession() => MsaSession(
      name: 'supgchuan',
      uuid: '0123456789abcdef0123456789abcdef',
      accessToken: 'token-1',
      refreshToken: 'refresh-1',
      clientId: '00000000402b5328',
      expiresAt: DateTime.now().toUtc().add(const Duration(hours: 12)),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  LauncherStore newStore() {
    final dir = Directory.systemTemp.createTempSync('account_ui_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = LauncherStore.load(dir.path);
    store.accountType = kAccountMicrosoft;
    return store;
  }

  Widget host(LauncherStore store, {MsaTokenStore? tokens}) => MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: AccountSection(
                c: McColors.of(ctx),
                store: store,
                onChanged: () {},
                tokenStore: tokens,
              ),
            ),
          ),
        ),
      );

  testWidgets('未填识别码：回退内置公共应用，按钮可用、配置卡收起', (tester) async {
    await tester.pumpWidget(host(newStore()));
    await tester.pumpAndSettle();

    expect(find.text('启动器识别码：内置（微软公共应用）'), findsOneWidget);
    expect(find.text('启动器识别码（一次性配置，不是你的微软账号）'), findsNothing);
    // 走旧流程时的说明，不是设备码那套。
    expect(find.textContaining('启动器不接触你的密码'), findsOneWidget);

    final btn = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '使用微软账号登录'),
    );
    expect(btn.onPressed, isNotNull);
  });

  testWidgets('点「修改」展开配置卡，给出注册指引', (tester) async {
    await tester.pumpWidget(host(newStore()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();

    expect(
      find.text('启动器识别码（一次性配置，不是你的微软账号）'),
      findsOneWidget,
    );
    expect(find.textContaining('Microsoft Entra ID'), findsOneWidget);
  });

  testWidgets('填自己的识别码：只留掩码一行，按钮可用', (tester) async {
    final store = newStore()
      ..msaClientId = '11111111-2222-3333-4444-555555555555';
    await tester.pumpWidget(host(store));
    await tester.pumpAndSettle();

    expect(find.text('启动器识别码：11111111…5555'), findsOneWidget);
    expect(find.text('启动器识别码（一次性配置，不是你的微软账号）'), findsNothing);
    expect(find.textContaining('微软不允许其他程序代收账号密码'), findsOneWidget);

    final btn = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '使用微软账号登录'),
    );
    expect(btn.onPressed, isNotNull);
  });

  testWidgets('正版已登录：账号下方出现「皮肤与披风」入口', (tester) async {
    final tokens = MemoryMsaTokenStore();
    await tokens.write(_msaSession());
    await tester.pumpWidget(host(newStore(), tokens: tokens));
    await tester.pumpAndSettle();

    expect(find.text('已登录：supgchuan'), findsOneWidget);
    expect(find.text('皮肤与披风'), findsOneWidget);
    expect(find.text('换肤 / 切换披风 / 存进本地库'), findsOneWidget);
  });

  testWidgets('点开皮肤面板：展示官方皮肤与披风列表', (tester) async {
    setHttpClientFactoryForTesting(
      () => MockClient((req) async {
        if (req.url.path == '/minecraft/profile') {
          return http.Response(
            jsonEncode({
              'id': '0123456789abcdef0123456789abcdef',
              'name': 'supgchuan',
              'skins': [],
              'capes': [
                {
                  'id': 'cape-1',
                  'state': 'ACTIVE',
                  'url': '',
                  'alias': 'Migrator',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response('', 404);
      }),
    );
    addTearDown(resetHttpClientFactory);

    final tokens = MemoryMsaTokenStore();
    await tokens.write(_msaSession());
    await tester.pumpWidget(host(newStore(), tokens: tokens));
    await tester.pumpAndSettle();

    await tester.tap(find.text('皮肤与披风'));
    await tester.pumpAndSettle();

    expect(find.text('官方披风'), findsOneWidget);
    expect(find.text('Migrator（已佩戴）'), findsOneWidget);
    expect(find.text('从本地皮肤库上传'), findsOneWidget);
    expect(find.text('选择 PNG 文件'), findsOneWidget);
    expect(find.text('存入本地皮肤库'), findsOneWidget);
  });
}
