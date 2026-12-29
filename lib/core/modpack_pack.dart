// 重新打包、CF 清单裁剪与发布排除规则
// part of 同一 library：共享 modpack.dart 的 import 与私有符号，行为不变。
part of 'modpack.dart';

/// 打包时比较路径用：统一分隔符 + Windows 下忽略大小写。
String _normPath(String p) {
  var s = p.replaceAll('\\', '/');
  while (s.endsWith('/') && s.length > 1) {
    s = s.substring(0, s.length - 1);
  }
  return Platform.isWindows ? s.toLowerCase() : s;
}

/// 把目录重新打包成可导入启动器的整合包。
/// 返回 (ok, msg, outPath)。
///
/// [progressCb] 用于向 UI 报告打包进度：(已完成文件数, 总文件数, 阶段名)。
///
/// 内存策略（重要）：用 [ZipFileEncoder] 的流式模式逐个把文件「从磁盘读进
/// 压缩流、立刻写出」，全程只保留单个条目的缓冲（约几 MB）；不再像旧实现
/// 那样把每个文件读成 `ArchiveFile` 攒在内存里再一次性 `encode()`——
/// 1.2 GB 的整合包在旧实现下峰值要吃 2.5 GB 以上（输入 1.2 G + 输出 1.1 G），
/// 机器内存紧张时进程会被系统直接杀掉，表现为「汉化到最后一步突然闪退」。
/// 现在峰值与包体大小无关。
///
/// 先写 `<outPath>.part`，成功后原子改名；失败即删临时文件，不会留下半个
/// 1 GB 的残包，也不会破坏上一次的成品。
/// 把工作目录打包成整合包。
///
/// [kind] 决定包内结构，三种形态对应三类消费者：
///
/// - `mrpack`：Modrinth 规范。文件落在 `overrides/`，索引写
///   `modrinth.index.json`。HMCL / PCL / PrismLauncher / Modrinth App
///   四方的 mrpack 安装器**只**解压 `overrides/` 与 `client-overrides/`，
///   放在根目录的文件它们看不到。
/// - `curseforge`：CurseForge 规范。文件同样落在 `overrides/`
///   ——CF 官方要求「manifest.json 里 `overrides` 字段声明的目录必须存在，
///   内容放在该目录下」。第三方启动器（PrismLauncher / CF 客户端 / HMCL
///   的 CurseModpackProvider）只从 `overrides/` 提取，摊在根目录等于
///   什么都装不上。
/// - `zip`：扁平根目录。用于「完整包」——它没有清单文件，是给
///   PCL「解压即用」准备的形态，不走任何规范。

/// CF 清单裁剪结果：重写后的 manifest.json 字节 + 被剔除的条目数。
class CfManifestPruneResult {
  final List<int> bytes;
  final int removed;
  final int kept;

  const CfManifestPruneResult(this.bytes, this.removed, this.kept);
}

/// 剔除 CF manifest.json 里「包内已有同名文件」的 files[] 条目。
///
/// 背景（详见 [packModpack] 里 kind == 'curseforge' 分支的注释）：
/// CF 清单的 files[] 指向 CDN 上的**原版** Mod，而汉化包 `overrides/mods/`
/// 里是**汉化版** jar，两者文件名完全相同。第三方启动器装包时先按 files[]
/// 联网下载原版，再解 overrides/，谁最后写谁赢 —— PCL 会用 hash 校验判定
/// 「本地文件不是这个 Mod」从而**覆盖掉汉化版**，汉化成果直接归零。
///
/// 修法：包内已有同名文件的条目从 files[] 移除，第三方便只解压 overrides/
/// 不再下载原版；包内确实没有的条目保留在清单里，由第三方照常下载补齐。
///
/// [cfFileNames] 是 `projectID:fileID → 真实文件名` 的映射，来自
/// [CfLinkCache.knownFileNames]。CF 清单本身只有数字 ID，没有文件名，
/// 拿不到映射时**不动清单**（宁可不改，也不能错删导致第三方少装 Mod）。
///
/// 返回 null 表示「无需处理」（清单不存在 / 不是 CF 包 / 无从判断），
/// 调用方应保持原样。
///
/// 裁剪结果**同时写回工作目录的 manifest.json** —— 打包时清单从目录读取，
/// 不写回的话包里仍是旧清单，裁剪等于没做。
CfManifestPruneResult? pruneCfManifestFiles(
  String root,
  Map<String, String> cfFileNames,
) {
  if (cfFileNames.isEmpty) return null;
  final manifestPath = '$root${Platform.pathSeparator}$cfManifest';
  final file = File(manifestPath);
  if (!file.existsSync()) return null;

  Map<String, dynamic> manifest;
  try {
    final decoded = jsonDecode(utf8.decode(file.readAsBytesSync()));
    if (decoded is! Map) return null;
    manifest = decoded.map((k, v) => MapEntry('$k', v));
  } catch (_) {
    return null;
  }

  final rawFiles = manifest['files'];
  if (rawFiles is! List || rawFiles.isEmpty) return null;

  // 收集包内已有的文件名（mods / resourcepacks / shaderpacks 都可能命中
  // CF 清单里的条目 —— CF 清单里资源包、光影包与 Mod 混在一起）。
  final present = <String>{};
  for (final sub in const ['mods', 'resourcepacks', 'shaderpacks']) {
    final dir = Directory('$root${Platform.pathSeparator}$sub');
    if (!dir.existsSync()) continue;
    try {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        present.add(e.path.split(RegExp(r'[\\/]')).last.toLowerCase());
      }
    } catch (_) {}
  }
  if (present.isEmpty) return null;

  final kept = <dynamic>[];
  var removed = 0;
  for (final entry in rawFiles) {
    if (entry is! Map) {
      kept.add(entry);
      continue;
    }
    final pid = (entry['projectID'] as num?)?.toInt() ??
        int.tryParse('${entry['projectID'] ?? ''}');
    final fid = (entry['fileID'] as num?)?.toInt() ??
        int.tryParse('${entry['fileID'] ?? ''}');
    final name = (pid != null && fid != null)
        ? (cfFileNames['$pid:$fid'] ?? '').trim()
        : '';
    if (name.isNotEmpty && present.contains(name.toLowerCase())) {
      removed++;
      continue;
    }
    kept.add(entry);
  }

  if (removed == 0) return null;

  manifest['files'] = kept;
  final bytes = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(manifest),
  );
  // 写回工作目录：打包时清单从目录读取，不写回等于没裁。
  try {
    file.writeAsBytesSync(bytes);
  } catch (_) {}
  return CfManifestPruneResult(bytes, removed, kept.length);
}

