/// 正版账号的皮肤与披风：Minecraft Services 官方接口。
///
/// 与离线链路的分工：
/// - 离线靠本地 Yggdrasil + authlib agent 把 PNG 塞给游戏，文件放在本地
///   `skins/` 目录；
/// - 正版改的是 Mojang 账号上的皮肤，游戏登录后由官方下发，与本地文件无关。
///
/// 两边共享的只有皮肤 PNG 与本地皮肤库（[SkinLibrary]），所以这里只负责
/// 「拉取 / 上传 / 切换披风」，预览渲染、导入、存库全部复用离线那套实现。
///
/// 接口行为（2026-12 实测口径）：
/// - `GET  /minecraft/profile`           读 skins / capes 列表；
/// - `POST /minecraft/profile/skins`     multipart 上传 PNG（**必须**传文件字节，
///   自 2026-10 起 JSON 形式会被防火墙 403 拦掉）；
/// - `DELETE /minecraft/profile/skins/active` 恢复默认皮肤；
/// - `PUT  /minecraft/profile/capes/active`   激活已拥有的披风，`{}` 之外要带 capeId；
///   `DELETE` 取下披风。披风不能上传自制，只能切换官方发放的。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;
import 'msa_auth.dart';
import 'skin_service.dart';

/// 账号上的一件披风。[active] 为真表示当前正穿着。
class MsaCapeItem {
  final String id;
  final String url;
  final String alias;
  final bool active;

  const MsaCapeItem({
    required this.id,
    required this.url,
    this.alias = '',
    this.active = false,
  });

  String get displayName => alias.trim().isEmpty ? '未命名披风' : alias.trim();
}

/// `/minecraft/profile` 的解析结果，只保留皮肤披风相关字段。
class MsaSkinProfile {
  final String name;
  final String skinUrl;
  final SkinModel model;
  final List<MsaCapeItem> capes;

  const MsaSkinProfile({
    required this.name,
    required this.skinUrl,
    required this.model,
    this.capes = const [],
  });

  bool get hasSkin => skinUrl.isNotEmpty;

  MsaCapeItem? get activeCape {
    for (final c in capes) {
      if (c.active) return c;
    }
    return null;
  }

  static const empty =
      MsaSkinProfile(name: '', skinUrl: '', model: SkinModel.classic);
}

/// 皮肤接口失败：带可读中文原因，UI 直接展示。
class MsaSkinException implements Exception {
  final String message;
  final int? status;

  const MsaSkinException(this.message, {this.status});

  @override
  String toString() => message;
}

class MsaSkinService {
  static const baseUrl = 'https://api.minecraftservices.com';

  static Uri _uri(String path) => Uri.parse('$baseUrl/minecraft/profile$path');

  static Map<String, String> _auth(MsaSession s) => {
        'Authorization': 'Bearer ${s.accessToken}',
        'Accept': 'application/json',
      };

  /// 拉取账号当前的皮肤与拥有的全部披风。
  static Future<MsaSkinProfile> fetch(
    MsaSession session, {
    http.Client? client,
  }) {
    return _withClient(client, (c) async {
      final resp = await c
          .get(_uri(''), headers: _auth(session))
          .timeout(const Duration(seconds: 20));
      return parseProfile(_okJson(resp));
    });
  }

