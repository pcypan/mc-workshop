part of 'mod_center.dart';

/// 整合包安装失败的文件信息：路径 + 失败原因，供 UI 明确告诉用户缺了什么。
class ModpackMissingFile {
  final String path;
  final String reason;

  const ModpackMissingFile(this.path, this.reason);

  @override
  String toString() => '$path（$reason）';
}

/// 本地复用判定结果：[none] 没命中，[exists] 目标已在，[copy] 需从 [src] 复制。
enum _ReuseDecision { none, exists, copy }

/// 只做判定、不动磁盘。
///
/// 目标已有同名文件 → 直接保留；本地任一来源命中同一 Mod（与汉化页共用
/// [LocalModIndex] 口径：文件名 → 身份键 → slug → modId）→ 记为可复制。
/// 不按清单 hash 否决——汉化会改写 jar，hash 必然对不上，硬校验等于每次
/// 重装都把汉化成果覆盖掉。真正下载下来的文件仍由 [FileChecker] 校验。
///
/// 真正的复制在后台 isolate 批量做（见 [_ReuseBatch]），主线程不再逐个
/// `copySync` 几十 MB 的 jar。
({_ReuseDecision kind, String src}) _decideLocalReuse(
  LocalModIndex index,
  String out,
  String rel, {
  int size = 0,
}) {
  if (File(out).existsSync()) return (kind: _ReuseDecision.exists, src: '');
  // 索引只收 jar；config / 资源包等非 Mod 文件仅做「目标已存在」判断，
  // 不能拿同名 jar 去顶替。
  if (!rel.toLowerCase().endsWith('.jar')) {
    return (kind: _ReuseDecision.none, src: '');
  }
  final src = index.find(rel, size: size);
  if (src == null) return (kind: _ReuseDecision.none, src: '');
  if (src.toLowerCase() == out.toLowerCase()) {
    return (kind: _ReuseDecision.exists, src: '');
  }
  return (kind: _ReuseDecision.copy, src: src);
}

/// 复用复制批次：收集待复制的 (源, 目标)，一次性丢后台 isolate 复制；
/// 单条复制失败（源被占用 / 跨盘失败）执行回退回调去下载，与旧版逐条
/// 同步复制失败时的语义一致。
class _ReuseBatch {
  final _jobs = <(String, String)>[];
  final _fallbacks = <void Function()>[];

  bool get isEmpty => _jobs.isEmpty;

  void defer(String src, String out, void Function() onCopyFailed) {
    _jobs.add((src, out));
    _fallbacks.add(onCopyFailed);
  }

  /// 返回成功复制的条数；失败条目执行其回退回调。
  Future<int> flush() async {
    if (_jobs.isEmpty) return 0;
    final jobs = List<(String, String)>.of(_jobs);
    final results = await Isolate.run(() {
      final ok = <bool>[];
      for (final (src, out) in jobs) {
        try {
          final t = File(out);
          t.parent.createSync(recursive: true);
          File(src).copySync(out);
          ok.add(true);
        } catch (_) {
          ok.add(false);
        }
      }
      return ok;
    });
    var done = 0;
    for (var i = 0; i < results.length; i++) {
      if (results[i]) {
        done++;
      } else {
        _fallbacks[i]();
      }
    }
    return done;
  }
}

/// 本地 Mod 索引扫描放后台：复用来源可能是整个游戏目录 / 汉化工作目录，
/// 大目录递归 listSync 会顿住主线程，这里整段丢 isolate。
Future<LocalModIndex> _scanLocalModIndexInIsolate(List<String> roots) =>
    Isolate.run(() => LocalModIndex.scan(roots));

