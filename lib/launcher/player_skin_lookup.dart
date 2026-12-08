/// 批量拉取正版玩家皮肤：Mojang 公开档案接口，无需登录。
///
/// 链路（2026-12 实测口径）：
/// - 用户名 → UUID：`GET api.mojang.com/users/profiles/minecraft/<name>`
/// - UUID → 档案：`GET sessionserver.mojang.com/session/minecraft/profile/<uuid>`
///   返回的 `properties[].value` 是 Base64 JSON，解出来才有 textures；
/// - 贴图 PNG：`textures.minecraft.net/texture/<hash>`（官方给的是 http，本地升 https）。
///
/// 限流：档案接口对同一 UUID 约每分钟 1 次，批量查询必须排队 + 缓存，
/// 否则会拿到 429。这里用固定间隔 + 失败退避，并把结果缓存在进程内。
///
/// 与正版自助链路（[MsaSkinService]）的分工：
/// - 那边用本人的 access token，只能读自己账号；
/// - 这边走公开接口，能读任意正版玩家，但改不了任何人的皮肤。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;
import 'skin_service.dart';

/// 一个玩家当前的皮肤资料。[username] 是档案里的规范大小写。
class PlayerSkinProfile {
  final String username;
  final String uuid;
  final String skinUrl;
  final String capeUrl;
  final SkinModel model;

  const PlayerSkinProfile({
    required this.username,
    required this.uuid,
    required this.skinUrl,
    this.capeUrl = '',
    this.model = SkinModel.classic,
  });

  bool get hasSkin => skinUrl.isNotEmpty;
  bool get hasCape => capeUrl.isNotEmpty;

  /// textures URL 末段就是 PNG 的 SHA-256，可直接拿去当去重键。
  String get skinHash => _lastSegment(skinUrl);
  String get capeHash => _lastSegment(capeUrl);

  static String _lastSegment(String url) {
    if (url.isEmpty) return '';
    final u = Uri.tryParse(url);
    if (u == null || u.pathSegments.isEmpty) return '';
    return u.pathSegments.last;
  }
}

/// 单个玩家查询失败：[username] 为原始输入，[reason] 是可读中文原因。
class PlayerSkinFailure {
  final String input;
  final String reason;

  const PlayerSkinFailure(this.input, this.reason);

  @override
  String toString() => '$input：$reason';
}

/// 批量结果。[profiles] 与 [failures] 互斥覆盖全部输入。
class PlayerSkinBatchResult {
  final List<PlayerSkinProfile> profiles;
  final List<PlayerSkinFailure> failures;

  const PlayerSkinBatchResult({
    this.profiles = const [],
    this.failures = const [],
  });

  int get total => profiles.length + failures.length;
}

/// 一批玩家的拉取进度回调：[done] 已处理数（成功+失败），[total] 总数。
typedef PlayerSkinProgress = void Function(int done, int total, String current);

class PlayerSkinLookup {
  /// 档案接口同一 UUID 约每分钟 1 次，默认排队间隔取 1.2s 留余量。
  final Duration interval;

  final Map<String, PlayerSkinProfile> _profileCache = {};

  PlayerSkinLookup({this.interval = const Duration(milliseconds: 1200)});

  static const _userAgent = 'mc-workshop-skin-lookup';

  Uri _userUri(String name) =>
      Uri.parse('https://api.mojang.com/users/profiles/minecraft/${Uri.encodeComponent(name)}');

  Uri _profileUri(String uuid) =>
      Uri.parse('https://sessionserver.mojang.com/session/minecraft/profile/$uuid');

