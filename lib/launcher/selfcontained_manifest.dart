part of 'selfcontained_modpack.dart';

/// [ModpackKind] → 本文件 switch 使用的内部类型键。
String _packKindKey(ModpackKind kind) => switch (kind) {
      ModpackKind.mrpack => 'modrinth',
      ModpackKind.mcbbs => 'mcbbs',
      ModpackKind.mmc => 'mmc',
      ModpackKind.hmcl => 'hmcl',
      _ => 'curseforge',
    };

/// 读压缩包，解析整合包依赖需求。纯文件操作，不发网络请求。
///
/// 支持 Modrinth(.mrpack)、CurseForge(manifest.json)、MCBBS(mcbbs.packmeta)、
/// MultiMC/Prism(mmc-pack.json) 与 HMCL(modpack.json)；清单可在 zip 根目录
/// 或一级目录下（PCL 同款查法）。
/// [bundled] 判定：zip 内是否存在 `versions/*/<id>.json` —— 这类"懒人包"
/// 自带游戏本体，优先使用。
PackRequirement readPackRequirement(String archivePath) {
  final f = File(archivePath);
  if (!f.existsSync()) throw Exception('整合包文件不存在：$archivePath');
  // 完整包可达 1~2 GB，不能 readAsBytesSync 整包进内存；只流式读中央目录。
  final input = InputFileStream(archivePath);
  late Archive zip;
  try {
    zip = decodeZipTolerant(input);
  } finally {
    input.close();
  }
  final fallbackName = _baseName(archivePath);
  var name = fallbackName;
  var mcVersion = '';
  var loader = '';
  var loaderVersion = '';
  var fullPack = false;

  // 清单定位与识别层共用 core/modpack.dart 的 resolvePackManifest：
  // 同一张表、同一优先级（mcbbs / mmc 在 manifest.json 之前，双清单包不会
  // 被当成 CurseForge），且子目录里的 overrides/manifest.json 不算清单。
  final hit = resolvePackManifest(zip.files.map((e) => e.name));
  ArchiveFile? rec;
  String? kind;
  if (hit != null) {
    for (final e in zip.files) {
      if (e.name == hit.entryName) {
        rec = e;
        break;
      }
    }
    if (rec != null) kind = _packKindKey(hit.kind);
  }
  if (rec == null || kind == null) {
    // PCL/HMCL 完整包没有清单：从 .minecraft/versions 的版本 json 里
    // 解析 MC 与加载器版本（这类 json 常没有 inheritsFrom）。
    // 只认严格的 `versions/<id>/<id>.json`：实测懒人包里还有
    // `versions/<id>/config/*.json` 这类 mod 配置，内容可能恰好含 `1.20.1`，
    // 旧逻辑会把它们先当成版本 JSON，解析出空 loader，进而误走下载分支。
    final versionJsons = <ArchiveFile>[];
    for (final e in zip.files) {
      final n = e.name.replaceAll('\\', '/').toLowerCase();
      final seg = n.split('/');
      final vi = seg.indexOf('versions');
      if (vi < 0 || seg.length != vi + 3) continue;
      if (!seg.last.endsWith('.json') || seg.last != '${seg[vi + 1]}.json') {
        continue;
      }
      versionJsons.add(e);
    }
    // 多个版本共存时：取第一个有效 MC 版本 + 第一个能识别的加载器，
    // 避免先命中原版 json 而漏掉带 forge 的版本。
    for (final e in versionJsons) {
      try {
        final meta =
            parseFullPackVersionText(utf8.decode(e.content, allowMalformed: true));
        if (meta == null) continue;
        if (mcVersion.isEmpty) mcVersion = meta.mcVersion;
        // 关键：版本目录里常同时有原版 json 和加载器 json（如 1.21.1 与
        // 1.21.1-NeoForge_21.1.119）。原版 json 解析出空加载器，不能立刻
        // 归一化成 vanilla 占位，否则后面的 NeoForge/Forge json 再也填不进来。
        if (loader.isEmpty && meta.loader.trim().isNotEmpty) {
          loader = _normalizeLoader(meta.loader);
          loaderVersion = extractLoaderVersion(meta.loader);
        }
        fullPack = true;
      } catch (_) {}
    }
    if (fullPack) {
      if (loader.isEmpty) loader = 'vanilla';
      name = _baseName(archivePath).replaceFirst(RegExp(r'\.[^.]+$'), '');
    }
    if (!fullPack) {
      throw Exception(
        '未识别的整合包：需要 modrinth.index.json / manifest.json / '
        'mcbbs.packmeta / mmc-pack.json / modpack.json 或完整包版本 json',
      );
    }
  }

  if (fullPack) {
    return PackRequirement(
      name: name,
      mcVersion: mcVersion,
      loader: loader,
      loaderVersion: loaderVersion,
      bundled: true,
      fullPack: true,
    );
  }

  final recBytes = rec!.content;
  final decoded = jsonDecode(utf8.decode(recBytes));
  if (decoded is! Map) throw Exception('整合包清单格式异常');
  // manifest.json 带 addons 字段的是 MCBBS 包（PCL 同款），改判后走
  // MCBBS 的 addons/launchInfo 解析，避免取错 CF 的 minecraft.version。
  if (kind == 'curseforge' && manifestIsMcbbs(decoded)) {
    kind = 'mcbbs';
  }

  String str(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v != null && '$v'.trim().isNotEmpty) return '$v'.trim();
    }
    return '';
  }

  /// 从 `forge-47.2.0` / `fabric-loader 0.14.21` 这类文本里取加载器与版本。
  void loaderFrom(String text) {
    if (text.trim().isEmpty) return;
    final m = RegExp(r'(neoforge|forge|fabric|quilt)', caseSensitive: false)
        .firstMatch(text);
    if (m == null) return;
    loader = _normalizeLoader(m.group(1)!);
    final tail = text
        .substring(m.end)
        .replaceFirst(RegExp(r'^[\s_\-]*(loader)?[\s_\-]*'), '')
        .trim();
    if (tail.isNotEmpty) loaderVersion = tail;
  }

  switch (kind) {
    case 'curseforge': {
      final n = str(decoded, ['name']);
      if (n.isNotEmpty) name = n;
      final mc = decoded['minecraft'];
      mcVersion = mc is Map ? str(mc, ['version']) : '';
      if (mc is Map && mc['modLoaders'] is List) {
        for (final e in (mc['modLoaders'] as List).whereType<Map>()) {
          final id = str(e, ['id']);
          final i = id.indexOf('-');
          if (i > 0) {
            loader = id.substring(0, i).toLowerCase();
            loaderVersion = id.substring(i + 1);
            break;
          }
        }
      }
    }
    case 'modrinth': {
      final n = str(decoded, ['name']);
      if (n.isNotEmpty) name = n;
      final deps = decoded['dependencies'];
      final d = deps is Map ? deps : const <dynamic, dynamic>{};
      mcVersion = str(d, ['minecraft']);
      // Modrinth 官方 dependencies 键名是 fabric-loader / quilt-loader；
      // 同时兼容旧写法 fabric / quilt，统一归一化成 fabric / quilt。
      for (final key in [
        'neoforge',
        'forge',
        'fabric-loader',
        'fabric',
        'quilt-loader',
        'quilt',
      ]) {
        if (d.containsKey(key)) {
          loader = _normalizeLoader(key);
          loaderVersion = '${d[key] ?? ''}';
          break;
        }
      }
    }
    case 'mcbbs': {
      final manifest = decoded['manifest'] is Map
          ? decoded['manifest'] as Map
          : decoded;
      final n = str(manifest, ['name']);
      if (n.isNotEmpty) name = n;
      // 新版 mcbbs.packmeta（manifestVersion 2）把 MC 版本与加载器写在
      // addons 数组里，旧字段读不到。统一交给 mcbbsMcVersion / mcbbsLoader，
      // 兼顾旧字段与 addons 两种结构。
      mcVersion = mcbbsMcVersion(decoded);
      final fromAddons = mcbbsLoader(decoded);
      if (fromAddons.$1.isNotEmpty) {
        loader = fromAddons.$1;
        loaderVersion = fromAddons.$2;
      }
      final launch = decoded['launchInfo'] is Map
          ? decoded['launchInfo'] as Map
          : const <dynamic, dynamic>{};
      if (loader.isEmpty) {
        loaderFrom(str(launch, ['loader', 'loaderVersion']));
      }
      if (loader.isEmpty) {
        loaderFrom(str(manifest, ['loader', 'loaderVersion']));
      }
    }
    case 'mmc': {
      final comps = decoded['components'] is List
          ? decoded['components'] as List
          : const <dynamic>[];
      for (final c in comps.whereType<Map>()) {
        final uid = str(c, ['uid']).toLowerCase();
        final v = str(c, ['version']);
        if (uid == 'net.minecraft') {
          mcVersion = v;
        } else if (uid.contains('neoforge') ||
            uid.contains('forge') ||
            uid.contains('fabric') ||
            uid.contains('quilt')) {
          // 必须传归一化名：net.fabricmc.fabric-loader 里的第一个 fabric
          // 出现在 fabricmc 中，直接整串匹配会把 "mc.fabric-loader" 当版本。
          final key = uid.contains('neoforge')
              ? 'neoforge'
              : uid.contains('forge')
                  ? 'forge'
                  : uid.contains('fabric')
                      ? 'fabric'
                      : 'quilt';
          loaderFrom('$key $v');
        }
      }
    }
    case 'hmcl': {
      final n = str(decoded, ['name']);
      if (n.isNotEmpty) name = n;
      mcVersion = str(decoded, ['minecraft', 'mcVersion', 'gameVersion']);
      final ver = decoded['version'] is Map
          ? decoded['version'] as Map
          : const <dynamic, dynamic>{};
      final id = str(ver, ['id']);
      if (mcVersion.isEmpty) {
        final vm = RegExp(r'\d+\.\d+(?:\.\d+)?').firstMatch(id);
        if (vm != null) mcVersion = vm.group(0)!;
      }
      loaderFrom('${str(decoded, ['loader', 'loaderVersion'])} $id');
    }
  }

  // 自带游戏根：zip 里有 versions/<id>/<id>.json（可能在 overrides/ 下）。
  var bundled = false;
  for (final e in zip.files) {
    final n = e.name.replaceAll('\\', '/').toLowerCase();
    if (!n.endsWith('.json')) continue;
    final seg = n.split('/');
    final vi = seg.indexOf('versions');
    if (vi < 0 || seg.length < vi + 3) continue;
    final id = seg[vi + 1];
    if (seg[vi + 2] == '$id.json') {
      bundled = true;
      break;
    }
  }

  return PackRequirement(
    name: _baseName(name),
    mcVersion: mcVersion,
    loader: loader,
    loaderVersion: loaderVersion,
    bundled: bundled,
    fullPack: fullPack,
  );
}