/// 打包分享包时跳过的**顶层目录名**（小写）。
///
/// 口径与完整包导出 [kFullPackExcludedDirs] 一致（日志、崩溃报告、截图、
/// 账号缓存、下载缓存等），另加 `saves`：玩家的存档不属于整合包内容，
/// 分享出去既侵权也泄隐私。
///
/// 只在**顶层**判定：这些目录都挂在游戏根下，若在所有层级生效，
/// `config/<mod>/local/` 这类正常目录会被误伤。
bool isPackPublishExcludedDir(String name) {
  final n = name.toLowerCase();
  return kFullPackExcludedDirs.contains(n) || n == 'saves';
}

/// 打包分享包时跳过的**文件名**（小写），在任意层级生效。
///
/// 与 [isExcludedFullPackFile] 同口径（账号凭据、服务器列表、玩家缓存、
/// `matches.log` 等），再加汉化流水线自己的中间产物：
/// - `*.bak`：手册 / 任务书 / 脚本汉化前的原文件备份；
/// - `*.disabled`：光影语言文件 / 任务书改写前的禁用备份（**仅 mods 之外**，见下）；
/// - `*.tmp_ds`：jar 原地改写的临时件（正常流程会 rename 掉，失败才残留）。
///
/// 这些后缀加载器一律不读，留在包里不影响运行，只是让接收方多出成百上千
/// 个无用文件、体积虚高。
///
/// **例外：`mods/` 下的 `*.jar.disabled` 不跳过。** 那不是流水线产物，而是
/// 整合包作者 / 玩家**刻意禁用**某个 Mod 的状态（PCL、HMCL 都认这个后缀）。
/// 汉化流水线的备份是 `xxx.snbt.disabled`（config）、`xxx.zip.disabled`
/// （shaderpacks），都不在 mods 下；而 jar 汉化的原版备份虽然也叫
/// `xxx.jar.disabled`，但它与「刻意禁用」同名、同目录，无法区分。
///
/// 权衡：宁可多带一个备份文件，也不能把「作者禁用的 Mod」静默丢掉——
/// 实测 TheFool 的 `mods/I18nUpdateMod-3.6.2-all.jar.disabled` 就是这样
/// 在重打包时消失，装出来的包比原包少一个文件。
///
/// [packRelPath] 传该文件在包内的相对路径（`/` 分隔）用于判断所在目录；
/// 只传文件名时按「不在 mods 下」处理，保持旧行为，兼容既有调用。
bool isPackPublishExcludedFile(String name, {String packRelPath = ''}) {
  final n = name.toLowerCase();
  if (isExcludedFullPackFile(n)) return true;
  if (n.endsWith('.bak')) return true;
  if (n.endsWith('.disabled')) {
    // mods 目录里的禁用 Mod 原样保留；其它目录的 .disabled 仍是流水线备份。
    final rel = packRelPath.toLowerCase().replaceAll('\\', '/');
    final dir = rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
    if (dir == 'mods' || dir.endsWith('/mods')) return false;
    return true;
  }
  if (n.endsWith('.tmp_ds')) return true;
  return false;
}

