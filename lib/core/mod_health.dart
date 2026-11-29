/// Mod 健康诊断（纯 Dart）：启动前的静态体检。
///
/// 检测：重复 modId / 缺前置 / MC 版本范围不符 / 加载器不符 / 未启用项。
/// 从 jar 元数据读取依赖，不依赖网络、不改任何文件。
/// 版本范围解析覆盖 Fabric 的 `>=1.20` / `1.20.x` / `*` 与 Forge 的 Maven 区间。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

enum ModIssueLevel { error, warning, info }

enum ModIssueKind { duplicate, missingDependency, versionMismatch, loaderMismatch, disabled }

class ModIssue {
  const ModIssue({
    required this.level,
    required this.kind,
    required this.title,
    required this.detail,
    required this.suggestion,
    this.searchQuery = '',
    this.modFileName = '',
  });

  final ModIssueLevel level;
  final ModIssueKind kind;
  final String title;
  final String detail;
  final String suggestion;

  /// 非空时 UI 显示「去下载」按钮并带上该关键词跳到 Mod 下载。
  final String searchQuery;

  /// 与该问题相关的 mod 文件名（多个时用「、」连接），供 UI 每条标注。
  /// 默认空：禁用项汇总等与单个文件无关的问题可不填。
  final String modFileName;
}

/// 体检用的 mod 摘要（由 UI 层从 ModEntry 转换，core 不依赖 launcher 层）。
class HealthMod {
  const HealthMod({
    required this.fileName,
    required this.path,
    required this.enabled,
    required this.modId,
    required this.modName,
    required this.loaderKind,
  });

  final String fileName;
  final String path;
  final bool enabled;
  final String modId;
  final String modName;
  final String loaderKind;

  String get displayName => modName.isNotEmpty ? modName : fileName;
}

/// 从 jar 里读出的前置依赖与版本约束。
class ModRequirements {
  const ModRequirements({
    this.mcRange = '',
    this.dependencies = const <String, String>{},
    this.embeddedIds = const <String>{},
    this.embeddedDependencies = const <String, String>{},
  });

  /// 该 mod 要求的 Minecraft 版本范围字符串（原样），空表示未声明。
  final String mcRange;

  /// 前置 modId → 版本范围，如 {'architectury': '>=9.0'}。
  final Map<String, String> dependencies;

  /// Jar-in-Jar 内嵌的 modId 集合。
  ///
  /// Forge/NeoForge 常用 JiJ 把前置 mod 打进自身 jar 的 META-INF/jars/，
  /// 这些前置无需用户单独安装。体检时必须把它们计入「已安装 modId」，
  /// 否则会把内嵌前置误报成「缺少前置」（用户反馈的高频误报来源）。
  final Set<String> embeddedIds;

  /// 内嵌 mod 自身声明的前置 → 版本范围。
  ///
  /// 内嵌 mod 若还依赖第三方（未被 JiJ 打包），这些依赖仍需用户安装，
  /// 合并进体检的依赖检查，避免漏报。
  final Map<String, String> embeddedDependencies;
}

class ModHealthReport {
  const ModHealthReport({
    required this.issues,
    required this.totalMods,
    required this.enabledMods,
  });

  final List<ModIssue> issues;
  final int totalMods;
  final int enabledMods;

  int get errors => issues.where((i) => i.level == ModIssueLevel.error).length;
  int get warnings => issues.where((i) => i.level == ModIssueLevel.warning).length;

  bool get healthy => errors == 0 && warnings == 0;
}

/// 平台自身提供的依赖 ID，不计入「缺前置」。
const Set<String> platformProvidedIds = {
  'minecraft', 'forge', 'fabric', 'fabricloader', 'fabric-loader',
  'neoforge', 'quilt', 'quilt-loader', 'java', 'mcp', 'loader',
};

