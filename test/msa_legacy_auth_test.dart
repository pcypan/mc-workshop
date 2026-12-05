/// 旧版 Live Connect 授权码流程测试（全程假 HTTP，不联网）。
///
/// 覆盖：授权地址参数、用户粘回内容的 code 提取、授权码换 token 的完整链路、
/// 过期会话走 legacy 端点续期，以及 client_id 的三级回退规则。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/msa_auth.dart';

/// 假微软 + Xbox 服务：token 端点记录请求体，其余端点返回固定成功。
Future<http.Response> handleMsa(http.Request req, List<String> tokenBodies) async {
  final url = req.url.toString();
  if (url == MsaLegacyAuth.tokenUrl) {
    tokenBodies.add(req.body);
    return http.Response(
      jsonEncode({
        'access_token': 'legacy-msa',
        'refresh_token': 'legacy-refresh',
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
    return http.Response(
      jsonEncode({
        'Token': 'xsts-token',
        'DisplayClaims': {
          'xui': [
            {'uhs': 'uhs-1', 'xid': '12345'}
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
  if (url.contains('minecraft/profile')) {
    return http.Response(
      jsonEncode({
        'id': 'abcdef0123456789abcdef0123456789',
        'name': 'Steve',
      }),
      200,
    );
  }
  return http.Response('{}', 404);
}

MockClient fakeMicrosoft(List<String> tokenBodies) =>
    MockClient((req) => handleMsa(req, tokenBodies));

void main() {
  tearDown(resetHttpClientFactory);

  group('授权地址', () {
    test('包含授权码流程所需参数', () {
      final url = MsaLegacyAuth.buildAuthorizeUrl(kLegacyMsaClientId);
      expect(url.startsWith(MsaLegacyAuth.authorizeBase), isTrue);
      final q = Uri.parse(url).queryParameters;
      expect(q['client_id'], kLegacyMsaClientId);
      expect(q['response_type'], 'code');
      expect(q['redirect_uri'], MsaLegacyAuth.redirectUri);
      expect(q['scope'], MsaLegacyAuth.scope);
    });
  });

  group('回调内容解析', () {
    test('完整回调地址带附加参数也能取到 code', () {
      expect(
        MsaLegacyAuth.extractCode(
            'https://login.live.com/oauth20_desktop.srf?code=M.R3_BAY.abc123&lc=1033'),
        'M.R3_BAY.abc123',
      );
    });

    test('只粘查询串', () {
      expect(MsaLegacyAuth.extractCode('?code=M.R3_BAY.xyz'), 'M.R3_BAY.xyz');
    });

    test('直接粘纯 code（含首尾空白）', () {
      expect(MsaLegacyAuth.extractCode('  M.R3_BAY.only  '), 'M.R3_BAY.only');
    });

    test('没有 code 时返回空串，交给 UI 提示', () {
      expect(
        MsaLegacyAuth.extractCode(
            'https://login.live.com/oauth20_desktop.srf'),
        '',
      );
      expect(MsaLegacyAuth.extractCode(''), '');
      expect(MsaLegacyAuth.extractCode('随便一段话'), '');
    });
  });

  group('授权码换会话', () {
    test('走 login.live.com 换 token 并完成后续四跳', () async {
      final bodies = <String>[];
      setHttpClientFactoryForTesting(() => fakeMicrosoft(bodies));
      final s = await MsaLegacyAuth.signInWithCode(
        clientId: kLegacyMsaClientId,
        code: 'M.R3_BAY.code',
      );
      expect(s.name, 'Steve');
      expect(s.uuid, 'abcdef0123456789abcdef0123456789');
      expect(s.accessToken, 'mc-token');
      expect(s.refreshToken, 'legacy-refresh');
      expect(s.xuid, '12345');
      expect(s.clientId, kLegacyMsaClientId);
      // 用授权码换，不是设备码轮询。
      expect(bodies.single, contains('grant_type=authorization_code'));
      expect(bodies.single, contains('code=M.R3_BAY.code'));
      expect(bodies.single, contains('redirect_uri='));
    });

    test('空授权码直接拒绝，不发任何请求', () async {
      var called = false;
      setHttpClientFactoryForTesting(() {
        called = true;
        return fakeMicrosoft(<String>[]);
      });
      await expectLater(
        MsaLegacyAuth.signInWithCode(clientId: kLegacyMsaClientId, code: ''),
        throwsA(isA<MsaException>().having((e) => e.code, 'code', 'NoCode')),
      );
      expect(called, isFalse);
    });
  });

  group('续期分支', () {
    test('过期的 legacy 会话走 login.live.com，不走 consumers 端点', () async {
      final urls = <String>[];
      final bodies = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            urls.add(req.url.toString());
            return handleMsa(req, bodies);
          }));

      final expired = MsaSession(
        name: 'Steve',
        uuid: 'abcdef0123456789abcdef0123456789',
        accessToken: 'mc-old',
        refreshToken: 'legacy-refresh',
        clientId: kLegacyMsaClientId,
        expiresAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
      );
      final out = await MsaAuthService.ensureFresh(
        clientId: kLegacyMsaClientId,
        session: expired,
      );
      expect(out.accessToken, 'mc-token');
      expect(urls.any((u) => u == MsaLegacyAuth.tokenUrl), isTrue);
      expect(urls.any((u) => u.contains('login.microsoftonline.com')), isFalse);
      expect(bodies.any((b) => b.contains('grant_type=refresh_token')), isTrue);
    });

    test('未过期不发任何请求', () async {
      var called = false;
      setHttpClientFactoryForTesting(() {
        called = true;
        return fakeMicrosoft(<String>[]);
      });
      final fresh = MsaSession(
        name: 'Steve',
        uuid: 'abcdef0123456789abcdef0123456789',
        accessToken: 'mc-token',
        refreshToken: 'legacy-refresh',
        clientId: kLegacyMsaClientId,
        expiresAt: DateTime.now().toUtc().add(const Duration(hours: 12)),
      );
      final out = await MsaAuthService.ensureFresh(
        clientId: kLegacyMsaClientId,
        session: fresh,
      );
      expect(identical(out, fresh), isTrue);
      expect(called, isFalse);
    });
  });

  group('client_id 回退', () {
    test('自填优先于一切', () {
      expect(resolveMsaClientId('aaaa-bbbb'), 'aaaa-bbbb');
    });

    test('留空时兜底为非空（构建期未注入即微软公共 ID）', () {
      final out = resolveMsaClientId('');
      expect(out.isNotEmpty, isTrue);
      if (kMsaClientId.isEmpty) expect(out, kLegacyMsaClientId);
    });

    test('legacy 判定只认那一个 ID', () {
      expect(isLegacyMsaClientId(kLegacyMsaClientId), isTrue);
      expect(isLegacyMsaClientId('  $kLegacyMsaClientId  '), isTrue);
      expect(
        isLegacyMsaClientId('11111111-1111-1111-1111-111111111111'),
        isFalse,
      );
    });
  });
}
