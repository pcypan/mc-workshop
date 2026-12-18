/// Minecraft version json 的解析、规则匹配与继承（inheritsFrom）合并。
///
/// 纯 Dart（仅 dart:io / dart:convert），不依赖 Flutter，便于单测。
///
/// 覆盖三种形态：
/// 1. 现代格式（1.13+）：`arguments.game/jvm` 数组，元素可以是字符串，
///    也可以是 `{rules: [...], value: String|List}` 的条件参数；
/// 2. 旧格式（≤1.12）：`minecraftArguments` 单行字符串；
/// 3. 扁平合并格式（PCL / 整合包安装器常见）：没有 inheritsFrom，
///    libraries 已经是全量列表（本机 1.21.1-NeoForge 实例即此类）。
library;

import 'dart:convert';
import 'dart:io';

import '../core/zip_path_guard.dart' show isSafeRelativeZipPath;

/// 运行平台上下文。本软件只发布 Windows x64，默认值即实机环境；
/// 保留参数是为了单测能模拟 osx / linux / x86。
class OsContext {
  final String name;
  final String arch;
  final String version;
  const OsContext({
    this.name = 'windows',
    this.arch = 'x86_64',
    this.version = '10.0',
  });

  static const windows = OsContext();
}

/// 判断一条 rule 是否命中当前平台 / 特性。
bool ruleMatches(
  Map<String, dynamic> rule,
  OsContext os,
  Map<String, bool> features,
) {
  final osRule = rule['os'];
  if (osRule is Map) {
    final n = osRule['name'];
    // 注意：os.name 是「包含即要求相等」，不是「不等于才排除」。
    if (n is String && n.isNotEmpty && n != os.name) return false;
    final a = osRule['arch'];
    if (a is String && a.isNotEmpty && a != os.arch) return false;
    final v = osRule['version'];
    if (v is String && v.isNotEmpty) {
      try {
        if (!RegExp(v).hasMatch(os.version)) return false;
      } catch (_) {
        // 非法正则视为不命中，避免整条规则被误放行。
        return false;
      }
    }
  }
  final f = rule['features'];
  if (f is Map) {
    for (final e in f.entries) {
      final want = e.value == true;
      final have = features['${e.key}'] ?? false;
      if (want != have) return false;
    }
  }
  return true;
}

/// Mojang 规则的语义：按顺序取「最后一条命中规则」的 action；
/// 一条都没命中时默认允许（无 rules 也是允许）。
bool rulesAllow(
  List<dynamic>? rules, {
  OsContext os = OsContext.windows,
  Map<String, bool> features = const {},
}) {
  if (rules == null || rules.isEmpty) return true;
  var allowed = false;
  for (final r in rules) {
    if (r is! Map) continue;
    final m = Map<String, dynamic>.from(r);
    if (!ruleMatches(m, os, features)) continue;
    allowed = (m['action'] as String? ?? 'allow') == 'allow';
  }
  return allowed;
}

/// 一条 library 依赖。
class Library {
  final String name;
  final List<dynamic>? rules;
  final Map<String, dynamic>? artifact;
  final Map<String, dynamic>? classifiers;
  final Map<String, dynamic>? natives;
  final Map<String, dynamic>? extract;
  final Map<String, dynamic> raw;

  Library._(this.raw)
      : name = (raw['name'] as String?) ?? '',
        rules = raw['rules'] as List<dynamic>?,
        artifact = _artifactOf(raw),
        classifiers = _classifiersOf(raw),
        natives = _mapOf(raw['natives']),
        extract = _mapOf(raw['extract']);

