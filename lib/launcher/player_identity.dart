/// 玩家身份（UUID）自检：同名但 UUID 不同时，进游戏会被当成另一个人。
///
/// 起因：用户用两个启动器玩同一个存档，一边正版、一边离线，或者用户名大小写
/// 不一致 —— 离线 UUID 由 `OfflinePlayer:<name>` 派生（见 `offlineUuid`），
/// 名字差一个字节 UUID 就完全不同。存档按 UUID 存玩家数据（`playerdata/<uuid>.dat`）、
/// 服务器按 UUID 记 OP / 白名单，所以「看起来是同一个人，实际没有权限、箱子也空了」。
///
/// 本模块只读不写：读 `usercache.json` / `usernamecache.json` 找出同名旧 UUID，
/// 再确认存档里是否真有那个旧 UUID 的玩家数据，够不够吓人由调用方决定。
///
/// 纯 Dart，根目录可注入，便于单元测试。
library;

import 'dart:convert';
import 'dart:io';

/// 一条「同名但 UUID 不同」的记录。
class StoredPlayerIdConflict {
  /// 玩家名（来自旧记录，保留原始大小写）。
  final String name;

  /// 旧记录里的 UUID（保持文件里原样，可能带/不带连字符）。
  final String storedUuid;

  /// 当前这次启动会用的 UUID（带连字符小写）。
  final String currentUuid;

  /// 存档里是否确实存在旧 UUID 的玩家数据（`playerdata/<uuid>.dat`）。
  final bool hasWorldData;

  /// 旧记录来自哪个文件。
  final String source;

  const StoredPlayerIdConflict({
    required this.name,
    required this.storedUuid,
    required this.currentUuid,
    required this.hasWorldData,
    required this.source,
  });

  /// 给用户看的一句话。不含内部路径之外的实现细节。
  String get message {
    final where = hasWorldData
        ? '存档里还有这个旧 ID 的玩家数据（物品、进度、权限都在旧 ID 名下）'
        : '旧记录用的是另一个 ID，存档里暂时没找到它的玩家数据';
    return '玩家 ID 与旧记录不一致：现在这次启动是 $currentUuid（玩家名 $name），'
        '但这台机器上 $name 以前用的是 $storedUuid —— $where。'
        '两个启动器请统一登录方式；否则进游戏会被当成另一个人，拿不到原来的物品与权限。';
  }
}

/// 去掉连字符并转小写，用于比较。
String normalizePlayerUuid(String raw) =>
    raw.replaceAll('-', '').trim().toLowerCase();

/// 把 UUID 排成 8-4-4-4-12；不是 32 位十六进制就原样返回。
String formatPlayerUuid(String raw) {
  final hex = normalizePlayerUuid(raw);
  if (hex.length != 32 || !RegExp(r'^[0-9a-f]{32}$').hasMatch(hex)) return raw;
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// 找一条同名但 UUID 不同的历史记录。
///
/// [roots] 依次尝试（通常传「实例游戏目录」和「游戏根」，两者都可能放着
/// `usercache.json`）。同名比较忽略大小写；UUID 比较忽略连字符。
/// 全都没有冲突时返回 null。
StoredPlayerIdConflict? findStoredPlayerIdConflict({
  required List<String> roots,
  required String username,
  required String currentUuid,
}) {
  final name = username.trim();
  if (name.isEmpty) return null;
  final sep = Platform.pathSeparator;
  final cur = normalizePlayerUuid(currentUuid);
  if (cur.isEmpty) return null;

  final seenDirs = <String>{};
  for (final raw in roots) {
    final root = raw.trim();
    if (root.isEmpty) continue;
    if (!seenDirs.add(root.replaceAll('\\', '/').toLowerCase())) continue;

    for (final entry in _readCaches(root, sep)) {
      if (entry.name.toLowerCase() != name.toLowerCase()) continue;
      if (normalizePlayerUuid(entry.uuid) == cur) continue;
      return StoredPlayerIdConflict(
        name: entry.name,
        storedUuid: formatPlayerUuid(entry.uuid),
        currentUuid: formatPlayerUuid(currentUuid),
        hasWorldData: _hasPlayerData(root, sep, entry.uuid),
        source: entry.source,
      );
    }
  }
  return null;
}

/// 是否有一份旧 UUID 的玩家数据（存档或服务端目录）。
///
/// 只看 `<root>/saves/<存档>/playerdata/`：服务端的 `world/playerdata` 不在
/// 启动器管的范围里，何况那里本来就该由服主配置权限。
bool _hasPlayerData(String root, String sep, String uuid) {
  final saves = Directory('$root${sep}saves');
  if (!saves.existsSync()) return false;
  final candidates = <String>{
    formatPlayerUuid(uuid).toLowerCase(),
    normalizePlayerUuid(uuid),
  };
  try {
    for (final world in saves.listSync()) {
      if (world is! Directory) continue;
      final data = Directory('${world.path}${sep}playerdata');
      if (!data.existsSync()) continue;
      for (final f in data.listSync()) {
        if (f is! File) continue;
        final base = f.path.split(sep).last.toLowerCase();
        for (final c in candidates) {
          if (base == '$c.dat') return true;
        }
      }
    }
  } catch (_) {
    // 存档目录不可读时按「没找到旧数据」处理，不挡启动。
  }
  return false;
}

class _NameUuid {
  final String name;
  final String uuid;
  final String source;
  const _NameUuid(this.name, this.uuid, this.source);
}

/// 读 `usercache.json`（name → uuid）与 `usernamecache.json`（uuid → name）。
List<_NameUuid> _readCaches(String root, String sep) {
  final out = <_NameUuid>[];

  final userCache = File('$root${sep}usercache.json');
  if (userCache.existsSync()) {
    try {
      final decoded = jsonDecode(userCache.readAsStringSync());
      if (decoded is List) {
        for (final e in decoded) {
          if (e is! Map) continue;
          final name = (e['name'] as String?)?.trim() ?? '';
          final uuid = (e['uuid'] as String?)?.trim() ?? '';
          if (name.isEmpty || uuid.isEmpty) continue;
          out.add(_NameUuid(name, uuid, userCache.path));
        }
      }
    } catch (_) {
      // 缓存损坏就当没有，不影响启动。
    }
  }

  final nameCache = File('$root${sep}usernamecache.json');
  if (nameCache.existsSync()) {
    try {
      final decoded = jsonDecode(nameCache.readAsStringSync());
      if (decoded is Map) {
        for (final e in decoded.entries) {
          final uuid = '${e.key}'.trim();
          final name = '${e.value}'.trim();
          if (name.isEmpty || uuid.isEmpty) continue;
          out.add(_NameUuid(name, uuid, nameCache.path));
        }
      }
    } catch (_) {
      // 同上。
    }
  }
  return out;
}
