/// 微软正版登录（Minecraft: Java Edition）。
///
/// 链路共五跳，任何一跳失败都不能继续：
/// 1. OAuth2 设备码授权 → Microsoft access_token + refresh_token
/// 2. Xbox Live 认证（XBL）→ Xbox token + user hash（uhs）
/// 3. XSTS 授权 → XSTS token + uhs + xuid
/// 4. Minecraft Services `login_with_xbox` → Minecraft access_token（约 24h）
/// 5. `GET /minecraft/profile` → uuid + 角色名（皮肤披风由官方按 uuid 下发）
///
/// 选设备码流程（device code flow）而不是本地回调：桌面启动器不需要开
/// 回调端口、不用内嵌浏览器，用户在任意设备打开链接输码即可完成授权。
///
/// 注意：正版账号**绝不注入 authlib-injector**。注入会把客户端的 session
/// service 劫持到第三方源，官方 token 反而通不过，皮肤也会退回默认。
///
/// 所有网络请求走 [newHttpClient]，测试可注入假实现覆盖。
library;

import 'dart:async';
import 'dart:convert';

import '../core/http_client.dart' show newHttpClient;

/// Azure 应用（公共客户端）的 Application ID。
///
/// 通过 `--dart-define=MSA_CLIENT_ID=xxxxxxxx-xxxx-...` 在构建时注入。
/// 个人开发者在 Azure 门户免费注册：账户类型选「任何组织目录中的账户和
/// Microsoft 个人账户」，并在「身份验证」里打开「允许公共客户端流」。
///
/// 新注册的应用默认不在 Minecraft 服务端白名单内，换游戏 token 会返回
/// 403 Invalid app registration，需向 Mojang 备案。因此它为空时不会阻塞
/// 功能，而是回退到 [kLegacyMsaClientId]（见 [resolveMsaClientId]）。
const String kMsaClientId =
    String.fromEnvironment('MSA_CLIENT_ID', defaultValue: '');

/// 微软自家的 Xbox Live 公共客户端 ID（旧版 Live Connect 体系）。
///
/// 它与 [kMsaClientId] 属于**两套并行体系**，实测差异：
/// - 它只认 `login.live.com/oauth20_*`（授权码流程），
///   打到 `login.microsoftonline.com/consumers` 会得到 AADSTS700016；
/// - 它由微软自己注册，因此在 Minecraft 服务端白名单内，
///   `login_with_xbox` 不会返回 403 Invalid app registration；
/// - 代价是需要从回调页地址栏手工取 code，且微软随时可能下线旧端点。
///
/// 没有配置自有应用 ID 时用它做兜底，保证正版登录开箱可用。
const String kLegacyMsaClientId = '00000000402b5328';

/// 该应用 ID 是否走旧版 Live Connect 授权码流程。
bool isLegacyMsaClientId(String clientId) =>
    clientId.trim() == kLegacyMsaClientId;

/// 解析本次实际生效的应用 ID，优先级：**用户自填 > 构建期注入 > 内置兜底**。
///
/// 1. 用户在账号页填了自己的 Azure 应用 ID → 走新设备码流程（合规路径）；
/// 2. 构建时带了 `--dart-define=MSA_CLIENT_ID=...` → 用注入值；
/// 3. 都没有 → 回退到微软公共 ID，走旧授权码流程，保证功能可用。
///
/// 换 ID 后旧 token 无法续期，[MsaAuthService.ensureFresh] 会提示重登。
String resolveMsaClientId([String custom = '']) {
  final trimmed = custom.trim();
  if (trimmed.isNotEmpty) return trimmed;
  if (kMsaClientId.isNotEmpty) return kMsaClientId;
  return kLegacyMsaClientId;
}

/// 一次正版登录的会话。
///
/// [accessToken] 是 Minecraft Services 的 token（约 24 小时），
/// [refreshToken] 是微软 OAuth 的长期凭据（滚动续期，可用于免密重登）。
/// 两者都只存系统凭据库，不写进 launcher.json。
class MsaSession {
  final String name;

