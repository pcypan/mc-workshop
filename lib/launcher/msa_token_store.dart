/// 正版登录凭据的系统凭据库存储。
///
/// 与 API Key 一致，token 走 [FlutterSecureStorage]（Windows 凭据管理器等），
/// **不写进 launcher.json 明文**。微软账号密码从不经过本应用，只保存
/// OAuth 的 refresh_token 与 Minecraft access_token。
///
/// 凭据库不可用时（例如测试环境没有平台通道）读操作返回 null、写操作静默失败，
/// 不影响正常离线启动。
library;

import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'msa_auth.dart';

class SecureMsaTokenStore implements MsaTokenStore {
  static const String _slot = 'mcworkshop.msa.session';

  final FlutterSecureStorage _storage;

  SecureMsaTokenStore([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  @override
  Future<MsaSession?> read() async {
    try {
      final raw = await _storage.read(key: _slot);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final session = MsaSession.fromJson(Map<String, dynamic>.from(decoded));
      return session.isValid ? session : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(MsaSession session) async {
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
