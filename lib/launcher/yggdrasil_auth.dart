/// 外置登录（Yggdrasil）协议客户端。
///
/// 外置登录指用第三方认证服务器（LittleSkin、OakSkin、私服自建站等）登录，
/// 走 Mojang 早年公开的 Yggdrasil 协议：
/// - `POST /authserver/authenticate`  账号密码换 token
/// - `POST /authserver/refresh`       刷新 token
/// - `POST /authserver/validate`      校验 token 是否仍有效
/// - `POST /authserver/signout`       注销
/// - `GET  /`                         服务元数据（用于确认地址可用 + 显示站名）
///
/// 客户端模式下，认证在这里完成，游戏进程只负责 session 校验；把 token 传给
/// authlib-injector 注入后的游戏即可。密码只在本次请求里用，**绝不落盘**。
///
/// 所有网络请求走 [newHttpClient]，测试可注入 MockClient 覆盖。
library;

import 'dart:async';
import 'dart:convert';

import '../core/http_client.dart' show newHttpClient;

/// 一次外置登录的会话。落盘时只存 [accessToken]/[clientToken]/[uuid]/[name]，
/// 不含密码。
class YggdrasilSession {
  /// 认证源 apiRoot（如 https://littleskin.cn/api/yggdrasil）。
  final String apiRoot;
  final String accessToken;
  final String clientToken;

  /// 无连字符 32 位 hex，正好符合 MC 26.x 对 `--uuid` 的格式要求。
  final String uuid;
  final String name;

  const YggdrasilSession({
    required this.apiRoot,
    required this.accessToken,
    required this.clientToken,
    required this.uuid,
    required this.name,
  });

  Map<String, dynamic> toJson() => {
        'apiRoot': apiRoot,
        'accessToken': accessToken,
        'clientToken': clientToken,
        'uuid': uuid,
        'name': name,
      };

  factory YggdrasilSession.fromJson(Map<String, dynamic> j) => YggdrasilSession(
        apiRoot: (j['apiRoot'] as String?) ?? '',
        accessToken: (j['accessToken'] as String?) ?? '',
        clientToken: (j['clientToken'] as String?) ?? '',
        uuid: (j['uuid'] as String?) ?? '',
        name: (j['name'] as String?) ?? '',
      );

  bool get isValid =>
      apiRoot.isNotEmpty &&
      accessToken.isNotEmpty &&
      uuid.isNotEmpty &&
      name.isNotEmpty;

  YggdrasilSession copyWith({
    String? accessToken,
    String? clientToken,
  }) =>
      YggdrasilSession(
        apiRoot: apiRoot,
        accessToken: accessToken ?? this.accessToken,
        clientToken: clientToken ?? this.clientToken,
        uuid: uuid,
        name: name,
      );
}

/// 认证失败。 [code] 保留服务端原始 error 字段便于排查， [message] 是给用户看的中文。
class YggdrasilException implements Exception {
  final String code;
  final String message;
  const YggdrasilException(this.code, this.message);

  @override
  String toString() => message;
}

/// 认证源信息（`GET /` 的 meta 段）。
class YggdrasilMeta {
  final String apiRoot;
  final String serverName;
  final String implementationName;

  const YggdrasilMeta({
    required this.apiRoot,
    required this.serverName,
    required this.implementationName,
  });
}

class YggdrasilAuthService {
  static const Duration _timeout = Duration(seconds: 20);

