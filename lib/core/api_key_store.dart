/// API Key 安全存储层。
///
/// 设计目标：让密钥不再以明文写进 config.json（配置备份/诊断包/网盘同步
/// 因此天然不携带密钥），同时保持 AppConfig 的同步 loadFrom/saveConfig
/// 签名不变——项目里有 40+ 处同步调用，改成异步会全线崩。
///
/// 架构：
/// - 抽象 [ApiKeyStore]：read/write/deleteAll，全部异步。
/// - [MemoryApiKeyStore]：进程内存实现，测试与纯 Dart 环境默认使用，
///   不触碰任何 platform channel，零副作用。
/// - [SecureApiKeyStore]：生产实现，Windows 走系统凭据管理器
///   （flutter_secure_storage），Key 不落任何项目文件。
///
/// 启动流程（main.dart）：
///   1. AppConfig.loadFrom(dir) 同步读配置，openaiKey 为空/占位。
///   2. await ApiKeyStore.instance.load(cfg) 从凭据库注入到内存 cfg。
///   3. 迁移：老配置 config.json 里若有明文 Key，写入凭据库后清空占位。
///
/// 保存流程：设置页/工坊页输入 Key 后调用 store.write()，
/// config.json 永久只写 [kKeyPlaceholder] 占位符。
library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api_key_placeholder.dart';
import 'app_config.dart';

export 'api_key_placeholder.dart' show kKeyPlaceholder;

/// 凭据库里的键名（一个 Key 一个条目，便于单独清除/迁移）。
const String kPrefPrimary = 'openai_api_key';
const String kPrefExtra = 'extra_api_keys';
const String kPrefVerify = 'verify_api_key';
/// 皮肤生成器图像 API Key（与翻译 Key 完全独立）。
const String kPrefImageApi = 'image_api_key';

abstract class ApiKeyStore {
  /// 全局实例。默认内存实现：纯 Dart 测试无需 mock platform channel。
  /// main() 在 WidgetsFlutterBinding.ensureInitialized() 之后切换为安全实现。
  static ApiKeyStore instance = MemoryApiKeyStore();

  /// 从持久层读取三个 Key，注入到 [cfg] 的内存字段。
  /// 读取失败静默降级（保留 cfg 现值），绝不影响启动。
  Future<void> load(AppConfig cfg);

  /// 写入一个 Key 到持久层。[slot] 用 kPref* 常量。
  Future<void> write(String slot, String value);

  /// 严格写入并回读确认。返回 true 仅当值真的落盘。
  /// 保存 Key 时必须用本方法，避免「config 写了占位符、凭据库却没存上」两头丢。
  Future<bool> writeStrict(String slot, String value);

  /// 清空所有已存 Key。
  Future<void> clear();

  /// 把老配置里的明文 Key 迁移进凭据库。
  /// 返回是否**成功**迁移（调用方据此决定是否重写 config.json 清除明文）。
  ///
  /// 约定：返回 true 必须意味着三个槽位都已写入且回读确认非空；
  /// 任何写入失败都返回 false 且保持 [cfg] 里的明文不变，绝不丢 Key。
  Future<bool> migrateLegacy(AppConfig cfg);
}

/// 把 cfg 里的 API Key 持久化，回读确认。
///
/// 现在只有**一个**槽位（[kPrefPrimary]）：翻译、皮肤设计、视觉审查、图像取色、
/// 双模型复核全都用这一把 Key。曾经还有 extra / verify / image 三个槽，已经下线，
/// 但读路径仍然保留（见 [ApiKeyStore.load]），老用户的凭据不会被无声删掉。
///
/// 返回是否成功。调用方必须**先拿到 true 再**把 config.json 写成占位符；
/// 失败时保留原配置，并明确告警用户，绝不能静默丢 Key。
Future<bool> saveApiKeys(AppConfig cfg) async {
  final store = ApiKeyStore.instance;
  return store.writeStrict(kPrefPrimary, cfg.engine.apiKey.trim());
}

/// 迁移老配置明文 Key 的共享逻辑，读写通过回调注入，便于测试凭据库失败分支。
///
/// 返回 true 仅当每个非空明文槽位都「写入成功且回读一致」；此时才会清空
/// [cfg] 中对应明文。任一槽位失败立即中止：所有明文原样保留，返回 false，
/// 调用方据此**不得**重写 config.json，避免明文被占位符覆盖后彻底丢失。
///
/// [slots] 为 (槽位名, 明文值) 列表；空值/占位符应由调用方预先过滤。
Future<bool> migrateKeysVerified(
  AppConfig cfg,
  List<({String slot, String value})> slots, {
  required Future<bool> Function(String slot, String value) write,
  required Future<String?> Function(String slot) read,
}) async {
  if (slots.isEmpty) return false;
  final staged = <({String slot, String value})>[];
  for (final s in slots) {
    final ok = await write(s.slot, s.value);
    if (!ok) return false;
    final back = await read(s.slot);
    if (back != s.value) return false;
    staged.add(s);
  }
  // 全部槽位确认落盘，才清空内存明文；config.json 随后由调用方写占位符。
  for (final s in staged) {
    switch (s.slot) {
      case kPrefPrimary:
        cfg.engine.apiKey = '';
      case kPrefExtra:
        cfg.extraApiKeys = '';
      case kPrefVerify:
        cfg.verifyApiKey = '';
      case kPrefImageApi:
        cfg.imageApiKey = '';
    }
  }
  return true;
}