Future<(String?, String)> packModpack(
  String root,
  String outPath, {
  String kind = 'mrpack',
  Map<String, dynamic>? index,
  Map<String, String> cfFileNames = const {},
  void Function(int done, int total, String phase)? progressCb,
}) async {
  final idxBytes = <int>[];
  if (kind == 'mrpack') {
    var idx = index;
    if (idx == null) {
      final p = '$root${Platform.pathSeparator}$mrpackIndex';
      idx = File(p).existsSync() ? _readJsonFile(p) : null;
    }
    idx ??= {
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': '1.0.0',
      'name': root.split(RegExp(r'[\\/]')).last,
      'files': <dynamic>[],
      'dependencies': <String, dynamic>{},
    };
    final (idx2, _, _) = updateMrpackIndex(root, idx);
    final data = jsonEncode(idx2);
    idxBytes.addAll(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(jsonDecode(data))),
    );
    // 同步写回目录
    try {
      File('$root${Platform.pathSeparator}$mrpackIndex')
          .writeAsBytesSync(idxBytes);
    } catch (_) {}
  } else if (kind == 'curseforge') {
    // CF 格式：汉化包自带的是**汉化版** Mod，而 manifest.json 的 files[]
    // 指向 CurseForge CDN 上的**原版** Mod（projectID/fileID）。
    //
    // 第三方启动器（PrismLauncher / CF 客户端 / HMCL / PCL）装包时都会
    // 先按 files[] 联网下载原版 Mod，再解 overrides/。汉化 jar 与原版 jar
    // **文件名完全相同**（汉化是原地改写 jar，不改名），于是：
    //   · PCL   —— 下载前用 FileChecker 校验 hash，汉化版对不上原版 hash
    //               → 判定「本地不是这个文件」→ 重新下载并**覆盖**汉化版；
    //   · HMCL  —— CurseCompletionTask 先下载原版，ModpackInstallTask 再用
    //               setReplaceExistentFile(true) 覆盖解压 overrides/ → 汉化版赢；
    //   · 顺序随实现而变，谁最后写谁赢 —— 结果不确定。
    //
    // 实测 DeceasedCraft_Beta：317 条 files[] 里 316 条的 fileName 与包内
    // 汉化版 jar 完全同名，只有 1 条（Corgilib）包内确实没有。
    //
    // 修法：把**包内已存在同名文件**的 files[] 条目剔除，让第三方只解压
    // overrides/，不再下载原版。包内没有的条目保留在清单里，第三方照常
    // 下载补齐 —— 这样既保住汉化成果，又不丢 Mod。
    //
    // 剔除依据是 fileName：CF 清单只有数字 ID，文件名要从 CfLinkCache
    // （汉化时解析过直链，缓存里带真实文件名）取。
    final pruned = pruneCfManifestFiles(root, cfFileNames);
    if (pruned != null) {
      try {
        File('$root${Platform.pathSeparator}$cfManifest')
            .writeAsBytesSync(pruned.bytes);
      } catch (_) {}
    }
  }
  var errors = 0;
  var skipped = 0;
  final outFile = File(outPath);
  // 先写 .part，成功后再改名；中途失败不会留下半个大包。
  final tmpPath = '$outPath.part';
  final tmpFile = File(tmpPath);
  final tmpAbs = _normPath(tmpPath);
  final outAbs = _normPath(outPath);
  ZipFileEncoder? encoder;
  var closed = false;
  try {
    outFile.parent.createSync(recursive: true);
    // 上次异常退出的残包先清掉，避免磁盘上留垃圾。
    if (tmpFile.existsSync()) {
      try {
        tmpFile.deleteSync();
      } catch (_) {}
    }
    final enc = ZipFileEncoder();
    encoder = enc;
    enc.create(tmpPath);
    if (idxBytes.isNotEmpty) {
      enc.addArchiveFile(ArchiveFile(mrpackIndex, idxBytes.length, idxBytes));
    }
    // 先把文件列表列出来（只存路径，不读内容）以便算总数与进度；
    // 中间产物与隐私文件在这一步就剔掉，不参与压缩、也不计入总数。
    final files = <File>[];
    for (final f in Directory(root).listSync(recursive: true).whereType<File>()) {
      final rel = f.path
          .substring(root.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), '');
      if (kind == 'mrpack' && rel == mrpackIndex) continue;
      // 输出文件若正好落在待打包目录里，必须跳过，否则会把自己打进去
      // （旧实现同样有这个问题，只是没人踩到）。
      final abs = _normPath(f.path);
      if (abs == outAbs || abs == tmpAbs) continue;
      final segs = rel.split('/');
      if (segs.length > 1 && isPackPublishExcludedDir(segs.first)) {
        skipped++;
        continue;
      }
      if (isPackPublishExcludedFile(segs.last, packRelPath: rel)) {
        skipped++;
        continue;
      }
      // 汉化流水线改写 jar 时会把原版另存为 `xxx.jar.disabled`。若同目录还有
      // 同名的 `xxx.jar`，它就是流水线备份而不是「作者刻意禁用」（后者没有
      // 同名的活 jar），打进包会让体积凭空翻一倍、PCL/HMCL 还会多出一条假的
      // 禁用项。只跳过这种「有活体孪生」的备份。
      if (segs.last.toLowerCase().endsWith('.jar.disabled')) {
        final live = f.path.substring(0, f.path.length - '.disabled'.length);
        if (File(live).existsSync()) {
          skipped++;
          continue;
        }
      }
      files.add(f);
    }
    final total = files.length;
    progressCb?.call(
      0,
      total,
      skipped > 0 ? '收集文件（已跳过 $skipped 个中间产物）' : '收集文件',
    );
    var done = 0;
    for (final ent in files) {
      final rel = ent.path
          .substring(root.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), '');
      try {
        // mrpack 规范里，实例文件必须放在 overrides/ 下：
        // HMCL / PCL / PrismLauncher 都只解压 /overrides 与 /client-overrides，
        // 放在 zip 根目录的文件它们根本看不到 —— 装出来是空实例（只有游戏本体
        // 和加载器，Mod / config / kubejs 全丢）。而 files[] 里的条目在汉化
        // 流水线里 downloads 为空（本地文件不联网下），第三方启动器同样跳过。
        //
        // CurseForge 规范同理：manifest.json 的 `overrides` 字段声明了
        // 目录名，第三方启动器只从该目录提取内容。摊在根目录时，PrismLauncher
        // / CF 客户端 / HMCL 的 CurseModpackProvider 一个文件都取不到，
        // 装出来只有 CF 清单里的原版 Mod —— 汉化成果（config / kubejs /
        // tacz / customnpcs）全部丢失。
        //
        // 只有 kind == 'zip'（完整包）保持扁平根目录：它没有清单文件，
        // 是给 PCL「解压即用」准备的形态，不走任何规范。
        //
        // 清单文件（manifest.json / modlist.html / modrinth.index.json）
        // 必须留在包根目录 —— CF 与 Modrinth 都要求清单在包根，
        // 塞进 overrides/ 会被当成实例内容解压出去。
        final isRootMeta = rel == 'manifest.json' ||
            rel == 'modlist.html' ||
            rel == 'modrinth.index.json';
        String arcPath;
        if (kind == 'mrpack') {
          arcPath = isRootMeta ? rel : 'overrides/$rel';
        } else if (kind == 'curseforge') {
          arcPath = isRootMeta ? rel : 'overrides/$rel';
        } else {
          arcPath = rel;
        }
        // addFile 内部用 InputFileStream 边读边压边写，不整体载入内存。
        await enc.addFile(ent, arcPath);
      } catch (_) {
        errors++;
      }
      done++;
      progressCb?.call(done, total, '压缩归档');
      // 每个文件后都让出一次事件循环：大 JAR 单个压缩也要几百毫秒，
      // 期间 UI 不能完全冻住（否则会被系统判定「未响应」）。
      await Future<void>.delayed(Duration.zero);
    }
    await enc.close();
    closed = true;
    if (outFile.existsSync()) {
      try {
        outFile.deleteSync();
      } catch (_) {}
    }
    try {
      tmpFile.renameSync(outPath);
    } on FileSystemException {
      // 目标被占用（资源管理器预览、杀软扫描）时改名会失败。此时退化成
      // 流式复制，别让刚花几分钟压好的包白费。
      final sink = outFile.openWrite();
      try {
        await tmpFile.openRead().pipe(sink);
      } finally {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        tmpFile.deleteSync();
      } catch (_) {}
    }
  } catch (e) {
    if (encoder != null && !closed) {
      try {
        await encoder.close();
      } catch (_) {}
    }
    try {
      if (tmpFile.existsSync()) tmpFile.deleteSync();
    } catch (_) {}
    return (null, '打包失败：$e');
  }
  // 写操作后置校验：rename / 流式复制都可能被安全软件静默拦下，
  // 此时不复查就会报「已打包」而磁盘上没有可用产物。
  if (!outFile.existsSync() || outFile.lengthSync() <= 0) {
    return (
      null,
      '打包输出校验失败：$outPath 不存在或为空文件，'
          '通常是安全软件拦截写盘，请关闭文档保护后重试',
    );
  }
  return (
    outPath,
    '已打包：$outPath'
        '${skipped > 0 ? '（已跳过 $skipped 个中间产物）' : ''}'
        '${errors > 0 ? '（$errors 个文件打包失败，详见日志）' : ''}',
  );
}
