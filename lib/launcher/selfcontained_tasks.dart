part of 'selfcontained_modpack.dart';

/// 在后台 isolate 读包需求：1~2 GB 完整包的中央目录解析耗时较长，
/// 同步执行会卡住安装页主线程。Isolate.run 只接受单个参数，用 Record 打包。
Future<PackRequirement> readPackRequirementInIsolate(
  String archivePath,
) =>
    Isolate.run(() => readPackRequirement(archivePath));

/// 在后台 isolate 解压整合包自带的游戏根，避免同步解压 1~2 GB 卡死 UI。
Future<int> extractBundledGameRootInIsolate(
  String archivePath,
  String dst,
) =>
    Isolate.run(() => extractBundledGameRoot(archivePath, dst));

/// 在后台 isolate 解压完整包的 mods/config/资源包等客户端文件。
Future<int> installFullPackClientFilesInIsolate(
  String archivePath,
  String dst,
) =>
    Isolate.run(() => installFullPackClientFiles(archivePath, dst));

/// 在后台 isolate 复制「MC 版本 + 加载器完全相同」的整个实例。
///
/// `versions/` + `libraries/` + `assets/` 动辄 3600+ 个文件、400~600 MB，
/// 同步 readAsBytesSync + writeAsBytesSync 会把主线程占满好几分钟
/// （实测「必要依赖」阶段 8 分钟无日志、界面完全无响应）。
Future<int> copyGameRootInIsolate(
  String src,
  String dst,
  String instanceId,
) =>
    Isolate.run(() => copyGameRoot(src, dst, instanceId));

/// 在后台 isolate 复制原版共享资源（libraries / assets / `versions/<mc>`）。
///
/// 同 [copyGameRootInIsolate]：几千个文件同步复制必须离开 UI 线程，
/// 否则「整合包安装」与「一键汉化」在复用本地版本时都会假死。
Future<int> copySharedVanillaRootInIsolate(
  String src,
  String dst,
  String mcVersion,
) =>
    Isolate.run(() => copySharedVanillaRoot(src, dst, mcVersion));

/// 带 PCL 同款 5 次重试的游戏根解压：文件被占用时递增等待后重试。
/// 写出的文件数 > 0 视为成功（空包也允许，由调用方后续校验 launchable）。
Future<int> extractBundledGameRootWithRetry(
  String archivePath,
  String dst, {
  void Function(int attempt, Object? error)? onRetry,
}) =>
    retryUnpack<int>(
      action: (a) => extractBundledGameRootInIsolate(archivePath, dst),
      succeeded: (n) => n >= 0,
      onRetry: onRetry,
    );

/// 完整包版本 json 的 `assets` 字段留空时，用包内 `assets/indexes` 的实际
/// 索引文件把字段补上，返回补写的版本数。
///
/// PCL/HMCL 完整包常把 `"assets"` 留空（甚至没有该字段），但 `assets/indexes`
/// 里其实有 `5.json` / `17.json` / `1.12.json`。不补的话实例体检会判
/// `hasAssetIndex=false`，安装流程误以为自带环境不完整，又走联网下载原版分支，
/// 启动时也会按 id 猜错索引（如把 1.20.1 猜成 `1.20`）。
int normalizeBundledAssetIndexes(String root) {
  final sep = Platform.pathSeparator;
  final versionsDir = Directory('$root${sep}versions');
  if (!versionsDir.existsSync()) return 0;
  final indexesDir = Directory('$root${sep}assets${sep}indexes');
  final indexIds = <String>{};
  if (indexesDir.existsSync()) {
    try {
      for (final e in indexesDir.listSync()) {
        if (e is! File) continue;
        final name = e.path.split(sep).last;
        if (!name.toLowerCase().endsWith('.json')) continue;
        indexIds.add(name.substring(0, name.length - 5));
      }
    } catch (_) {}
  }
  if (indexIds.isEmpty) return 0;

  var fixed = 0;
  List<FileSystemEntity> entries;
  try {
    entries = versionsDir.listSync();
  } catch (_) {
    return 0;
  }
  for (final entry in entries) {
    if (entry is! Directory) continue;
    final id = entry.path.split(sep).last;
    final jsonFile = File('${entry.path}$sep$id.json');
    if (!jsonFile.existsSync()) continue;
    Map<String, dynamic> json;
    try {
      final raw = jsonDecode(jsonFile.readAsStringSync());
      if (raw is! Map) continue;
      json = Map<String, dynamic>.from(raw);
    } catch (_) {
      continue;
    }
    final current = '${json['assets'] ?? ''}'.trim();
    if (current.isNotEmpty && indexIds.contains(current)) continue;

    var pick = '';
    // 1) 版本 json 自带 assetIndex.id 时优先用它。
    final ai = json['assetIndex'];
    if (ai is Map) {
      final aid = '${ai['id'] ?? ''}'.trim();
      if (aid.isNotEmpty && indexIds.contains(aid)) pick = aid;
    }
    // 2) 子版本（如 Forge）可继承父版本（原版 json）的 assets。
    if (pick.isEmpty) {
      final inh = '${json['inheritsFrom'] ?? ''}'.trim();
      if (inh.isNotEmpty && inh != id) {
        try {
          final parentFile = File('$root${sep}versions$sep$inh$sep$inh.json');
          if (parentFile.existsSync()) {
            final parent = jsonDecode(parentFile.readAsStringSync());
            if (parent is Map) {
              var pa = '${parent['assets'] ?? ''}'.trim();
              if (pa.isEmpty && parent['assetIndex'] is Map) {
                pa = '${(parent['assetIndex'] as Map)['id'] ?? ''}'.trim();
              }
              if (pa.isNotEmpty && indexIds.contains(pa)) pick = pa;
            }
          }
        } catch (_) {}
      }
    }
    // 3) 包内只有一个索引文件时，直接用它。
    if (pick.isEmpty && indexIds.length == 1) pick = indexIds.first;
    if (pick.isEmpty) continue;

    json['assets'] = pick;
    try {
      jsonFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));
      fixed++;
    } catch (_) {
      // 单文件被占用 / 无权限：跳过，后续流程仍会走兜底。
    }
  }
  return fixed;
}

/// 带 PCL 同款 5 次重试的完整包客户端文件解压。
Future<int> installFullPackClientFilesWithRetry(
  String archivePath,
  String dst, {
  void Function(int attempt, Object? error)? onRetry,
}) =>
    retryUnpack<int>(
      action: (a) => installFullPackClientFilesInIsolate(archivePath, dst),
      succeeded: (n) => n >= 0,
      onRetry: onRetry,
    );
