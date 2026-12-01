/// CustomSkinLoader（CSL）皮肤同步服务。
///
/// 很多整合包自带 CustomSkinLoader mod，它自己接管皮肤加载、直接请求 Mojang
/// 官方 API，会绕过 authlib-injector 下发的离线皮肤，导致游戏里永远是默认
/// Steve。解决办法是顺着 CSL 的机制来：
/// - 把当前生效皮肤/披风写到 `<gameDir>/CustomSkinLoader/LocalSkin/skins|capes/{USERNAME}.png`；
/// - 把配置里的 `LocalSkin` loader 提升到 loadlist 第一位（CSL 按顺序取第一个
///   成功的 profile，LocalSkin 有文件就必成功，后面的 Mojang 便不再生效）。
///
/// 兼容要点：
/// - CSL 用 `{USERNAME}` 占位符时按**小写**用户名查文件，因此同时写小写和
///   原大小写两份 PNG，避免因角色名含大写而皮肤生效、披风找不到；
/// - 版本隔离时 CSL 配置可能仍在 `.minecraft` 根目录，而非 `versions/<id>`，
///   因此会在 gameDir 及其两级父目录内查找配置。
///
/// 纯磁盘操作、无网络；不改 mod 本体，只改它的数据目录与 JSON 配置，
/// 不装 CSL 的实例调用后直接返回 null，零副作用。单测用临时目录覆盖。
library;

import 'dart:convert';
import 'dart:io';

const String _kCslDirName = 'CustomSkinLoader';
const String _kConfigName = 'CustomSkinLoader.json';

/// CSL 同步结果，便于日志与测试断言。
class CslSkinSyncResult {
  final bool applied;
  final String message;
  const CslSkinSyncResult(this.applied, this.message);
}

/// 把皮肤同步给实例的 CustomSkinLoader。
///
/// [gameDir] 是游戏运行目录（版本隔离时为 `versions/<id>`），[username] 是
/// 游戏内角色名（CSL 的 `{USERNAME}` 占位符）。找不到 CSL 配置时返回
/// [applied] = false，调用方无需任何处理。
CslSkinSyncResult syncSkinToCsl({
  required String gameDir,
  required String username,
  required List<int> skinBytes,
  List<int>? capeBytes,
}) {
  final configFile = _findCslConfig(gameDir);
  if (configFile == null) {
    return const CslSkinSyncResult(false, '实例未安装 CustomSkinLoader，跳过同步');
  }
  final cslDir = configFile.parent;

  // 用户名来自启动配置，理论上不会含路径分隔符；做一次清洗，避免越界写入。
  final safeName = username.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  if (safeName.isEmpty) {
    return const CslSkinSyncResult(false, '用户名为空，跳过 CSL 皮肤同步');
  }
  // CSL 历史版本按小写用户名查 {USERNAME}，新版按原样；两份都写，覆盖两种行为。
  final names = <String>{safeName, safeName.toLowerCase()};

  final skinsDir = Directory('${cslDir.path}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}skins');
  final capesDir = Directory('${cslDir.path}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}capes');
  skinsDir.createSync(recursive: true);
  capesDir.createSync(recursive: true);

  // 幂等：内容相同就不重写，避免每次启动都刷新文件时间戳。
  for (final name in names) {
    _writeIfChanged('${skinsDir.path}${Platform.pathSeparator}$name.png', skinBytes);
  }

  var capeCount = 0;
  if (capeBytes != null && capeBytes.isNotEmpty) {
    for (final name in names) {
      _writeIfChanged(
        '${capesDir.path}${Platform.pathSeparator}$name.png',
        capeBytes,
      );
      capeCount++;
    }
  }

  // 调整 loadlist：把 LocalSkin 提到最前；没配置过则补一条标准 LocalSkin。
  _ensureLocalSkinFirst(configFile);

  final cape = capeCount == 0 ? '（无披风）' : ' + 披风($capeCount 份文件名)';
  return CslSkinSyncResult(
    true,
    '已同步皮肤到整合包的 CustomSkinLoader：$safeName.png$cape，并设为优先加载'
    '（配置：${configFile.path}）',
  );
}