  /// 归一化用户输入的地址：补协议头、去尾部斜杠。
  static String normalizeApiRoot(String input) {
    var u = input.trim();
    if (u.isEmpty) return '';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      u = 'https://$u';
    }
    return u;
  }

  /// 从用户输入解析出真正可用的 apiRoot。
  ///
  /// 用户可能填站点首页（`https://littleskin.cn`）而不是 apiRoot；先试原地址，
  /// 失败再试补 `/api/yggdrasil`。返回第一个能取到合法 meta 的地址。
  static Future<String> resolveApiRoot(String input) async {
    final base = normalizeApiRoot(input);
    if (base.isEmpty) {
      throw const YggdrasilException('EmptyAddress', '请填写认证源地址');
    }
    final candidates = <String>[base];
    if (!base.contains('/api/yggdrasil')) {
      candidates.add('$base/api/yggdrasil');
    }
    Object? lastError;
    for (final candidate in candidates) {
      try {
        await fetchMeta(candidate);
        return candidate;
      } catch (e) {
        lastError = e;
      }
    }
    if (lastError is YggdrasilException) throw lastError;
    throw const YggdrasilException('Unreachable', '无法连接认证源，请检查地址与网络');
  }

  /// 读取服务元数据，确认地址确实是一个 Yggdrasil 服务。
  static Future<YggdrasilMeta> fetchMeta(String apiRoot) async {
    final client = newHttpClient();
    try {
      final resp = await client
          .get(Uri.parse(apiRoot), headers: _headers)
          .timeout(_timeout);
      if (resp.statusCode != 200) {
        throw YggdrasilException(
          'Http${resp.statusCode}',
          resp.statusCode == 404
              ? '该地址不是可用的认证源（404），请确认是否漏了 /api/yggdrasil'
              : '认证源返回 HTTP ${resp.statusCode}',
        );
      }
      // 皮肤站普遍返回 UTF-8 但不一定声明 charset；http 的 `body` 会按 latin1
      // 解码导致中文乱码，这里统一用 bodyBytes + utf8。
      final body = _decodeJson(
        utf8.decode(resp.bodyBytes, allowMalformed: true),
        '认证源元数据',
      );
      final meta = body['meta'];
      final serverName = meta is Map
          ? (meta['serverName'] as String?)?.trim() ?? ''
          : '';
      final impl = meta is Map
          ? (meta['implementationName'] as String?)?.trim() ?? ''
          : '';
      // 没有 meta 段的多半是普通网页，不是 Yggdrasil 服务。
      if (serverName.isEmpty && impl.isEmpty) {
        throw const YggdrasilException(
          'NotYggdrasil',
          '该地址不是 Yggdrasil 认证源（缺少服务元数据）',
        );
      }
      return YggdrasilMeta(
        apiRoot: apiRoot,
        serverName: serverName.isEmpty ? impl : serverName,
        implementationName: impl,
      );
    } on TimeoutException {
      throw const YggdrasilException('Timeout', '连接认证源超时，请检查网络');
    } on YggdrasilException {
      rethrow;
    } catch (e) {
      throw YggdrasilException('Network', '无法连接认证源：$e');
    } finally {
      client.close();
    }
  }

  /// 账号密码登录，返回会话。
  static Future<YggdrasilSession> authenticate({
    required String apiRoot,
    required String username,
    required String password,
    String clientToken = '',
  }) async {
    if (username.trim().isEmpty) {
      throw const YggdrasilException('EmptyUsername', '请填写账号（邮箱或用户名）');
    }
    if (password.isEmpty) {
      throw const YggdrasilException('EmptyPassword', '请填写密码');
    }
    final body = await _post(apiRoot, '/authserver/authenticate', {
      'agent': {'name': 'Minecraft', 'version': 1},
      'username': username.trim(),
      'password': password,
      if (clientToken.isNotEmpty) 'clientToken': clientToken,
      'requestUser': false,
    }, what: '登录');

    final session = _sessionFromBody(apiRoot, body, fallbackClientToken: clientToken);
    return session;
  }

  /// 刷新 accessToken。过期后仍可用 clientToken 续命，避免每次启动都要输密码。
  static Future<YggdrasilSession> refresh(
    YggdrasilSession session, {
    Duration timeout = _timeout,
  }) async {
    final body = await _post(session.apiRoot, '/authserver/refresh', {
      'accessToken': session.accessToken,
      'clientToken': session.clientToken,
      'requestUser': false,
    }, what: '刷新登录', timeout: timeout);
    return _sessionFromBody(
      session.apiRoot,
      body,
      fallbackClientToken: session.clientToken,
    ).copyWith(clientToken: session.clientToken);
  }

  /// 校验 token 是否仍有效。服务端返回 204 表示有效。
  static Future<bool> validate(
    YggdrasilSession session, {
    Duration timeout = _timeout,
  }) async {
    final client = newHttpClient();
    try {
      final resp = await client
          .post(
            Uri.parse('${session.apiRoot}/authserver/validate'),
            headers: _headers,
            body: jsonEncode({
              'accessToken': session.accessToken,
              if (session.clientToken.isNotEmpty)
                'clientToken': session.clientToken,
            }),
          )
          .timeout(timeout);
      return resp.statusCode == 204 || resp.statusCode == 200;
    } catch (_) {
      // 网络问题不等于 token 失效，交由调用方决定是否继续用旧 token 启动。
      return false;
    } finally {
      client.close();
    }
  }

  /// 注销。失败不抛异常——本地清除即可，服务端会话过期无副作用。
  static Future<void> signout(YggdrasilSession session) async {
    final client = newHttpClient();
    try {
      await client
          .post(
            Uri.parse('${session.apiRoot}/authserver/signout'),
            headers: _headers,
            body: jsonEncode({
              'username': session.name,
              'password': '',
            }),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {
      // 忽略：本地凭据已清，服务端会话自然过期。
    } finally {
      client.close();
    }
  }

  static const Map<String, String> _headers = {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    'User-Agent': 'MCWorkshop/1.0 (authlib-injector compatible)',
  };

  static Future<Map<String, dynamic>> _post(
    String apiRoot,
    String path,
    Map<String, dynamic> payload, {
    required String what,
    Duration timeout = _timeout,
  }) async {
    final client = newHttpClient();
    try {
      final resp = await client
          .post(
            Uri.parse('$apiRoot$path'),
            headers: _headers,
            body: jsonEncode(payload),
          )
          .timeout(timeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        if (resp.bodyBytes.isEmpty) return <String, dynamic>{};
        return _decodeJson(
          utf8.decode(resp.bodyBytes, allowMalformed: true),
          what,
        );
      }
      // Yggdrasil 错误体：{ error, errorMessage }
      String error = '';
      String errorMessage = '';
      try {
        final j = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
        if (j is Map) {
          error = (j['error'] as String?) ?? '';
          errorMessage = (j['errorMessage'] as String?) ?? '';
        }
      } catch (_) {
        // 非 JSON 错误体（如网关 HTML），保持空。
      }
      throw YggdrasilException(error.isEmpty ? 'Http${resp.statusCode}' : error,
          _mapError(resp.statusCode, error, errorMessage, what));
    } on TimeoutException {
      throw const YggdrasilException('Timeout', '请求超时，请检查网络');
    } on YggdrasilException {
      rethrow;
    } catch (e) {
      throw YggdrasilException('Network', '网络请求失败：$e');
    } finally {
      client.close();
    }
  }

  /// 把服务端的 error / errorMessage 翻成中文可操作提示。
  static String _mapError(
    int status,
    String error,
    String errorMessage,
    String what,
  ) {
    final msg = errorMessage.toLowerCase();
    if (error.contains('ForbiddenOperation')) {
      if (msg.contains('invalid credential') ||
          msg.contains('incorrect') ||
          msg.contains('password')) {
        return '账号或密码错误';
      }
      if (msg.contains('token')) {
        return '登录状态已失效，请重新登录';
      }
      if (msg.contains('ban') || msg.contains('disabled')) {
        return '账号已被封禁或停用';
      }
      return '服务器拒绝了$what请求${errorMessage.isEmpty ? '' : '：$errorMessage'}';
    }
    if (error.contains('IllegalArgumentException')) {
      return '账号密码格式不正确${errorMessage.isEmpty ? '' : '：$errorMessage'}';
    }
    if (status == 404) {
      return '认证源地址不对（404），请确认是否漏了 /api/yggdrasil';
    }
    if (status == 429) return '请求过于频繁，请稍后再试';
    if (status >= 500) return '认证源服务器出错（$status），请稍后再试';
    if (errorMessage.isNotEmpty) return '$what失败：$errorMessage';
    return '$what失败（HTTP $status）';
  }

  static YggdrasilSession _sessionFromBody(
    String apiRoot,
    Map<String, dynamic> body, {
    required String fallbackClientToken,
  }) {
    final accessToken = (body['accessToken'] as String?) ?? '';
    final clientToken = (body['clientToken'] as String?) ?? fallbackClientToken;
    final selected = body['selectedProfile'];
    if (selected is! Map) {
      throw const YggdrasilException(
        'NoProfile',
        '该账号还没有创建游戏角色，请先在皮肤站网站里添加一个角色',
      );
    }
    final uuid = (selected['id'] as String?) ?? '';
    final name = (selected['name'] as String?) ?? '';
    if (accessToken.isEmpty || uuid.isEmpty || name.isEmpty) {
      throw const YggdrasilException('BadResponse', '认证源返回的数据不完整');
    }
    return YggdrasilSession(
      apiRoot: apiRoot,
      accessToken: accessToken,
      // 服务端可能不回 clientToken，沿用请求里的或空串。
      clientToken: clientToken,
      uuid: uuid.replaceAll('-', ''),
      name: name,
    );
  }

  static Map<String, dynamic> _decodeJson(String body, String what) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw const FormatException('不是 JSON 对象');
    } catch (_) {
      throw YggdrasilException('BadJson', '$what返回的不是合法 JSON');
    }
  }
}

/// 外置登录 token 的持久化抽象。
///
/// 生产实现走系统凭据库（Windows 凭据管理器等），不落明文；测试用内存实现。
abstract class YggdrasilTokenStore {
  Future<YggdrasilSession?> read();
  Future<void> write(YggdrasilSession session);
  Future<void> clear();
}

/// 测试用内存实现。
class MemoryYggdrasilTokenStore implements YggdrasilTokenStore {
  YggdrasilSession? _session;

  MemoryYggdrasilTokenStore([this._session]);

  @override
  Future<YggdrasilSession?> read() async => _session;

  @override
  Future<void> write(YggdrasilSession session) async => _session = session;

  @override
  Future<void> clear() async => _session = null;
}
