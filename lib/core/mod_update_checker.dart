/// Mod 在线更新检查（不破坏汉化成果）。
///
/// 设计要点：
/// - 只做「检查 + 给出建议」，绝不自动覆盖文件。真正的下载/替换由宿主 UI
///   在用户确认后执行；汉化 mod 一律跳过更新，提示重新汉化。
/// - 汉化判定：本地 jar 的 SHA1 与身份表 [ModNameRecord.originalSha1] 不一致
///   即视为「已汉化」（翻译改写了字节）。没有身份记录时退化为「同目录存在
///   xxx.jar.disabled 伴生备份」的启发式判断。两条都取不到才当普通 mod。
/// - 身份查询必须走 lookupByFileName / lookupByModId / lookupBySlug 原语：
///   lookupByFileNameOrSlug 会过滤 chinese 为空的记录，恰好漏掉只有身份
///   （projectId）没中文名的那批，而那批正是更新检查最需要的。
/// - 纯 Dart + 依赖注入，网络/哈希/查表都可替换，便于脱离 UI 单测。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart' show InputFileStream, ZipDecoder;
import 'package:crypto/crypto.dart';

import '../launcher/mod_center.dart'
    show
        CenterFile,
        CenterItem,
        CenterKind,
        CenterPlatform,
        fetchCenterFiles,
        pickCenterFile,
        searchCenter;
import 'mod_names.dart' show ModNameRecord, ModNameTable;

/// 单个 mod 的更新检查结果。
enum ModUpdateStatus {
  /// 已是最新（本地版本 >= 远端适配版本，或哈希命中远端版本）。
  upToDate,

  /// 有可用更新，且是普通 mod：可安全下载覆盖。
  hasUpdate,

  /// 有可用更新，但本地是汉化 mod：跳过更新，提示重新汉化。
  localizedNeedRetranslate,

  /// 没有身份信息（身份表无记录 / 无法反查项目）：无法检查。
  noIdentity,

  /// 远端有版本，但没有适配当前 MC 版本 / 加载器的：跳过，绝不跨版本更新。
  noCompatible,

  /// 检查过程出错（网络失败等），不影响其它 mod。
  error,
}

class ModUpdateInfo {
  final String filePath;
  final String fileName;
  final ModUpdateStatus status;

  /// 本地版本（元数据里的 modVersion）。
  final String currentVersion;

  /// 远端适配版本（含版本号、下载地址、SHA1）。有更新时非空。
  final CenterFile? latest;

  /// 面向用户的说明（为什么是这个状态 / 该怎么办）。
  final String note;

  /// 该文件是否已被汉化（改写）。
  ///
  /// 判定口径与内部跳转一致：优先 originalSha1 与当前哈希比对；没有身份
  /// 记录时退化为「存在 .disabled 伴生」的启发式。UI 用它决定更新按钮
  /// 是「更新」还是「更新并重译」——更新后必须重跑一遍翻译才不会丢中文。
  final bool localized;

  const ModUpdateInfo({
    required this.filePath,
    required this.fileName,
    required this.status,
    this.currentVersion = '',
    this.latest,
    this.note = '',
    this.localized = false,
  });

  bool get canUpdate => status == ModUpdateStatus.hasUpdate && latest != null;
  bool get needsRetranslate =>
      status == ModUpdateStatus.localizedNeedRetranslate;

  Map<String, dynamic> toJson() => {
        'filePath': filePath,
        'fileName': fileName,
        'status': status.name,
        'currentVersion': currentVersion,
        'latestVersion': latest?.version ?? '',
        'note': note,
        'localized': localized,
      };

  factory ModUpdateInfo.fromJson(Map<String, dynamic> j) => ModUpdateInfo(
        filePath: '${j['filePath'] ?? ''}',
        fileName: '${j['fileName'] ?? ''}',
        status: ModUpdateStatus.values.firstWhere(
          (s) => s.name == j['status'],
          orElse: () => ModUpdateStatus.error,
        ),
        currentVersion: '${j['currentVersion'] ?? ''}',
        note: '${j['note'] ?? ''}',
        // 旧缓存没有 localized 字段：localizedNeedRetranslate 状态本身就
        // 意味着已汉化，据此兜底，否则升级后旧结果会显示成普通可更新。
        localized: j['localized'] == true ||
            j['status'] == ModUpdateStatus.localizedNeedRetranslate.name,
      );
}