/// 从 mod 文件名提取可能对应的 modId 候选。
///
/// 汉化后的常见形态：
/// - `sodium_zh_cn.jar`（独立汉化产物，原版存 `sodium.jar.disabled`）
/// - `sodium.jar`（就地汉化，元数据里仍是 `sodium`）
/// - `fabric-api-0.91.0+1.20.1.jar`（文件名带版本号）
///
/// 若翻译/重写导致 jar 元数据读取失败（modId 为空），这些候选用于补足
/// 「已安装 modId」集合，避免把实际装了的前置误报成「缺少前置」。
/// 只取去版本后的基础名做精确匹配，不做前缀模糊，以免把
/// `sodium-extra` 误认成 `sodium`。`.jar.disabled` 不参与候选：禁用的
/// mod 不会被加载，被依赖时必须如实报「缺少前置」，便于定位原因。
Set<String> modIdCandidatesFromFileName(String fileName) {
  var name = fileName.trim();
  // 带 .disabled 后缀 = 用户主动禁用的 mod，不生成兜底候选。
  // 禁用的 mod 不会被游戏加载；若它是别的前置，必须照常报「缺少前置」，
  // 否则用户禁用了前置却查不到原因。
  if (RegExp(r'\.jar\.disabled(\.\d+)?$', caseSensitive: false).hasMatch(name)) {
    return const <String>{};
  }
  name = name.replaceFirst(RegExp(r'\.jar$', caseSensitive: false), '');
  if (name.isEmpty) return const <String>{};

  final out = <String>{name.toLowerCase()};
  // 翻译标记后缀：_zh_cn / _zh（大小写不敏感）
  final base = name.replaceFirst(
    RegExp(r'_zh(?:_cn)?$', caseSensitive: false),
    '',
  );
  if (base.isNotEmpty && base != name) {
    out.add(base.toLowerCase());
  }
  // 版本后缀：`-0.91.0+1.20.1` / `-1.20.1` / `-v1.2.3`
  for (final stem in <String>{name, base}) {
    final m = RegExp(r'^(.+?)-[vV]?\d[^ ]*$').firstMatch(stem);
    final stripped = m?.group(1);
    if (stripped != null && stripped.isNotEmpty) {
      out.add(stripped.toLowerCase());
    }
  }
  return out;
}

String _textOf(dynamic f) {
  final content = f is List<int> ? f : const <int>[];
  try {
    return utf8.decode(content);
  } catch (_) {
    return '';
  }
}

dynamic _tryJson(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}

/// 从单个 zip 的元数据文件解析依赖。返回 null 表示该 zip 无可识别元数据。
///
/// [embedded] 为 true 时用于 JiJ 内嵌 jar：只关心它的 modId 与自身依赖，
/// 不再递归展开下一层（JiJ 通常只有一层；嵌套展开会导致恶意 zip 深度递归）。
ModRequirements? _requirementsFromArchive(Archive archive, {bool embedded = false}) {
  String? fabricJson;
  String? modsToml;
  String? neoToml;
  for (final f in archive.files) {
    final lower = f.name.toLowerCase();
    if (lower.endsWith('fabric.mod.json')) {
      fabricJson = _textOf(f.content);
    } else if (lower.endsWith('neoforge.mods.toml')) {
      neoToml = _textOf(f.content);
    } else if (lower.endsWith('mods.toml')) {
      modsToml = _textOf(f.content);
    }
  }

  if (fabricJson != null) {
    final j = _tryJson(fabricJson);
    if (j is Map) {
      final deps = j['depends'];
      final result = <String, String>{};
      var mcRange = '';
      if (deps is Map) {
        deps.forEach((k, v) {
          final id = '$k';
          final range = '$v';
          if (id == 'minecraft') {
            mcRange = range;
          } else if (!platformProvidedIds.contains(id.toLowerCase())) {
            result[id.toLowerCase()] = range;
          }
        });
      }
      final modId = (j['id'] as String?)?.toLowerCase() ?? '';
      return ModRequirements(
        mcRange: mcRange,
        dependencies: result,
        embeddedIds: embedded && modId.isNotEmpty ? {modId} : const <String>{},
      );
    }
  }

  final toml = neoToml ?? modsToml;
  if (toml != null && toml.isNotEmpty) {
    final result = <String, String>{};
    var mcRange = '';
    String? selfId;
    // [[mods]] modId="..." 是本 jar 的 modId（JiJ 内嵌靠它计入已安装）。
    for (final block in toml.split(RegExp(r'\[\['))) {
      if (block.trimLeft().startsWith('mods')) {
        final m = RegExp(r'modId\s*=\s*"([^"]+)"').firstMatch(block);
        if (m != null) {
          selfId = m.group(1)!.toLowerCase();
          break;
        }
      }
    }
    // [[dependencies.xxx]] modId="..." versionRange="..." 逐块解析。
    for (final block in toml.split(RegExp(r'\[\['))) {
      // [[mods]] 块声明的是本 jar 自己的身份，不是依赖；不排除会造出
      // 「被依赖：自己」的自环，污染依赖关系图。
      if (block.trimLeft().startsWith('mods')) continue;
      final idMatch = RegExp(r'modId\s*=\s*"([^"]+)"').firstMatch(block);
      final rangeMatch = RegExp(r'versionRange\s*=\s*"([^"]+)"').firstMatch(block);
      if (idMatch == null) continue;
      final id = idMatch.group(1)!.toLowerCase();
      final range = rangeMatch?.group(1) ?? '';
      if (id == 'minecraft') {
        mcRange = range;
      } else if (!platformProvidedIds.contains(id) && id != selfId) {
        result[id] = range;
      }
    }
    final ownId = selfId?.toLowerCase() ?? '';
    return ModRequirements(
      mcRange: mcRange,
      dependencies: result,
      embeddedIds: embedded && ownId.isNotEmpty ? {ownId} : const <String>{},
    );
  }
  return null;
}

