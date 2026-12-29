// 解包流水线、后台 isolate、重试与工作目录路径
// part of 同一 library：共享 modpack.dart 的 import 与私有符号，行为不变。
part of 'modpack.dart';

/// 解包统计
class UnpackStats {
  int files = 0;
  int overrides = 0;
  int errors = 0;
}

/// 把整合包展开成一个「可直接游玩的目录」。
/// 返回 (ok, msg, stats)。
(ModpackInfoUnpack?, String, UnpackStats) unpackModpack(
  String path,
  String outDir, {
  void Function(int done, int total, String phase)? progressCb,
}) {
  final stats = UnpackStats();
  if (!File(path).existsSync() && !Directory(path).existsSync()) {
    return (null, '路径不存在', stats);
  }
  Directory(outDir).createSync(recursive: true);

  // 目录：整体复制（跳过 SKIP_DIRS）
  if (Directory(path).existsSync()) {
    final ok = _copyDir(path, outDir, stats);
    final msg =
        '已复制目录：${stats.files} 个文件'
        '${stats.errors > 0 ? '（${stats.errors} 个文件复制失败，详见日志）' : ''}';
    return (
      ModpackInfoUnpack(ok: ok, files: stats.files, overrides: stats.overrides),
      msg,
      stats,
    );
  }

  // zip / mrpack：流式解压。整包 readAsBytesSync + decodeBytes 会把大整合包
  // 整体载入内存并再复制一份，几百 MB 时极易失败；InputFileStream 按需读取。
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final archive = decodeZipTolerant(input);
    final total = archive.files.length;
    var i = 0;
    for (final item in archive.files) {
      if (item.isFile) {
        final target = safeModpackTarget(outDir, item.name);
        if (target != null) {
          try {
            final data = item.content;
            File(target).parent.createSync(recursive: true);
            File(target).writeAsBytesSync(data);
            stats.files++;
          } catch (_) {
            stats.errors++;
          }
        }
      }
      i++;
      if (i % 20 == 0) progressCb?.call(i, total, '解包');
    }
  } catch (e) {
    return (null, '解压失败：$e', stats);
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }

  // overrides 提升到根
  for (final od in overridesDirs) {
    final src = '$outDir${Platform.pathSeparator}$od';
    if (!Directory(src).existsSync()) continue;
    _copyDir(src, outDir, stats, isOverride: true);
    try {
      Directory(src).deleteSync(recursive: true);
    } catch (_) {}
  }

  final msg =
      '已解包：${stats.files} 个文件'
      '${stats.overrides > 0 ? '，overrides 提升 ${stats.overrides} 个' : ''}'
      '${stats.errors > 0 ? '（${stats.errors} 个文件复制失败，详见日志）' : ''}';
  return (
    ModpackInfoUnpack(ok: true, files: stats.files, overrides: stats.overrides),
    msg,
    stats,
  );
}

/// 在后台 isolate 里解包，避免 1~2 GB 完整包的同步解压卡死 UI（白屏）。
/// 闭包必须放在顶层函数里，否则 Isolate.run 序列化时会捕获调用方的 this。
/// 进度回传在 isolate 场景下不便实现，调用方改用阶段式提示；解包完成后
/// 一次性刷新进度即可。
Future<(ModpackInfoUnpack?, String, UnpackStats)> unpackModpackInIsolate(
  String path,
  String outDir,
) => Isolate.run(() => unpackModpack(path, outDir));

/// 带 PCL 同款 5 次重试的解包（在 isolate 内执行，主线程不卡）。
/// 文件被占用 / 临时 IO 失败时按 2s×次数 递增等待后重试；
/// [onRetry] 供 UI 显示「第 N 次重试」。
Future<(ModpackInfoUnpack?, String, UnpackStats)> unpackModpackWithRetry(
  String path,
  String outDir, {
  void Function(int attempt, Object? error)? onRetry,
}) =>
    retryUnpack<(ModpackInfoUnpack?, String, UnpackStats)>(
      action: (a) => unpackModpackInIsolate(path, outDir),
      succeeded: (r) => !r.$2.startsWith('解压失败') && r.$2.isNotEmpty,
      onRetry: onRetry,
    );

/// 「放入即一键汉化」流水线使用的自动解包目录。
///
/// 固定放在数据目录下的 `modpack_work/<包名>`，不弹目录选择框。同名目录
/// 复用（上次汉化的产物还在），换包时按包名区分互不覆盖。
String modpackWorkDir(String dataDir, String packName) {
  var safe = packName.trim();
  if (safe.isEmpty) safe = 'modpack';
  // 只保留文件系统安全字符，避免包名里的 / \ : * 等造成乱目录。
  safe = safe.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
  if (safe.length > 80) safe = safe.substring(0, 80);
  return '$dataDir${Platform.pathSeparator}modpack_work'
      '${Platform.pathSeparator}$safe';
}

/// 目录里是否已经有解包内容（用于判定「仅补下」能否复用旧工作目录）。
///
/// 只探测几个标志性路径，不遍历整棵树：几百 MB 的包全量 listSync 本身
/// 就是一次多余的全盘扫描。命中任一即认为解包过。
bool isUnpackedWorkDir(String dir) {
  if (!Directory(dir).existsSync()) return false;
  const probes = <String>[
    'mods',
    'config',
    'manifest.json',
    'modrinth.index.json',
    'minecraftinstance.json',
  ];
  final sep = Platform.pathSeparator;
  for (final name in probes) {
    final path = '$dir$sep$name';
    if (File(path).existsSync() || Directory(path).existsSync()) return true;
  }
  return false;
}