  static Map<String, dynamic>? _mapOf(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : null;

  /// 原生库条目是否需要解压到 natives 目录。
  ///
  /// 标准写法是 `natives: {windows: "natives-windows"}`；但老整合包 / PCL
  /// 生成的扁平 json 里，同一个坐标常拆成两条：一条主 jar（带 artifact），
  /// 一条只有 `downloads.classifiers.natives-windows`（没有 natives 字段）。
  /// 后者同样要解压，否则 natives 目录缺 dll / so，启动即 UnsatisfiedLinkError。
  bool get needsNativeExtraction {
    if (isNativeArchive) return true;
    final c = classifiers;
    if (c == null || c.isEmpty) return false;
    if (artifact != null) return false;
    return c.keys.any((k) => k.startsWith('natives-'));
  }

  /// ≤1.12 的 Mojang 官方 json 把 natives 定义在 downloads.classifiers；
  /// 部分 PCL 扁平 json 则直接平铺在 library 上。两处都要读。
  static Map<String, dynamic>? _classifiersOf(Map<String, dynamic> raw) {
    final d = raw['downloads'];
    if (d is Map) {
      final c = d['classifiers'];
      if (c is Map) return Map<String, dynamic>.from(c);
    }
    return _mapOf(raw['classifiers']);
  }

  static Map<String, dynamic>? _artifactOf(Map<String, dynamic> raw) {
    final d = raw['downloads'];
    if (d is Map) {
      final a = d['artifact'];
      if (a is Map) return Map<String, dynamic>.from(a);
    }
    // 旧版 PCL / Forge 生成的 json 可能把 artifact 平铺在 library 上。
    if (raw['artifact'] is Map) {
      return Map<String, dynamic>.from(raw['artifact'] as Map);
    }
    return null;
  }

  factory Library.fromJson(Map<String, dynamic> json) => Library._(json);

  /// `group:artifact:version[:classifier][@ext]`
  List<String> get _parts {
    var n = name;
    if (n.contains('@')) n = n.split('@').first;
    return n.split(':');
  }

  String get group => _parts.isNotEmpty ? _parts[0] : '';
  String get artifactName => _parts.length > 1 ? _parts[1] : '';
  String get version => _parts.length > 2 ? _parts[2] : '';
  String? get classifier => _parts.length > 3 ? _parts[3] : null;

  /// 变体键：group + artifact + classifier（不含 version），用于平台规则
  /// 过滤后合并「同一坐标的不同版本」。
  /// 1.12.2 原版 json 里 lwjgl 有两组条目：`2.9.4-nightly-20150209`（规则
  /// allow 非 osx）与 `2.9.2-nightly-20140822`（规则仅 allow osx），两者
  /// group:artifact 相同、版本不同。不能预先按它去重，否则后者会把前者
  /// 覆盖掉，Windows 上 2.9.4 整个从 classpath 消失；先由 [allows] 过滤，
  /// 再按本键去重（保留后出现的子版本），见 [VersionMeta.librariesFor]。
  ///
  /// 扁平 version json（整合包 / PCL 生成）里，同一个 name 常拆成两条：
  /// 一条主 jar（无 natives 字段）+ 一条原生库（带 natives 字段或只有
  /// classifiers.natives-*），两者 classifier 都为 null。若不区分，后出现的
  /// natives 条目会覆盖主 jar 条目，导致主 jar 不进 classpath（lwjgl 丢失 →
  /// MemoryUtil 找不到）。因此原生库变体在变体键上追加 '@natives' 与主 jar
  /// 分开去重。
  String get key {
    final base = '$group:$artifactName:${classifier ?? ''}';
    // name 已带 classifier（标准 Mojang 1.13+ 格式）时天然与主 jar 区分，
    // 只有原生库 name 无 classifier 时才需要后缀。
    if (needsNativeExtraction && (classifier == null || classifier!.isEmpty)) {
      return '$base@natives';
    }
    return base;
  }

  /// 身份键：变体键 + version。同一 json 内完全相同的重复条目仍会去重；
  /// 父子合并时不同版本的库各自保留，平台规则过滤后再由
  /// [VersionMeta.librariesFor] 按变体键解析覆盖关系。
  String get identityKey => '$key:$version';

  bool allows(OsContext os, Map<String, bool> features) =>
      rulesAllow(rules, os: os, features: features);

  /// 该库是否为「需要解压到 natives 目录」的旧式原生库（≤1.12）。
  bool get isNativeArchive => natives != null && natives!.isNotEmpty;

  /// 旧式 natives 库在当前平台对应的 classifier（如 natives-windows-x86_64）。
  /// `${arch}` 会被替换成 64 / 32（Mojang 历史约定）。
  String? nativeClassifier(OsContext os) {
    final bits = os.arch == 'x86' ? '32' : '64';
    final n = natives;
    if (n != null) {
      final v = n[os.name];
      if (v is String && v.isNotEmpty) return v.replaceAll(r'${arch}', bits);
    }
    // 无 natives 字段、只有 classifiers 的条目：按 os 取 natives-<os>[-<arch>]。
    final c = classifiers;
    if (c == null) return null;
    final archKey = 'natives-${os.name}-$bits';
    if (c.containsKey(archKey)) return archKey;
    final osKey = 'natives-${os.name}';
    if (c.containsKey(osKey)) return osKey;
    return null;
  }

  /// 库文件相对于 libraries/ 的路径。
  /// 优先用 json 里的 artifact.path（官方精确值）；
  /// Fabric/Quilt/部分整合包生成的 json 没有 downloads，按 Maven 坐标推导。
  String? get relativePath {
    final p = artifact?['path'];
    // version.json 可来自用户导入的整合包。若 path 含 `../` 或盘符，
    // 直接拼进 libraries/ 会把下载写到游戏目录外（补全/安装都会中招）。
    // 用统一路径守卫拒绝，返回 null 让调用方跳过这条库。
    if (p is String && p.isNotEmpty) {
      return isSafeRelativeZipPath(p) ? p : null;
    }
    if (group.isEmpty || artifactName.isEmpty || version.isEmpty) return null;
    final dir = group.replaceAll('.', '/');
    final cls = classifier;
    final file = cls == null || cls.isEmpty
        ? '$artifactName-$version.jar'
        : '$artifactName-$version-$cls.jar';
    final rel = '$dir/$artifactName/$version/$file';
    return isSafeRelativeZipPath(rel) ? rel : null;
  }

  /// 下载地址。没有 downloads.url 时回退到 Maven Central 风格仓库。
  String? get downloadUrl {
    final u = artifact?['url'];
    if (u is String && u.isNotEmpty) return u;
    return null;
  }

  Map<String, dynamic>? get extractRules => extract;
}

/// argument 数组的单个元素：纯字符串，或带 rules 的条件参数。
class ArgumentEntry {
  final List<dynamic>? rules;
  final Object value; // String 或 List
  const ArgumentEntry({this.rules, required this.value});