/// 读取单个 jar 的前置依赖、MC 版本范围，以及 Jar-in-Jar 内嵌 mod。
/// 失败返回空约束（不阻断体检）。
ModRequirements readModRequirements(String jarPath) {
  try {
    // 用 readAsBytesSync + decodeBytes，避免 InputFileStream 未 close 导致文件句柄泄漏
    // （Windows 上会锁住 jar，测试清理和游戏覆盖文件都会失败）。
    final bytes = File(jarPath).readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(bytes);
    final base = _requirementsFromArchive(archive);

    // 展开 META-INF/jars/*.jar（Forge/NeoForge 的 JiJ 标准位置）。
    final embeddedIds = <String>{};
    final embeddedDeps = <String, String>{};
    for (final f in archive.files) {
      final lower = f.name.toLowerCase();
      if (!lower.startsWith('meta-inf/jars/') || !lower.endsWith('.jar')) continue;
      final raw = f.content;
      if (raw is! List<int>) continue;
      try {
        final inner = ZipDecoder().decodeBytes(raw);
        final req = _requirementsFromArchive(inner, embedded: true);
        if (req == null) continue;
        embeddedIds.addAll(req.embeddedIds);
        // 内嵌 mod 自身的文件名也是一条可靠 id 线索（元数据损坏时兜底）。
        final innerName = f.name.split(RegExp(r'[\\/]')).last;
        final fromName = modIdCandidatesFromFileName(innerName);
        if (fromName.isNotEmpty) {
          embeddedIds.addAll(fromName);
        }
        for (final entry in req.dependencies.entries) {
          embeddedDeps.putIfAbsent(entry.key, () => entry.value);
        }
      } catch (_) {
        // 单个内嵌 jar 损坏不影响主 jar 体检。
      }
    }

    if (base == null) {
      return ModRequirements(
        embeddedIds: embeddedIds,
        embeddedDependencies: embeddedDeps,
      );
    }
    return ModRequirements(
      mcRange: base.mcRange,
      dependencies: base.dependencies,
      embeddedIds: embeddedIds,
      embeddedDependencies: embeddedDeps,
    );
  } catch (_) {
    // 非 jar / 损坏 / 占用中：跳过依赖读取，继续体检其它 mod。
  }
  return const ModRequirements();
}

/// 把 `1.20.1` / `1.20` 解析成可比较的段；非数字版本（快照等）返回 null。
List<int>? parseMcVersion(String raw) {
  final v = raw.trim();
  if (v.isEmpty) return null;
  final m = RegExp(r'^(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(v);
  if (m == null) return null;
  return [
    int.parse(m.group(1)!),
    int.parse(m.group(2)!),
    int.tryParse(m.group(3) ?? '0') ?? 0,
  ];
}

int _compare(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    final x = a[i];
    final y = b[i];
    if (x != y) return x < y ? -1 : 1;
  }
  return 0;
}

