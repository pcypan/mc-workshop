/// 启动前「加载器缺失」体检。
///
/// 场景：整合包/ mods 目录里放了 mod，但选中的版本是原版（没有加载器），
/// 启动后 mod 全部不生效，用户往往以为是 mod 坏了。本模块在启动前给出提示。
///
/// 判定口径刻意保守，只在证据明确时提示，避免误报打扰正常启动：
/// - 版本识别为原版（vanilla）且有「启用的 mod」→ 一定缺加载器。
/// - OptiFine 版本严格说有加载，但 OptiFine 不加载普通 mod；若有启用 mod
///   也提示（归为「加载器不符」），但不声称「原版」。
/// - 只有禁用 mod（.jar.disabled）不提示——那是用户主动关掉的。
/// - 加载器版本已识别（Fabric/NeoForge/Forge/Quilt）一律不提示——即使
///   mod 与加载器不匹配，那属于「加载器不符」，不是「缺失」，交给 mod 体检页。
///
/// 纯 Dart，无 IO、无 UI 依赖，便于单测。
library;

import 'instance.dart';

/// 加载器缺失诊断结果。
class LoaderMissingIssue {
  /// 用户可读的原因（例如「选中的是原版 26.1.1，但有 26 个 mod」）。
  final String reason;

  /// 建议动作（例如「到游戏中心为该版本安装 Fabric/NeoForge 加载器」）。
  final String advice;

  const LoaderMissingIssue({required this.reason, required this.advice});

  @override
  String toString() => '$reason $advice';
}

/// 从 mod 元数据推断出的加载器类型。
enum ModLoaderKind { fabric, quilt, forge, neoForge }

/// 一类加载器的识别结果与依据。
class LoaderSuggestion {
  final ModLoaderKind kind;
  final int count;

  /// 命中的 mod 展示名（最多 3 个），用于在弹窗里解释「为什么建议装它」。
  final List<String> examples;

  const LoaderSuggestion({
    required this.kind,
    required this.count,
    this.examples = const [],
  });

  String get label => switch (kind) {
        ModLoaderKind.fabric => 'Fabric',
        ModLoaderKind.quilt => 'Quilt',
        ModLoaderKind.forge => 'Forge',
        ModLoaderKind.neoForge => '新 Forge（NeoForge）',
      };

  @override
  String toString() => '$label × $count';
}

/// 一个已启用 mod 的加载器线索，供 [suggestLoaders] 统计。
class ModLoaderHint {
  final String loaderKind;
  final String modName;

  const ModLoaderHint(this.loaderKind, this.modName);
}

/// 根据已启用 mod 的加载器标识，统计需要安装哪类加载器。
///
/// [hints] 来自 mod 条目的 `loaderKind` 与 `displayName`（`Fabric` /
/// `Forge` / `NeoForge` / `Quilt` / `未知`），只接受四种已知值，未知项忽略
/// ——它们没有足够证据支撑「一键装某个加载器」，此时 UI 应回退到手动安装页。
///
/// 排序：数量降序；数量相同按 Fabric > NeoForge > Forge > Quilt 稳定排列，
/// 因为 Fabric 覆盖面最广、NeoForge 兼容部分 Forge mod，优先推荐更通用者。
List<LoaderSuggestion> suggestLoaders(Iterable<ModLoaderHint> hints) {
  const order = [
    ModLoaderKind.fabric,
    ModLoaderKind.neoForge,
    ModLoaderKind.forge,
    ModLoaderKind.quilt,
  ];
  final counts = <ModLoaderKind, int>{};
  final examples = <ModLoaderKind, List<String>>{};
  for (final kind in order) {
    counts[kind] = 0;
    examples[kind] = <String>[];
  }
  for (final hint in hints) {
    final k = _parseLoaderKind(hint.loaderKind);
    if (k == null) continue;
    counts[k] = counts[k]! + 1;
    if (examples[k]!.length < 3 && hint.modName.trim().isNotEmpty) {
      examples[k]!.add(hint.modName.trim());
    }
  }
  final out = <LoaderSuggestion>[];
  for (final kind in order) {
    final count = counts[kind]!;
    if (count > 0) {
      out.add(
        LoaderSuggestion(
          kind: kind,
          count: count,
          examples: List.unmodifiable(examples[kind]!),
        ),
      );
    }
  }
  out.sort((a, b) {
    final c = b.count.compareTo(a.count);
    return c != 0 ? c : order.indexOf(a.kind).compareTo(order.indexOf(b.kind));
  });
  return out;
}

/// 把 jar 元数据里的 loaderKind 字符串归一化。
ModLoaderKind? _parseLoaderKind(String raw) {
  final l = raw.trim().toLowerCase().replaceAll('-', '').replaceAll('_', '');
  switch (l) {
    case 'fabric':
      return ModLoaderKind.fabric;
    case 'quilt':
      return ModLoaderKind.quilt;
    case 'forge':
    case 'forge112':
      return ModLoaderKind.forge;
    case 'neoforge':
      return ModLoaderKind.neoForge;
    default:
      return null;
  }
}

/// 判断一个加载器标识是否等价于「无 mod 加载器」。
///
/// instance.dart 的 [InstanceInfo.loader] 取值：vanilla / NeoForge / Forge /
/// Fabric / Quilt / OptiFine；大小写可能混用，统一小写比较。
bool _isNoModLoader(String loader) {
  final l = loader.trim().toLowerCase();
  return l.isEmpty || l == 'vanilla' || l == 'optifine' || l == 'unknown';
}

/// 检查实例是否存在「有 mod 但没有加载器」的问题。
///
/// 返回 null 表示可以正常启动；非 null 时 UI 应提示用户确认是否继续。
LoaderMissingIssue? detectLoaderMissing(InstanceInfo inst) {
  // 没有任何启用的 mod：无需提示（禁用 mod 不算）。
  if (inst.modsEnabled <= 0) return null;

  // 已识别到 mod 加载器：不报「缺失」（不匹配是另一类问题，不在此误导）。
  if (!_isNoModLoader(inst.loader)) return null;

  final modWord = inst.modsDisabled > 0
      ? '${inst.modsEnabled} 个已启用的 mod（另有 ${inst.modsDisabled} 个被禁用）'
      : '${inst.modsEnabled} 个 mod';

  final isOptiFine = inst.loader.trim().toLowerCase() == 'optifine';
  final versionLabel = isOptiFine
      ? 'OptiFine ${inst.mcVersion}'
      : '原版 ${inst.mcVersion}';

  return LoaderMissingIssue(
    reason: '当前选中的是 $versionLabel，但 mods 目录里有 $modWord。'
        '这类版本不会加载 mod，启动后这些 mod 全部不生效。',
    advice: '启动前会按 mods 目录里的 mod 类型推断需要的加载器，'
        '可直接一键下载对应版本；也可到「游戏中心 → 安装加载器」手动选择。',
  );
}
