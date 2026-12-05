// 正版皮肤接口：profile 解析、上传 multipart、披风切换、错误码翻译。
//
// 全部走注入的 MockClient，不联网。
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/launcher/msa_auth.dart';
import 'package:mc_localizer_flutter/launcher/msa_skin_service.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';
import 'package:test/test.dart';

MsaSession _session({String token = 'token-1'}) => MsaSession(
      name: 'supgchuan',
      uuid: '0123456789abcdef0123456789abcdef',
      accessToken: token,
      refreshToken: 'refresh-1',
      clientId: '00000000402b5328',
      expiresAt: DateTime.now().toUtc().add(const Duration(hours: 12)),
    );

/// 造一个 64×N 的 PNG 头。validateSkinPng 只读签名与 IHDR 尺寸，不校验 CRC。
Uint8List _fakePng(int w, int h) {
  final b = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(const [0, 0, 0, 13])
    ..add(ascii.encode('IHDR'))
    ..add([(w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF])
    ..add([(h >> 24) & 0xFF, (h >> 16) & 0xFF, (h >> 8) & 0xFF, h & 0xFF])
    ..add(const [8, 6, 0, 0, 0])
    ..add(const [0, 0, 0, 0]);
  return b.toBytes();
}

Map<String, dynamic> _profileJson({
  String variant = 'SLIM',
  List<Map<String, dynamic>> capes = const [],
}) =>
    {
      'id': '0123456789abcdef0123456789abcdef',
      'name': 'supgchuan',
      'skins': [
        {
          'id': 'skin-1',
          'state': 'ACTIVE',
          'url': 'http://textures.minecraft.net/texture/aaa',
          'variant': variant,
        },
      ],
      'capes': capes,
    };

void main() {
  group('parseProfile', () {
    test('取 ACTIVE 皮肤、模型从 variant 映射', () {
      final p = MsaSkinService.parseProfile(_profileJson(variant: 'SLIM'));
      expect(p.name, 'supgchuan');
      expect(p.hasSkin, isTrue);
      expect(p.model, SkinModel.slim);
      expect(p.skinUrl, contains('textures.minecraft.net'));
    });

    test('CLASSIC 与大小写不敏感', () {
      expect(MsaSkinService.parseProfile(_profileJson(variant: 'classic')).model,
          SkinModel.classic);
      expect(MsaSkinService.parseProfile(_profileJson(variant: 'Classic')).model,
          SkinModel.classic);
    });

    test('非 ACTIVE 的皮肤被忽略', () {
      final p = MsaSkinService.parseProfile({
        'name': 'x',
        'skins': [
          {
            'state': 'INACTIVE',
            'url': 'http://textures.minecraft.net/texture/old',
            'variant': 'SLIM',
          },
        ],
      });
      expect(p.hasSkin, isFalse);
      expect(p.model, SkinModel.classic);
    });

    test('披风列表保留顺序并标出已佩戴的那件', () {
      final p = MsaSkinService.parseProfile(_profileJson(capes: [
        {'id': 'c1', 'state': 'INACTIVE', 'url': 'u1', 'alias': 'Migrator'},
        {'id': 'c2', 'state': 'ACTIVE', 'url': 'u2', 'alias': 'Minecon2012'},
      ]));
      expect(p.capes.map((e) => e.id), ['c1', 'c2']);
      expect(p.activeCape?.id, 'c2');
      expect(p.activeCape?.displayName, 'Minecon2012');
    });

    test('没有别名时给可读占位名', () {
      final p = MsaSkinService.parseProfile(_profileJson(capes: [
        {'id': 'c1', 'state': 'ACTIVE', 'url': 'u1'},
      ]));
      expect(p.activeCape?.displayName, '未命名披风');
    });

    test('字段残缺时不抛异常', () {
      final p = MsaSkinService.parseProfile(const {});
      expect(p.hasSkin, isFalse);
      expect(p.capes, isEmpty);
      expect(p.activeCape, isNull);
    });
  });

  group('fetch', () {
    test('带 Bearer 头请求 profile 并解析', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode(_profileJson()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final p = await MsaSkinService.fetch(_session(), client: client);
      expect(seen.method, 'GET');
      expect(seen.url.toString(),
          'https://api.minecraftservices.com/minecraft/profile');
      expect(seen.headers['authorization'], 'Bearer token-1');
      expect(p.model, SkinModel.slim);
    });

    test('401 翻译成「重新登录」而不是英文错误', () async {
      final client = MockClient(
        (_) async => http.Response('{"error":"Unauthorized"}', 401),
      );
      await expectLater(
        MsaSkinService.fetch(_session(), client: client),
        throwsA(isA<MsaSkinException>().having(
          (e) => e.message,
          'message',
          contains('重新登录'),
        )),
      );
    });

    test('429 提示频率限制', () async {
      final client = MockClient((_) async => http.Response('', 429));
      await expectLater(
        MsaSkinService.fetch(_session(), client: client),
        throwsA(isA<MsaSkinException>().having(
          (e) => e.message,
          'message',
          contains('太频繁'),
        )),
      );
    });

    test('返回 HTML 拦截页时提示非 JSON，而不是抛 FormatException', () async {
      final client = MockClient(
        (_) async => http.Response('<html>The request is blocked</html>', 403),
      );
      await expectLater(
        MsaSkinService.fetch(_session(), client: client),
        throwsA(isA<MsaSkinException>().having(
          (e) => e.message,
          'message',
          contains('403'),
        )),
      );

      // 200 但内容是 HTML（代理插页）也要给出可读原因。
      final sneaky = MockClient(
        (_) async => http.Response('<html>portal</html>', 200),
      );
      await expectLater(
        MsaSkinService.fetch(_session(), client: sneaky),
        throwsA(isA<MsaSkinException>().having(
          (e) => e.message,
          'message',
          contains('非 JSON'),
        )),
      );
    });
  });

  group('uploadSkin', () {
    test('multipart 里带 variant 与 PNG 字节，POST 到 /skins', () async {
      late http.Request seen;
      final png = _fakePng(64, 64);
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode(_profileJson(variant: 'SLIM')),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final p = await MsaSkinService.uploadSkin(
        _session(),
        png,
        model: SkinModel.slim,
        client: client,
      );
      expect(seen.method, 'POST');
      expect(seen.url.path, '/minecraft/profile/skins');
      expect(seen.headers['authorization'], 'Bearer token-1');
      expect(seen.headers['content-type'], contains('multipart/form-data'));
      final body = latin1.decode(seen.bodyBytes);
      expect(body, contains('name="variant"'));
      expect(body, contains('slim'));
      expect(body, contains('filename="skin.png"'));
      expect(p.model, SkinModel.slim);
    });

    test('64×128 的 HD 皮肤在本地就被拦下，不发请求', () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('', 200);
      });
      await expectLater(
        MsaSkinService.uploadSkin(
          _session(),
          _fakePng(64, 128),
          model: SkinModel.classic,
          client: client,
        ),
        throwsA(isA<MsaSkinException>().having(
          (e) => e.message,
          'message',
          contains('64×128'),
        )),
      );
      expect(called, isFalse);
    });

    test('不是 PNG 时直接报错', () async {
      final client = MockClient((_) async => http.Response('', 200));
      await expectLater(
        MsaSkinService.uploadSkin(
          _session(),
          Uint8List.fromList(List.filled(64, 7)),
          model: SkinModel.classic,
          client: client,
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('setCape', () {
    test('PUT 带 capeId，返回体直接解析', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode(_profileJson(capes: [
            {'id': 'c1', 'state': 'ACTIVE', 'url': 'u1', 'alias': 'Migrator'},
          ])),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final p = await MsaSkinService.setCape(_session(), 'c1', client: client);
      expect(seen.method, 'PUT');
      expect(seen.url.path, '/minecraft/profile/capes/active');
      expect(seen.headers['content-type'], contains('application/json'));
      expect(jsonDecode(seen.body)['capeId'], 'c1');
      expect(p.activeCape?.id, 'c1');
    });

    test('空 capeId 走 DELETE 取下披风', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode(_profileJson()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      await MsaSkinService.setCape(_session(), '  ', client: client);
      expect(seen.method, 'DELETE');
      expect(seen.url.path, '/minecraft/profile/capes/active');
      expect(seen.bodyBytes, isEmpty);
    });

    test('204 空体时补一次 GET 拿最新状态', () async {
      final calls = <String>[];
      final client = MockClient((req) async {
        calls.add('${req.method} ${req.url.path}');
        if (req.method == 'DELETE') return http.Response('', 204);
        return http.Response(
          jsonEncode(_profileJson()),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final p = await MsaSkinService.setCape(_session(), '', client: client);
      expect(calls, [
        'DELETE /minecraft/profile/capes/active',
        'GET /minecraft/profile',
      ]);
      expect(p.hasSkin, isTrue);
    });
  });

  group('resetSkin 与纹理下载', () {
    test('DELETE /skins/active 后拿到默认皮肤', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
          jsonEncode(_profileJson(variant: 'CLASSIC')),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final p = await MsaSkinService.resetSkin(_session(), client: client);
      expect(seen.method, 'DELETE');
      expect(seen.url.path, '/minecraft/profile/skins/active');
      expect(p.model, SkinModel.classic);
    });

    test('纹理地址从 http 升到 https，原样返回字节', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response.bytes([1, 2, 3], 200);
      });
      final bytes = await MsaSkinService.downloadTexture(
        'http://textures.minecraft.net/texture/aaa',
        client: client,
      );
      expect(seen.url.scheme, 'https');
      expect(seen.url.host, 'textures.minecraft.net');
      expect(bytes, [1, 2, 3]);
    });

    test('纹理 404 抛可读错误', () async {
      final client = MockClient((_) async => http.Response('', 404));
      await expectLater(
        MsaSkinService.downloadTexture('https://textures.minecraft.net/x',
            client: client),
        throwsA(isA<MsaSkinException>().having(
          (e) => e.message,
          'message',
          contains('404'),
        )),
      );
    });
  });
}
