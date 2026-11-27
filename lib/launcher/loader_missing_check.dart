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
    advice: '建议先到「游戏中心 → 安装加载器」为 Minecraft ${inst.mcVersion} '
        '装上对应的 Fabric / NeoForge / Forge 加载器，再启动游戏。',
  );
}
