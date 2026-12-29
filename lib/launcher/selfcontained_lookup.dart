part of 'selfcontained_modpack.dart';

/// 在本地若干游戏根中找「MC 版本 + 加载器版本完全相同」的可启动实例。
/// 找不到返回 null —— 调用方据此决定是否重新下载。
InstanceInfo? findExactInstance(
  List<String> roots,
  PackRequirement req,
) {
  if (req.mcVersion.isEmpty) return null;
  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      if (!Directory(root).existsSync()) continue;
      for (final inst in scanInstances(root)) {
        if (!inst.launchable) continue;
        if (inst.mcVersion != req.mcVersion) continue;
        final wantLoader = _normalizeLoader(req.loader);
        final gotLoader = _normalizeLoader(inst.loader);
        if (wantLoader != gotLoader) continue;
        if (wantLoader != 'vanilla' &&
            req.loaderVersion.isNotEmpty &&
            !sameLoaderVersion(inst.loaderVersion, req.loaderVersion)) {
          continue;
        }
        return inst;
      }
    } catch (_) {
      // 单个根不可读不影响其它候选。
    }
  }
  return null;
}

/// 在本地若干游戏根中找「MC 版本相同、加载器可以不同」的可启动实例。
///
/// 与 [findExactInstance] 的区别：不要求加载器一致。libraries 与 assets 与
/// 加载器版本无关，同 MC 版本的资源可以直接复用，只是加载器要另装。
InstanceInfo? findSameMcInstance(List<String> roots, String mcVersion) {
  if (mcVersion.trim().isEmpty) return null;
  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      if (!Directory(root).existsSync()) continue;
      for (final inst in scanInstances(root)) {
        if (!inst.launchable) continue;
        if (inst.mcVersion != mcVersion) continue;
        return inst;
      }
    } catch (_) {
      // 单个根不可读不影响其它候选。
    }
  }
  return null;
}

/// 找一个「带原版共享资源、且存在同 MC 版本痕迹」的游戏根，用于复制
/// `libraries/` 与 `assets/`。
///
/// 与 [findSameMcInstance] 的区别是不要求该实例可启动：PCL / HMCL 的
/// 完整包经常把资源索引塞进版本 json 的 libraries 里、`assets` 字段留空，
/// 实例体检会判成不可启动，但它的 483 个库和 7878 个资源对象仍然能直接
/// 搬过来，省掉 400–600 MB 重下。
String? findSharedVanillaRoot(List<String> roots, String mcVersion) {
  if (mcVersion.trim().isEmpty) return null;
  final sep = Platform.pathSeparator;
  bool hasVanillaDirs(String dir) =>
      dir.trim().isNotEmpty &&
      (Directory('$dir${sep}assets').existsSync() ||
          Directory('$dir${sep}libraries').existsSync());

  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      if (!Directory(root).existsSync()) continue;
      for (final inst in scanInstances(root)) {
        if (inst.mcVersion != mcVersion) continue;
        // 普通实例的资源在游戏根（inst.root == root）；自包含整合包
        // （`versions/<包名>/assets`、`libraries`）的游戏根是包根，
        // 也有少数 PCL 包把资源直接放在版本目录下。
        for (final cand in [inst.root, inst.dir, root]) {
          if (hasVanillaDirs(cand)) return cand;
        }
      }
    } catch (_) {
      // 单个根不可读不影响其它候选。
    }
  }
  return null;
}

/// 实例 [inst] 所属游戏根：普通 `.../.minecraft/versions/<id>` → `.../.minecraft`，
/// 自包含包 `.../versions/<包名>/versions/<id>` → `.../versions/<包名>`。
String? gameRootOfInstance(InstanceInfo inst) {
  final i = inst.dir.lastIndexOf(
      '${Platform.pathSeparator}versions${Platform.pathSeparator}');
  if (i <= 0) return null;
  return inst.dir.substring(0, i);
}

/// 在 [searchRoots] 里找可复用的本地原版资源来源（游戏根 + 可读标签）。
///
/// 统一「安装」与「一键汉化补下」两条链路的复用口径：
/// ① 优先找同 MC 版本且可启动的实例（加载器版本可以不同）；
/// ② 找不到可启动实例时用 [findSharedVanillaRoot] 兜底，覆盖资源索引缺失
///    而体检不可启动、但 assets/libraries 仍完整的自包含整合包。
({String root, String label})? findReusableVanillaSource(
  List<String> searchRoots,
  String mcVersion,
) {
  final sameMc = findSameMcInstance(searchRoots, mcVersion);
  if (sameMc != null) {
    final root = gameRootOfInstance(sameMc);
    if (root != null) return (root: root, label: sameMc.id);
  }
  final shared = findSharedVanillaRoot(searchRoots, mcVersion);
  if (shared != null) return (root: shared, label: _baseName(shared));
  return null;
}