/// 判断当前版本是否满足声明的范围。无法解析时返回 null（未知，不误报）。
bool? versionSatisfies(String version, String range) {
  final v = parseMcVersion(version);
  if (v == null) return null;
  final r = range.trim();
  if (r.isEmpty || r == '*') return true;

  // 点号通配：1.20.x / 1.20.X
  final wildcard = RegExp(r'^(\d+)\.(\d+)\.[xX*]$').firstMatch(r);
  if (wildcard != null) {
    return v[0] == int.parse(wildcard.group(1)!) && v[1] == int.parse(wildcard.group(2)!);
  }

  // 比较符：>=1.20 / <=1.20.1 / >1.19 / <1.21 / =1.20
  final cmp = RegExp(r'^(>=|<=|>|<|=)\s*(.+)$').firstMatch(r);
  if (cmp != null) {
    final target = parseMcVersion(cmp.group(2)!);
    if (target == null) return null;
    final c = _compare(v, target);
    return switch (cmp.group(1)!) {
      '>=' => c >= 0,
      '<=' => c <= 0,
      '>' => c > 0,
      '<' => c < 0,
      _ => c == 0,
    };
  }

  // Maven 区间：[1.20,1.21) / [1.20.1,) / (,1.21] / [1.20]
  if (r.startsWith('[') || r.startsWith('(')) {
    final close = r.endsWith(']') ? ']' : (r.endsWith(')') ? ')' : '');
    final inner = r.substring(1, r.length - (close.isEmpty ? 0 : 1));
    final parts = inner.split(',');
    if (parts.length == 1) {
      final exact = parseMcVersion(parts.first.trim());
      if (exact == null) return null;
      return _compare(v, exact) == 0;
    }
    final lowerRaw = parts.first.trim();
    final upperRaw = parts.last.trim();
    if (lowerRaw.isNotEmpty) {
      final lower = parseMcVersion(lowerRaw);
      if (lower == null) return null;
      final c = _compare(v, lower);
      if (c < 0 || (c == 0 && r.startsWith('('))) return false;
    }
    if (upperRaw.isNotEmpty) {
      final upper = parseMcVersion(upperRaw);
      if (upper == null) return null;
      final c = _compare(v, upper);
      if (c > 0 || (c == 0 && close == ')')) return false;
    }
    return true;
  }

  // 精确版本：段数较少时按前缀匹配（1.20 视为 1.20.x）。
  final target = parseMcVersion(r);
  if (target == null) return null;
  final declaredSegments = r.split('.').length;
  if (declaredSegments == 1) return v[0] == target[0];
  if (declaredSegments == 2) return v[0] == target[0] && v[1] == target[1];
  return _compare(v, target) == 0;
}

/// 加载器是否兼容。未知 / 无法判断返回 null（不误报）。
bool? loaderCompatible(String instanceLoader, String modLoader) {
  final inst = instanceLoader.toLowerCase();
  final mod = modLoader.toLowerCase();
  if (mod.isEmpty || mod == '未知' || mod == 'unknown') return null;
  if (inst.isEmpty || inst == 'vanilla') return false;
  if (inst.startsWith('fabric') || inst.startsWith('quilt')) {
    return mod.startsWith('fabric') || mod.startsWith('quilt');
  }
  if (inst.startsWith('neoforge')) {
    // NeoForge 对多数 Forge mod 有兼容层，标为「警告」由调用方处理。
    return mod.startsWith('neoforge') || mod.startsWith('forge');
  }
  if (inst.startsWith('forge') || inst.startsWith('optifine')) {
    return mod.startsWith('forge') || mod.startsWith('neoforge');
  }
  return null;
}

/// 依赖图节点：一个已安装 mod 及其依赖/反向依赖。
class ModDependencyNode {
  const ModDependencyNode({
    required this.id,
    required this.displayName,
    required this.fileName,
    required this.enabled,
    required this.dependencies,
    this.missingDependencies = const <String>{},
    this.dependedBy = const <String>{},
  });

  final String id;
  final String displayName;
  final String fileName;
  final bool enabled;
  /// 该 mod 依赖的 modId → 版本范围。
  final Map<String, String> dependencies;
  /// 声明了但未安装的依赖 modId。
  final Set<String> missingDependencies;
  /// 依赖了本 mod 的其它 modId（反向边，用于定位"谁需要它"）。
  final Set<String> dependedBy;
}

/// 依赖图（供「模组关系页」可视化）。
class ModDependencyGraph {
  const ModDependencyGraph({
    required this.nodes,
    required this.uninstalledDependencies,
  });

