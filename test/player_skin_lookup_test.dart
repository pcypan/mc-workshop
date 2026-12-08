/// 玩家皮肤查询（Mojang 公开接口）的解析与限流测试。
///
/// 只测纯逻辑：Base64 textures 解析、UUID 形状识别、https 升级、限流排队。
/// 不打真实网络，避免测试依赖外网。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/player_skin_lookup.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

/// 构造一份 sessionserver 档案 JSON（textures 在 properties[].value 里）。
Map<String, dynamic> buildProfile({
  required String name,
  String skinUrl = '',
  String capeUrl = '',
  String? model,
}) {
  final textures = <String, dynamic>{};
  if (skinUrl.isNotEmpty) {
    textures['SKIN'] = {
      'url': skinUrl,
      if (model != null) 'metadata': {'model': model},
    };
  }
  if (capeUrl.isNotEmpty) {
    textures['CAPE'] = {'url': capeUrl};
  }
  final payload = {
    'timestamp': 1,
    'profileName': name,
    'textures': textures,
  };
  return {
    'id': '069a79f444e94726a5befca90e38aaf5',
    'name': name,
    'properties': [
      {
        'name': 'textures',
        'value': base64.encode(utf8.encode(jsonEncode(payload))),
      }
    ],
  };
}

void main() {
  group('PlayerSkinProfile 解析', () {
    test('经典模型：无 metadata 时默认 classic，http 升 https', () {
      final json = buildProfile(
        name: 'Notch',
        skinUrl: 'http://textures.minecraft.net/texture/abc123',
      );
      final p = PlayerSkinLookup.parseProfileForTest(json, '069a79f4');
      expect(p, isNotNull);
      expect(p!.username, 'Notch');
      expect(p.model, SkinModel.classic);
      expect(p.skinUrl, startsWith('https://'), reason: '官方给 http，必须升 https');
      expect(p.hasCape, isFalse);
    });

    test('纤细模型：metadata.model == slim 时识别为 slim', () {
      final json = buildProfile(
        name: 'Alex',
        skinUrl: 'https://textures.minecraft.net/texture/def456',
        model: 'slim',
      );
      final p = PlayerSkinLookup.parseProfileForTest(json, 'uuid');
      expect(p!.model, SkinModel.slim);
    });

    test('披风 URL 被解析出来', () {
      final json = buildProfile(
        name: 'jeb_',
        skinUrl: 'https://textures.minecraft.net/texture/skinhash',
        capeUrl: 'https://textures.minecraft.net/texture/capehash',
      );
      final p = PlayerSkinLookup.parseProfileForTest(json, 'uuid');
      expect(p!.hasCape, isTrue);
      expect(p.capeUrl, contains('capehash'));
      expect(p.capeHash, 'capehash');
    });

    test('没有 textures 属性时返回档案但 hasSkin 为假', () {
      final json = {
        'id': 'x',
        'name': 'nobody',
        'properties': <Map<String, dynamic>>[],
      };
      final p = PlayerSkinLookup.parseProfileForTest(json, 'uuid');
      expect(p, isNotNull, reason: '名字存在即视为查到档案');
      expect(p!.hasSkin, isFalse);
    });

    test('Base64 损坏不抛异常，按无皮肤处理', () {
      final json = {
        'id': 'x',
        'name': 'broken',
        'properties': [
          {'name': 'textures', 'value': '!!!not-base64!!!'}
        ],
      };
      // name 非空但 skinUrl 空 → 返回档案（hasSkin false），不崩。
      final p = PlayerSkinLookup.parseProfileForTest(json, 'uuid');
      expect(p, isNotNull);
      expect(p!.hasSkin, isFalse);
    });
  });

  group('skinHash 提取', () {
    test('从 textures URL 末段取 SHA256 作为去重键', () {
      final p = PlayerSkinProfile(
        username: 'x',
        uuid: 'u',
        skinUrl: 'https://textures.minecraft.net/texture/'
            '292009a4925b58f02c77dadc3ecef07ea4c7472f64e0fdc32ce5522489362680',
      );
      expect(p.skinHash.length, 64);
    });

    test('空 URL 返回空串', () {
      const p = PlayerSkinProfile(username: 'x', uuid: 'u', skinUrl: '');
      expect(p.skinHash, '');
      expect(p.capeHash, '');
    });
  });

  group('批量进度与失败归类', () {
    test('输入含空串时被跳过，不影响进度计数', () async {
      final lookup = PlayerSkinLookup(interval: Duration.zero);
      // 全部空输入：不发网络请求，全部跳过。
      final r = await lookup.lookupMany(['', '  ', '']);
      expect(r.profiles, isEmpty);
      expect(r.failures, isEmpty);
    });

    test('可取消：shouldCancel 返回 true 时立即停止', () async {
      final lookup = PlayerSkinLookup(interval: Duration.zero);
      var calls = 0;
      final r = await lookup.lookupMany(
        ['Notch', 'jeb_', 'Dinnerbone'],
        shouldCancel: () {
          calls++;
          return true; // 第一条就取消
        },
      );
      expect(r.total, 0);
      expect(calls, 1);
    });
  });

  group('Namemc 链接解析', () {
    const hash = '292009a4925b58f02c77dadc3ecef07ea4c7472f64e0fdc32ce5522489362680';

    test('中文站皮肤页链接', () {
      expect(
        PlayerSkinLookup.parseNamemcHash('https://zh-cn.namemc.com/skin/$hash'),
        hash,
      );
    });

    test('英文站皮肤页链接', () {
      expect(
        PlayerSkinLookup.parseNamemcHash('https://namemc.com/skin/$hash'),
        hash,
      );
    });

    test('英文站皮肤页链接带查询参数也能解析', () {
      expect(
        PlayerSkinLookup.parseNamemcHash('https://namemc.com/skin/$hash?foo=1'),
        hash,
      );
    });

    test('官方纹理直链', () {
      expect(
        PlayerSkinLookup.parseNamemcHash(
            'https://textures.minecraft.net/texture/$hash'),
        hash,
      );
    });

    test('裸 hash', () {
      expect(PlayerSkinLookup.parseNamemcHash(hash), hash);
    });

    test('大写 hash 归一为小写', () {
      expect(PlayerSkinLookup.parseNamemcHash(hash.toUpperCase()), hash);
    });

    test('普通昵称解析不出 hash', () {
      expect(PlayerSkinLookup.parseNamemcHash('Notch'), '');
    });

    test('UUID 解析不出 hash（避免误判成 Namemc）', () {
      expect(
        PlayerSkinLookup.parseNamemcHash('069a79f4-44e9-4726-a5be-fca90e38aaf5'),
        '',
      );
    });

    test('短 hash（Namemc 排行榜展示的 16 位）不算有效', () {
      expect(PlayerSkinLookup.parseNamemcHash('2629cf541bd7d364'), '');
    });

    test('textureUrlForHash 拼出官方直链', () {
      expect(
        PlayerSkinLookup.textureUrlForHash(hash),
        'https://textures.minecraft.net/texture/$hash',
      );
    });

    test('batch 按 hash 分流：无效输入进 failures', () async {
      final lookup = PlayerSkinLookup(interval: Duration.zero);
      final r = await lookup.importNamemcHashes(['not-a-hash', hash]);
      expect(r.profiles.length, 1);
      expect(r.profiles.first.skinUrl, contains(hash));
      expect(r.failures.length, 1);
    });
  });

  group('图片直链（其它皮肤站）', () {
    test('.png 直链被识别', () {
      expect(
        PlayerSkinLookup.parseDirectImageUrl(
            'https://www.minecraftskins.com/uploads/skins/2026/01/01/abc.png'),
        isNotEmpty,
      );
    });

    test('.png 带查询参数仍识别', () {
      expect(
        PlayerSkinLookup.parseDirectImageUrl('https://cdn.example.com/a.png?v=2'),
        isNotEmpty,
      );
    });

    test('大写 .PNG 也识别', () {
      expect(
        PlayerSkinLookup.parseDirectImageUrl('https://x.com/a.PNG'),
        isNotEmpty,
      );
    });

    test('作品页链接不算图片直链（避免猜错下到网页）', () {
      expect(
        PlayerSkinLookup.parseDirectImageUrl(
            'https://www.minecraftskins.com/skin/12345/cool-skin/'),
        '',
      );
    });

    test('Namemc 页面链接不算图片直链', () {
      expect(
        PlayerSkinLookup.parseDirectImageUrl(
            'https://zh-cn.namemc.com/skin/'
            '292009a4925b58f02c77dadc3ecef07ea4c7472f64e0fdc32ce5522489362680'),
        '',
      );
    });

    test('非 http(s) 不算', () {
      expect(PlayerSkinLookup.parseDirectImageUrl('file:///c:/a.png'), '');
    });

    test('importImageUrls 取 URL 末段做皮肤名', () async {
      final lookup = PlayerSkinLookup(interval: Duration.zero);
      final r = await lookup.importImageUrls(
          ['https://cdn.example.com/dir/cool_skin.png']);
      expect(r.profiles.length, 1);
      expect(r.profiles.first.username, 'cool_skin');
      expect(r.failures, isEmpty);
    });

    test('importImageUrls 非图片进 failures', () async {
      final lookup = PlayerSkinLookup(interval: Duration.zero);
      final r = await lookup.importImageUrls(['Notch']);
      expect(r.profiles, isEmpty);
      expect(r.failures.length, 1);
    });
  });

  group('皮肤站清单', () {
    test('全部是 https 且 url 非空', () {
      expect(kSkinSites, isNotEmpty);
      for (final s in kSkinSites) {
        expect(s.url, startsWith('https://'), reason: '${s.label} 必须是 https');
        expect(s.label.trim(), isNotEmpty);
        expect(s.id.trim(), isNotEmpty);
      }
    });

    test('id 唯一（按钮 Key 不会撞）', () {
      final ids = kSkinSites.map((s) => s.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('Namemc 在清单里且指向中文站', () {
      final namemc = kSkinSites.where((s) => s.id == 'namemc').toList();
      expect(namemc.length, 1);
      expect(namemc.first.url, contains('namemc.com'));
    });
  });

  group('64×32 皮肤可入库', () {
    test('validateSkinPng 接受 64×32（官方老格式）', () {
      // 最小合法 PNG 头 + IHDR 声明 64×32，足够让尺寸校验通过。
      final bytes = _fakePng(64, 32);
      final info = validateSkinPng(bytes);
      expect(info.valid, isTrue);
      expect(info.width, 64);
      expect(info.height, 32);
    });

    test('validateSkinPng 接受 64×64', () {
      final info = validateSkinPng(_fakePng(64, 64));
      expect(info.valid, isTrue);
    });

    test('validateSkinPng 拒绝非 64 宽（抛 FormatException）', () {
      expect(
        () => validateSkinPng(_fakePng(32, 32)),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

/// 造一个只有签名 + IHDR 的假 PNG，用于尺寸校验测试。
List<int> _fakePng(int width, int height) {
  final b = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  // IHDR 长度 13
  b.addAll([0, 0, 0, 13]);
  b.addAll('IHDR'.codeUnits);
  b.addAll([
    (width >> 24) & 0xFF,
    (width >> 16) & 0xFF,
    (width >> 8) & 0xFF,
    width & 0xFF,
    (height >> 24) & 0xFF,
    (height >> 16) & 0xFF,
    (height >> 8) & 0xFF,
    height & 0xFF,
    8, // bit depth
    6, // color type RGBA
    0,
    0,
    0,
  ]);
  return b;
}