  /// 无连字符 32 位 hex，正好符合 MC 26.x 对 `--uuid` 的格式要求。
  final String uuid;
  final String accessToken;
  final String refreshToken;

  /// XSTS 下发的 XUID，用于 `--xuid`。可能为空。
  final String xuid;

  /// 签发这份凭据的 Azure 应用 ID。
  ///
  /// refresh_token 与 client_id 绑定：换了应用 ID 再拿旧 token 续期会被
  /// 微软判 `invalid_grant`。记录在这里，续期前就能识别并提示重新登录。
  final String clientId;

  /// Minecraft token 的过期时刻（UTC）。
  final DateTime expiresAt;

  const MsaSession({
    required this.name,
    required this.uuid,
    required this.accessToken,
    required this.refreshToken,
    this.xuid = '',
    this.clientId = '',
    required this.expiresAt,
  });

  bool get isValid =>
      name.isNotEmpty && uuid.isNotEmpty && accessToken.isNotEmpty;

  /// 提前 5 分钟视为过期：避免卡在启动瞬间刚好失效。
  bool get needsRefresh =>
      DateTime.now().toUtc().isAfter(expiresAt.subtract(const Duration(minutes: 5)));

  MsaSession copyWith({
    String? accessToken,
    String? refreshToken,
    String? xuid,
    String? clientId,
    DateTime? expiresAt,
  }) =>
      MsaSession(
        name: name,
        uuid: uuid,
        accessToken: accessToken ?? this.accessToken,
        refreshToken: refreshToken ?? this.refreshToken,
        xuid: xuid ?? this.xuid,
        clientId: clientId ?? this.clientId,
        expiresAt: expiresAt ?? this.expiresAt,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'uuid': uuid,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'xuid': xuid,
        'clientId': clientId,
        'expiresAt': expiresAt.toIso8601String(),
      };