  factory ArgumentEntry.fromJson(Object json) {
    if (json is String) return ArgumentEntry(value: json);
    if (json is Map) {
      final m = Map<String, dynamic>.from(json);
      return ArgumentEntry(
        rules: m['rules'] as List<dynamic>?,
        value: m['value'] ?? '',
      );
    }
    return ArgumentEntry(value: '$json');
  }

  /// 展开为参数列表（规则不命中时返回空）。
  List<String> expand({
    required OsContext os,
    required Map<String, bool> features,
  }) {
    if (!rulesAllow(rules, os: os, features: features)) return const [];
    final v = value;
    if (v is List) return [for (final e in v) '$e'];
    return ['$v'];
  }
}

/// 完整版本描述（已按需与父版本合并）。
class VersionMeta {
  final String id;
  final String? inheritsFrom;
  final String? mainClass;
  final String? jar;
  final String type;
  final String? assets;
  final String? assetIndexId;
  final String? assetIndexUrl;
  final int? javaMajorVersion;
  final List<Library> libraries;
  final List<ArgumentEntry> jvmArgs;
  final List<ArgumentEntry> gameArgs;
  final String? minecraftArguments;
  final String? clientVersion;
  final Map<String, dynamic>? loggingClient;
  final Map<String, dynamic> raw;

  VersionMeta._({
    required this.id,
    required this.inheritsFrom,
    required this.mainClass,
    required this.jar,
    required this.type,
    required this.assets,
    required this.assetIndexId,
    required this.assetIndexUrl,
    required this.javaMajorVersion,
    required this.libraries,
    required this.jvmArgs,
    required this.gameArgs,
    required this.minecraftArguments,
    required this.clientVersion,
    required this.loggingClient,
    required this.raw,
  });