/// 统一整合包安装入口：按压缩包内容识别 Modrinth / CurseForge。
///
/// 整合并包包页签与下载中心到这一个实现：不再靠扩展名判断（改名、
/// 大小写、双重扩展都能正确处理），也不再有两份 overrides 逻辑。
/// 在后台 isolate 流式读取整合包，只保留「清单 JSON + overrides/client-overrides」
/// 条目并重新编码成精简字节，回传给下游解码。
///
/// 背景：旧实现 `readAsBytesSync() + decodeBytes()` 把 1~2 GB 整包读进主线程
/// 内存再复制一份解码，是大包安装卡顿的主因。这里改为：
///   - InputFileStream 只流式解析中央目录，内存与包大小无关；
///   - 只解压真正需要的条目（清单很小、overrides 通常几十 MB，远端 Mod 本就不在包里）；
///   - 全程在 isolate，主线程保持响应。
/// 重新编码后下游 `_installMrpackBytes` / `_installCurseforgeBytes` 逻辑零改动。
/// 后台精简结果的完整回传：精简字节 + 同一遍扫描里识别出的清单信息。
///
/// 主线程据此直接分流到各安装器，不必再把精简包整体 `decodeBytes` 一遍
/// （包内 overrides 有几十 MB，同步 inflate 正是安装卡顿的来源之一）。
typedef SlimPackInfo = ({
  List<int> bytes,
  String? manifestEntry,
  String manifestPrefix,
  ModpackKind? kind,
  String manifestJson,
});