  factory MsaSession.fromJson(Map<String, dynamic> j) => MsaSession(
        name: (j['name'] as String?) ?? '',
        uuid: ((j['uuid'] as String?) ?? '').replaceAll('-', ''),
        accessToken: (j['accessToken'] as String?) ?? '',
        refreshToken: (j['refreshToken'] as String?) ?? '',
        xuid: (j['xuid'] as String?) ?? '',
        // 旧版本存的会话没有这个字段，留空表示「来源未知」，不做换 ID 校验。
        clientId: (j['clientId'] as String?) ?? '',
        expiresAt: DateTime.tryParse((j['expiresAt'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
}

/// 设备码授权返回给用户看的信息。
class MsaDeviceCode {
  /// 轮询用的内部码，不要展示给用户。
  final String deviceCode;

  /// 用户在 microsoft.com/link 输入的一次性短码。
  final String userCode;

  /// 授权页面地址（通常 https://microsoft.com/link）。
  final String verificationUri;

  /// 轮询间隔（秒），服务端指定。
  final int intervalSeconds;

  /// 短码有效期（秒）。
  final int expiresInSeconds;

  const MsaDeviceCode({
    required this.deviceCode,
    required this.userCode,
    required this.verificationUri,
    required this.intervalSeconds,
    required this.expiresInSeconds,
  });
}

/// 登录失败。[code] 保留服务端原始错误码便于排查，[message] 是给用户看的中文。
class MsaException implements Exception {
  final String code;
  final String message;
  const MsaException(this.code, this.message);

  @override
  String toString() => message;
}

/// 微软账号登录服务。
///
/// [clientId] 是 Azure 应用（公共客户端）的 Application ID。个人开发者可在
/// Azure 门户免费注册：账户类型选「个人 Microsoft 账户」，平台选「移动和
/// 桌面应用程序」，并在「身份验证」里打开「允许公共客户端流」。
class MsaAuthService {
  /// 消费者租户：只允许个人微软账号，不接受企业/学校目录账号
  /// （Minecraft 正版只绑定个人账号）。
  static const String _authBase =
      'https://login.microsoftonline.com/consumers/oauth2/v2.0';
  static const String _scope = 'XboxLive.signin offline_access';
  static const Duration _timeout = Duration(seconds: 20);

  static const Map<String, String> _jsonHeaders = {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
  };

  static const Map<String, String> _formHeaders = {
    'Content-Type': 'application/x-www-form-urlencoded',
    'Accept': 'application/json',
  };

  /// 轮询等待。测试把它替换成立即返回，避免真的等 1–5 秒。
  static Future<void> Function(Duration) pollDelay = Future<void>.delayed;

  /// 设备码轮询的总时长上限。测试可调小以验证超时路径。
  static Duration deviceFlowTimeout = const Duration(minutes: 15);

  /// 第一步：申请设备码。UI 拿到 [MsaDeviceCode] 后展示 userCode。
  static Future<MsaDeviceCode> requestDeviceCode(String clientId) async {
    _requireClientId(clientId);
    final resp = await _postForm('$_authBase/devicecode', {
      'client_id': clientId,
      'scope': _scope,
    }, what: '申请授权码');
    final deviceCode = (resp['device_code'] as String?) ?? '';
    final userCode = (resp['user_code'] as String?) ?? '';
    final uri = (resp['verification_uri'] as String?) ?? '';
    if (deviceCode.isEmpty || userCode.isEmpty) {
      throw const MsaException('BadResponse', '微软返回的授权码不完整，请重试');
    }
    return MsaDeviceCode(
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUri: uri.isEmpty ? 'https://microsoft.com/link' : uri,
      intervalSeconds: (resp['interval'] as num?)?.toInt() ?? 5,
      expiresInSeconds: (resp['expires_in'] as num?)?.toInt() ?? 900,
    );
  }

  /// 从申请设备码一路走到登录完成，适合 UI 一次调用。
  ///
  /// [onDeviceCode] 在拿到短码时回调，UI 应立刻展示并复制到剪贴板。
  /// [isCancelled] 返回 true 时停止轮询（用户点了取消）。
  static Future<MsaSession> signInWithDeviceCode({
    required String clientId,
    required void Function(MsaDeviceCode code) onDeviceCode,
    bool Function()? isCancelled,
  }) async {
    final code = await requestDeviceCode(clientId);
    onDeviceCode(code);
    final msaToken = await _pollDeviceToken(
      clientId: clientId,
      code: code,
      isCancelled: isCancelled,
    );
    return _exchange(msaToken, clientId: clientId);
  }

  /// 用 refresh_token 免密重登。token 失效或被撤销时抛 [MsaException]。
  static Future<MsaSession> signInWithRefreshToken({
    required String clientId,
    required String refreshToken,
  }) async {
    _requireClientId(clientId);
    if (refreshToken.isEmpty) {
      throw const MsaException('NoRefreshToken', '登录状态已失效，请重新登录');
    }
    final resp = await _postForm('$_authBase/token', {
      'client_id': clientId,
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
      'scope': _scope,
    }, what: '刷新登录');
    final msaToken = _MsaToken(
      accessToken: (resp['access_token'] as String?) ?? '',
      refreshToken: (resp['refresh_token'] as String?) ?? refreshToken,
      expiresIn: (resp['expires_in'] as num?)?.toInt() ?? 3600,
    );
    if (msaToken.accessToken.isEmpty) {
      throw const MsaException('BadResponse', '微软没有返回访问令牌，请重新登录');
    }
    return _exchange(msaToken, clientId: clientId);
  }

  /// 校验并（必要时）续期。网络失败时保留原会话，交由游戏自己去报错，
  /// 避免断网导致完全无法启动。
  static Future<MsaSession> ensureFresh({
    required String clientId,
    required MsaSession session,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (!session.needsRefresh) return session;
    // refresh_token 与 client_id 绑定。用户换过应用 ID 后旧凭据续不出来，
    // 提前给出明确原因，而不是让微软回一个含糊的 invalid_grant。
    if (session.clientId.isNotEmpty && session.clientId != clientId) {
      throw const MsaException(
        'ClientIdMismatch',
        '登录凭据属于另一个微软应用 ID，请重新登录',
      );
    }
    try {
      // 两套体系的 token 端点不同，续期也必须走各自那套。
      final refreshed = isLegacyMsaClientId(clientId)
          ? MsaLegacyAuth.signInWithRefreshToken(
              clientId: clientId,
              refreshToken: session.refreshToken,
            )
          : signInWithRefreshToken(
              clientId: clientId,
              refreshToken: session.refreshToken,
            );
      return await refreshed.timeout(timeout);
    } on TimeoutException {
      return session;
    } on MsaException catch (e) {
      // 凭据被撤销 / 账号无游戏所有权：这两类必须让用户重新登录。
      if (e.code == 'NoMinecraft' ||
          e.code == 'InvalidGrant' ||
          e.code == 'ClientIdMismatch') {
        rethrow;
      }
      return session;
    } catch (_) {
      return session;
    }
  }

  // ---- 第二步：轮询设备码 ----

  static Future<_MsaToken> _pollDeviceToken({
    required String clientId,
    required MsaDeviceCode code,
    bool Function()? isCancelled,
  }) async {
    final expires = Duration(seconds: code.expiresInSeconds.clamp(60, 1800));
    final deadline = DateTime.now()
        .add(expires < deviceFlowTimeout ? expires : deviceFlowTimeout);
    var interval = code.intervalSeconds.clamp(1, 60);
    while (DateTime.now().isBefore(deadline)) {
      if (isCancelled?.call() ?? false) {
        throw const MsaException('Cancelled', '已取消登录');
      }
      await pollDelay(Duration(seconds: interval));
      if (isCancelled?.call() ?? false) {
        throw const MsaException('Cancelled', '已取消登录');
      }
      final client = newHttpClient();
      try {
        final resp = await client.post(
          Uri.parse('$_authBase/token'),
          headers: _formHeaders,
          body: _formBody({
            'client_id': clientId,
            'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
            'device_code': code.deviceCode,
          }),
        ).timeout(_timeout);
        final body = _decodeMap(resp.bodyBytes, '授权结果');
        final err = (body['error'] as String?) ?? '';
        if (resp.statusCode == 200 && err.isEmpty) {
          final token = (body['access_token'] as String?) ?? '';
          if (token.isEmpty) {
            throw const MsaException('BadResponse', '微软没有返回访问令牌，请重试');
          }
          return _MsaToken(
            accessToken: token,
            refreshToken: (body['refresh_token'] as String?) ?? '',
            expiresIn: (body['expires_in'] as num?)?.toInt() ?? 3600,
          );
        }
        // 这些是正常的过程状态，继续轮询。
        if (err == 'authorization_pending') continue;
        if (err == 'slow_down') {
          interval += 5;
          continue;
        }
        throw MsaException(err.isEmpty ? 'Http${resp.statusCode}' : err,
            _mapDeviceError(err, body));
      } on TimeoutException {
        // 单次超时不算失败，继续下一轮。
        continue;
      } finally {
        client.close();
      }
    }
    throw const MsaException('Expired', '授权码已过期，请重新发起登录');
  }

  // ---- 第三、四、五步：XBL → XSTS → Minecraft ----

  static Future<MsaSession> _exchange(
    _MsaToken msaToken, {
    required String clientId,
  }) async {
    final xbl = await _xboxLiveAuthenticate(msaToken.accessToken);
    final xsts = await _xstsAuthorize(xbl.token);
    final mc = await _minecraftLogin(xsts.uhs, xsts.token);
    final profile = await _minecraftProfile(mc.accessToken);
    return MsaSession(
      name: profile.name,
      uuid: profile.id.replaceAll('-', ''),
      accessToken: mc.accessToken,
      refreshToken: msaToken.refreshToken,
      xuid: xsts.xid,
      clientId: clientId,
      expiresAt: DateTime.now()
          .toUtc()
          .add(Duration(seconds: mc.expiresIn.clamp(300, 86400))),
    );
  }

  static Future<_XblToken> _xboxLiveAuthenticate(String msaAccessToken) async {
    final resp = await _postJson(
      'https://user.auth.xboxlive.com/user/authenticate',
      {
        'Properties': {
          'AuthMethod': 'RPS',
          'SiteName': 'user.auth.xboxlive.com',
          'RpsTicket': 'd=$msaAccessToken',
        },
        'RelyingParty': 'http://auth.xboxlive.com',
        'TokenType': 'JWT',
      },
      what: 'Xbox Live 认证',
    );
    final token = (resp['Token'] as String?) ?? '';
    final uhs = _firstClaim(resp, 'uhs');
    if (token.isEmpty || uhs.isEmpty) {
      throw const MsaException('BadXbl', 'Xbox Live 认证返回的数据不完整');
    }
    return _XblToken(token: token, uhs: uhs);
  }

  static Future<_XstsToken> _xstsAuthorize(String xblToken) async {
    final client = newHttpClient();
    try {
      final resp = await client
          .post(
            Uri.parse('https://xsts.auth.xboxlive.com/xsts/authorize'),
            headers: _jsonHeaders,
            body: jsonEncode({
              'Properties': {
                'SandboxId': 'RETAIL',
                'UserTokens': [xblToken],
              },
              'RelyingParty': 'rp://api.minecraftservices.com/',
              'TokenType': 'JWT',
            }),
          )
          .timeout(_timeout);
      final body = _decodeMap(resp.bodyBytes, 'XSTS 授权');
      if (resp.statusCode != 200) {
        // XSTS 用 XErr 表示具体原因，比 HTTP 状态有用得多。
        final xerr = (body['XErr'] as num?)?.toInt() ?? 0;
        throw MsaException('Xsts$xerr', _mapXstsError(xerr));
      }
      final token = (body['Token'] as String?) ?? '';
      final uhs = _firstClaim(body, 'uhs');
      final xid = _firstClaim(body, 'xid');
      if (token.isEmpty || uhs.isEmpty) {
        throw const MsaException('BadXsts', 'XSTS 授权返回的数据不完整');
      }
      return _XstsToken(token: token, uhs: uhs, xid: xid);
    } on TimeoutException {
      throw const MsaException('Timeout', 'XSTS 授权超时，请检查网络');
    } on MsaException {
      rethrow;
    } catch (e) {
      throw MsaException('Network', 'XSTS 授权失败：$e');
    } finally {
      client.close();
    }
  }

  static Future<_McToken> _minecraftLogin(String uhs, String xstsToken) async {
    final resp = await _postJson(
      'https://api.minecraftservices.com/authentication/login_with_xbox',
      {'identityToken': 'XBL3.0 x=$uhs;$xstsToken'},
      what: 'Minecraft 登录',
    );
    final token = (resp['access_token'] as String?) ?? '';
    if (token.isEmpty) {
      throw const MsaException('BadMcToken', 'Minecraft 登录没有返回令牌，请重试');
    }
    return _McToken(
      accessToken: token,
      expiresIn: (resp['expires_in'] as num?)?.toInt() ?? 86400,
    );
  }

  static Future<_McProfile> _minecraftProfile(String mcAccessToken) async {
    final client = newHttpClient();
    try {
      final resp = await client.get(
        Uri.parse('https://api.minecraftservices.com/minecraft/profile'),
        headers: {
          'Accept': 'application/json',
          'Authorization': 'Bearer $mcAccessToken',
        },
      ).timeout(_timeout);
      if (resp.statusCode == 404) {
        // 有微软账号但没有买过 Java 版，这是最常见的失败。
        throw const MsaException(
          'NoMinecraft',
          '该微软账号没有 Minecraft: Java Edition 的游戏所有权',
        );
      }
      if (resp.statusCode == 401) {
        throw const MsaException('InvalidGrant', '登录凭据已失效，请重新登录');
      }
      if (resp.statusCode != 200) {
        throw MsaException('Http${resp.statusCode}',
            '读取游戏档案失败（HTTP ${resp.statusCode}），请稍后再试');
      }
      final body = _decodeMap(resp.bodyBytes, '游戏档案');
      final id = (body['id'] as String?) ?? '';
      final name = (body['name'] as String?) ?? '';
      if (id.isEmpty || name.isEmpty) {
        throw const MsaException('BadProfile', '游戏档案数据不完整，请重新登录');
      }
      return _McProfile(id: id, name: name);
    } on TimeoutException {
      throw const MsaException('Timeout', '读取游戏档案超时，请检查网络');
    } on MsaException {
      rethrow;
    } catch (e) {
      throw MsaException('Network', '读取游戏档案失败：$e');
    } finally {
      client.close();
    }
  }

  // ---- HTTP helpers ----

  static void _requireClientId(String clientId) {
    if (clientId.trim().isEmpty) {
      throw const MsaException(
        'NoClientId',
        '当前版本未配置微软应用 ID，正版登录暂不可用',
      );
    }
  }

  static Future<Map<String, dynamic>> _postForm(
    String url,
    Map<String, String> fields, {
    required String what,
  }) async {
    final client = newHttpClient();
    try {
      final resp = await client.post(
        Uri.parse(url),
        headers: _formHeaders,
        body: _formBody(fields),
      ).timeout(_timeout);
      final body = _decodeMap(resp.bodyBytes, what);
      final err = (body['error'] as String?) ?? '';
      if (resp.statusCode >= 200 && resp.statusCode < 300 && err.isEmpty) {
        return body;
      }
      throw MsaException(err.isEmpty ? 'Http${resp.statusCode}' : err,
          _mapDeviceError(err, body));
    } on TimeoutException {
      throw MsaException('Timeout', '$what超时，请检查网络');
    } on MsaException {
      rethrow;
    } catch (e) {
      throw MsaException('Network', '$what失败：$e');
    } finally {
      client.close();
    }
  }

  static Future<Map<String, dynamic>> _postJson(
    String url,
    Map<String, dynamic> payload, {
    required String what,
  }) async {
    final client = newHttpClient();
    try {
      final resp = await client.post(
        Uri.parse(url),
        headers: _jsonHeaders,
        body: jsonEncode(payload),
      ).timeout(_timeout);
      final body = _decodeMap(resp.bodyBytes, what);
      if (resp.statusCode >= 200 && resp.statusCode < 300) return body;
      throw MsaException('Http${resp.statusCode}', _mapHttpError(resp.statusCode, what));
    } on TimeoutException {
      throw MsaException('Timeout', '$what超时，请检查网络');
    } on MsaException {
      rethrow;
    } catch (e) {
      throw MsaException('Network', '$what失败：$e');
    } finally {
      client.close();
    }
  }

  static String _formBody(Map<String, String> fields) => fields.entries
      .map((e) =>
          '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');

  /// 微软与 XSTS 都返回 UTF-8 但不一定声明 charset，统一走 bodyBytes。
  static Map<String, dynamic> _decodeMap(List<int> bytes, String what) {
    if (bytes.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw const FormatException('不是 JSON 对象');
    } catch (_) {
      throw MsaException('BadJson', '$what返回的不是合法 JSON');
    }
  }

  /// DisplayClaims.xui[0] 里的字段（uhs / xid）。
  static String _firstClaim(Map<String, dynamic> body, String key) {
    final claims = body['DisplayClaims'];
    if (claims is! Map) return '';
    final xui = claims['xui'];
    if (xui is! List || xui.isEmpty) return '';
    final first = xui.first;
    if (first is! Map) return '';
    return (first[key] as String?)?.trim() ?? '';
  }

  static String _mapDeviceError(String err, Map<String, dynamic> body) {
    switch (err) {
      case 'authorization_declined':
        return '你在微软授权页拒绝了登录';
      case 'bad_verification_code':
        return '授权码无效，请重新发起登录';
      case 'expired_token':
        return '授权码已过期，请重新发起登录';
      case 'invalid_grant':
        return '登录凭据已失效，请重新登录';
      case 'invalid_client':
        return '微软应用 ID 无效，请检查配置';
      case 'unauthorized_client':
        return '微软应用未开启公共客户端流，请在 Azure 后台打开';
    }
    final desc = (body['error_description'] as String?) ?? '';
    final cut = desc.split('\n').first.trim();
    return cut.isEmpty ? '登录失败（$err）' : '登录失败：$cut';
  }

  static String _mapXstsError(int xerr) {
    switch (xerr) {
      case 2148916233:
        return '该微软账号还没有 Xbox 档案，请先到 xbox.com 创建';
      case 2148916235:
        return '该账号所在地区不支持 Xbox Live';
      case 2148916236:
      case 2148916237:
        return '该账号需要先完成年龄验证';
      case 2148916238:
        return '未成年账号需要由家长加入 Microsoft 家庭组后才能登录';
      case 2148916227:
        return '该 Xbox 账号已被封禁';
      default:
        return 'Xbox 授权失败（XErr $xerr）';
    }
  }

  static String _mapHttpError(int status, String what) {
    if (status == 401 || status == 403) return '$what被拒绝，请重新登录';
    if (status == 429) return '请求过于频繁，请稍后再试';
    if (status >= 500) return '微软服务器出错（$status），请稍后再试';
    return '$what失败（HTTP $status）';
  }
}

/// 旧版 Live Connect 授权码流程（微软公共客户端 ID 专用）。
///
/// 与设备码流程并列的第二条链路，只负责拿 Microsoft access_token；
/// 之后的 XBL → XSTS → Minecraft 与设备码流程完全一致（复用
/// [MsaAuthService._exchange]）。
///
/// 为什么需要它：微软公共 ID `00000000402b5328` 不在 Entra 的 consumer
/// 租户里，打到 `consumers/oauth2/v2.0/devicecode` 会直接 700016；只能走
/// `login.live.com` 这套老端点。好处是它在 Minecraft 白名单内，不用备案
/// 就能换到游戏 token；代价是需要用户从回调页地址栏手工取一次 code。
class MsaLegacyAuth {
  static const String authorizeBase =
      'https://login.live.com/oauth20_authorize.srf';
  static const String tokenUrl = 'https://login.live.com/oauth20_token.srf';

  /// 授权完成后微软跳转到这个地址。它只是一个空白页，
  /// 授权码挂在它的查询串里（`?code=...`）。
  static const String redirectUri =
      'https://login.live.com/oauth20_desktop.srf';

  static const String scope = 'service::user.auth.xboxlive.com::MBI_SSL';

  /// 构造授权页地址，UI 直接用系统浏览器打开。
  static String buildAuthorizeUrl(String clientId) {
    final params = <String, String>{
      'client_id': clientId,
      'response_type': 'code',
      'redirect_uri': redirectUri,
      'scope': scope,
      'display': 'touch',
      'locale': 'zh_CN',
    };
    final query = params.entries
        .map((e) =>
            '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return '$authorizeBase?$query';
  }

  /// 从用户粘贴的内容里取出授权码。
  ///
  /// 实际会遇到这些形态：完整回调地址、带前后空白的同上、只剩查询串
  /// `?code=...`、以及直接粘 code 本身。
  static String extractCode(String raw) {
    var s = raw.trim().replaceAll(RegExp(r'^["\s]+|["\s]+$'), '');
    if (s.isEmpty) return '';
    final uri = Uri.tryParse(s);
    if (uri != null && uri.queryParameters.containsKey('code')) {
      return (uri.queryParameters['code'] ?? '').trim();
    }
    final m = RegExp(r'[?&]?code=([^&\s]+)').firstMatch(s);
    if (m != null) return Uri.decodeComponent(m.group(1)!).trim();
    // 已经是纯 code：Live Connect 的码形如 `M.R3_BAY.xxxx`，
    // 只由 ASCII 字母数字和 . _ - 组成，且不会很短。
    // 用这个形状做最后一道判断，避免把用户随手粘的一句话当成 code。
    if (RegExp(r'^[A-Za-z0-9._\-]{8,}$').hasMatch(s)) return s;
    return '';
  }

  /// 用授权码换 token，并走完后续四跳。
  static Future<MsaSession> signInWithCode({
    required String clientId,
    required String code,
  }) async {
    if (code.isEmpty) {
      throw const MsaException('NoCode', '没有拿到授权码，请重新打开授权页');
    }
    final resp = await MsaAuthService._postForm(tokenUrl, {
      'client_id': clientId,
      'grant_type': 'authorization_code',
      'code': code,
      'redirect_uri': redirectUri,
      'scope': scope,
    }, what: '换取登录令牌');
    return _sessionFrom(resp, clientId, fallbackRefresh: '');
  }

  /// 用 refresh_token 续期，用户无感。
  static Future<MsaSession> signInWithRefreshToken({
    required String clientId,
    required String refreshToken,
  }) async {
    if (refreshToken.isEmpty) {
      throw const MsaException('NoRefreshToken', '登录状态已失效，请重新登录');
    }
    final resp = await MsaAuthService._postForm(tokenUrl, {
      'client_id': clientId,
      'grant_type': 'refresh_token',
      'refresh_token': refreshToken,
      'redirect_uri': redirectUri,
      'scope': scope,
    }, what: '刷新登录');
    return _sessionFrom(resp, clientId, fallbackRefresh: refreshToken);
  }

  static Future<MsaSession> _sessionFrom(
    Map<String, dynamic> resp,
    String clientId, {
    required String fallbackRefresh,
  }) async {
    final accessToken = (resp['access_token'] as String?) ?? '';
    if (accessToken.isEmpty) {
      throw const MsaException('BadResponse', '微软没有返回访问令牌，请重新登录');
    }
    return MsaAuthService._exchange(
      _MsaToken(
        accessToken: accessToken,
        refreshToken: (resp['refresh_token'] as String?) ?? fallbackRefresh,
        expiresIn: (resp['expires_in'] as num?)?.toInt() ?? 3600,
      ),
      clientId: clientId,
    );
  }
}

class _MsaToken {
  final String accessToken;
  final String refreshToken;
  final int expiresIn;
  const _MsaToken({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresIn,
  });
}

class _XblToken {
  final String token;
  final String uhs;
  const _XblToken({required this.token, required this.uhs});
}

class _XstsToken {
  final String token;
  final String uhs;
  final String xid;
  const _XstsToken({required this.token, required this.uhs, required this.xid});
}

class _McToken {
  final String accessToken;
  final int expiresIn;
  const _McToken({required this.accessToken, required this.expiresIn});
}

class _McProfile {
  final String id;
  final String name;
  const _McProfile({required this.id, required this.name});
}

/// 会话持久化抽象：生产走系统凭据库，测试走内存实现。
abstract class MsaTokenStore {
  Future<MsaSession?> read();
  Future<void> write(MsaSession session);
  Future<void> clear();
}

/// 测试用内存实现。
class MemoryMsaTokenStore implements MsaTokenStore {
  MsaSession? _session;

  MemoryMsaTokenStore([this._session]);

  @override
  Future<MsaSession?> read() async => _session;

  @override
  Future<void> write(MsaSession session) async => _session = session;

  @override
  Future<void> clear() async => _session = null;
}
