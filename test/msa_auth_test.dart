/// 微软正版登录链路测试（全程假 HTTP，不联网）。
///
/// 覆盖：设备码 pending → 成功、XBL/XSTS/MC/profile 的字段映射、
/// 错误码翻译（无游戏所有权 / 未成年 / 未配置 clientId）、以及
/// 「未过期不发请求」的续期短路。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/msa_auth.dart';

void main() {
  setUp(() {
    // 轮询不真的等，测试才能秒过。
    MsaAuthService.pollDelay = (_) async {};
    MsaAuthService.deviceFlowTimeout = const Duration(seconds: 30);
  });

  tearDown(() {
    resetHttpClientFactory();
    MsaAuthService.pollDelay = Future<void>.delayed;
    MsaAuthService.deviceFlowTimeout = const Duration(minutes: 15);
  });

  MockClient client({
    int pendingTimes = 0,
    int profileStatus = 200,
    int xstsStatus = 200,
    int? xstsErr,
  }) {
    var tokenCalls = 0;
    return MockClient((req) async {
      final url = req.url.toString();
      if (url.endsWith('/devicecode')) {
        return http.Response(
          jsonEncode({
            'device_code': 'device-1',
            'user_code': 'ABCD-EFGH',
            'verification_uri': 'https://microsoft.com/link',
            'expires_in': 900,
            'interval': 0,
          }),
          200,
        );
      }
      if (url.endsWith('/oauth2/v2.0/token')) {
        tokenCalls++;
        if (tokenCalls <= pendingTimes) {
          return http.Response(
            jsonEncode({'error': 'authorization_pending'}),
            400,
          );
        }
        return http.Response(
          jsonEncode({
            'access_token': 'msa-access',
            'refresh_token': 'msa-refresh',
            'expires_in': 3600,
          }),
          200,
        );
      }
      if (url.contains('user.auth.xboxlive.com')) {
        return http.Response(
          jsonEncode({
            'Token': 'xbl-token',
            'DisplayClaims': {
              'xui': [
                {'uhs': 'uhs-1'}
              ]
            },
          }),
          200,
        );
      }
      if (url.contains('xsts.auth.xboxlive.com')) {
        if (xstsStatus != 200) {
          return http.Response(
            jsonEncode({'XErr': xstsErr ?? 0}),
            xstsStatus,
          );
        }
        return http.Response(
          jsonEncode({
            'Token': 'xsts-token',
            'DisplayClaims': {
              'xui': [
                {'uhs': 'uhs-1', 'xid': 'xid-1'}
              ]
            },
          }),
          200,
        );
      }
      if (url.contains('login_with_xbox')) {
        return http.Response(
          jsonEncode({'access_token': 'mc-token', 'expires_in': 86400}),
          200,
        );
      }
      if (url.contains('/minecraft/profile')) {
        if (profileStatus != 200) {
          return http.Response('{"error":"NOT_FOUND"}', profileStatus);
        }
        return http.Response(
          jsonEncode({'id': 'aaaa-bbbb-cccc-dddd', 'name': 'Notch'}),
          200,
        );
      }
      return http.Response('not found', 404);
    });
  }

  test('设备码 pending 两次后成功，产出完整会话', () async {
    // 工厂每次调用都会 new 一个 MockClient，计数会被重置；这里复用同一实例，
    // 否则 authorization_pending 永远走不完。
    final c = client(pendingTimes: 2);
    setHttpClientFactoryForTesting(() => c);
    MsaDeviceCode? shown;
    final s = await MsaAuthService.signInWithDeviceCode(
      clientId: 'client-id',
      onDeviceCode: (c) => shown = c,
    );
    expect(shown, isNotNull);
    expect(shown!.userCode, 'ABCD-EFGH');
    expect(shown!.verificationUri, 'https://microsoft.com/link');
    expect(s.name, 'Notch');
    // uuid 去掉连字符，符合 MC 对 --uuid 的要求。
    expect(s.uuid, 'aaaabbbbccccdddd');
    expect(s.accessToken, 'mc-token');
    expect(s.refreshToken, 'msa-refresh');
    expect(s.xuid, 'xid-1');
    expect(s.isValid, isTrue);
    expect(s.needsRefresh, isFalse);
  });

  test('账号没有 Java 版所有权：profile 404 翻译成可操作提示', () async {
    final c = client(profileStatus: 404);
    setHttpClientFactoryForTesting(() => c);
    expect(
      () => MsaAuthService.signInWithDeviceCode(
        clientId: 'client-id',
        onDeviceCode: (_) {},
      ),
      throwsA(isA<MsaException>().having(
        (e) => e.code,
        'code',
        'NoMinecraft',
      )),
    );
  });

  test('XSTS 2148916238（未成年）：提示加入家庭组', () async {
    final c = client(xstsStatus: 401, xstsErr: 2148916238);
    setHttpClientFactoryForTesting(() => c);
    try {
      await MsaAuthService.signInWithDeviceCode(
        clientId: 'client-id',
        onDeviceCode: (_) {},
      );
      fail('应当抛出 MsaException');
    } on MsaException catch (e) {
      expect(e.code, 'Xsts2148916238');
      expect(e.message, contains('家庭组'));
    }
  });

  test('未配置 clientId：立刻失败且不发任何请求', () async {
    var called = false;
    final c = client();
    setHttpClientFactoryForTesting(() {
      called = true;
      return c;
    });
    await expectLater(
      MsaAuthService.signInWithDeviceCode(
        clientId: '',
        onDeviceCode: (_) {},
      ),
      throwsA(isA<MsaException>().having((e) => e.code, 'code', 'NoClientId')),
    );
    expect(called, isFalse);
  });

  test('会话未过期时 ensureFresh 直接返回，不发请求', () async {
    var called = false;
    final c = client();
    setHttpClientFactoryForTesting(() {
      called = true;
      return c;
    });
    final s = MsaSession(
      name: 'Notch',
      uuid: 'aaaabbbbccccdddd',
      accessToken: 'mc-token',
      refreshToken: 'msa-refresh',
      expiresAt: DateTime.now().toUtc().add(const Duration(hours: 12)),
    );
    final out = await MsaAuthService.ensureFresh(
      clientId: 'client-id',
      session: s,
    );
    expect(identical(out, s), isTrue);
    expect(called, isFalse);
  });

  test('resolveMsaClientId：用户自填优先，空则回退注入值或内置兜底', () {
    // 构建期注入过就用注入值，没注入则回退微软公共 ID（不再返回空）。
    final fallback = kMsaClientId.isEmpty ? kLegacyMsaClientId : kMsaClientId;
    expect(resolveMsaClientId(''), fallback);
    expect(resolveMsaClientId('   '), fallback);
    // 用户填了就用用户的，且自动去空白。
    expect(resolveMsaClientId('  my-app-id  '), 'my-app-id');
  });

  test('应用 ID 变更后：旧凭据续期直接报错，不发请求', () async {
    var called = false;
    final c = client();
    setHttpClientFactoryForTesting(() {
      called = true;
      return c;
    });
    final s = MsaSession(
      name: 'Notch',
      uuid: 'aaaabbbbccccdddd',
      accessToken: 'mc-token',
      refreshToken: 'msa-refresh',
      clientId: 'old-app-id',
      // 已过期，必然触发续期分支。
      expiresAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
    );
    await expectLater(
      MsaAuthService.ensureFresh(clientId: 'new-app-id', session: s),
      throwsA(isA<MsaException>()
          .having((e) => e.code, 'code', 'ClientIdMismatch')),
    );
    expect(called, isFalse);
  });

  test('会话序列化保留 clientId，旧数据缺字段时留空', () {
    final s = MsaSession(
      name: 'Notch',
      uuid: 'aaaabbbbccccdddd',
      accessToken: 'mc',
      refreshToken: 'rt',
      clientId: 'app-id',
      expiresAt: DateTime.utc(2026, 12, 5),
    );
    final back = MsaSession.fromJson(s.toJson());
    expect(back.clientId, 'app-id');
    final legacy = MsaSession.fromJson({
      'name': 'Steve',
      'uuid': 'aaaabbbbccccdddd',
      'accessToken': 'mc',
      'refreshToken': 'rt',
      'expiresAt': '2026-12-05T00:00:00.000Z',
    });
    expect(legacy.clientId, isEmpty);
  });
}