/// 「仅补下」是否可以复用已有工作目录，从而跳过「删目录 + 重新解包」。
///
/// 补下是增量语义：复用后只下缺失的依赖与 Mod。完整一键汉化（fetchOnly=false）
/// 必须清空重解包，避免上一轮汉化产物 / 中间文件混进新包。
bool canReuseWorkDirForFetch({required bool fetchOnly, String? unpackDir}) =>
    fetchOnly && unpackDir != null && isUnpackedWorkDir(unpackDir);

/// 汉化后整合包的默认输出路径（与原始包同目录，名字加 `_汉化`）。
///
/// 用户不必再手选保存位置；重打包产物直接可用于「安装整合包」。
/// 保持原格式：mrpack 仍出 mrpack，普通 zip / CurseForge / 目录都出 zip。
String modpackLocalizedOutputPath(String packPath, ModpackKind kind) {
  final ext = kind == ModpackKind.mrpack ? 'mrpack' : 'zip';
  final dir = File(packPath).parent.path;
  var stem = packPath
      .split(RegExp(r'[\\/]'))
      .last
      .replaceFirst(RegExp(r'\.(mrpack|zip)$', caseSensitive: false), '');
  if (stem.isEmpty) stem = 'modpack';
  return '$dir${Platform.pathSeparator}${stem}_汉化.$ext';
}

/// 「按配置补充成完整包」的默认输出路径：与原包同目录，名字加 `_完整包`。
///
/// 统一出 `.zip`（不是 mrpack）：完整包含全部实际文件（mods / config /
/// assets 等），导入任何启动器都不需要再联网下载。
String modpackCompletePackPath(String packPath) {
  final dir = File(packPath).parent.path;
  var stem = packPath
      .split(RegExp(r'[\\/]'))
      .last
      .replaceFirst(RegExp(r'\.(mrpack|zip)$', caseSensitive: false), '');
  if (stem.isEmpty) stem = 'modpack';
  return '$dir${Platform.pathSeparator}${stem}_完整包.zip';
}

/// 完整包落盘路径：优先源包同目录；只读卷 / 网盘挂载点不可写时退回数据目录。
///
/// [fallbackDir] 传数据目录（`cfg.dataDir`），回退到 `modpack_work/<文件名>`。
String modpackCompletePackOutputPath(
  String packPath, {
  String? fallbackDir,
}) {
  final primary = modpackCompletePackPath(packPath);
  if (isWritableDir(File(primary).parent.path)) return primary;
  final fb = (fallbackDir ?? '').trim();
  if (fb.isEmpty) return primary;
  final name = primary.split(RegExp(r'[\\/]')).last;
  return '$fb${Platform.pathSeparator}modpack_work'
      '${Platform.pathSeparator}$name';
}

/// 已有完整包是否仍然对得上工作目录内容（据此避免每次重打 GB 级包）。
///
/// 判据：工作目录里没有比完整包更新的文件。补下过新 Mod、改过 config 都会
/// 让某个文件变新，此时返回 false 要求重打；完整包缺失或为空也返回 false。
bool isCompletePackUpToDate(String completePath, String workDir) {
  final f = File(completePath);
  if (!f.existsSync()) return false;
  try {
    if (f.lengthSync() == 0) return false;
  } catch (_) {
    return false;
  }
  final packedAt = f.lastModifiedSync();
  try {
    for (final ent in Directory(workDir).listSync(recursive: true)) {
      if (ent is File && ent.lastModifiedSync().isAfter(packedAt)) return false;
    }
  } catch (_) {
    return false;
  }
  return true;
}

/// 汉化失败「留存完整包」时该写到哪个路径；返回 null 表示就用默认路径。
///
/// 为什么不能直接看当前 `_completePackPath`：连续失败两次时，第一次已经把
/// 它改成了 `<默认>_补下留存.zip`，第二次若按「当前不是留存包才另存」判断，
/// 就会退回默认路径**覆盖掉用户手动生成的那份**，随后汉化成功又被
/// 「成功只留汉化包」删掉。所以判据必须落在默认路径上，而不是当前路径。
///
/// - 默认路径不存在 → 直接写默认路径（这份本身就是我们留的）。
/// - 默认路径存在且已标记为留存产物（`currentIsRetention` 且路径相同）
///   → 仍是我们的文件，覆盖它。
/// - 其余情况 → 默认路径归用户，另存 `_补下留存.zip`，绝不覆盖。
String? completePackRetentionPath({
  required String defaultPath,
  required bool currentIsRetention,
  String? currentPath,
}) {
  final f = File(defaultPath);
  if (!f.existsSync()) return null;
  if (currentIsRetention && currentPath == defaultPath) return null;
  return defaultPath.replaceFirst(
    RegExp(r'\.zip$', caseSensitive: false),
    '_补下留存.zip',
  );
}

bool _copyDir(
  String srcRoot,
  String dstRoot,
  UnpackStats stats, {
  bool isOverride = false,
}) {
  var okAll = true;
  for (final ent in Directory(srcRoot).listSync(recursive: true)) {
    if (ent is File) {
      final rel = ent.path.substring(srcRoot.length);
      if (isOverride) {
        stats.overrides++;
      } else {
        stats.files++;
      }
      try {
        final target = dstRoot + rel;
        File(target).parent.createSync(recursive: true);
        ent.copySync(target);
      } catch (_) {
        stats.errors++;
        okAll = false;
      }
    }
  }
  return okAll;
}

/// 解包统计对象（ok 标记）
class ModpackInfoUnpack {
  final bool ok;
  final int files;
  final int overrides;
  ModpackInfoUnpack({
    required this.ok,
    required this.files,
    required this.overrides,
  });
}

