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

import 'instance.dart' show gameRootForDir;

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
  final versions = Directory('$root${sep}versions');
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
    return Directory('$root${sep}mods').existsSync();
  } catch (_) {
    return false;
  }
}

/// 读取 PCL 的 Setup.ini，解析用户当前选中的游戏目录。
///
/// PCL2 的配置在 `<pclBase>\PCL\Setup.ini`，键为 `LaunchFolderSelect`。
/// 值以 `$` 开头表示相对 PCL 主目录的父目录（即 [pclBase]），
/// 否则是绝对路径。可能带尾部 `\`，需归一化。
/// 只返回磁盘上真实存在、且看起来像游戏根（含 versions/ 或 mods/）的结果。
///
/// 纯函数：[env] / [drives] / [pclBases] 可注入，便于脱离真实磁盘测试。
List<PclGameRoot> readPclSelectedGameRoot({
  Map<String, String>? env,
  List<String>? drives,
  List<String>? pclBases,
}) {
  // env 仅为保持与 discoverPclGameRoots 一致的注入签名；Setup.ini 走文件系统路径。
  final driveLetters = drives ?? const ['C', 'D', 'E', 'F', 'G'];
  final sep = Platform.pathSeparator;
  final out = <PclGameRoot>[];
  final seen = <String>{};

  String join(String a, String b) => '$a$sep$b';
  final bases = <String>[
    for (final d in driveLetters) ...[
      join('$d:', 'PCL2'),
      join('$d:', 'PCL'),
    ],
    ...?pclBases,
  ];

  for (final base in bases) {
    // PCL2 在 <base>\PCL\Setup.ini；老版 PCL 直接在 <base>\Setup.ini。
    for (final iniPath in <String>[
      join(join(base, 'PCL'), 'Setup.ini'),
      join(base, 'Setup.ini'),
    ]) {
      final ini = File(iniPath);
      if (!ini.existsSync()) continue;
      String content;
      try {
        content = ini.readAsStringSync();
      } catch (_) {
        continue;
      }
      for (final line in content.split(RegExp(r'\r?\n'))) {
        final idx = line.indexOf(':');
        if (idx <= 0) continue;
        final key = line.substring(0, idx).trim();
        if (key.toLowerCase() != 'launchfolderselect') continue;
        var val = line.substring(idx + 1).trim();
        if (val.isEmpty) continue;
        // 去掉尾部分隔符。
        while (val.endsWith('\\') || val.endsWith('/')) {
          val = val.substring(0, val.length - 1);
        }
        // PCL 的 $ 相对路径基准是 Setup.ini 所在目录的父目录（即 base）。
        // val 里是 Windows 反斜杠相对路径，统一转换分隔符。
        final rel = val.substring(1).replaceAll('\\', sep).replaceAll('/', sep);
        final absolute = val.startsWith(r'$')
            ? join(base, rel)
            : val.replaceAll('\\', sep).replaceAll('/', sep);
        // PCL 的 LaunchFolderSelect 偶尔会指到 `<.minecraft>/versions/<包名>`
        // 这种自包含整合包根：真实包根里既有 versions/<id>/<id>.json 也有
        // mods/，不能被「看起来像游戏根」的判据直接放进来；统一归一化回它
        // 所属的外层游戏根（有 versions 段且装着有效实例）。
        final root = gameRootForDir(absolute);
        final norm = root.replaceAll('\\', '/').toLowerCase();
        if (!seen.add(norm)) continue;
        final dir = Directory(root);
        if (!dir.existsSync()) continue;
        // 确认是游戏根：下面要有 versions/ 或 mods/ 或 PCL.ini。
        final count = _countVersions(root, sep);
        final looksLikeRoot =
            count > 0 ||
            Directory(join(root, 'mods')).existsSync() ||
            File(join(root, 'PCL.ini')).existsSync();
        if (!looksLikeRoot) continue;
        out.add(PclGameRoot(
          path: root,
          label: 'PCL 当前使用',
          instanceCount: count,
          hasMods: _hasMods(root, sep),
        ));
      }
    }
  }
  return out;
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
    final raw = p.trim();
    if (raw.isEmpty) return;
    // 统一把误指到实例目录的路径（如自包含包根）还原成外层游戏根。
    final t = gameRootForDir(raw);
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
    for (final d in driveLetters) ...[join('$d:', 'PCL2'), join('$d:', 'PCL')],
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

  // PCL 的 Setup.ini 记录了用户当前选中的游戏目录（LaunchFolderSelect），
  // 这可能是任意自定义层级（如 D:\PCL2\蛊真人\...\.minecraft），
  // 固定候选路径和 instances/* 扫描都发现不了。必须读配置才能定位。
  final pclSelected = readPclSelectedGameRoot(
    env: e,
    drives: driveLetters,
    pclBases: pclBases,
  );
  for (final sel in pclSelected) {
    if (sel.path.isEmpty || !Directory(sel.path).existsSync()) continue;
    final norm = sel.path.replaceAll('\\', '/').toLowerCase();
    if (roots.containsKey(norm)) {
      // 已由其它规则发现，升级标签为「PCL 当前使用」。
      labels[norm] = 'PCL 当前使用';
    } else {
      roots[norm] = sel.path;
      labels[norm] = 'PCL 当前使用';
    }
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
    // PCL 当前使用的目录即使 count==0（如精简包）也保留，
    // 否则用户会在列表里看不到自己真正在玩的目录。
    final isPclCurrent = labels[key] == 'PCL 当前使用';
    if (count == 0 && !looksMc && !isPclCurrent) continue;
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