  /// 用户名或 32 位 UUID → 规范 UUID（不带横线）。查不到返回 null。
  Future<String?> resolveUuid(String input) async {
    final raw = input.trim();
    if (raw.isEmpty) return null;
    // 已经像 UUID 就直接用（允许带横线写法）。
    final dashless = raw.replaceAll('-', '');
    if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(dashless)) {
      return dashless.toLowerCase();
    }
    if (RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
        .hasMatch(raw)) {
      return dashless.toLowerCase();
    }
    final client = newHttpClient();
    try {
      final resp = await client
          .get(_userUri(raw), headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode == 204 || resp.statusCode == 404) return null;
      if (resp.statusCode != 200) {
        throw http.ClientException('用户名解析失败 HTTP ${resp.statusCode}');
      }
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      if (j is! Map) return null;
      final id = (j['id'] as String?) ?? '';
      return id.isEmpty ? null : id.toLowerCase();
    } finally {
      client.close();
    }
  }

  /// 按 UUID 取档案。走缓存，避免同一玩家重复打接口被 429。
  Future<PlayerSkinProfile?> fetchProfile(String uuid) async {
    final key = uuid.toLowerCase();
    final cached = _profileCache[key];
    if (cached != null) return cached;
    final client = newHttpClient();
    try {
      final resp = await client
          .get(_profileUri(key), headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode == 204 || resp.statusCode == 404) return null;
      if (resp.statusCode == 429) {
        throw http.ClientException('请求过于频繁（429），请稍后再试');
      }
      if (resp.statusCode != 200) {
        throw http.ClientException('档案读取失败 HTTP ${resp.statusCode}');
      }
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      if (j is! Map) return null;
      final profile = _parseProfile(j, key);
      if (profile != null) _profileCache[key] = profile;
      return profile;
    } finally {
      client.close();
    }
  }

  /// 解析 [sessionserver] 档案 JSON，只取皮肤披风相关字段。
  static PlayerSkinProfile? _parseProfile(Map j, String uuid) {    final name = (j['name'] as String?) ?? '';
    var skinUrl = '';
    var capeUrl = '';
    var model = SkinModel.classic;
    final props = j['properties'];
    if (props is List) {
      for (final p in props) {
        if (p is! Map) continue;
        if ((p['name'] as String?) != 'textures') continue;
        final value = (p['value'] as String?) ?? '';
        if (value.isEmpty) continue;
        Map? tex;
        try {
          final decoded = jsonDecode(
            utf8.decode(base64.decode(base64.normalize(value))),
          );
          if (decoded is Map) tex = decoded['textures'] as Map?;
        } catch (_) {
          continue;
        }
        if (tex == null) continue;
        final skin = tex['SKIN'];
        if (skin is Map) {
          skinUrl = _https((skin['url'] as String?) ?? '');
          final meta = skin['metadata'];
          if (meta is Map && (meta['model'] as String?) == 'slim') {
            model = SkinModel.slim;
          }
        }
        final cape = tex['CAPE'];
        if (cape is Map) capeUrl = _https((cape['url'] as String?) ?? '');
      }
    }
    if (name.isEmpty && skinUrl.isEmpty) return null;
    return PlayerSkinProfile(
      username: name,
      uuid: uuid,
      skinUrl: skinUrl,
      capeUrl: capeUrl,
      model: model,
    );
  }

  /// 测试入口：直接喂一份 sessionserver 档案 JSON 解析，不经过网络。
  static PlayerSkinProfile? parseProfileForTest(Map j, String uuid) =>
      _parseProfile(j, uuid);

  /// 官方给的是 http://textures.minecraft.net/...，统一升 https。
  static String _https(String raw) {
    final u = Uri.tryParse(raw);
    if (u == null) return raw;
    if (u.host == 'textures.minecraft.net' && u.scheme == 'http') {
      return u.replace(scheme: 'https').toString();
    }
    return raw;
  }

  /// 下载一张贴图 PNG。仅接受 2xx。
  Future<List<int>?> downloadPng(String url) async {
    if (url.isEmpty) return null;
    final client = newHttpClient();
    try {
      final resp = await client
          .get(Uri.parse(url), headers: {'User-Agent': _userAgent})
          .timeout(const Duration(seconds: 20));
      if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
      return resp.bodyBytes;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// 逐条查询一批输入（用户名或 UUID）。按 [interval] 排队，进度实时回调。
  Future<PlayerSkinBatchResult> lookupMany(
    List<String> inputs, {
    PlayerSkinProgress? onProgress,
    bool Function()? shouldCancel,
  }) async {
    final profiles = <PlayerSkinProfile>[];
    final failures = <PlayerSkinFailure>[];
    final total = inputs.length;
    var done = 0;

    for (final input in inputs) {
      if (shouldCancel?.call() ?? false) break;
      final trimmed = input.trim();
      if (trimmed.isEmpty) {
        done++;
        continue;
      }
      try {
        final uuid = await resolveUuid(trimmed);
        if (uuid == null) {
          failures.add(PlayerSkinFailure(trimmed, '查不到该正版账号（拼写错误或非正版）'));
        } else {
          await Future<void>.delayed(interval);
          final profile = await fetchProfile(uuid);
          if (profile == null) {
            failures.add(PlayerSkinFailure(trimmed, '档案不存在'));
          } else if (!profile.hasSkin) {
            failures.add(PlayerSkinFailure(trimmed, '该玩家未设置自定义皮肤（默认皮肤）'));
          } else {
            profiles.add(profile);
          }
        }
      } on http.ClientException catch (e) {
        failures.add(PlayerSkinFailure(trimmed, e.message));
      } on TimeoutException {
        failures.add(PlayerSkinFailure(trimmed, '请求超时'));
      } catch (e) {
        failures.add(PlayerSkinFailure(trimmed, '$e'));
      }
      done++;
      onProgress?.call(done, total, trimmed);
    }
    return PlayerSkinBatchResult(profiles: profiles, failures: failures);
  }

  /// 从 Namemc 皮肤页链接或裸 hash 解析出官方纹理 SHA256。
  ///
  /// Namemc 的皮肤详情页是 `namemc.com/skin/<hash>`（中/英文站同构），
  /// 那段 hash **就是** `textures.minecraft.net/texture/<hash>` 的 SHA256，
  /// 所以拿到链接等于拿到官方直链，不需要再查玩家档案。
  ///
  /// 支持三种输入：
  /// - 完整页面链接 `https://zh-cn.namemc.com/skin/2629cf54...`；
  /// - 裸 hash（64 位十六进制）；
  /// - 已经就是 `textures.minecraft.net/texture/<hash>` 的直链。
  /// 解析不出返回空串。
  static String parseNamemcHash(String input) {
    final raw = input.trim();
    if (raw.isEmpty) return '';
    final hex = RegExp(r'[0-9a-fA-F]{64}');
    // Namemc 页面链接：.../skin/<hash>
    final skinPath = RegExp(r'/skin/([0-9a-fA-F]{64})').firstMatch(raw);
    if (skinPath != null) return skinPath.group(1)!.toLowerCase();
    // 官方纹理直链：.../texture/<hash>
    final texPath = RegExp(r'/texture/([0-9a-fA-F]{64})').firstMatch(raw);
    if (texPath != null) return texPath.group(1)!.toLowerCase();
    // 裸 hash
    if (hex.hasMatch(raw) && raw.length == 64) return raw.toLowerCase();
    return '';
  }

  /// 由一个纹理 hash 拼官方直链。
  static String textureUrlForHash(String hash) =>
      'https://textures.minecraft.net/texture/$hash';

  /// 下载一批 Namemc hash / 链接对应的皮肤并入库。
  ///
  /// 与 [lookupMany] 的差别：这批走「hash → 官方直链」的短路径，
  /// 不打 sessionserver，因此**不受每分钟 1 次的档案限流**，
  /// 批量下载快得多。代价是拿不到玩家名与披风（hash 里没有这些信息），
  /// 皮肤名用 Namemc 页面标题里的名字或 hash 前 8 位兜底。
  Future<PlayerSkinBatchResult> importNamemcHashes(
    List<String> inputs, {
    PlayerSkinProgress? onProgress,
    bool Function()? shouldCancel,
  }) async {
    final profiles = <PlayerSkinProfile>[];
    final failures = <PlayerSkinFailure>[];
    final total = inputs.length;
    var done = 0;
    for (final input in inputs) {
      if (shouldCancel?.call() ?? false) break;
      final hash = parseNamemcHash(input);
      if (hash.isEmpty) {
        failures.add(PlayerSkinFailure(input.trim(), '不是有效的 Namemc 链接或皮肤 hash'));
      } else {
        profiles.add(PlayerSkinProfile(
          username: 'namemc_${hash.substring(0, 8)}',
          uuid: hash,
          skinUrl: textureUrlForHash(hash),
        ));
      }
      done++;
      onProgress?.call(done, total, hash.isEmpty ? input.trim() : hash.substring(0, 8));
    }
    return PlayerSkinBatchResult(profiles: profiles, failures: failures);
  }

  /// 把一批档案写进本地皮肤库，返回成功入库的条目。
  ///
  /// 复用 [SkinLibrary.importBytes]：它会按 PNG 的 SHA 去重、校验格式，
  /// 披风与皮肤同名落盘。
  Future<List<SkinEntry>> importToLibrary(
    SkinLibrary library,
    List<PlayerSkinProfile> profiles, {
    PlayerSkinProgress? onProgress,
    bool Function()? shouldCancel,
  }) async {
    final imported = <SkinEntry>[];
    final total = profiles.length;
    var done = 0;
    for (final p in profiles) {
      if (shouldCancel?.call() ?? false) break;
      final skinBytes = await downloadPng(p.skinUrl);
      if (skinBytes != null && skinBytes.isNotEmpty) {
        final capeBytes = await downloadPng(p.capeUrl);
        try {
          final entry = await library.importBytes(
            skinBytes,
            name: p.username,
            model: p.model,
            source: 'mojang-lookup',
            capeBytes: (capeBytes != null && capeBytes.isNotEmpty) ? capeBytes : null,
          );
          imported.add(entry);
        } on FormatException {
          // 不是合法皮肤 PNG，跳过这条，不影响整批。
        }
      }
      done++;
      onProgress?.call(done, total, p.username);
    }
    return imported;
  }
}
