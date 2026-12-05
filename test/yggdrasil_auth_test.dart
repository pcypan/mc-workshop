/// 外置登录协议客户端：成功解析、错误中文化、地址自动补全、token 校验。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/yggdrasil_auth.dart';

void main() {
  tearDown(resetHttpClientFactory);

  void mock(Future<http.Response> Function(http.Request) handler) {
    setHttpClientFactoryForTesting(() => MockClient(handler));
  }

  test('authenticate 发送标准请求体并解析 profile', () async {
    mock((req) async {
      expect(
        req.url.toString(),
        'https://a.example/api/yggdrasil/authserver/authenticate',
      );
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      expect(body['username'], 'user@example.com');
      expect(body['agent'], {'name': 'Minecraft', 'version': 1});
      return http.Response(
        jsonEncode({
          'accessToken': 'tok',
          'clientToken': 'cli',
          'selectedProfile': {'id': 'aa-bb-cc', 'name': 'Steve'},
        }),
        200,
      );
    });

    final s = await YggdrasilAuthService.authenticate(
      apiRoot: 'https://a.example/api/yggdrasil',
      username: 'user@example.com',
      password: 'pw',
    );
    expect(s.accessToken, 'tok');
    expect(s.clientToken, 'cli');
    // MC 26.x 要求无连字符 32 位 hex。
    expect(s.uuid, 'aabbcc');
    expect(s.name, 'Steve');
    expect(s.isValid, isTrue);
  });

  test('密码错误翻译成中文可操作提示', () async {
    mock((req) async => http.Response(
          jsonEncode({
            'error': 'ForbiddenOperationException',
            'errorMessage': 'Invalid credentials. Invalid username or password.',
          }),
          403,
        ));

    await expectLater(
      YggdrasilAuthService.authenticate(
        apiRoot: 'https://a/api/yggdrasil',
        username: 'u',
        password: 'p',
      ),
      throwsA(isA<YggdrasilException>().having(
        (e) => e.message,
        'message',
        contains('账号或密码错误'),
      )),
    );
  });

  test('账号还没有游戏角色时给出引导', () async {
    mock((req) async => http.Response(
          jsonEncode({'accessToken': 'tok', 'clientToken': 'cli'}),
          200,
        ));

    await expectLater(
      YggdrasilAuthService.authenticate(
        apiRoot: 'https://a/api/yggdrasil',
        username: 'u',
        password: 'p',
      ),
      throwsA(isA<YggdrasilException>().having(
        (e) => e.message,
        'message',
        contains('还没有创建游戏角色'),
      )),
    );
  });

  test('resolveApiRoot 自动补 /api/yggdrasil', () async {
    mock((req) async {
      if (req.url.path.endsWith('/api/yggdrasil')) {
        // 用 bytes + utf8 构造：Response(String) 默认 latin1 编码，中文会抛错，
        // 这也贴近真实服务端「返回 UTF-8 但不声明 charset」的情况。
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'meta': {'serverName': '测试站', 'implementationName': 'Blessing Skin'},
          })),
          200,
        );
      }
      // 站点首页不是 JSON。
      return http.Response('<html></html>', 200);
    });

    final root = await YggdrasilAuthService.resolveApiRoot('https://skin.example');
    expect(root, 'https://skin.example/api/yggdrasil');
  });

  test('resolveApiRoot 对非 Yggdrasil 地址报错', () async {
    mock((req) async => http.Response('<html></html>', 200));
    await expectLater(
      YggdrasilAuthService.resolveApiRoot('https://not-a-skin-site.example'),
      throwsA(isA<YggdrasilException>()),
    );
  });

  test('validate：204 有效，403 失效', () async {
    const session = YggdrasilSession(
      apiRoot: 'https://a/api/yggdrasil',
      accessToken: 'tok',
      clientToken: 'cli',
      uuid: 'aabb',
      name: 'Steve',
    );

    mock((req) async => http.Response('', 204));
    expect(await YggdrasilAuthService.validate(session), isTrue);

    mock((req) async => http.Response('', 403));
    expect(await YggdrasilAuthService.validate(session), isFalse);
  });

  test('validate 遇到网络异常不误判为失效', () async {
    mock((req) async => throw StateError('offline'));
    // 网络问题不等于 token 失效，返回 false 由调用方决定是否继续用旧 token。
    expect(
      await YggdrasilAuthService.validate(const YggdrasilSession(
        apiRoot: 'https://a/api/yggdrasil',
        accessToken: 'tok',
        clientToken: 'cli',
        uuid: 'aabb',
        name: 'Steve',
      )),
      isFalse,
    );
  });

  test('normalizeApiRoot 补协议头、去尾部斜杠', () {
    expect(YggdrasilAuthService.normalizeApiRoot('littleskin.cn/api/yggdrasil/'),
        'https://littleskin.cn/api/yggdrasil');
    expect(YggdrasilAuthService.normalizeApiRoot('http://x.test/'), 'http://x.test');
    expect(YggdrasilAuthService.normalizeApiRoot('   '), '');
  });

  test('refresh 沿用原 clientToken', () async {
    mock((req) async => http.Response(
          jsonEncode({
            'accessToken': 'tok2',
            'selectedProfile': {'id': 'aa', 'name': 'Steve'},
          }),
          200,
        ));
    const old = YggdrasilSession(
      apiRoot: 'https://a/api/yggdrasil',
      accessToken: 'tok1',
      clientToken: 'cli',
      uuid: 'aa',
      name: 'Steve',
    );
    final s = await YggdrasilAuthService.refresh(old);
    expect(s.accessToken, 'tok2');
    expect(s.clientToken, 'cli');
  });
}
