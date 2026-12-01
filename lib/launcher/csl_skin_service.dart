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
///   因此会在 gameDir 及其两级父目录内查找配置；
/// - 带披风皮肤启动前，确保 `<gameDir>/options.txt` 的 `modelPart_cape` 为
///   `true`——CSL 日志显示披风已加载但游戏里完全看不到时，多半是这个显示
///   开关被关掉了，贴图再正确也没用。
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

/// 确保游戏实例的“显示披风”开关打开。
///
/// Minecraft 1.20.5+ 把皮肤各部件做成独立开关，写在 `options.txt` 的
/// `modelPart_cape` 行；为 `false` 时 CSL 仍会加载披风贴图，但第三人称
/// 完全不渲染。版本隔离实例通常在 `versions/<id>/options.txt`，因此同样
/// 向上查找两级。找到并写成功返回 true；没有 options.txt 或写失败返回 false。
bool ensureCapeModelPartEnabled(String gameDir) {
  if (gameDir.isEmpty) return false;
  var dir = Directory(gameDir);
  for (var i = 0; i < 3; i++) {
    if (!dir.existsSync()) return false;
    final options = File('${dir.path}${Platform.pathSeparator}options.txt');
    if (options.existsSync()) {
      return _setOptionsBool(options, 'modelPart_cape', 'true');
    }
    final parent = dir.parent;
    if (parent.path == dir.path) return false;
    dir = parent;
  }
  return false;
}

/// 关闭 Epic Fight 的化妆品披风系统，让 CSL 下发的原版披风能被渲染。
///
/// Epic Fight 的 `PatchedCapeLayer` 在 `enable_cosmetics = true` 时走自己的
/// 布料模拟披风（只显示它化妆品界面里选的披风），完全跳过原版 `CapeLayer`；
/// CSL/离线皮肤服务下发的 CAPE 走的正是原版路径，因此被整层吞掉。设为
/// `false` 后才回落到原版披风渲染。配置通常在 `<gameDir>/config/epicfight-client.toml`，
/// 版本隔离时也可能在整合包根目录，因此向上找两级。兼容 `= true` / `=true` 等
/// TOML 写法，跳过注释行。没装 Epic Fight / 找不到配置 / 已是 false 都返回 false。
bool disableEpicFightCosmetics(String gameDir) {
  if (gameDir.isEmpty) return false;
  final sep = Platform.pathSeparator;
  final regex = RegExp(r'^(\s*enable_cosmetics\s*=\s*)true(\s*(?:#.*)?)$');
  var dir = Directory(gameDir);
  for (var i = 0; i < 3; i++) {
    if (!dir.existsSync()) return false;
    final config = File('${dir.path}${sep}config${sep}epicfight-client.toml');
    if (!config.existsSync()) {
      final parent = dir.parent;
      if (parent.path == dir.path) return false;
      dir = parent;
      continue;
    }
    String original;
    try {
      original = config.readAsStringSync();
    } catch (_) {
      return false;
    }
    final eol = original.contains('\r\n') ? '\r\n' : '\n';
    final lines = original.split(eol);
    var changed = false;
    for (var j = 0; j < lines.length; j++) {
      if (lines[j].trimLeft().startsWith('#')) continue;
      final match = regex.firstMatch(lines[j]);
      if (match == null) continue;
      lines[j] = '${match.group(1)}false${match.group(2) ?? ''}';
      changed = true;
    }
    if (!changed) return false;

    final backup = File('${config.path}.mcworkshop.capebak');
    if (!backup.existsSync()) {
      try {
        backup.writeAsStringSync(original, flush: true);
      } catch (_) {}
    }
    var updated = lines.join(eol);
    if (original.endsWith(eol)) updated += eol;
    try {
      config.writeAsStringSync(updated, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }
  return false;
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

/// 把 options.txt 里的布尔项设为 [value]，缺行则补一行。
/// 首次改动前留 `.mcworkshop.capebak`，不覆盖用户其它设置。
bool _setOptionsBool(File file, String key, String value) {
  String original;
  try {
    original = file.readAsStringSync();
  } catch (_) {
    return false;
  }
  final eol = original.contains('\r\n') ? '\r\n' : '\n';
  final lines = original.split(eol);
  final target = '$key:$value';
  var found = false;
  var changed = false;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].trimLeft().startsWith('$key:')) {
      found = true;
      if (lines[i] != target) {
        lines[i] = target;
        changed = true;
      }
    }
  }
  if (!found) {
    if (lines.isNotEmpty && lines.last.isEmpty) {
      lines.insert(lines.length - 1, target);
    } else {
      lines.add(target);
    }
    changed = true;
  }
  if (!changed) return true;

  final backup = File('${file.path}.mcworkshop.capebak');
  if (!backup.existsSync()) {
    try {
      backup.writeAsStringSync(original, flush: true);
    } catch (_) {}
  }
  var updated = lines.join(eol);
  if (original.endsWith(eol)) updated += eol;
  try {
    file.writeAsStringSync(updated, flush: true);
    return true;
  } catch (_) {
    return false;
  }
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