SlimPackInfo _slimPackSync(String archivePath) {
  final input = InputFileStream(archivePath);
  late Archive zip;
  try {
    zip = decodeZipTolerant(input);
    final slim = Archive();
    // 清单可能在一级目录下（MyPack/mcbbs.packmeta），内容与清单同级。
    // 先定位清单拿到前缀，后面的「是否 overrides」「是否顶层内容」都按
    // 剥掉前缀后的相对路径判断，否则带目录的包会被整包裁空。
    final hit = resolvePackManifest(zip.files.map((f) => f.name));
    final pk = (hit?.prefix ?? '').toLowerCase();
    String relOf(String low) =>
        (pk.isNotEmpty && low.startsWith(pk)) ? low.substring(pk.length) : low;
    // 是否存在 overrides/ 条目决定要不要保留顶层游戏目录：标准 mrpack /
    // CF 包有 overrides，顶层 mods/ 是无关内容；一键汉化的展平包没有
    // overrides，config/mods 直接躺在顶层，必须留下。
    final hasOverridePrefix = zip.files.any((f) {
      final low = f.name.replaceAll(r'\', '/').toLowerCase();
      final rel = relOf(low);
      return rel.startsWith('overrides/') || rel.startsWith('client-overrides/');
    });
    for (final f in zip.files) {
      final n = f.name.replaceAll(r'\', '/');
      final low = n.toLowerCase();
      if (n.endsWith('/')) continue;
      final rel = relOf(low);
      // 五种清单都要留下，且都在一等目录时也留（与 resolvePackManifest 的
      // 可识别范围保持一致）；overrides/ 里的同名 json 是内容，不算清单。
      const manifestNames = {
        'modrinth.index.json',
        'manifest.json',
        'mcbbs.packmeta',
        'mmc-pack.json',
        'modpack.json',
      };
      final segs = low.split('/');
      final isManifest = manifestNames.contains(segs.last) &&
          (segs.length == 1 ||
              (segs.length == 2 &&
                  !const {
                    'overrides',
                    'client-overrides',
                    'server-overrides',
                    '.minecraft',
                    'mods',
                    'config',
                  }.contains(segs.first)));
      final isOverride = rel.startsWith('overrides/') ||
          rel.startsWith('client-overrides/');
      // 一键汉化重打包产物是「展平」的 CF 包：config/mods/kubejs 直接在
      // 顶层，没有 overrides/ 前缀。若在这里丢掉，下游根本判断不出它是
      // 展平包（看不到任何可复制内容），装出来只剩从 CF 下载的 Mod。
      // 只保留游戏目录里已知会用到的顶层目录与根级配置文件，避免把
      // 整个大包（可能有几百 MB 素材）重新读进内存。
      final top = rel.split('/').first;
      final isFlattenedContent = !hasOverridePrefix && const <String>{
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
        '.minecraft',
      }.contains(top);
      final isRootFile = rel.split('/').length == 1 &&
          (rel.endsWith('.txt') ||
              rel.endsWith('.json') ||
              rel.endsWith('.properties') ||
              // MultiMC 实例名/配置在根级 instance.cfg；根级 servers.dat
              // 也属于实例配置。两者都很小，保留后由复制阶段决定取舍。
              rel.endsWith('.cfg') ||
              rel.endsWith('.dat'));
      if (!isManifest && !isOverride && !isFlattenedContent && !isRootFile) {
        continue;
      }
      final content = f.content;
      slim.addFile(ArchiveFile(n, content.length, content));
    }
    String manifestJson = '';
    if (hit != null) {
      for (final f in slim.files) {
        if (f.name == hit.entryName) {
          manifestJson = utf8.decode(f.content, allowMalformed: true);
          break;
        }
      }
    }
    return (
      bytes: ZipEncoder().encode(slim),
      manifestEntry: hit?.entryName,
      manifestPrefix: hit?.prefix ?? '',
      kind: hit?.kind,
      manifestJson: manifestJson,
    );
  } finally {
    input.close();
  }
}

/// 流式 + isolate 精简整合包；携带清单信息一起回传，见 [SlimPackInfo]。
Future<SlimPackInfo> slimPackInIsolate(String archivePath) =>
    Isolate.run(() => _slimPackSync(archivePath));

/// 只取精简字节的兼容入口（旧调用方与测试在用）。
Future<List<int>> slimPackBytesInIsolate(String archivePath) =>
    Isolate.run(() => _slimPackSync(archivePath).bytes);

/// 返回 (已安装文件数, 实例名)。
Future<(int, String)> installModpack(
  String archivePath,
  String mcDir, {

  /// 传入后把整合包的文件批量下载登记到统一下载管理页。
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,

  /// client=optional / CF required=false 的 Mod 清单：不自动下载，仅回调供提示
  /// （PCL 同款语义）。与一键汉化页共用的缓存文件由 [linkCache] 传入。
  void Function(List<String> paths)? onOptionalMods,

  /// 与一键汉化共用的 CurseForge 直链缓存；不传则每次重新查 API。
  CfLinkCache? linkCache,

  /// 用户勾选「同时安装可选 Mod」时置 true：optional 项照常下载。
  bool includeOptionalMods = false,

  /// 仅补下模式：跳过游戏版本校验（目标目录还没装游戏环境）,只下载文件。
  bool requireVersion = true,

  /// 已安装游戏版本的目录（通常是游戏中心的 .minecraft 根）。整合包可以
  /// 装到独立目录，但依赖的 Minecraft 版本在游戏目录里，校验要看这里。
  /// 可传多个（PCL 导入的多个游戏根）。为空时只查 [mcDir]，兼容旧调用。
  List<String> versionRoots = const [],

  /// 本地可复用的 Mod 来源目录（汉化工作目录、游戏库实例等）。
  ///
  /// 与汉化页共用 [LocalModIndex] 判定：目标已有同名文件、或本地任一来源
  /// 命中（文件名 / 身份键 / modId）就不再下载，直接复制或原样保留。
  /// 汉化会改写 jar，大小与清单 hash 不再一致，这里刻意不按 hash 否决，
  /// 否则重装会把汉化成果覆盖掉。
  List<String> reuseModRoots = const [],

  /// 外层阶段会话的暂停门：传入后整合包文件下载也随外层暂停/继续。
  Future<void> Function()? gate,
}) async {
  final f = File(archivePath);
  if (!f.existsSync()) {
    if (Directory(archivePath).existsSync()) {
      throw Exception('这是整合包目录，请先重打包为 .mrpack 再安装');
    }
    throw Exception('整合包文件不存在：$archivePath');
  }
  if (mcDir.isEmpty || !Directory(mcDir).existsSync()) {
    throw Exception('游戏目录不存在：$mcDir');
  }
  // 流式 + isolate：只提取清单与 overrides，清单解析也在后台一并做完，
  // 主线程不再整包 decodeBytes（几十 MB overrides 的 inflate 会冻结界面）。
  final slim = await slimPackInIsolate(archivePath);
  final entry = slim.manifestEntry;
  final kind0 = slim.kind;
  if (entry == null || kind0 == null) {
    throw Exception(
      '未识别的整合包：需要 modrinth.index.json / manifest.json / '
      'mcbbs.packmeta / mmc-pack.json / modpack.json 之一',
    );
  }
  // 与识别层、安装需求层共用 resolvePackManifest：同一张清单表、同一套
  // 优先级，五种格式都能落到各自的分支，不再出现「预览认得、安装报未识别」。
  final manifestJson = _decodeManifestText(entry, slim.manifestJson);
  // manifest.json 带 addons 的是 MCBBS 包（PCL 同款判别），改判后按 addons 下载。
  var kind = kind0;
  if (kind == ModpackKind.curseforge && manifestIsMcbbs(manifestJson)) {
    kind = ModpackKind.mcbbs;
  }
  final bytes = slim.bytes;
  final prefix = slim.manifestPrefix;
  switch (kind) {
    case ModpackKind.mrpack:
      return _installMrpackBytes(
        bytes,
        mcDir,
        indexEntry: entry,
        packPrefix: prefix,
        manifestJson: manifestJson,
        manager: manager,
        onProgress: onProgress,
        cancel: cancel,
        onFailures: onFailures,
        onMissing: onMissing,
        onOptionalMods: onOptionalMods,
        includeOptionalMods: includeOptionalMods,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
        reuseModRoots: reuseModRoots,
        gate: gate,
      );
    case ModpackKind.curseforge:
      return _installCurseforgeBytes(
        bytes,
        mcDir,
        manifestEntry: entry,
        packPrefix: prefix,
        manifestJson: manifestJson,
        manager: manager,
        onProgress: onProgress,
        cancel: cancel,
        onFailures: onFailures,
        onMissing: onMissing,
        onOptionalMods: onOptionalMods,
        linkCache: linkCache,
        includeOptionalMods: includeOptionalMods,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
        reuseModRoots: reuseModRoots,
        gate: gate,
      );
    case ModpackKind.mcbbs:
      return _installMcbbsBytes(
        bytes,
        mcDir,
        manifestEntry: entry,
        packPrefix: prefix,
        manifestJson: manifestJson,
        manager: manager,
        onProgress: onProgress,
        cancel: cancel,
        onFailures: onFailures,
        onMissing: onMissing,
        onOptionalMods: onOptionalMods,
        linkCache: linkCache,
        includeOptionalMods: includeOptionalMods,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
        reuseModRoots: reuseModRoots,
        gate: gate,
      );
    case ModpackKind.mmc:
    case ModpackKind.hmcl:
      // 这两种清单只描述版本/加载器，没有远端文件列表：把包内 mods/config
      // 原样复制进目标实例即可（内容可能在 overrides/、.minecraft/ 或包根）。
      return _installContentOnlyBytes(
        bytes,
        mcDir,
        kind: kind,
        manifestEntry: entry,
        packPrefix: prefix,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
      );
    default:
      throw Exception('不支持的整合包类型：${kind.name}');
  }
}

/// 把后台回传的清单文本解析成 JSON 对象；失败给出与旧实现一致的提示。
Map<String, dynamic> _decodeManifestText(String entry, String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (e) {
    throw Exception('整合包清单 $entry 解析失败：$e');
  }
  if (decoded is Map) return Map<String, dynamic>.from(decoded);
  throw Exception('整合包清单 $entry 格式异常（不是 JSON 对象）');
}

/// 从 zip 里读出清单 JSON（按条目名精确匹配），失败抛明确异常。
Map<String, dynamic> _packJsonFromEntry(Archive zip, String entry) {
  ArchiveFile? rec;
  for (final f in zip.files) {
    if (f.name == entry) {
      rec = f;
      break;
    }
  }
  if (rec == null) throw Exception('整合包清单 $entry 在包内不存在');
  Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(rec.content, allowMalformed: true));
  } catch (e) {
    throw Exception('整合包清单 $entry 解析失败：$e');
  }
  if (decoded is Map) return Map<String, dynamic>.from(decoded);
  throw Exception('整合包清单 $entry 格式异常（不是 JSON 对象）');
}

/// 检查某个 Minecraft 版本是否已安装。
///
/// 依次在 [mcDir] 与 [versionRoots]（游戏目录）下查 `versions/<包含版本号>/`。
/// 整合包可以装到任意独立目录，但依赖版本一定在游戏目录里，所以两边都要看；
/// 否则用户明明在版本管理里装了对应版本，安装整合包却报「请先安装版本」。
bool _hasInstalledVersion(
  String required,
  String mcDir,
  List<String> versionRoots,
) {
  if (required.isEmpty) return true;
  final roots = <String>[mcDir, ...versionRoots];
  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      final versionsDir = Directory('$root${Platform.pathSeparator}versions');
      if (!versionsDir.existsSync()) continue;
      final has = versionsDir.listSync().any(
            (e) =>
                e is Directory &&
                e.path.split(Platform.pathSeparator).last.contains(required),
          );
      if (has) return true;
    } catch (_) {
      // 单个目录不可读（权限/移动盘）不影响其它候选根。
    }
  }
  return false;
}
