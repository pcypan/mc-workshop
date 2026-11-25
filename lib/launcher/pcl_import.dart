/// PCL2 / PCL 游戏目录一键迁移探测。
///
/// PCL2 与官方启动器用的都是「一个 .minecraft 根 + versions/`id`」布局，
/// 整合包则可能是独立的 `<PCL 目录>/instances/<名称>/.minecraft`。
/// 本模块只负责「找出这些根 + 数出各有几个版本」，不改动任何配置；
/// UI 让用户选一个根，再复用现有 LauncherStore + scanInstances 完成迁移。
///
/// 纯 Dart，env / drives 可注入，便于单元测试。
library;

import 'dart:io';

/// 一个探测到的游戏根候选。
class PclGameRoot {
  final String path; // .minecraft 根绝对路径
  final String label; // 来源说明，如 PCL2 主目录 / 整合包实例
  final int instanceCount; // versions/ 下可识别版本数
  final bool hasMods; // 根目录下是否有 mods/

  const PclGameRoot({
    required this.path,
    required this.label,
    required this.instanceCount,
    required this.hasMods,
  });

  @override
  String toString() => '$label: $path ($instanceCount 个版本)';
}

int _countVersions(String root, String sep) {
  final versions = Directory('$root$sep versions'.replaceAll(' ', ''));
  if (!versions.existsSync()) return 0;
  var count = 0;
  try {
    for (final e in versions.listSync()) {
      if (e is! Directory) continue;
      final name = e.path.split(sep).last;
      if (File('${e.path}$sep$name.json').existsSync()) {
        count++;
      }
    }
  } catch (_) {
    // 权限等异常不应让探测整体失败。
  }
  return count;
}

bool _hasMods(String root, String sep) {
  try {
    return Directory('$root$sep mods'.replaceAll(' ', '')).existsSync();
  } catch (_) {
    return false;
  }
}

/// 扫描 PCL2 / PCL / 官方默认位置的全部游戏根候选，按版本数降序、去重。
///
/// [preferred] 是当前已配置的目录，永远排第一（便于用户确认"现状"）。
/// [env] / [drives] / [pclBases] 注入可让测试脱离真实磁盘。
List<PclGameRoot> discoverPclGameRoots({
  String preferred = '',
  Map<String, String>? env,
  List<String>? drives,
  List<String>? pclBases,
}) {
  final e = env ?? Platform.environment;
  final driveLetters = drives ?? const ['C', 'D', 'E', 'F', 'G'];
  final sep = Platform.pathSeparator;
  String join(String a, String b) => '$a$sep$b';

  final roots = <String, String>{}; // normalized key -> 真实路径
  final labels = <String, String>{}; // normalized key -> label
  void put(String p, String label) {
    final t = p.trim();
    if (t.isEmpty) return;
    final key = t.replaceAll('\\', '/').toLowerCase();
    final existing = labels[key];
    if (existing == null || (label.startsWith('PCL2') && !existing.startsWith('PCL2'))) {
      labels[key] = label;
      roots[key] = t;
    }
  }

  // 官方 / 用户默认目录。
  final appData = e['APPDATA'];
  if (appData != null && appData.isNotEmpty) {
    put(join(appData, '.minecraft'), '官方默认（AppData）');
  }
  final userProfile = e['USERPROFILE'];
  if (userProfile != null && userProfile.isNotEmpty) {
    put(join(userProfile, '.minecraft'), '用户目录');
    put(join(join(userProfile, 'Documents'), 'minecraft'), '文档目录');
  }

  // 各盘符下的 PCL2 / PCL / 根目录 .minecraft。
  for (final d in driveLetters) {
    put(join(join('$d:', 'PCL2'), '.minecraft'), 'PCL2 主目录');
    put(join(join('$d:', 'PCL'), '.minecraft'), 'PCL 主目录');
    put(join('$d:', '.minecraft'), '根目录 .minecraft');
    put(join(join('$d:', 'Minecraft'), '.minecraft'), 'Minecraft 目录');
  }

  // PCL2 整合包独立实例：<PCL2 目录>/instances/*/{.minecraft,}。
  // 默认扫各盘符的 PCL2/PCL 目录；测试可通过 pclBases 注入。
  final bases = <String>[
    for (final d in driveLetters) ...['$d:$sep PCL2'.replaceAll(' ', ''), '$d:$sep PCL'.replaceAll(' ', '')],
    ...?pclBases,
  ];
  for (final base in bases) {
    final inst = Directory(join(base, 'instances'));
    if (!inst.existsSync()) continue;
    try {
      for (final child in inst.listSync()) {
        if (child is! Directory) continue;
        final name = child.path.split(sep).last;
        final nestedMc = join(join(join(base, 'instances'), name), '.minecraft');
        if (Directory(nestedMc).existsSync()) {
          put(nestedMc, '整合包实例 · $name');
        } else {
          // 有的整合包把 versions 直接放在实例根。
          put(child.path, '整合包实例 · $name');
        }
      }
    } catch (_) {
      // 单个盘符扫描失败不影响其它候选。
    }
  }

  if (preferred.isNotEmpty) {
    put(preferred, '当前游戏目录');
  }

  final out = <PclGameRoot>[];
  for (final entry in roots.entries) {
    final key = entry.key;
    final path = entry.value;
    final dir = Directory(path);
    if (!dir.existsSync()) continue;
    final count = _countVersions(path, sep);
    final looksMc = dir
        .listSync()
        .any((x) => x is File && x.path.toLowerCase().endsWith('launcher_profiles.json'));
    if (count == 0 && !looksMc) continue;
    out.add(
      PclGameRoot(
        path: path,
        label: labels[key] ?? '游戏目录',
        instanceCount: count,
        hasMods: _hasMods(path, sep),
      ),
    );
  }

  final preferredKey = preferred.replaceAll('\\', '/').toLowerCase();
  out.sort((a, b) {
    final ka = a.path.replaceAll('\\', '/').toLowerCase();
    final kb = b.path.replaceAll('\\', '/').toLowerCase();
    if (ka == preferredKey) return -1;
    if (kb == preferredKey) return 1;
    final c = b.instanceCount.compareTo(a.instanceCount);
    if (c != 0) return c;
    return a.path.compareTo(b.path);
  });
  return out;
}