/// 检查 [mods] 的更新。返回结果按输入顺序，逐个独立处理，单个失败不影响其它。
///
/// [identityTablePath] 指向 userdata/mods_name.json。传空字符串表示不读身份表
/// （此时所有 mod 都是 noIdentity，除非有 .disabled 伴生被判为汉化）。
/// [gameVersion] / [loader] 用于从版本列表里挑适配当前实例的版本。
/// 各依赖可注入以便单测：
/// - [hashOf]：算文件 SHA1，默认同步读取；
/// - [fetchFiles]：按项目查版本列表，默认 [fetchCenterFiles]；
/// - [disabledExists]：判断同目录是否有 xxx.jar.disabled 伴生。
Future<List<ModUpdateInfo>> checkModUpdates(
  List<ModView> mods, {
  required String identityTablePath,
  String gameVersion = '',
  String loader = '',
  Future<String> Function(String path)? hashOf,
  Future<List<CenterFile>> Function(CenterItem item)? fetchFiles,
  bool Function(String path)? disabledExists,

  /// 身份表查不到时，从 jar 内元数据反查 modId（默认实现读 fabric.mod.json /
  /// mods.toml / mcmod.info）。传一个返回空的回调可关闭该能力。
  JarIdentity Function(String path)? readJarIdentity,

  /// 拿到 modId 后按关键词搜远端项目拿平台 + projectId。默认走 Modrinth 搜索。
  /// 传一个返回空的回调可关闭该能力。
  Future<ResolvedProject> Function(JarIdentity identity, {String loader})?
      resolveProject,
}) async {
  if (mods.isEmpty) return const [];

  final table = identityTablePath.isNotEmpty
      ? ModNameTable.load(identityTablePath)
      : ModNameTable.load(_nonexistentTablePath());
  final hash = hashOf ?? _defaultHashOf;
  final fetch = fetchFiles ?? fetchCenterFiles;
  final hasDisabled = disabledExists ?? _defaultDisabledExists;
  final readJar = readJarIdentity ?? readJarIdentityFromJar;
  final resolve = resolveProject ?? _defaultResolveProject;

  final out = <ModUpdateInfo>[];
  // 反查要发网络搜索，单批次限制数量，避免大型整合包（数百 mod）一次点
  // 「检查更新」就打几百次请求导致卡顿或被源站限流。
  var lookupsLeft = 30;
  for (final m in mods) {
    out.add(await _checkOne(
      m,
      table: table,
      gameVersion: gameVersion,
      loader: loader,
      hashOf: hash,
      fetchFiles: fetch,
      disabledExists: hasDisabled,
      readJarIdentity: readJar,
      resolveProject: (identity, {loader = ''}) async {
        if (lookupsLeft <= 0) {
          return const ResolvedProject(platform: '', projectId: '');
        }
        lookupsLeft--;
        return resolve(identity, loader: loader);
      },
    ));
  }
  return out;
}

/// 传给检查器的最小 mod 视图（与 UI 的 ModEntry 解耦，便于构造测试数据）。
class ModView {
  final String path;
  final String fileName;
  final String modId;
  final String modVersion;

  const ModView({
    required this.path,
    required this.fileName,
    this.modId = '',
    this.modVersion = '',
  });
}

/// 从 jar 内元数据读到的身份（供身份表缺失时反查项目用）。
class JarIdentity {
  final String modId;
  final String version;
  final String name;

  const JarIdentity({
    this.modId = '',
    this.version = '',
    this.name = '',
  });

  bool get isEmpty => modId.trim().isEmpty;
}

/// 反查到的远端项目身份：平台 + 项目 id，交给 fetchFiles 查版本。
class ResolvedProject {
  final String platform;
  final String projectId;

  const ResolvedProject({
    required this.platform,
    required this.projectId,
  });

  bool get isEmpty => projectId.trim().isEmpty;
}

