/// 角色性别与皮肤一致性回归：
/// - 男 → Steve/classic、女 → Alex/slim 默认皮肤；
/// - 选中皮肤与角色一致时用选中皮肤；不一致时回退默认并提示；
/// - Yggdrasil profile/textures 路由按生效皮肤返回正确模型与纹理。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/default_skin_assets.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

void main() {
  late Directory tmp;
  late SkinLibrary lib;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('skin_gender_test');
    lib = SkinLibrary('${tmp.path}${Platform.pathSeparator}skins');
    await lib.load();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Uint8List makePng() {
    // 用真实内置皮肤字节做「自定义皮肤」，避免 PNG 校验干扰。
    return steveSkinBytes();
  }

  test('内置默认皮肤是 64×64 PNG 且 Steve/Alex 字节不同', () {
    final s = steveSkinBytes();
    final a = alexSkinBytes();
    for (final b in [s, a]) {
      expect(b[0], 0x89);
      expect(b[1], 0x50);
      final w = ByteData.sublistView(Uint8List.fromList(b)).getUint32(16);
      final h = ByteData.sublistView(Uint8List.fromList(b)).getUint32(20);
      expect(w, 64);
      expect(h, 64);
    }
    expect(skinHash(s) == skinHash(a), isFalse);
  });

  test('CharacterGender 线格式与期望模型映射', () {
    expect(CharacterGenderX.fromWire('female'), CharacterGender.female);
    expect(CharacterGenderX.fromWire('male'), CharacterGender.male);
    expect(CharacterGenderX.fromWire(null), CharacterGender.male);
    expect(CharacterGender.male.expectedModel, SkinModel.classic);
    expect(CharacterGender.female.expectedModel, SkinModel.slim);
    expect(CharacterGender.male.wire, 'male');
    expect(CharacterGender.female.label, '女');
  });

  test('未选皮肤：男用 Steve classic，女用 Alex slim', () {
    final male = resolveEffectiveSkin(CharacterGender.male, null);
    expect(male.isDefault, isTrue);
    expect(male.mismatch, isFalse);
    expect(male.model, SkinModel.classic);
    expect(skinHash(male.bytes), skinHash(steveSkinBytes()));

    final female = resolveEffectiveSkin(CharacterGender.female, null);
    expect(female.isDefault, isTrue);
    expect(female.mismatch, isFalse);
    expect(female.model, SkinModel.slim);
    expect(skinHash(female.bytes), skinHash(alexSkinBytes()));
  });

  test('选中皮肤与角色一致：使用选中皮肤', () async {
    final entry = await lib.importBytes(makePng(), name: 'MySteve');
    final path = '${lib.rootDir}${Platform.pathSeparator}${entry.fileName}';
    final eff = resolveEffectiveSkin(CharacterGender.male, entry, currentPath: path);
    expect(eff.entry?.id, entry.id);
    expect(eff.model, SkinModel.classic);
    expect(eff.mismatch, isFalse);
  });

  test('选中 slim 皮肤但角色为男：回退 Steve 且标记不一致', () async {
    final entry = await lib.importBytes(
      alexSkinBytes(),
      name: 'AlexGirl',
      model: SkinModel.slim,
    );
    final path = '${lib.rootDir}${Platform.pathSeparator}${entry.fileName}';
    final eff = resolveEffectiveSkin(CharacterGender.male, entry, currentPath: path);
    expect(eff.entry, isNull);
    expect(eff.model, SkinModel.classic);
    expect(eff.mismatch, isTrue);
    expect(skinHash(eff.bytes), skinHash(steveSkinBytes()));
  });

  test('选中 classic 皮肤但角色为女：回退 Alex 且标记不一致', () async {
    final entry = await lib.importBytes(makePng(), name: 'SteveBoy');
    final path = '${lib.rootDir}${Platform.pathSeparator}${entry.fileName}';
    final eff = resolveEffectiveSkin(CharacterGender.female, entry, currentPath: path);
    expect(eff.entry, isNull);
    expect(eff.model, SkinModel.slim);
    expect(eff.mismatch, isTrue);
    expect(skinHash(eff.bytes), skinHash(alexSkinBytes()));
  });

  test('Yggdrasil profile 返回生效皮肤的模型；textures 返回其字节', () async {
    final server = LocalYggdrasilServer(
      username: 'Tester',
      library: lib,
      gender: CharacterGender.female,
      effectiveSkin: resolveEffectiveSkin(CharacterGender.female, null),
    );
    final root = await server.start();
    try {
      final client = HttpClient();
      try {
        final profileReq = await client.getUrl(Uri.parse(
          '$root/sessionserver/session/minecraft/profile/abc',
        ));
        final profileResp = await profileReq.close();
        final profile = jsonDecode(await profileResp.transform(utf8.decoder).join())
            as Map<String, dynamic>;
        final props = profile['properties'] as List;
        final value = props.first['value'] as String;
        final textures = jsonDecode(utf8.decode(base64.decode(value)))
            as Map<String, dynamic>;
        final skin = (textures['textures'] as Map)['SKIN'] as Map;
        expect(skin['metadata']['model'], 'slim');

        final url = skin['url'] as String;
        final texReq = await client.getUrl(Uri.parse(url));
        final texResp = await texReq.close();
        expect(texResp.statusCode, 200);
        final bytes = await consolidateHttpClientResponseBytes(texResp);
        expect(skinHash(bytes), skinHash(alexSkinBytes()));
      } finally {
        client.close();
      }
    } finally {
      await server.stop();
    }
  });
}

/// flutter_test 环境里没有 package:http 的辅助函数，手写一个拼接。
Future<Uint8List> consolidateHttpClientResponseBytes(HttpClientResponse resp) async {
  final chunks = <int>[];
  await for (final chunk in resp) {
    chunks.addAll(chunk);
  }
  return Uint8List.fromList(chunks);
}