/// 在 [gameDir] 及其两级父目录内找 CustomSkinLoader.json。
/// 版本隔离时 mod 的配置可能仍在 `.minecraft` 根目录，只查 gameDir 会漏掉。
File? _findCslConfig(String gameDir) {
  if (gameDir.isEmpty) return null;
  var dir = Directory(gameDir);
  for (var i = 0; i < 3; i++) {
    if (!dir.existsSync()) return null;
    final file = File(
      '${dir.path}${Platform.pathSeparator}$_kCslDirName${Platform.pathSeparator}$_kConfigName',
    );
    if (file.existsSync()) return file;
    final parent = dir.parent;
    // 到盘符根就停，不向上越界扫描（避免误改别的游戏配置）。
    if (parent.path == dir.path) return null;
    dir = parent;
  }
  return null;
}

void _writeIfChanged(String path, List<int> bytes) {
  final file = File(path);
  if (file.existsSync()) {
    try {
      final old = file.readAsBytesSync();
      if (old.length == bytes.length) {
        var same = true;
        for (var i = 0; i < bytes.length; i++) {
          if (old[i] != bytes[i]) {
            same = false;
            break;
          }
        }
        if (same) return;
      }
    } catch (_) {
      // 读失败就覆盖写，不影响主流程。
    }
  }
  file.writeAsBytesSync(bytes, flush: true);
}

/// 读取并回写 CSL 配置，把 LocalSkin loader 放到 loadlist 第一位。
void _ensureLocalSkinFirst(File configFile) {
  Map<String, dynamic> cfg;
  try {
    final decoded = jsonDecode(configFile.readAsStringSync());
    if (decoded is! Map<String, dynamic>) return;
    cfg = decoded;
  } catch (_) {
    // 配置损坏时不猜写，保持原样，交回 CSL 自己修复。
    return;
  }
  // 有些 CSL 版本把字段写成 loadList；字段缺失时补一条，不放弃同步。
  final listKey = cfg.containsKey('loadlist') ? 'loadlist' : 'loadList';
  final rawList = cfg[listKey];
  final list = rawList is List ? rawList : <dynamic>[];

  // 保留用户自定义项，仅重排 + 补齐，不动其他 loader。
  // 只按 name 识别，不要求 type 恰好是 Legacy（整合包可能改过 type）。
  int localIndex = -1;
  for (var i = 0; i < list.length; i++) {
    final e = list[i];
    if (e is Map && (e['name'] as String?)?.toLowerCase() == 'localskin') {
      localIndex = i;
      break;
    }
  }
  Map<String, dynamic> local;
  if (localIndex >= 0) {
    final e = list.removeAt(localIndex);
    local = Map<String, dynamic>.from(e as Map);
  } else {
    local = <String, dynamic>{
      'name': 'LocalSkin',
      'type': 'Legacy',
      'checkPNG': false,
      'skin': 'LocalSkin/skins/{USERNAME}.png',
      'model': 'auto',
      'cape': 'LocalSkin/capes/{USERNAME}.png',
      'elytra': 'LocalSkin/elytras/{USERNAME}.png',
    };
  }
  // 本地文件加载必须走 Legacy，且路径必须指向刚写入的 LocalSkin 目录。
  local['type'] = 'Legacy';
  // 明确指向本地文件，避免整合包预设成外链导致仍然拿默认皮肤。
  local['skin'] = 'LocalSkin/skins/{USERNAME}.png';
  local['cape'] = 'LocalSkin/capes/{USERNAME}.png';
  local['checkPNG'] = false;
  list.insert(0, local);
  cfg[listKey] = list;

  // 首次改动前留一份备份，方便用户比对/还原。
  final backup = File('${configFile.path}.mcworkshop.bak');
  if (!backup.existsSync()) {
    try {
      backup.writeAsStringSync(configFile.readAsStringSync(), flush: true);
    } catch (_) {}
  }
  try {
    configFile.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(cfg),
      flush: true,
    );
  } catch (_) {
    // 写配置失败不影响皮肤文件已落盘的结果。
  }
}
