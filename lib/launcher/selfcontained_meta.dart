part of 'selfcontained_modpack.dart';

/// 目标目录里是否已有「MC 版本 + 加载器 + 加载器版本」都与清单一致的实例。
///
/// 整合包安装的复用判定必须走这一条：只看「有实例」会让上一次失败留下的
/// 原版 1.20.1 冒充「环境已就绪」，于是清单要求的 Forge 被静默跳过，
/// 玩家点启动才看到「缺加载器」，再被一键补装成另一个版本。
bool hasManifestLoader(String root, PackRequirement req) {
  final want = _normalizeLoader(req.loader);
  final wantVer = req.loaderVersion.trim();
  for (final e in scanInstances(root)) {
    if (!e.launchable) continue;
    if (req.mcVersion.isNotEmpty && e.mcVersion != req.mcVersion) continue;
    if (_normalizeLoader(e.loader) != want) continue;
    if (want != 'vanilla' && wantVer.isNotEmpty) {
      // Forge/NeoForge 的库坐标是 `net.minecraftforge:forge:1.20.1-47.4.0`，
      // 解析出的 loaderVersion 带 MC 前缀（1.20.1-47.4.0），清单里只写
      // 47.4.0；要按后缀比对，否则永远判「不一致」，每次安装都重装加载器。
      if (!sameLoaderVersion(e.loaderVersion, wantVer)) continue;
    }
    return true;
  }
  return false;
}

/// 加载器版本是否同一版：`1.20.1-47.4.0` 与 `47.4.0` 视为相同，
/// `47.4.28` 与 `47.4.0` 不同。
bool sameLoaderVersion(String have, String want) {
  final h = have.trim().toLowerCase();
  final w = want.trim().toLowerCase();
  if (h.isEmpty) return false;
  if (h == w) return true;
  return h.endsWith('-$w') || h.startsWith('$w-') || h.contains('-$w-');
}

/// 读包根 json 的现有键值（宽松解析，损坏/不存在都当空），用于 merge 写，
/// 避免重装时把 savesImportedFrom 等扩展字段冲掉。
Map<String, dynamic> _readPackMeta(File file) {
  final m = <String, dynamic>{};
  if (!file.existsSync()) return m;
  try {
    final old = jsonDecode(file.readAsStringSync());
    if (old is Map) m.addAll(old.map((k, v) => MapEntry('$k', v)));
  } catch (_) {}
  return m;
}

void _writePackMeta(File file, Map<String, dynamic> meta) {
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(meta));
}

/// 把整合包清单里的加载器要求写到包根，供启动时的「补装加载器」按清单
/// 装对的版本，而不是去取该 MC 版本的最新 Forge。
///
/// merge 写：只覆盖本函数负责的 4 个字段，保留 savesImportedFrom 等其它键。
String? writePackRequirement(String root, PackRequirement req) {
  if (req.mcVersion.isEmpty) return null;
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  try {
    final meta = _readPackMeta(file);
    meta['name'] = req.name;
    meta['mcVersion'] = req.mcVersion;
    meta['loader'] = _normalizeLoader(req.loader);
    meta['loaderVersion'] = req.loaderVersion;
    _writePackMeta(file, meta);
    return file.path;
  } catch (_) {
    return null;
  }
}

/// 在包根清单里记下存档来源（安装后自动/手动搬入时调用）。
///
/// 供以后判断「这份存档从哪搬来」，避免重装重复复制。merge 写，
/// 不覆盖 name / mcVersion / loader 等既有字段。
String? markSavesImportedFrom(String root, String sourceGameRoot) {
  final src = sourceGameRoot.trim();
  if (src.isEmpty) return null;
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  try {
    final meta = _readPackMeta(file);
    meta['savesImportedFrom'] = src;
    _writePackMeta(file, meta);
    return file.path;
  } catch (_) {
    return null;
  }
}

/// 读包根清单里记下的存档来源；没有 / 损坏返回 null。
String? readSavesImportedFrom(String root) {
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  if (!file.existsSync()) return null;
  try {
    final m = jsonDecode(file.readAsStringSync()) as Map;
    final s = '${m['savesImportedFrom'] ?? ''}'.trim();
    return s.isEmpty ? null : s;
  } catch (_) {
    return null;
  }
}

/// 包根清单快照文件名（不是给游戏读的，仅本启动器复用）。
const String kPackRequirementFile = '.mcworkshop-pack.json';

/// 读包根清单快照；没有就返回 null（老安装或手工复制的包根）。
PackRequirement? readPackRequirementFile(String root) {
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  if (!file.existsSync()) return null;
  try {
    final m = jsonDecode(file.readAsStringSync()) as Map;
    final mc = '${m['mcVersion'] ?? ''}'.trim();
    if (mc.isEmpty) return null;
    return PackRequirement(
      name: '${m['name'] ?? ''}',
      mcVersion: mc,
      loader: '${m['loader'] ?? 'vanilla'}',
      loaderVersion: '${m['loaderVersion'] ?? ''}',
      bundled: false,
    );
  } catch (_) {
    return null;
  }
}
