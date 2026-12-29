part of 'selfcontained_modpack.dart';

/// 游戏根的来源，写进日志/提示，便于用户理解这次是"复制"还是"下载"。
enum GameRootSource { bundled, copied, downloaded, reused }

/// 整合包解析出的依赖需求。
class PackRequirement {
  final String name;
  final String mcVersion;
  final String loader; // forge / neoforge / fabric / quilt / vanilla
  final String loaderVersion;
  final bool bundled; // zip 内是否自带可启动的 versions 树

  /// PCL/HMCL 完整包：无 modrinth/manifest 清单，版本信息在
  /// `.minecraft/versions/*/*.json` 里，客户端文件也在 `.minecraft/` 下。
  final bool fullPack;

  const PackRequirement({
    required this.name,
    required this.mcVersion,
    required this.loader,
    required this.loaderVersion,
    required this.bundled,
    this.fullPack = false,
  });
}

/// 自包含安装结果。
class SelfContainedResult {
  final int fileCount;
  final String name;
  final String targetDir;
  final GameRootSource source;

  const SelfContainedResult({
    required this.fileCount,
    required this.name,
    required this.targetDir,
    required this.source,
  });
}

/// 阶段汇报：[stage] 是大阶段名，[done]/[total] 为该阶段内进度。
typedef StageReporter = void Function(
  String stage,
  int done,
  int total,
  String message,
);

/// 把内层子阶段（版本描述 / 客户端 / 依赖库 / 资源文件…）折算成外层阶段
/// 的一条进度。
///
/// 以前外层「游戏本体」只在开始时报一次 0/1，真正进度全在内层条目上，
/// 于是外层永远 0%、静止计时一路涨，看起来像卡死。这里按已出现的子阶段
/// 取平均，外层进度条跟着动，内层明细仍然照常显示。
class StageAggregator {
  StageAggregator(this._emit, this.outer, {this.label = ''});

  final void Function(String stage, int done, int total, String msg) _emit;
  final String outer;
  final String label;
  final Map<String, double> _ratios = {};

  /// 喂一个子阶段进度。[inner] 相同则覆盖，不同则增加分母。
  void feed(String inner, int done, int total, String msg) {
    _ratios[inner] = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
    final avg = _ratios.isEmpty
        ? 0.0
        : _ratios.values.fold(0.0, (a, b) => a + b) / _ratios.length;
    _emit(
      outer,
      (avg * 100).round().clamp(0, 100),
      100,
      label.isEmpty ? msg : '$label：$msg',
    );
  }

  void complete(String msg) => _emit(outer, 100, 100, msg);
}

String _baseName(String p) =>
    p.split(RegExp(r'[\\/]')).last.replaceAll(r'\', '');

/// 把包名转成安全文件夹名：去掉非法字符，空则用 modpack。
String safePackFolderName(String name) {
  final cleaned = name
      .replaceAll(RegExp(r'[<>:"|?*\\/]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final result = cleaned.isEmpty ? 'modpack' : cleaned;
  // Windows 保留名与结尾的 dot/space 都会让目录创建失败。
  final reserved = RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  );
  return reserved.hasMatch(result) ? '_$result' : result;
}

/// 安装根选错时抛的异常：`toString()` 直接是中文提示，UI 不必再剥
/// `Exception: ` 前缀。
class InstallRootException implements Exception {
  final String message;
  const InstallRootException(this.message);

  @override
  String toString() => message;
}

/// 检查玩家给的「整合包安装根」是否选错层级。
///
/// 安装目标是 `<installRoot>/<包名>/`，所以 [installRoot] 必须是**放包的父目录**
/// （`<.minecraft>/versions`、某个磁盘目录都行）。两种常见的选错：
/// - 选成了某个版本目录 `versions/<id>`（同目录有同名 json）→ 会装出
///   `versions/<id>/<包名>` 这种三层残骸，PCL 和本程序都认不出来；
/// - 选成了某个整合包包根（内部还有一层 `versions/<id>/<id>.json`）→ 包中套包。
///
/// 返回中文提示；没问题返回 null。
String? installRootProblem(String installRoot) {
  final root = installRoot.trim();
  if (root.isEmpty) return '整合包安装目录不能为空';
  final sep = Platform.pathSeparator;
  final parts = root
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;
  final name = parts.last;
  // 版本目录：同名 json 就在旁边。
  if (File('$root$sep$name.json').existsSync()) {
    return '「$root」本身是一个游戏版本目录，整合包会装进它里面，'
        '变成 versions/<版本>/<包名> 的三层结构。请把安装目录改成它的上一级。';
  }
  // 整合包包根：内部再嵌一层 versions/<id>/<id>.json。
  try {
    final nested = Directory('$root$sep''versions');
    if (nested.existsSync()) {
      for (final e in nested.listSync()) {
        if (e is! Directory) continue;
        final id = e.path.split(sep).last;
        if (File('${e.path}$sep$id.json').existsSync()) {
          return '「$root」已经是某个整合包的根目录，不能在里面再装一个包。'
              '请把安装目录改成它的上一级。';
        }
      }
    }
  } catch (_) {
    // 读不到就交给后续流程，别因探测失败挡住安装。
  }
  return null;
}
