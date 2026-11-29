// 从 mods 文件夹收集待汉化的 jar（供批量 tab 拖入整个文件夹使用）。
import 'dart:io';

import 'jar_utils.dart' show isDisabledModFileName;

/// 目录扫描结果。
class JarCollectResult {
  /// 可直接加入批量列表的 jar 路径（已排序、去重）。
  final List<String> jars;

  /// 被跳过的汉化输出数量（`*_zh_cn.jar`）。
  final int skippedLocalized;

  /// 被跳过的 PCL 已禁用 mod 数量（`*.jar.disabled` 及 `*.jar.disabled.N`）。
  final int skippedDisabled;

  /// 实际遍历到的文件系统条目数。
  final int scanned;

  /// 是否因达到条目上限而提前停止扫描。
  final bool truncated;

  const JarCollectResult({
    required this.jars,
    this.skippedLocalized = 0,
    this.skippedDisabled = 0,
    this.scanned = 0,
    this.truncated = false,
  });

  bool get isEmpty => jars.isEmpty;
}

/// 统一路径分隔符并去掉末尾斜杠，便于跨 Windows/macOS 比较。
String _norm(String p) =>
    p.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');

/// 相对目录路径里是否含隐藏段（`.backup`、`.git` 等）。
/// 只检查传入目录**内部**的相对路径，避免用户目录本身带点时被误判。
/// 允许出现的隐藏目录白名单：MC 标准游戏目录 `.minecraft` 以点开头，
/// PCL/HMCL 的「完整包」把 Mod 放在 `.minecraft/versions/<版本>/mods/`，
/// 若一概跳过隐藏目录，这类整合包会扫不到任何 Mod。其余 `.git` / `.gradle`
/// / `.backup` 等仍按隐藏目录跳过。
const Set<String> _kAllowedHiddenSegments = {'.minecraft'};

bool _hasHiddenSegment(String entityPath, String dirPath) {
  // 两边统一转绝对路径：相对路径调用时 dir.list() 返回的子项路径会带
  // 相对前缀，直接做字符串比较会把所有条目误判为隐藏段。
  final full = _norm(File(entityPath).absolute.path);
  final base = _norm(Directory(dirPath).absolute.path);
  final rel = full.toLowerCase().startsWith(base.toLowerCase())
      ? full.substring(base.length)
      : full;
  for (final seg in rel.split('/')) {
    if (seg.isEmpty) continue;
    if (seg.startsWith('.') &&
        !_kAllowedHiddenSegments.contains(seg.toLowerCase())) {
      return true;
    }
  }
  return false;
}

/// 扫描 [dirPath] 里的 mod jar。
///
/// 用异步流式遍历，避免大文件夹卡住 UI；默认递归（部分启动器会把 mod 放在
/// 版本子目录里）。跳过：非 `.jar` 文件、PCL 禁用文件（`.jar.disabled` 及
/// 同名避让的 `.jar.disabled.N`）、隐藏目录、以及已是汉化输出的
/// `*_zh_cn.jar`（避免二次汉化）。
/// 目录不存在或读取被拒时返回已收集到的部分，不抛异常。
Future<JarCollectResult> collectJarsFromDir(
  String dirPath, {
  bool recursive = true,
  int maxEntries = 20000,
}) async {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return const JarCollectResult(jars: []);

  final found = <String>{};
  var skippedLocalized = 0;
  var skippedDisabled = 0;
  var scanned = 0;
  var truncated = false;
  try {
    await for (final entity in dir.list(
      recursive: recursive,
      followLinks: false,
    )) {
      scanned++;
      if (scanned > maxEntries) {
        truncated = true;
        break;
      }
      if (entity is! File) continue;
      final path = entity.path;
      if (_hasHiddenSegment(path, dirPath)) continue;
      final name = _norm(path).split('/').last.toLowerCase();
      if (isDisabledModFileName(name)) {
        skippedDisabled++;
        continue;
      }
      if (!name.endsWith('.jar')) continue;
      if (name.endsWith('_zh_cn.jar')) {
        skippedLocalized++;
        continue;
      }
      found.add(path);
    }
  } catch (_) {
    // 权限不足 / 目录扫描中途被删除：返回已收集到的部分
  }
  final sorted = found.toList()..sort();
  return JarCollectResult(
    jars: sorted,
    skippedLocalized: skippedLocalized,
    skippedDisabled: skippedDisabled,
    scanned: scanned,
    truncated: truncated,
  );
}