  /// 按 modId 排序的节点列表。
  final List<ModDependencyNode> nodes;
  /// 被依赖但未安装的 modId → 依赖它的 modId 集合（可直接跳下载）。
  final Map<String, Set<String>> uninstalledDependencies;
}

/// 从已安装 mod + requirements 构建依赖图（纯 Dart，不读文件、不联网）。
///
/// 用于「模组关系页」展示依赖树、谁依赖谁、哪些前置未装。
/// [mods] 与 [analyzeMods] 入参一致；[requirements] key 为 mod.path 或 fileName。
ModDependencyGraph buildDependencyGraph(
  List<HealthMod> mods, {
  Map<String, ModRequirements>? requirements,
}) {
  final reqs = requirements ?? const <String, ModRequirements>{};
  final installedIds = <String>{};
  for (final m in mods) {
    final id = m.modId.trim().toLowerCase();
    if (id.isNotEmpty) installedIds.add(id);
    installedIds.addAll(modIdCandidatesFromFileName(m.fileName));
  }

  final nodes = <ModDependencyNode>[];
  final dependedBy = <String, Set<String>>{};
  final uninstalled = <String, Set<String>>{};

  for (final m in mods) {
    final id = m.modId.trim().toLowerCase();
    final req = reqs[m.path] ?? reqs[m.fileName] ?? const ModRequirements();
    final deps = <String, String>{...req.dependencies, ...req.embeddedDependencies};
    final missing = <String>{};
    for (final dep in deps.keys) {
      if (installedIds.contains(dep) ||
          platformProvidedIds.contains(dep) ||
          req.embeddedIds.contains(dep)) {
        continue;
      }
      missing.add(dep);
      uninstalled.putIfAbsent(dep, () => <String>{}).add(id.isEmpty ? m.fileName : id);
    }
    for (final dep in deps.keys) {
      if (missing.contains(dep)) continue;
      dependedBy.putIfAbsent(dep, () => <String>{}).add(id.isEmpty ? m.fileName : id);
    }
    nodes.add(ModDependencyNode(
      id: id,
      displayName: m.displayName,
      fileName: m.fileName,
      enabled: m.enabled,
      dependencies: deps,
      missingDependencies: missing,
    ));
  }

  // 回填反向边。
  final withBack = nodes
      .map((n) => ModDependencyNode(
            id: n.id,
            displayName: n.displayName,
            fileName: n.fileName,
            enabled: n.enabled,
            dependencies: n.dependencies,
            missingDependencies: n.missingDependencies,
            dependedBy: dependedBy[n.id] ?? const <String>{},
          ))
      .toList()
    ..sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));

  return ModDependencyGraph(
    nodes: withBack,
    uninstalledDependencies: uninstalled,
  );
}

