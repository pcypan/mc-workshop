/// 外置登录 token 的系统凭据库存储。
///
/// 与 API Key 一致，token 走 [FlutterSecureStorage]（Windows 凭据管理器等），
/// **不写进 launcher.json 明文**。密码从不落盘。
///
/// 凭据库不可用时（例如测试环境没有平台通道）读操作返回 null、写操作静默失败，
/// 不影响正常离线启动。
library;

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'yggdrasil_auth.dart';

class SecureYggdrasilTokenStore implements YggdrasilTokenStore {
  static const String _slot = 'mcworkshop.yggdrasil.session';

  final FlutterSecureStorage _storage;

  SecureYggdrasilTokenStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<YggdrasilSession?> read() async {
    try {
      final raw = await _storage.read(key: _slot);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final session =
          YggdrasilSession.fromJson(Map<String, dynamic>.from(decoded));
      return session.isValid ? session : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(YggdrasilSession session) async {
    try {
      await _storage.write(key: _slot, value: jsonEncode(session.toJson()));
    } catch (_) {
      // 写失败不影响本次启动（内存里已有会话），只是下次要重新登录。
    }
  }

  @override
  Future<void> clear() async {
    try {
      await _storage.delete(key: _slot);
    } catch (_) {}
  }
}