  factory VersionMeta.fromJson(Map<String, dynamic> json, {String? fallbackId}) {
    final argRoot = json['arguments'];
    final jvm = <ArgumentEntry>[];
    final game = <ArgumentEntry>[];
    if (argRoot is Map) {
      final j = argRoot['jvm'];
      if (j is List) {
        for (final e in j) {
          jvm.add(ArgumentEntry.fromJson(e));
        }
      }
      final g = argRoot['game'];
      if (g is List) {
        for (final e in g) {
          game.add(ArgumentEntry.fromJson(e));
        }
      }
    }

    // 同一个 json 里可能有重复库（PCL/整合包安装器生成的扁平 json 常见，
    // 本机 1.21.1-NeoForge 实例就有 11 个重复项）。按 identityKey 去重保留
    // 最后一条，否则 NeoForge 的 BootstrapLauncher 会因为 union 文件系统里
    // 同一个 jar 出现两次而抛 "Duplicate key"，游戏根本起不来。
    // 注意不能只按 key 去重：1.12.2 同一 json 里 lwjgl 2.9.4 与 2.9.2 规则
    // 互斥，必须都留下，交给 librariesFor 按平台规则解析。
    final libs = <String, Library>{};
    final rawLibs = json['libraries'];
    if (rawLibs is List) {
      for (final l in rawLibs) {
        if (l is Map) {
          final lib = Library.fromJson(Map<String, dynamic>.from(l));
          libs[lib.identityKey] = lib;
        }
      }
    }

    final ai = json['assetIndex'];
    Map<String, dynamic>? assetIndex;
    if (ai is Map) assetIndex = Map<String, dynamic>.from(ai);

    final jv = json['javaVersion'];
    int? major;
    if (jv is Map && jv['majorVersion'] is num) {
      major = (jv['majorVersion'] as num).toInt();
    }

    final log = json['logging'];
    Map<String, dynamic>? logClient;
    if (log is Map && log['client'] is Map) {
      logClient = Map<String, dynamic>.from(log['client'] as Map);
    }

    return VersionMeta._(
      id: (json['id'] as String?) ?? fallbackId ?? '',
      inheritsFrom: json['inheritsFrom'] as String?,
      mainClass: json['mainClass'] as String?,
      jar: json['jar'] as String?,
      type: (json['type'] as String?) ?? 'release',
      assets: json['assets'] as String?,
      assetIndexId: (assetIndex?['id'] as String?) ?? json['assets'] as String?,
      assetIndexUrl: assetIndex?['url'] as String?,
      javaMajorVersion: major,
      libraries: libs.values.toList(growable: false),
      jvmArgs: jvm,
      gameArgs: game,
      minecraftArguments: json['minecraftArguments'] as String?,
      clientVersion: json['clientVersion'] as String?,
      loggingClient: logClient,
      raw: json,
    );
  }

  /// 子版本（this）覆盖父版本的字段。顺序语义：
  /// libraries 父在前、子在后；同 identityKey 覆盖（保持原位置），其余按
  /// 身份键追加。不同版本的同一变体先都保留，由 [librariesFor] 在平台
  /// 规则过滤后决定实际生效的那一条，避免提前去重误删规则互斥的条目。
  /// 参数列表父在前、子在后（现代加载器都这么拼）。
  VersionMeta mergeWithParent(VersionMeta parent) {
    final libMap = <String, Library>{};
    for (final l in parent.libraries) {
      libMap[l.identityKey] = l;
    }
    for (final l in libraries) {
      libMap[l.identityKey] = l;
    }
    return VersionMeta._(
      id: id,
      inheritsFrom: inheritsFrom,
      mainClass: mainClass ?? parent.mainClass,
      jar: jar ?? parent.jar,
      type: type.isEmpty ? parent.type : type,
      assets: assets ?? parent.assets,
      assetIndexId: assetIndexId ?? parent.assetIndexId,
      assetIndexUrl: assetIndexUrl ?? parent.assetIndexUrl,
      javaMajorVersion: javaMajorVersion ?? parent.javaMajorVersion,
      libraries: libMap.values.toList(growable: false),
      jvmArgs: [...parent.jvmArgs, ...jvmArgs],
      gameArgs: [...parent.gameArgs, ...gameArgs],
      minecraftArguments: minecraftArguments ?? parent.minecraftArguments,
      clientVersion: clientVersion ?? parent.clientVersion,
      loggingClient: loggingClient ?? parent.loggingClient,
      raw: {...parent.raw, ...raw},
    );
  }

  /// 按当前平台 / 特性解析出实际生效的库列表：
  /// 1. 先按 rules 过滤（1.12.2 的 lwjgl 2.9.4 / 2.9.2 在这一步只剩当前平台
  ///    需要的那一版）；
  /// 2. 再按变体键 [Library.key] 去重并保留后出现的一条，使子版本覆盖父版本
  ///    的同名库，同时避免同一个 jar 以不同版本重复进入 classpath。
  List<Library> librariesFor(OsContext os, Map<String, bool> features) {
    final resolved = <String, Library>{};
    for (final lib in libraries) {
      if (!lib.allows(os, features)) continue;
      resolved[lib.key] = lib;
    }
    return resolved.values.toList(growable: false);
  }