/// 主体检入口。
ModHealthReport analyzeMods(
  List<HealthMod> mods, {
  required String mcVersion,
  required String loader,
  Map<String, ModRequirements>? requirements,
}) {
  final issues = <ModIssue>[];
  final enabled = mods.where((m) => m.enabled).toList();

  // 1) 重复 modId（同一 mod 装了两份是最常见的启动失败原因）。
  final byId = <String, List<HealthMod>>{};
  for (final m in enabled) {
    final id = m.modId.trim().toLowerCase();
    if (id.isEmpty) continue;
    byId.putIfAbsent(id, () => []).add(m);
  }
  for (final entry in byId.entries) {
    if (entry.value.length < 2) continue;
    issues.add(ModIssue(
      level: ModIssueLevel.error,
      kind: ModIssueKind.duplicate,
      title: '重复安装：${entry.value.first.displayName}',
      detail: '${entry.value.map((m) => m.fileName).join('、')} 使用同一个 modId「${entry.key}」',
      suggestion: '保留一个版本，其余移除或禁用，否则启动时会报重复 mod。',
      searchQuery: entry.value.first.modName,
      modFileName: entry.value.map((m) => m.fileName).join('、'),
    ));
  }

  // 2) 前置缺失 / 版本范围 / 加载器。
  final installedIds = <String>{};
  final reqs = requirements ?? const <String, ModRequirements>{};
  for (final m in enabled) {
    final id = m.modId.trim().toLowerCase();
    if (id.isNotEmpty) installedIds.add(id);
    // 翻译后的 jar 元数据可能读不到 modId；用文件名兜底，避免误报缺前置。
    installedIds.addAll(modIdCandidatesFromFileName(m.fileName));
    // JiJ 内嵌的前置随主 mod 一起加载，等同已安装，避免误报缺前置。
    installedIds.addAll(reqs[m.path]?.embeddedIds ?? const <String>{});
    installedIds.addAll(reqs[m.fileName]?.embeddedIds ?? const <String>{});
  }
  for (final m in enabled) {
    final req = reqs[m.path] ?? reqs[m.fileName] ?? const ModRequirements();

    if (req.mcRange.isNotEmpty) {
      final ok = versionSatisfies(mcVersion, req.mcRange);
      if (ok == false) {
        issues.add(ModIssue(
          level: ModIssueLevel.error,
          kind: ModIssueKind.versionMismatch,
          title: '${m.displayName} 与游戏版本不符',
          detail: '当前 MC $mcVersion，该 mod 要求 ${req.mcRange}',
          suggestion: '下载匹配 $mcVersion 的版本，或切换到对应的游戏实例。',
          searchQuery: m.modName.isNotEmpty ? m.modName : m.fileName.replaceAll(RegExp(r'\.jar.*$', caseSensitive: false), ''),
          modFileName: m.fileName,
        ));
      }
    }

    final isNeoRunningForge = loader.toLowerCase().startsWith('neoforge') &&
        m.loaderKind.toLowerCase().startsWith('forge');
    final compat = loaderCompatible(loader, m.loaderKind);
    if (compat == false) {
      issues.add(ModIssue(
        level: ModIssueLevel.error,
        kind: ModIssueKind.loaderMismatch,
        title: '${m.displayName} 加载器不符',
        detail: '实例加载器为 $loader，该 mod 是 ${m.loaderKind}',
        suggestion: '换用 ${loader.isEmpty ? '匹配实例' : loader} 版本的 mod，或切换实例加载器。',
        searchQuery: m.modName.isNotEmpty ? m.modName : m.fileName.replaceAll(RegExp(r'\.jar.*$', caseSensitive: false), ''),
        modFileName: m.fileName,
      ));
    } else if (isNeoRunningForge) {
      issues.add(ModIssue(
        level: ModIssueLevel.warning,
        kind: ModIssueKind.loaderMismatch,
        title: '${m.displayName} 是 Forge 版',
        detail: '当前实例为 NeoForge，部分 Forge mod 需要兼容层才能运行',
        suggestion: '优先替换为 NeoForge 版本；若启动报错再考虑兼容层。',
        searchQuery: m.modName,
        modFileName: m.fileName,
      ));
    }

    // 主 mod 的直接依赖 + JiJ 内嵌 mod 自身的外部依赖，都要检查。
    final allDeps = <String, String>{...req.dependencies, ...req.embeddedDependencies};
    for (final dep in allDeps.entries) {
      if (installedIds.contains(dep.key) || platformProvidedIds.contains(dep.key)) continue;
      issues.add(ModIssue(
        level: ModIssueLevel.error,
        kind: ModIssueKind.missingDependency,
        title: '${m.displayName} 缺少前置',
        detail: '未找到 modId「${dep.key}」${dep.value.isEmpty ? '' : '（要求 ${dep.value}）'}',
        suggestion: '下载并安装该前置 mod，否则游戏会在加载阶段崩溃。',
        searchQuery: dep.key,
        modFileName: m.fileName,
      ));
    }
  }

  // 3) 禁用项汇总为一条提示。
  final disabled = mods.length - enabled.length;
  if (disabled > 0) {
    issues.add(ModIssue(
      level: ModIssueLevel.info,
      kind: ModIssueKind.disabled,
      title: '$disabled 个 mod 处于禁用状态',
      detail: '这些 .jar.disabled 文件不会被加载，属于正常现象。',
      suggestion: '如需启用，可在「游戏中心 → 模组」里切换。',
    ));
  }

  final order = {ModIssueLevel.error: 0, ModIssueLevel.warning: 1, ModIssueLevel.info: 2};
  issues.sort((a, b) => order[a.level]!.compareTo(order[b.level]!));
  return ModHealthReport(issues: issues, totalMods: mods.length, enabledMods: enabled.length);
}
