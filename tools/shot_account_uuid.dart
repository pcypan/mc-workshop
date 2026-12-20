/// 截图工具（不属于产品代码）：账号区块新增的「玩家 ID」行，
/// 覆盖离线（由用户名推导）与正版已登录（显示微软账号 UUID）两种状态。
///
/// 跑法：flutter test tools\shot_account_uuid.dart
/// 输出：build\ui_shots\account_uuid_offline.png / account_uuid_msa.png
///
/// 一律用固定时长的 pump，不用 pumpAndSettle：区块里有轮询与动画。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart'
    show kAccountMicrosoft, kAccountOffline;
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher/msa_auth.dart';
import 'package:mc_localizer_flutter/launcher/msa_token_store.dart';
import 'package:mc_localizer_flutter/launcher_settings_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

class _FakeTokens implements MsaTokenStore {
  _FakeTokens([this.session]);

  MsaSession? session;

  @override
  Future<MsaSession?> read() async => session;

  @override
  Future<void> write(MsaSession s) async => session = s;

  @override
  Future<void> clear() async => session = null;
}

Future<void> _settle(WidgetTester tester, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _shot(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2.0);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    final out = Directory(r'build\ui_shots')..createSync(recursive: true);
    File('${out.path}\\$name.png').writeAsBytesSync(bd!.buffer.asUint8List());
  });
}

Future<void> _loadFonts() async {
  // 直接把系统黑体注册成主题用的那几个 family 名：buildMcTheme 主 family 是
  // Segoe UI，fallback 是微软雅黑；按钮/label 走的是别的 textTheme 分支，
  // 只有同名注册才能全部命中，否则会剩下几个「口口」。
  const families = <String>[
    'Segoe UI',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'CjkShot',
  ];
  for (final path in const [
    r'C:\Windows\Fonts\simhei.ttf',
    r'C:\Windows\Fonts\msyh.ttc',
  ]) {
    final f = File(path);
    if (!f.existsSync()) continue;
    for (final family in families) {
      final loader = FontLoader(family);
      loader.addFont(Future.value(f.readAsBytesSync().buffer.asByteData()));
      await loader.load();
    }
    break;
  }
  for (final path in <String>[
    r'E:\flutter\bin\cache\artifacts\material_fonts\materialicons-regular.otf',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}'
        r'\material_fonts\materialicons-regular.otf',
  ]) {
    final icon = File(path);
    if (!icon.existsSync()) continue;
    final loader = FontLoader('MaterialIcons');
    loader.addFont(Future.value(icon.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    break;
  }
}

Future<void> _mount(
  WidgetTester tester,
  GlobalKey key,
  LauncherStore store,
  MsaSession? session,
) async {
  // buildMcTheme 指定了 Segoe UI，测试环境里没有这个字体，中文会变方块；
  // 这里把 textTheme 整体换成本次挂载的 CjkShot。
  final base = buildMcTheme(Brightness.dark);
  final theme = base.copyWith(
    textTheme: base.textTheme.apply(fontFamily: 'CjkShot'),
    primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'CjkShot'),
    // ChoiceChip 的文字走 chipTheme.labelStyle，不跟 textTheme 走，
    // 不单独指一次就会剩下「离线 / 正版」两个方块。
    chipTheme: base.chipTheme.copyWith(
      labelStyle: (base.chipTheme.labelStyle ?? const TextStyle())
          .copyWith(fontFamily: 'CjkShot'),
    ),
    // 同理：按钮文字走各自的 buttonTheme。
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: const TextStyle(fontFamily: 'CjkShot'),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        textStyle: const TextStyle(fontFamily: 'CjkShot'),
      ),
    ),
  );
  await tester.pumpWidget(MaterialApp(
    theme: theme,
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 720,
          child: SingleChildScrollView(
            child: RepaintBoundary(
              key: key,
              child: Builder(
                builder: (ctx) => Material(
                  color: McColors.of(ctx).card,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: AccountSection(
                      // 换 key 让区块重建：同一 State 会一直沿用 initState 读到的
                      // 旧会话，第二次挂载就看不出正版态。
                      key: ValueKey<String>(session?.name ?? 'offline'),
                      c: McColors.of(ctx),
                      store: store,
                      onChanged: () {},
                      tokenStore: _FakeTokens(session),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ));
  await _settle(tester, 14);
}

void main() {
  testWidgets('账号区块：玩家 ID（离线 + 正版）', (tester) async {
    await _loadFonts();
    final tmp = Directory.systemTemp.createTempSync('shot_account');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await tester.binding.setSurfaceSize(const Size(800, 900));

    final store = LauncherStore.load(tmp.path)
      ..username = 'Steve'
      ..accountType = kAccountOffline;

    final key = GlobalKey();
    await _mount(tester, key, store, null);
    expect(find.text('玩家 ID'), findsOneWidget, reason: '离线态应有玩家 ID 行');
    await _shot(tester, key, 'account_uuid_offline');

    // 正版已登录：同一区块改成显示微软账号 UUID。
    store.accountType = kAccountMicrosoft;
    final msa = MsaSession(
      name: 'SteveCN',
      uuid: '069a79f444e94726a5befca90e38aaf5',
      accessToken: 'demo-access',
      refreshToken: 'demo-refresh',
      expiresAt: DateTime.now().toUtc().add(const Duration(hours: 6)),
    );
    await _mount(tester, key, store, msa);
    expect(
      find.textContaining('069a79f4-44e9-4726-a5be-fca90e38aaf5'),
      findsOneWidget,
      reason: '正版态应显示带连字符的玩家 ID',
    );
    await _shot(tester, key, 'account_uuid_msa');
  });
}