  /// 读取 `versions/<id>/<id>.json` 并向上解析 inheritsFrom。
  ///
  /// 允许父版本 json 缺失（扁平 json 不需要父）；缺失时返回自身并记警告。
  static VersionMeta load(
    String versionsDir,
    String id, {
    List<String>? warnings,
    int depth = 0,
  }) {
    if (depth > 8) {
      warnings?.add('版本继承层级过深（可能存在循环）：$id');
      return VersionMeta.fromJson(const {}, fallbackId: id);
    }
    // 版本 id 来自用户导入的整合包 json 的 inheritsFrom，不能含 `../` 或盘符，
    // 否则会跳出 versions/ 目录读任意文件（纵深防御）。
    if (!isSafeRelativeZipPath(id)) {
      throw VersionJsonMissing('版本 id 不安全：$id');
    }
    final sep = Platform.pathSeparator;
    final path = '$versionsDir$sep$id$sep$id.json';
    final f = File(path);
    if (!f.existsSync()) {
      throw VersionJsonMissing('版本描述文件不存在：$path');
    }
    final Map<String, dynamic> json;
    try {
      json = Map<String, dynamic>.from(
        jsonDecode(f.readAsStringSync()) as Map,
      );
    } catch (e) {
      throw VersionJsonMissing('版本描述文件损坏（$path）：$e');
    }
    final self = VersionMeta.fromJson(json, fallbackId: id);
    final parentId = self.inheritsFrom;
    if (parentId == null || parentId.isEmpty || parentId == id) return self;
    if (!isSafeRelativeZipPath(parentId)) {
      warnings?.add('父版本 id 不安全（$parentId），忽略继承');
      return self;
    }
    final parentPath = '$versionsDir$sep$parentId$sep$parentId.json';
    if (!File(parentPath).existsSync()) {
      warnings?.add('父版本 $parentId 未安装，按扁平 json 直接启动');
      return self;
    }
    final parent = load(
      versionsDir,
      parentId,
      warnings: warnings,
      depth: depth + 1,
    );
    return self.mergeWithParent(parent);
  }
}

class VersionJsonMissing implements Exception {
  final String message;
  const VersionJsonMissing(this.message);
  @override
  String toString() => message;
}

/// 版本实际使用的客户端 jar id。
/// 顺序：显式 `jar` 字段 > 自身 jar > 原版 clientVersion > 父版本 jar > 自身 id。
///
/// 启动体检与依赖补全必须共用这一套规则：否则体检查 A.jar、
/// 补全却下 B.jar，就会出现「补全后仍显示缺失」。
///
/// 父版本回退是真实场景必需的：PCL 懒人包里 Forge 子版本
/// （如 `1.18.2-forge-40.3.0`）只有自身 json，父版本目录只有 `1.18.2.jar`
/// 而没有 `1.18.2.json`。此时不能用子版本 id 凭空造一个 jar 说它缺失，
/// 因为游戏本来就该用父版本的客户端 jar。
String resolveJarId(String mcDir, VersionMeta meta) {
  final sep = Platform.pathSeparator;
  bool has(String id) =>
      File('$mcDir${sep}versions$sep$id$sep$id.jar').existsSync();

  final jar = meta.jar;
  if (jar != null && jar.isNotEmpty && has(jar)) return jar;
  if (has(meta.id)) return meta.id;
  final cv = meta.clientVersion;
  if (cv != null && cv.isNotEmpty && has(cv)) return cv;
  final parent = meta.inheritsFrom;
  if (parent != null && parent.isNotEmpty && has(parent)) return parent;
  return jar != null && jar.isNotEmpty ? jar : meta.id;
}

/// 解析资源索引 id。
///
/// 优先用 json 声明；父版本 json 缺失时（PCL 懒人包常见），从
/// `inheritsFrom` / 自身 id 中的 MC 版本号推断（1.18.2 → 1.18），
/// 而不是一律回退 `legacy` —— 那会让 1.13+ 的实例找不到资源索引、
/// 又因为没有下载地址而「点补全仍缺」。
String resolveAssetIndexId(VersionMeta meta) {
  final explicit = meta.assetIndexId ?? meta.assets;
  if (explicit != null && explicit.isNotEmpty) return explicit;
  final raw = meta.inheritsFrom ?? meta.id;
  final m = RegExp(r'^(\d+)\.(\d+)').firstMatch(raw);
  if (m != null) {
    final major = int.tryParse(m.group(1)!) ?? 0;
    final minor = int.tryParse(m.group(2)!) ?? 0;
    // 1.6 起资源索引按大版本分组（1.6 / 1.7 / … / 1.21）；更早才是 legacy。
    if (major == 1 && minor >= 6) return '1.$minor';
  }
  return 'legacy';
}