  /// 上传皮肤并立即生效。模型（Steve / Alex）由调用方决定：
  /// PNG 本身不记录手臂粗细，这是账号属性。
  ///
  /// 声明成 `async`：本地校验失败也要以 Future 异常形式返回，调用方统一
  /// `try/catch` 即可，不会出现「同步抛」漏网。
  static Future<MsaSkinProfile> uploadSkin(
    MsaSession session,
    List<int> png, {
    required SkinModel model,
    http.Client? client,
  }) async {
    // 先按离线那套规则校验一遍，尺寸不合规就不必浪费一次网络请求。
    final info = validateSkinPng(png, preferredModel: model);
    if (info.width != 64 || (info.height != 32 && info.height != 64)) {
      throw MsaSkinException(
        'Mojang 只接受 64×64 或 64×32 的皮肤，当前是 '
        '${info.width}×${info.height}（64×128 的 HD 皮肤无法上传）',
      );
    }
    final bytes = Uint8List.fromList(png);
    final req = http.MultipartRequest('POST', _uri('/skins'))
      ..headers.addAll(_auth(session))
      ..fields['variant'] = model.wire
      ..files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: 'skin.png'),
      );
    return _withClient(client, (c) async {
      final streamed = await c.send(req).timeout(const Duration(seconds: 30));
      final resp = await http.Response.fromStream(streamed)
          .timeout(const Duration(seconds: 30));
      return parseProfile(_okJson(resp));
    });
  }

  /// 恢复账号默认皮肤（Steve / Alex）。
  static Future<MsaSkinProfile> resetSkin(
    MsaSession session, {
    http.Client? client,
  }) {
    return _withClient(client, (c) async {
      final resp = await c
          .delete(_uri('/skins/active'), headers: _auth(session))
          .timeout(const Duration(seconds: 20));
      return _profileAfter(resp, session, c);
    });
  }

  /// 激活已拥有的披风；[capeId] 为空表示取下披风。
  static Future<MsaSkinProfile> setCape(
    MsaSession session,
    String capeId, {
    http.Client? client,
  }) {
    final id = capeId.trim();
    return _withClient(client, (c) async {
      final http.Response resp;
      if (id.isEmpty) {
        resp = await c
            .delete(_uri('/capes/active'), headers: _auth(session))
            .timeout(const Duration(seconds: 20));
      } else {
        resp = await c
            .put(
              _uri('/capes/active'),
              headers: {..._auth(session), 'Content-Type': 'application/json'},
              body: jsonEncode({'capeId': id}),
            )
            .timeout(const Duration(seconds: 20));
      }
      return _profileAfter(resp, session, c);
    });
  }

  /// 下载纹理（官方皮肤 / 披风的 PNG）。这些地址不需要鉴权。
  static Future<Uint8List> downloadTexture(
    String url, {
    http.Client? client,
  }) {
    final uri = _secureTextureUri(url);
    return _withClient(client, (c) async {
      final resp =
          await c.get(uri).timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw MsaSkinException(
          '纹理下载失败（HTTP ${resp.statusCode}）',
          status: resp.statusCode,
        );
      }
      if (resp.bodyBytes.isEmpty) {
        throw const MsaSkinException('纹理内容为空，可能是网络被劫持或代理返回了空响应');
      }
      return resp.bodyBytes;
    });
  }

  /// 纯函数解析，便于单测覆盖各种返回形态。
  static MsaSkinProfile parseProfile(Map<String, dynamic> json) {
    var skinUrl = '';
    var model = SkinModel.classic;
    final skins = json['skins'];
    if (skins is List) {
      for (final e in skins) {
        if (e is! Map) continue;
        if ('${e['state']}'.toUpperCase() != 'ACTIVE') continue;
        skinUrl = (e['url'] as String?) ?? '';
        model = '${e['variant']}'.toUpperCase() == 'SLIM'
            ? SkinModel.slim
            : SkinModel.classic;
      }
    }
    final capes = <MsaCapeItem>[];
    final rawCapes = json['capes'];
    if (rawCapes is List) {
      for (final e in rawCapes) {
        if (e is! Map) continue;
        final id = (e['id'] as String?) ?? '';
        if (id.isEmpty) continue;
        capes.add(
          MsaCapeItem(
            id: id,
            url: (e['url'] as String?) ?? '',
            alias: (e['alias'] as String?) ?? '',
            active: '${e['state']}'.toUpperCase() == 'ACTIVE',
          ),
        );
      }
    }
    return MsaSkinProfile(
      name: (json['name'] as String?) ?? '',
      skinUrl: skinUrl,
      model: model,
      capes: capes,
    );
  }

  /// 写操作有的返回 profile，有的返回 204 空体，统一兜成一份最新 profile。
  static Future<MsaSkinProfile> _profileAfter(
    http.Response resp,
    MsaSession session,
    http.Client c,
  ) async {
    if (resp.statusCode == 204 || resp.bodyBytes.isEmpty) {
      final fresh = await c
          .get(_uri(''), headers: _auth(session))
          .timeout(const Duration(seconds: 20));
      return parseProfile(_okJson(fresh));
    }
    return parseProfile(_okJson(resp));
  }

  static Map<String, dynamic> _okJson(http.Response resp) {
    if (resp.statusCode < 200 || resp.statusCode >= 300) _fail(resp);
    final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
    if (text.trim().isEmpty) return const {};
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      // 防火墙 / 代理偶发返回 HTML 拦截页，直接抛 jsonDecode 的英文异常
      // 用户看不懂，这里换成「非 JSON」并带上开头片段。
      final head = text.trim();
      final snippet = head.length <= 80 ? head : '${head.substring(0, 80)}…';
      throw MsaSkinException(
        'Mojang 返回了非 JSON 内容（HTTP ${resp.statusCode}），'
        '可能被网络代理或防火墙拦截：$snippet',
        status: resp.statusCode,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const MsaSkinException('Mojang 返回了无法识别的内容');
    }
    return decoded;
  }

  /// 把 HTTP 状态码翻成用户能看懂的话，而不是抛一串英文。
  static Never _fail(http.Response resp) {
    final brief = utf8
        .decode(resp.bodyBytes, allowMalformed: true)
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final tail =
        brief.length <= 120 ? brief : '${brief.substring(0, 120)}…';
    final String msg;
    if (resp.statusCode == 401) {
      msg = '登录状态已过期，请退出正版账号后重新登录再试';
    } else if (resp.statusCode == 403) {
      msg = 'Mojang 拒绝了这个请求（403）：账号可能无权修改皮肤，'
          '或请求被服务器防火墙拦截';
    } else if (resp.statusCode == 404) {
      msg = '账号上没有找到对应资源（404）。若刚购买 Minecraft，'
          '先用官方客户端启动一次初始化档案再试';
    } else if (resp.statusCode == 429) {
      msg = '操作太频繁（429），等一分钟再试';
    } else {
      msg = '请求失败（HTTP ${resp.statusCode}）'
          '${tail.isEmpty ? '' : '：$tail'}';
    }
    throw MsaSkinException(msg, status: resp.statusCode);
  }

  /// 官方返回的是 http://textures.minecraft.net/...，本地统一升到 https，
  /// 免得明文图片被中间代理替换。
  static Uri _secureTextureUri(String raw) {
    final uri = Uri.parse(raw.trim());
    if (uri.host == 'textures.minecraft.net' && uri.scheme == 'http') {
      return uri.replace(scheme: 'https');
    }
    return uri;
  }

  static Future<T> _withClient<T>(
    http.Client? injected,
    Future<T> Function(http.Client c) body,
  ) async {
    final c = injected ?? newHttpClient();
    try {
      return await body(c);
    } finally {
      if (injected == null) c.close();
    }
  }
}