Future<ModUpdateInfo> _checkOne(
  ModView m, {
  required ModNameTable table,
  required String gameVersion,
  required String loader,
  required Future<String> Function(String path) hashOf,
  required Future<List<CenterFile>> Function(CenterItem item) fetchFiles,
  required bool Function(String path) disabledExists,
  required JarIdentity Function(String path) readJarIdentity,
  required Future<ResolvedProject> Function(JarIdentity identity, {String loader})
      resolveProject,
}) async {
  // 1. 取身份记录：三个原语依次尝试，绝不用会过滤 chinese 的综合查询。
  final rec = table.lookupByFileName(m.fileName) ??
      table.lookupByModId(m.modId) ??
      table.lookupBySlug(m.modId);

  // 2. 判定是否汉化：优先用 originalSha1 与当前哈希比对；无记录时退化到
  //    .disabled 伴生的启发式（可能是用户手动禁用，但保守起见仍跳过更新，
  //    宁可让用户手动确认，也不能静默覆盖可能带汉化的文件）。
  var localized = false;
  var currentHash = '';
  try {
    currentHash = await hashOf(m.path);
  } catch (_) {
    currentHash = '';
  }
  if (rec != null && rec.originalSha1.isNotEmpty && currentHash.isNotEmpty) {
    localized = currentHash.toLowerCase() != rec.originalSha1.toLowerCase();
  } else if (rec == null) {
    try {
      localized = disabledExists(m.path);
    } catch (_) {
      localized = false;
    }
  }

  // 3. 没有 projectId 时，退化到 jar 内元数据反查：读 modId → 搜远端项目。
  //    这一步让没身份表的 mod 也能查更新；读取/搜索都可注入以便单测。
  var projectId = rec?.projectId ?? '';
  var platform = rec == null ? 'modrinth' : _platformOf(rec);
  if (projectId.isEmpty) {
    try {
      final jarId = readJarIdentity(m.path);
      final queryId = jarId.modId.isNotEmpty ? jarId.modId : m.modId;
      if (queryId.isNotEmpty) {
        final resolved = await resolveProject(
          JarIdentity(modId: queryId, version: jarId.version, name: jarId.name),
          loader: loader,
        );
        if (!resolved.isEmpty) {
          projectId = resolved.projectId;
          platform = resolved.platform;
        }
      }
    } catch (_) {
      // 反查失败不影响：下面仍返回 noIdentity，只是换成更准确的说明。
    }
  }
  if (projectId.isEmpty) {
    return ModUpdateInfo(
      filePath: m.path,
      fileName: m.fileName,
      status: ModUpdateStatus.noIdentity,
      currentVersion: m.modVersion,
      localized: localized,
      note: localized
          ? '未锁定项目身份且疑似已汉化（存在 .disabled 备份），跳过更新'
          : '未锁定项目身份，无法检查更新（jar 内元数据也没反查到项目）',
    );
  }

  // 4. 查远端版本列表并挑适配版本。

  try {
    final files = await fetchFiles(
      CenterItem(platform: platform, id: projectId),
    );
    if (files.isEmpty) {
      return ModUpdateInfo(
        filePath: m.path,
        fileName: m.fileName,
        status: ModUpdateStatus.error,
        currentVersion: m.modVersion,
        localized: localized,
        note: '远端未返回可用版本',
      );
    }
    // 硬过滤：只接受同一 MC 版本 + 同一加载器的文件。
    // 打分制（pickCenterFile 默认行为）在「远端只剩新版本」时会退而求其次，
    // 把 1.21 的 jar 装进 1.20.1 的实例，结局是游戏启动即崩。这里宁可不更新。
    final latest = pickCenterFile(
      files,
      gameVersion: gameVersion,
      loader: loader,
      requireCompatible: true,
    );
    if (latest == null) {
      return ModUpdateInfo(
        filePath: m.path,
        fileName: m.fileName,
        status: ModUpdateStatus.noCompatible,
        currentVersion: m.modVersion,
        localized: localized,
        note: '远端 ${files.length} 个文件里没有适配 '
            '${gameVersion.isEmpty ? '当前版本' : 'MC $gameVersion'}'
            '${loader.isEmpty ? '' : ' / $loader'} 的，已跳过（不会跨版本更新）。'
            '需要新版请手动核对后安装。',
      );
    }

    // 5. 已是最新？哈希命中或本地版本 >= 远端版本。
    final sameHash = currentHash.isNotEmpty &&
        latest.sha1 != null &&
        currentHash.toLowerCase() == latest.sha1!.toLowerCase();
    final upToDate = sameHash ||
        _versionAtLeast(
          m.modVersion,
          latest.version,
          gameVersion: gameVersion,
        );
    if (upToDate) {
      return ModUpdateInfo(
        filePath: m.path,
        fileName: m.fileName,
        status: ModUpdateStatus.upToDate,
        currentVersion: m.modVersion,
      localized: localized,
        latest: latest,
        note: '已是最新版本',
      );
    }

    // 6. 有更新：汉化 mod 一律跳过，提示重新汉化。
    if (localized) {
      return ModUpdateInfo(
        filePath: m.path,
        fileName: m.fileName,
        status: ModUpdateStatus.localizedNeedRetranslate,
        currentVersion: m.modVersion,
      localized: localized,
        latest: latest,
        note: '检测到已汉化（文件已被改写）。直接更新会丢失中文，'
            '请下载新版原版后重新汉化，勿直接覆盖。',
      );
    }

    return ModUpdateInfo(
      filePath: m.path,
      fileName: m.fileName,
      status: ModUpdateStatus.hasUpdate,
      currentVersion: m.modVersion,
      localized: localized,
      latest: latest,
      note: '可更新到 ${latest.version}',
    );
  } catch (e) {
    return ModUpdateInfo(
      filePath: m.path,
      fileName: m.fileName,
      status: ModUpdateStatus.error,
      currentVersion: m.modVersion,
      localized: localized,
      note: '检查失败：$e',
    );
  }
}

