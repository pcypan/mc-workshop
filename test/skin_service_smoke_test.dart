import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';
import 'package:pointycastle/export.dart';

/// 构造一张合法的 64x64 PNG（只有 IHDR，够校验用）。
Uint8List fakePng({int w = 64, int h = 64}) {
  final bytes = <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    // IHDR chunk: length(4) = 13
    0, 0, 0, 13,
  ];
  final data = ByteData(13);
  data.setUint32(0, w, Endian.big);
  data.setUint32(4, h, Endian.big);
  data.setUint8(8, 8); // bit depth
  data.setUint8(9, 6); // RGBA
  data.setUint8(10, 0);
  data.setUint8(11, 0);
  data.setUint8(12, 0);
  bytes.addAll(ascii.encode('IHDR'));
  bytes.addAll(data.buffer.asUint8List());
  bytes.addAll([0, 0, 0, 0]); // CRC 占位（校验不验 CRC）
  bytes.addAll(ascii.encode('IEND'));
  bytes.addAll([0, 0, 0, 0]);
  return Uint8List.fromList(bytes);
}

void main() {
  test('validateSkinPng 接受 64x64/64x128，拒绝非法尺寸与非 PNG', () {
    expect(validateSkinPng(fakePng()).valid, true);
    expect(validateSkinPng(fakePng(h: 128)).valid, true);
    expect(() => validateSkinPng(fakePng(w: 32)), throwsFormatException);
    expect(() => validateSkinPng(ascii.encode('hello')), throwsFormatException);
  });

  test('validateCapePng 仅接受 64×32', () {
    validateCapePng(fakePng(w: 64, h: 32)); // 合法尺寸不抛异常
    expect(() => validateCapePng(fakePng(w: 64, h: 64)), throwsFormatException);
    expect(() => validateCapePng(ascii.encode('nope')), throwsFormatException);
  });

  test('buildTexturesJson 有 capeHash 时下发 CAPE.url', () {
    final noCape = jsonDecode(buildTexturesJson(
      skinHash: 'a' * 64,
      apiRoot: 'http://127.0.0.1:1234',
    )) as Map<String, dynamic>;
    expect((noCape['textures'] as Map).containsKey('CAPE'), isFalse);

    final withCape = jsonDecode(buildTexturesJson(
      skinHash: 'a' * 64,
      apiRoot: 'http://127.0.0.1:1234',
      capeHash: 'b' * 64,
    )) as Map<String, dynamic>;
    final tex = withCape['textures'] as Map<String, dynamic>;
    expect(tex['CAPE']['url'], 'http://127.0.0.1:1234/textures/${'b' * 64}');
    expect(tex['SKIN']['url'], 'http://127.0.0.1:1234/textures/${'a' * 64}');
  });

  test('SkinLibrary 导入带披风后随皮肤落盘，删除时一并清理', () async {
    final dir = Directory.systemTemp.createTempSync('capelib_test');
    final lib = SkinLibrary(dir.path);
    await lib.load();
    final entry = await lib.importBytes(
      fakePng(),
      name: 'superman',
      capeBytes: fakePng(w: 64, h: 32),
    );
    expect(entry.capeFileName, isNotEmpty);
    expect(File('${dir.path}${Platform.pathSeparator}${entry.capeFileName}')
        .existsSync(), isTrue);
    await lib.setCurrent(entry.id);
    await lib.delete(entry.id);
    expect(File('${dir.path}${Platform.pathSeparator}${entry.capeFileName}')
        .existsSync(), isFalse);
    dir.deleteSync(recursive: true);
  });

  test('signTextures 生成的签名能被内置公钥用 SHA1withRSA 验过', () {
    final value = base64.encode(utf8.encode('{"textures":{}}'));
    final sig = signTextures(value);
    final priv = parseSkinPrivateKey(kSkinPrivateKeyDerBase64);
    final pub = RSAPublicKey(priv.modulus!, BigInt.from(65537));
    final verifier = Signer('SHA-1/RSA')
      ..init(false, PublicKeyParameter<RSAPublicKey>(pub));
    expect(
      verifier.verifySignature(utf8.encode(value), RSASignature(base64.decode(sig))),
      true,
    );
    // 篡改 value 后必须验不过
    expect(
      verifier.verifySignature(
        utf8.encode('{"textures":{"x":1}}'),
        RSASignature(base64.decode(sig)),
      ),
      false,
    );
  });

  test('SkinLibrary import/delete 校验且不残文件', () async {
    final dir = Directory.systemTemp.createTempSync('skinlib_test');
    final lib = SkinLibrary(dir.path);
    await lib.load();
    final entry = await lib.importBytes(fakePng(), name: 'test');
    expect(lib.entries.length, 1);
    expect(lib.entries.first.id, entry.id);
    await lib.setCurrent(entry.id);
    expect(lib.current?.name, 'test');
    await lib.delete(entry.id);
    expect(lib.entries.isEmpty, true);
    expect(lib.currentId, '');
    dir.deleteSync(recursive: true);
  });

  test('buildTexturesJson 用协议值 default/slim，且带 profileId/profileName', () {
    final decoded = jsonDecode(buildTexturesJson(
      skinHash: 'a' * 64,
      apiRoot: 'http://127.0.0.1:1234',
      model: SkinModel.classic,
      profileId: 'f' * 32,
      profileName: 'Steve',
    )) as Map<String, dynamic>;
    final skin = (decoded['textures'] as Map)['SKIN'] as Map;
    // 协议只认 default/slim；classic 是非协议值，客户端可能当未知模型。
    expect((skin['metadata'] as Map)['model'], 'default');
    expect(decoded['profileId'], 'f' * 32);
    expect(decoded['profileName'], 'Steve');

    final slim = jsonDecode(buildTexturesJson(
      skinHash: 'a' * 64,
      apiRoot: 'http://127.0.0.1:1234',
      model: SkinModel.slim,
    )) as Map<String, dynamic>;
    expect(
      (((slim['textures'] as Map)['SKIN'] as Map)['metadata'] as Map)['model'],
      'slim',
    );
  });

  test('buildSignedTexturesProperty 的签名能被内置公钥验过', () {
    final eff = EffectiveSkin(
      bytes: fakePng(),
      model: SkinModel.classic,
    );
    final prop = buildSignedTexturesProperty(
      effective: eff,
      apiRoot: 'http://127.0.0.1:1234',
      username: 'Steve',
    );
    final priv = parseSkinPrivateKey(kSkinPrivateKeyDerBase64);
    final pub = RSAPublicKey(priv.modulus!, BigInt.from(65537));
    final verifier = Signer('SHA-1/RSA')
      ..init(false, PublicKeyParameter<RSAPublicKey>(pub));
    expect(
      verifier.verifySignature(
        utf8.encode(prop.value),
        RSASignature(base64.decode(prop.signature)),
      ),
      true,
    );
  });

  test('hasJoined 端点返回带签名 textures 的完整 profile', () async {
    final lib = SkinLibrary(Directory.systemTemp.createTempSync('hj_lib').path);
    await lib.load();
    final server = LocalYggdrasilServer(
      username: 'Tester',
      library: lib,
      gender: CharacterGender.male,
    );
    final root = await server.start();
    try {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(
          '$root/sessionserver/session/minecraft/hasJoined?username=Tester&serverId=x',
        ));
        final resp = await req.close();
        expect(resp.statusCode, 200);
        final profile = jsonDecode(await resp.transform(utf8.decoder).join())
            as Map<String, dynamic>;
        final props = profile['properties'] as List;
        expect(props.isNotEmpty, true);
        expect(props.first['name'], 'textures');
        expect((props.first as Map).containsKey('signature'), true);
        final textures = jsonDecode(
          utf8.decode(base64.decode(props.first['value'] as String)),
        ) as Map<String, dynamic>;
        expect((textures['textures'] as Map).containsKey('SKIN'), true);
      } finally {
        client.close();
      }
    } finally {
      await server.stop();
    }
  });

  test('带披风的皮肤端到端：profile 下发 CAPE.url 且纹理端点能取回披风', () async {
    final dir = Directory.systemTemp.createTempSync('cape_e2e_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final lib = SkinLibrary(dir.path);
    await lib.load();
    final skin = fakePng();
    final cape = fakePng(w: 64, h: 32);
    final entry = await lib.importBytes(
      skin,
      name: 'cape-hero',
      capeBytes: cape,
    );
    await lib.setCurrent(entry.id);

    final effective = resolveEffectiveSkin(
      CharacterGender.male,
      lib.current,
      currentPath: lib.currentPath(),
    );
    expect(effective.capeBytes, isNotNull);
    expect(effective.capeBytes, equals(cape));

    final server = LocalYggdrasilServer(
      username: 'Tester',
      library: lib,
      gender: CharacterGender.male,
      effectiveSkin: effective,
    );
    final root = await server.start();
    try {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(
          '$root/sessionserver/session/minecraft/profile/${'a' * 32}',
        ));
        final resp = await req.close();
        expect(resp.statusCode, 200);
        final profile = jsonDecode(await resp.transform(utf8.decoder).join())
            as Map<String, dynamic>;
        final prop =
            (profile['properties'] as List).first as Map<String, dynamic>;
        final textures = jsonDecode(
          utf8.decode(base64.decode(prop['value'] as String)),
        ) as Map<String, dynamic>;
        final capeUrl =
            (textures['textures'] as Map)['CAPE']['url'] as String;
        expect(capeUrl, '$root/textures/${skinHash(cape)}');

        final texReq = await client.getUrl(Uri.parse(capeUrl));
        final texResp = await texReq.close();
        expect(texResp.statusCode, 200);
        expect(texResp.headers.contentType?.mimeType, 'image/png');
        final body = <int>[];
        await texResp.forEach(body.addAll);
        expect(body, equals(cape));
      } finally {
        client.close();
      }
    } finally {
      await server.stop();
    }
  });

  test('buildApiRootMetadata 含 PEM 签名公钥与域名白名单', () {
    final m = jsonDecode(buildApiRootMetadata()) as Map<String, dynamic>;
    // authlib-injector 要求 PEM（带 BEGIN/END 头尾），裸 Base64 会报
    // "Bad signature public key" 导致游戏引导崩溃。
    expect(m['signaturePublickey'], kSkinPublicKeyPem);
    expect(m['signaturePublickey'], startsWith('-----BEGIN PUBLIC KEY-----'));
    expect(m['signaturePublickey'], endsWith('-----END PUBLIC KEY-----'));
    expect(m['signaturePublickey'], contains(kSkinPublicKeyDerBase64));
    expect(m['skinDomains'], contains('127.0.0.1'));
  });
}
