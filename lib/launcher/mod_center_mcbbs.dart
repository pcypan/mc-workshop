part of 'mod_center.dart';

/// 安装 MCBBS 整合包（`mcbbs.packmeta`，或带 `addons` 的 `manifest.json`）。
///
/// `addons[]` 是远端文件清单：条目形如 `238222:4576555`（CurseForge
/// projectID:fileID），需要联网解析直链，与 CurseForge 分支共用
/// [_resolveCfLinks]；`forge` / `game` 这类声明加载器与版本的条目不下载。
/// 包内内容（config、资源包等）在 overrides/ 或清单同级目录，直接复制。
Future<(int, String)> _installMcbbsBytes(
  List<int> bytes,
  String mcDir, {
  required String manifestEntry,
  String packPrefix = '',

  /// 已由后台 isolate 解析好的清单；为空时回退到主线程解码 [bytes]。
  Map<String, dynamic>? manifestJson,
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  CfLinkCache? linkCache,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
  List<String> reuseModRoots = const [],
  Future<void> Function()? gate,
}) async {
  final m = manifestJson ??
      _packJsonFromEntry(ZipDecoder().decodeBytes(bytes), manifestEntry);
  final manifest =
      m['manifest'] is Map ? Map<String, dynamic>.from(m['manifest'] as Map) : m;
  final name = '${manifest['name'] ?? m['name'] ?? 'modpack'}';
  final mcVersion = packManifestMcVersion(m);
  if (requireVersion &&
      mcVersion.isNotEmpty &&
      !_hasInstalledVersion(mcVersion, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft $mcVersion，请先在游戏中心安装该版本');
  }

  final addons = m['addons'];
  final pending = <(int, int)>[];
  final parseMissing = <ModpackMissingFile>[];
  final optionalMods = <String>[];
  if (addons is List) {
    for (final e in addons.whereType<Map>()) {
      final id = e['id'];
      // forge / game / fabric-loader 这些是版本与加载器声明，不是 Mod。
      if (isMcbbsLoaderOrGameAddon(id)) continue;
      final pair = parseMcbbsAddonId(id);
      if (pair == null) {
        parseMissing.add(ModpackMissingFile(
          '$id',
          '无法识别的 addons 条目（非 CurseForge 文件引用），需手动安装',
        ));
        continue;
      }
      if (e['required'] == false && !includeOptionalMods) {
        optionalMods.add('${pair.$1}:${pair.$2}');
        continue;
      }
      pending.add(pair);
    }
  }
  final files = await _resolveCfLinks(
    pending,
    cancel: cancel,
    linkCache: linkCache,
    onProgress: onProgress,
    parseMissing: parseMissing,
  );

  final sep = Platform.pathSeparator;
  final modsDir = '$mcDir${sep}mods';
  if (files.isNotEmpty && !Directory(modsDir).existsSync()) {
    Directory(modsDir).createSync(recursive: true);
  }
  final tasks = <NetFile>[];
  final localIndex = await _scanLocalModIndexInIsolate([mcDir, ...reuseModRoots]);
  final reuse = _ReuseBatch();
  var reused = 0;
  for (final f in files) {
    final fileName = f.fileName.split(RegExp(r'[\\/]')).last;
    final out = safeModpackTarget(modsDir, fileName);
    if (out == null) {
      parseMissing.add(ModpackMissingFile(fileName, '非法文件名'));
      continue;
    }
    final dec =
        _decideLocalReuse(localIndex, out, 'mods/$fileName', size: f.size);
    if (dec.kind == _ReuseDecision.exists) {
      reused++;
      continue;
    }
    NetFile buildTask() => NetFile(
          DlSources.forFile(f.url),
          out,
          checker: FileChecker(actualSize: f.size),
        );

    if (dec.kind == _ReuseDecision.copy) {
      reuse.defer(dec.src, out, () => tasks.add(buildTask()));
      continue;
    }
    tasks.add(buildTask());
  }
  reused += await reuse.flush();

  var failedCount = 0;
  var failedPaths = const <String>[];
  if (tasks.isNotEmpty) {
    final r = await _downloadPackTasks(
      tasks,
      name,
      manager: manager,
      onProgress: onProgress,
      cancel: cancel,
      gate: gate,
    );
    failedCount = r.$1;
    failedPaths = r.$2;
  }
  if (failedCount > 0) onFailures?.call(failedCount);
  final missing = <ModpackMissingFile>[
    ...parseMissing,
    for (final p in failedPaths)
      ModpackMissingFile(
        p.split(RegExp(r'[\\/]')).last,
        '所有下载源均失败或校验不通过',
      ),
  ];
  if (missing.isNotEmpty) onMissing?.call(missing);
  if (optionalMods.isNotEmpty) onOptionalMods?.call(optionalMods);

  final copied = await _copyPackContentInIsolate(
    bytes,
    mcDir,
    packPrefix,
    skipEntries: {manifestEntry},
  );
  return (tasks.length - failedCount + reused + copied, name);
}

/// 安装 MultiMC/Prism（mmc-pack.json）与 HMCL（modpack.json）整合包。
///
/// 这两种清单只描述版本与加载器，没有远端文件列表，包内 mods/config 要么
/// 在 overrides/、要么在 .minecraft/、要么直接铺在清单同级目录。整包复制
/// 即可，不再要求包里额外带一份 CurseForge / Modrinth 清单。
///
/// 解码 zip、解析清单、取实例名、逐文件写盘全部在后台 isolate；主线程只做
/// 版本校验和结果判定。
Future<(int, String)> _installContentOnlyBytes(
  List<int> bytes,
  String mcDir, {
  required ModpackKind kind,
  required String manifestEntry,
  String packPrefix = '',
  bool requireVersion = true,
  List<String> versionRoots = const [],
}) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      final m = _packJsonFromEntry(zip, manifestEntry);
      var name = '${m['name'] ?? ''}'.trim();
      var mcVersion = '';
      if (kind == ModpackKind.mmc) {
        final comps = m['components'];
        if (comps is List) {
          for (final c in comps.whereType<Map>()) {
            if ('${c['uid'] ?? ''}'.toLowerCase() == 'net.minecraft') {
              mcVersion = '${c['version'] ?? ''}'.trim();
            }
          }
        }
      } else {
        mcVersion = '${m['minecraft'] ?? m['mcVersion'] ?? m['gameVersion'] ?? ''}'
            .trim();
        if (mcVersion.isEmpty) {
          final ver = m['version'];
          final id = ver is Map ? '${ver['id'] ?? ''}' : '';
          final match = RegExp(r'\d+\.\d+(?:\.\d+)?').firstMatch(id);
          if (match != null) mcVersion = match.group(0)!;
        }
      }
      if (name.isEmpty) {
        // MultiMC 的实例名写在同级 instance.cfg 的 name= 里。
        name = _instanceCfgName(zip, packPrefix) ?? 'modpack';
      }
      final copied = _copyPackContent(
        zip,
        mcDir,
        packPrefix,
        skipEntries: {manifestEntry},
      );
      return (
        copied: copied,
        name: name,
        mcVersion: mcVersion,
        err: null,
      );
    } catch (e) {
      return (copied: 0, name: '', mcVersion: '', err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  if (requireVersion &&
      r.mcVersion.isNotEmpty &&
      !_hasInstalledVersion(r.mcVersion, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft ${r.mcVersion}，请先在游戏中心安装该版本');
  }
  if (r.copied == 0) {
    throw Exception('整合包内没有可安装的内容（mods / config / overrides 全空）');
  }
  return (r.copied, r.name);
}

/// 后台把精简包里的游戏内容复制进 [mcDir]（MCBBS 包使用）。
Future<int> _copyPackContentInIsolate(
  List<int> bytes,
  String mcDir,
  String packPrefix, {
  Set<String> skipEntries = const {},
}) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      return (
        n: _copyPackContent(zip, mcDir, packPrefix, skipEntries: skipEntries),
        err: null,
      );
    } catch (e) {
      return (n: 0, err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  return r.n;
}

/// 从 MultiMC 的 instance.cfg 里取实例名（`name=xxx` 一行）。
String? _instanceCfgName(Archive zip, String packPrefix) {
  final target = '${packPrefix}instance.cfg'.toLowerCase();
  for (final f in zip.files) {
    if (f.name.replaceAll(r'\', '/').toLowerCase() != target) continue;
    try {
      final text = utf8.decode(f.content, allowMalformed: true);
      final match =
          RegExp(r'^\s*name\s*=\s*(.+)$', multiLine: true).firstMatch(text);
      final name = match?.group(1)?.trim() ?? '';
      if (name.isNotEmpty) return name;
    } catch (_) {}
  }
  return null;
}

/// 把包内游戏内容复制进 [mcDir]。
///
/// 来源按 `overrides/` → `client-overrides/` → `.minecraft/` → 清单同级目录
/// 的顺序取第一个非空的，剥掉前缀后落盘；都不匹配时按「平铺包」处理，只
/// 认顶层已知内容目录（mods / config / kubejs…），避免把说明文档、截图之类的
/// 杂物也铺进游戏根。`versions/` `libraries/` `assets/` 由游戏本体准备流程
/// 负责，这里跳过，避免把上 GB 的文件再写一遍。
int _copyPackContent(
  Archive zip,
  String mcDir,
  String packPrefix, {
  Set<String> skipEntries = const {},
}) {
  final p = packPrefix.toLowerCase();
  final candidates = <String>[
    '${p}overrides/',
    '${p}client-overrides/',
    '$p.minecraft/',
    p,
  ];
  var chosen = '';
  for (final c in candidates) {
    if (c.isEmpty) continue;
    final has = zip.files.any((f) {
      final n = f.name.replaceAll(r'\', '/').toLowerCase();
      return !n.endsWith('/') &&
          n.startsWith(c) &&
          n.length > c.length &&
          !skipEntries.any((s) => s.toLowerCase() == n);
    });
    if (has) {
      chosen = c;
      break;
    }
  }
  // 平铺包：内容直接放在清单同级，没有任何 overrides/.minecraft 外壳。
  final loose = chosen.isEmpty;
  const contentDirs = {
    'mods',
    'config',
    'defaultconfigs',
    'kubejs',
    'resourcepacks',
    'shaderpacks',
    'saves',
    'customnpcs',
    'tacz',
    'local',
    'scripts',
    'openloader',
    'patchouli',
    'structures',
    'datapacks',
  };
  const skipDirs = {'versions', 'libraries', 'assets'};
  // 平铺包根目录里的启动器元数据/清单不搬进实例根（MultiMC 的
  // instance.cfg、HMCL modpack.json、MCBBS packmeta 等）。
  const skipRootFiles = {
    'instance.cfg',
    'mmc-pack.json',
    'modpack.json',
    'mcbbs.packmeta',
    'manifest.json',
    'modlist.html',
  };
  // 平铺包根目录下的关键配置文件（options.txt 等）也要保留；只认这几个
  // 明确属于游戏实例的文件，避免把说明文档/截图铺进实例根。
  const rootContentFiles = {
    'options.txt',
    'optionsof.txt',
    'optionsshaders.txt',
    'servers.dat',
  };
  final skipLow = skipEntries.map((s) => s.toLowerCase()).toSet();
  var copied = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll(r'\', '/');
    if (n.endsWith('/')) continue;
    final low = n.toLowerCase();
    if (skipLow.contains(low)) continue;
    String rel;
    if (loose) {
      if (p.isNotEmpty) {
        if (!low.startsWith(p)) continue;
        rel = n.substring(p.length);
      } else {
        rel = n;
      }
      final relLow = rel.toLowerCase();
      final isRootFile = !relLow.contains('/') && rootContentFiles.contains(relLow);
      if (!relLow.contains('/') && skipRootFiles.contains(relLow)) continue;
      if (rel.isEmpty ||
          (!isRootFile && !contentDirs.contains(relLow.split('/').first))) {
        continue;
      }
    } else {
      if (!low.startsWith(chosen)) continue;
      rel = n.substring(chosen.length);
    }
    if (rel.isEmpty) continue;
    if (skipDirs.contains(rel.toLowerCase().split('/').first)) continue;
    final out = safeModpackTarget(mcDir, rel);
    if (out == null) throw Exception('整合包内容含非法路径：$rel');
    // mods 下已存在的 jar（通常是上一轮汉化产物）不覆盖，避免重装抹掉汉化。
    if (rel.toLowerCase().startsWith('mods/') && File(out).existsSync()) {
      continue;
    }
    final parent = Directory(File(out).parent.path);
    if (!parent.existsSync()) parent.createSync(recursive: true);
    File(out).writeAsBytesSync(f.content);
    copied++;
  }
  return copied;
}