String _platformOf(ModNameRecord rec) {
  final s = rec.source.toLowerCase();
  if (s.contains('curseforge') || s.contains('curse')) return 'curseforge';
  return 'modrinth';
}

/// 比较 mod 版本：a >= b 返回 true。
///
/// mod 版本格式极杂（如 `1.20.1-forge-47.2.0`、`v3.0.0+1.20.1`），
/// 很多以 MC 版本开头。若 `gameVersion` 命中字符串里的 MC 版本片段，
/// 剥掉它再比真正的 mod 版本，避免「MC 版本 1.x < mod 版本 47.x」这类
/// 误判把已装最新版提示成可更新——那会诱导用户覆盖汉化成果。
///
/// 解析含糊时保守判为「已最新」（返回 true），宁可漏报也不误导更新。
bool _versionAtLeast(String a, String b, {String? gameVersion}) {
  final pa = _parseVersion(a, gameVersion: gameVersion);
  final pb = _parseVersion(b, gameVersion: gameVersion);
  if (pa == null || pb == null) {
    // 无法解析出数字：只有完全相同才算已最新，否则保守不报更新。
    return a.trim().toLowerCase() == b.trim().toLowerCase();
  }
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x > y) return true;
    if (x < y) return false;
  }
  return true;
}

/// 提取用于比较的版本数字段。命中 [gameVersion] 时优先取剩余段。
List<int>? _parseVersion(String s, {String? gameVersion}) {
  final matches = RegExp(r'(\d+(?:\.\d+)*)').allMatches(s).toList();
  if (matches.isEmpty) return null;
  int? mcIdx;
  final gv = gameVersion?.trim() ?? '';
  if (gv.isNotEmpty) {
    mcIdx = matches.indexWhere((m) => m.group(1) == gv);
  }
  // 命中 MC 版本且其后还有别的数字段（真正的 mod 版本）→ 用后者。
  if (mcIdx != null && mcIdx >= 0 && mcIdx + 1 < matches.length) {
    return _digits(matches[mcIdx + 1].group(1)!);
  }
  // 否则退回第一段数字（兼容纯 `47.2.0`、`2.1.0` 等常规版本）。
  return _digits(matches.first.group(1)!);
}

List<int> _digits(String s) =>
    s.split('.').map((e) => int.tryParse(e) ?? 0).toList();

Future<String> _defaultHashOf(String path) async =>
    sha1.convert(File(path).readAsBytesSync()).toString();

bool _defaultDisabledExists(String path) {
  final f = File(path);
  final name = f.uri.pathSegments.last;
  if (!name.toLowerCase().endsWith('.jar')) return false;
  final dir = f.parent.path;
  final sep = Platform.pathSeparator;
  return File('$dir$sep$name.disabled').existsSync();
}