/// 收集配置里的明文槽位（过滤空值与占位符），并走统一校验迁移。
/// 读写通过回调注入：Memory 用内存读写，Secure 用带异常捕获的严格读写。
Future<bool> _migrateWith(
  AppConfig cfg, {
  required Future<bool> Function(String slot, String value) write,
  required Future<String?> Function(String slot) read,
}) async {
  final slots = <({String slot, String value})>[];
  final p = cfg.engine.apiKey.trim();
  if (p.isNotEmpty && p != kKeyPlaceholder) {
    slots.add((slot: kPrefPrimary, value: p));
  }
  final e = cfg.extraApiKeys.trim();
  if (e.isNotEmpty && e != kKeyPlaceholder) {
    slots.add((slot: kPrefExtra, value: e));
  }
  final v = cfg.verifyApiKey.trim();
  if (v.isNotEmpty && v != kKeyPlaceholder) {
    slots.add((slot: kPrefVerify, value: v));
  }
  // 图像槽曾经漏在这里：只迁移了前三个槽，随后 saveConfig() 把 imageApiKey 写成
  // 占位符，而凭据库里从来没有过它 —— 本次会话还能用（内存里是明文），下次启动
  // 就永久空了。现在四个槽一起迁移，任何槽失败都整体返回 false、明文原样保留。
  final i = cfg.imageApiKey.trim();
  if (i.isNotEmpty && i != kKeyPlaceholder) {
    slots.add((slot: kPrefImageApi, value: i));
  }
  return migrateKeysVerified(cfg, slots, write: write, read: read);
}

/// 内存实现：测试/工具脚本默认，完全不触碰 platform channel。
class MemoryApiKeyStore implements ApiKeyStore {
  final Map<String, String> _data = {};

  /// 供测试断言读取原始槽位值。
  String? peek(String slot) => _data[slot];

  @override
  Future<void> load(AppConfig cfg) async {
    final p = _data[kPrefPrimary];
    if (p != null && p.isNotEmpty) cfg.engine.apiKey = p;
    final e = _data[kPrefExtra];
    if (e != null && e.isNotEmpty) cfg.extraApiKeys = e;
    final v = _data[kPrefVerify];
    if (v != null && v.isNotEmpty) cfg.verifyApiKey = v;
    final i = _data[kPrefImageApi];
    if (i != null && i.isNotEmpty) cfg.imageApiKey = i;
  }

  @override
  Future<void> write(String slot, String value) async {
    if (value.isEmpty) {
      _data.remove(slot);
    } else {
      _data[slot] = value;
    }
  }

  @override
  Future<void> clear() async => _data.clear();

  /// 测试可设为 true 模拟凭据库写入失败（验证不会静默丢 Key）。
  bool failWrites = false;

  @override
  Future<bool> writeStrict(String slot, String value) async {
    if (failWrites) return false;
    await write(slot, value);
    return (value.isEmpty ? null : peek(slot)) == (value.isEmpty ? null : value);
  }

  @override
  Future<bool> migrateLegacy(AppConfig cfg) => _migrateWith(
        cfg,
        write: (slot, value) async {
          await write(slot, value);
          return true; // 内存写入不会失败
        },
        read: (slot) async => peek(slot),
      );
}

/// 生产实现：flutter_secure_storage，Windows 映射到系统凭据管理器。
class SecureApiKeyStore implements ApiKeyStore {
  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  /// 迁移标记写在配置旁边的小文件里，避免每次启动重复读明文。
  /// 用内存态即可——迁移只发生一次，config.json 清空后自然不再触发。
  @override
  Future<void> load(AppConfig cfg) async {
    // 四个槽位并行读取：凭据管理器单次读取有几十毫秒开销，串行 await 会
    // 把启动加载页拖长数倍；彼此独立，合并成一次 Future.wait。
    Future<String?> read(String key) async {
      try {
        return await _storage.read(key: key);
      } catch (_) {
        return null;
      }
    }

    final values = await Future.wait<String?>([
      read(kPrefPrimary),
      read(kPrefExtra),
      read(kPrefVerify),
      read(kPrefImageApi),
    ]);
    final p = values[0];
    if (p != null && p.isNotEmpty) cfg.engine.apiKey = p;
    final e = values[1];
    if (e != null && e.isNotEmpty) cfg.extraApiKeys = e;
    final v = values[2];
    if (v != null && v.isNotEmpty) cfg.verifyApiKey = v;
    final i = values[3];
    if (i != null && i.isNotEmpty) cfg.imageApiKey = i;
  }

  @override
  Future<void> write(String slot, String value) async {
    try {
      if (value.isEmpty) {
        await _storage.delete(key: slot);
      } else {
        await _storage.write(key: slot, value: value);
      }
    } catch (_) {
      // 凭据库不可用（如部分精简版 Windows）：静默降级为不保存。
      // 不回落到明文 config.json——那会让密钥随备份/诊断包泄露。
    }
  }

  @override
  Future<void> clear() async {
    for (final slot in [
      kPrefPrimary,
      kPrefExtra,
      kPrefVerify,
      kPrefImageApi,
    ]) {
      await write(slot, '');
    }
  }

  @override
  Future<bool> writeStrict(String slot, String value) => _writeStrict(slot, value);

  /// 严格写入：捕获异常并回读确认，返回是否真的落盘。
  /// 与静默的 [write] 不同，迁移必须用本方法，失败时绝不清空明文。
  Future<bool> _writeStrict(String slot, String value) async {
    try {
      if (value.isEmpty) {
        await _storage.delete(key: slot);
        final back = await _storage.read(key: slot);
        return back == null || back.isEmpty;
      }
      await _storage.write(key: slot, value: value);
      final back = await _storage.read(key: slot);
      return back == value;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _readStrict(String slot) async {
    try {
      return await _storage.read(key: slot);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> migrateLegacy(AppConfig cfg) async {
    final ok = await _migrateWith(
      cfg,
      write: _writeStrict,
      read: _readStrict,
    );
    if (ok) await load(cfg); // 与持久层对齐内存态
    return ok;
  }
}