String _nonexistentTablePath() {
  // 用一个绝不存在的文件路径，让 ModNameTable.load 返回空表。
  final sep = Platform.pathSeparator;
  return '${Directory.systemTemp.path}${sep}__mcworkshop_no_identity_table__.json';
}

/// 默认 jar 身份读取：从 fabric.mod.json / META-INF/mods.toml /
/// META-INF/neoforge.mods.toml / mcmod.info 拿 modId + version + name。
/// latin1 文件名兜底，兼容 GBK 中文整合包的 jar（同 mod_manager 的容错口径）。
JarIdentity readJarIdentityFromJar(String path) {
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final archive = ZipDecoder(filenameEncoding: latin1).decodeStream(input);
    String? fabricJson;
    String? modsToml;
    String? neoToml;
    String? mcmodInfo;
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final lower = f.name.replaceAll('\\', '/').toLowerCase();
      String text() {
        try {
          final bytes = f.readBytes();
          return bytes == null ? '' : utf8.decode(bytes, allowMalformed: true);
        } catch (_) {
          return '';
        }
      }

      if (lower == 'fabric.mod.json') {
        fabricJson = text();
      } else if (lower == 'meta-inf/mods.toml') {
        modsToml = text();
      } else if (lower == 'meta-inf/neoforge.mods.toml') {
        neoToml = text();
      } else if (lower == 'mcmod.info') {
        mcmodInfo = text();
      }
    }
    if (fabricJson != null) {
      try {
        final j = jsonDecode(fabricJson) as Map;
        return JarIdentity(
          modId: '${j['id'] ?? ''}',
          version: '${j['version'] ?? ''}',
          name: '${j['name'] ?? ''}',
        );
      } catch (_) {}
    }
    final toml = neoToml ?? modsToml;
    if (toml != null) {
      return JarIdentity(
        modId: _tomlValue(toml, 'modId'),
        version: _tomlValue(toml, 'version'),
        name: _tomlValue(toml, 'displayName'),
      );
    }
    if (mcmodInfo != null) {
      try {
        final decoded = jsonDecode(mcmodInfo);
        final first = decoded is List && decoded.isNotEmpty
            ? decoded.first
            : decoded is Map
                ? decoded['modList'] is List && (decoded['modList'] as List).isNotEmpty
                    ? (decoded['modList'] as List).first
                    : decoded
                : null;
        if (first is Map) {
          return JarIdentity(
            modId: '${first['modid'] ?? ''}',
            version: '${first['version'] ?? ''}',
            name: '${first['name'] ?? ''}',
          );
        }
      } catch (_) {}
    }
  } catch (_) {
    // 坏 jar / 非 zip → 无身份，交给上层返回 noIdentity。
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }
  return const JarIdentity();
}

/// mods.toml 里 `key = "value"` 的最简提取（够用，不上 TOML 解析器）。
String _tomlValue(String text, String key) {
  final m = RegExp('^\\s*$key\\s*=\\s*["\']([^"\']*)["\']', multiLine: true)
      .firstMatch(text);
  return m?.group(1) ?? '';
}

/// 默认项目反查：用 modId 搜 Modrinth，取标题/ slug 最贴近的一个。
Future<ResolvedProject> _defaultResolveProject(
  JarIdentity identity, {
  String loader = '',
}) async {
  try {
    final items = await searchCenter(
      identity.modId,
      kind: CenterKind.mod,
      loader: loader,
      platform: CenterPlatform.modrinth,
      limit: 5,
    );
    final id = identity.modId.toLowerCase().trim();
    // 优先 slug / 标题精确命中，否则取第一个结果。
    final exact = items.where((it) =>
        it.slug.toLowerCase() == id ||
        it.title.toLowerCase().replaceAll(' ', '') == id.replaceAll(' ', ''));
    final picked = exact.isNotEmpty ? exact.first : (items.isNotEmpty ? items.first : null);
    if (picked == null || picked.id.isEmpty) return const ResolvedProject(platform: '', projectId: '');
    return ResolvedProject(
      platform: picked.platform.isEmpty ? 'modrinth' : picked.platform,
      projectId: picked.id,
    );
  } catch (_) {
    return const ResolvedProject(platform: '', projectId: '');
  }
}
