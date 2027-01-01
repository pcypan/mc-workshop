/// jar 处理：扫描语言文件、重打包、备份、签名检测。
///
/// 移植自 Python 版 `mc_localizer_core.py` 的 find_lang_files / repack_jar /
/// has_signature / restore_backup 等。基于 `archive` 包读写 zip。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';

import 'localized_marker.dart';
import 'safe_fs.dart';

/// Minecraft 语言文件固定位于 assets/`modid`/lang/ 目录下
const String langMarker = '/lang/';

/// 返回 jar 内所有语言文件路径列表，例如 assets/examplemod/lang/en_us.json
///
/// 支持三种扩展名：
/// - `.json`：1.13+ 主流格式（扁平或嵌套 JSON）
/// - `.lang`：1.12 及更早 Forge 格式（key=value 文本）
/// - `.snbt`：1.20.4+ 引入的 SNBT 格式（结构与 JSON 兼容，Mojang 用 NBT 解析器读取）。
///   遗漏 snbt 会导致 2024 年以后的现代 mod 找不到语言文件而被整包判失败。
List<String> findLangFiles(String jarPath) =>
    JarReader.open(jarPath).langFiles();

/// 已解压 JAR 的只读视图：同一 JAR 多次读取时只解码一次 zip。
///
/// 旧代码每个语言目标都要重新打开并整包解码（findLangFiles / readEntry /
/// listAllEntries / zh 读取各一次），多命名空间 JAR 会被重复解码十余次。
/// 解析阶段改为共享一个 [JarReader]，zip 只解一次。
class JarReader {
  final String jarPath;
  final Archive _archive;

  JarReader._(this.jarPath, this._archive);

  factory JarReader.open(String jarPath) =>
      JarReader._(jarPath, _openZip(jarPath));

  /// 全部条目名（保持归档顺序）。
  List<String> get entryNames => [for (final f in _archive.files) f.name];

  bool hasEntry(String name) => _archive.files.any((f) => f.name == name);

  /// 读取条目字节；条目不存在时返回 null。
  List<int>? readEntryOrNull(String name) {
    for (final f in _archive.files) {
      if (f.name == name) return List<int>.from(f.content as List<int>);
    }
    return null;
  }

  /// 全部语言文件（assets/*/lang/*.json|.lang|.snbt），排序后返回。
  List<String> langFiles() {
    final result = <String>[];
    for (final file in _archive.files) {
      final name = file.name;
      if (name.contains(langMarker) &&
          (name.endsWith('.json') ||
              name.endsWith('.lang') ||
              name.endsWith('.snbt'))) {
        result.add(name);
      }
    }
    result.sort();
    return result;
  }

  /// 是否包含签名文件（META-INF/*.SF / *.RSA / *.DSA）。
  bool hasSignature() {
    for (final f in _archive.files) {
      final up = f.name.toUpperCase();
      if (up.startsWith('META-INF/') &&
          (up.endsWith('.SF') || up.endsWith('.RSA') || up.endsWith('.DSA'))) {
        return true;
      }
    }
    return false;
  }
}

/// 从语言文件路径提取语言代码，例如 en_us / zh_cn
String getLangCode(String langPath) {
  final base = langPath.split('/').last;
  final idx = base.lastIndexOf('.');
  return idx < 0 ? base : base.substring(0, idx);
}

/// 从 `assets/<namespace>/lang/en_us.json` 提取命名空间；异常路径返回 null。
String? langNamespaceOfEntry(String langPath) {
  final parts = langPath.replaceAll('\\', '/').split('/');
  final langIndex = parts.lastIndexOf('lang');
  if (langIndex <= 0 || langIndex >= parts.length - 1) return null;
  return parts[langIndex - 1];
}

/// 返回语言文件所在目录，例如 `assets/<namespace>/lang`。
String langDirectoryOfEntry(String langPath) {
  final normalized = langPath.replaceAll('\\', '/');
  final index = normalized.lastIndexOf('/lang/');
  if (index >= 0) return normalized.substring(0, index + '/lang'.length);
  final slash = normalized.lastIndexOf('/');
  return slash < 0 ? '' : normalized.substring(0, slash);
}

/// 读取 jar 内某个条目的字节内容
List<int> readEntry(String jarPath, String entryName) {
  final data = JarReader.open(jarPath).readEntryOrNull(entryName);
  if (data != null) return data;
  throw Exception('jar 中找不到条目: $entryName');
}

/// 列出 jar 内所有条目名
List<String> listAllEntries(String jarPath) =>
    JarReader.open(jarPath).entryNames;

/// 根据源语言文件路径，推算中文语言文件路径（zh_cn 加同后缀）
String zhEntryName(String langEntry) {
  final lastSlash = langEntry.lastIndexOf('/');
  final directory = lastSlash < 0 ? '' : langEntry.substring(0, lastSlash);
  final idx = langEntry.lastIndexOf('.');
  final ext = idx < 0 ? '' : langEntry.substring(idx);
  return '$directory/zh_cn$ext';
}

/// 检查 jar 是否包含签名文件（META-INF/*.SF / *.RSA / *.DSA）
bool hasSignature(String jarPath) => JarReader.open(jarPath).hasSignature();

Archive _openZip(String jarPath) {
  final bytes = File(jarPath).readAsBytesSync();
  return ZipDecoder().decodeBytes(bytes);
}

/// 已压缩/已编码的素材格式：zip 里再压缩只会浪费 CPU 且体积几乎不变。
/// 这些条目在重打包时用 store（compress=false），豆包实测 73MB 包 4.4x 提速。
final Set<String> _storeExts = {
  '.png', '.jpg', '.jpeg', '.ogg', '.mp3', '.webp', '.gif', '.zip', '.jar',
  '.ttf', '.otf', '.mp4', '.webm', '.wav', '.flac', '.aac', '.wma',
  '.woff', '.woff2', '.gz', '.7z', '.lzma', '.xz',
};

bool _shouldStore(String name) {
  final lower = name.toLowerCase();
  for (final ext in _storeExts) {
    if (lower.endsWith(ext)) return true;
  }
  return false;
}

/// 翻译时原版 jar 的处置方式。
///
/// 备份统一用 PCL 启动器识别的 `xxx.jar.disabled` 后缀（PCL 显示为「已禁用」，
/// 可随时切回），不再用 PCL 不认的 `xxx.jar.backup`。
enum JarBackupMode {
  /// 只换后缀：复制一份 `xxx.jar.disabled` 作备份，原 `xxx.jar` 保留且仍启用。
  /// 之后照常点「应用汉化」禁用原版即可。
  copyDisabled,

  /// 翻译即禁用原版：打包完成后把 `xxx.jar` 直接重命名为
  /// `xxx.jar.disabled`，不额外复制。PCL 里立刻是「原版禁用 + 汉化版启用」，
  /// 无需再点「应用汉化」。
  disableOriginal,

  /// 不生成备份、不改动原版（对应旧的 noBackup=true）。
  none,
}

/// 在汉化产物写完之后处置原版，返回 (备份路径, 警告)。
///
/// 必须在 [jarPath] 的内容读取完毕、输出文件写好之后调用：
/// [JarBackupMode.disableOriginal] 会重命名原 jar，提前做会让后续读不到源文件。
/// 备份恒放在**原 jar 同目录**（PCL 只扫 mods 目录），不受 outDir 影响。
/// 已有同名 `.disabled`（硬编码写回的原版备份 / 上次翻译留下的）一律不覆盖：
/// copy 模式直接复用，disable 模式避让成 `.disabled.N`。
/// 失败只回传警告、不抛出，保证汉化产物不因备份失败而丢失。
(String?, String?) _applyBackup(String jarPath, JarBackupMode mode) {
  if (mode == JarBackupMode.none) return (null, null);
  final disabled = '$jarPath.disabled';
  try {
    if (mode == JarBackupMode.copyDisabled) {
      if (!File(disabled).existsSync()) {
        File(jarPath).copySync(disabled);
      }
      return (disabled, null);
    }
    var target = disabled;
    var n = 1;
    while (File(target).existsSync()) {
      target = '$disabled.$n';
      n++;
    }
    File(jarPath).renameSync(target);
    return (target, null);
  } catch (e) {
    return (null, '原版备份失败（汉化产物已生成）：$e');
  }
}

/// 原版备份失败：用于「即将覆盖原文件」的场景，必须中止写回。
///
/// 非就地模式（输出 xxx_zh_cn.jar、原文件不动）仍可保留旧行为：
/// 备份失败只回警告；只有原地覆盖才抛本异常，避免无声丢失原版。
class BackupFailedException implements Exception {
  final String message;
  const BackupFailedException(this.message);
  @override
  String toString() => message;
}

/// 公开备份原语：按 [mode] 处置原版 jar，返回 (备份路径, 警告)。
/// 供 Patchouli / 硬编码等原地改写模块复用，统一 `.disabled` 口径。
/// 语义与 [_applyBackup] 完全一致（同目录、已存在不覆盖、disable 模式避让）。
(String?, String?) backupJarOriginal(String jarPath, JarBackupMode mode) =>
    _applyBackup(jarPath, mode);

/// 强制备份原语：备份失败即抛 [BackupFailedException]，调用方不得继续覆盖原文件。
///
/// 供原地改写（硬编码 / Patchouli）与就地翻译使用。[mode] 为 [JarBackupMode.none]
/// 时用户明确放弃备份，直接放行。返回备份路径（无备份时为 null）。
String? backupJarOriginalOrThrow(String jarPath, JarBackupMode mode) {
  final (backupPath, warning) = _applyBackup(jarPath, mode);
  if (warning != null) throw BackupFailedException(warning);
  return backupPath;
}

/// 重打包的纯计算部分：解压 → 写入 zh 语言文件 → 重新压缩。
/// （**不再去签名**：签名 jar 在 [repackJar] 入口就被拦下，根本走不到这里。）
///
/// 同步版与 isolate 版共用本函数，避免两份逐字重复的逻辑日后改出一处漏改。
/// 不碰磁盘，可安全放进 Isolate.run。
({List<int> bytes, bool signed}) _buildRepackedJarBytes(
  String jarPath,
  Map<String, List<int>> zhBytesByEntry,
) {
  final signed = hasSignature(jarPath);
  final inArchive = _openZip(jarPath);
  final outArchive = Archive();
  for (final item in inArchive.files) {
    final name = item.name;
    // 跳过旧中文（可能是多命名空间里的任意一个），稍后统一写入新内容
    if (zhBytesByEntry.containsKey(name)) continue;
    // 旧标记一并丢弃，避免同一个 jar 里出现两份指纹。
    if (name == kLocalizedMarkerEntry) continue;
    // 注意：这里**不再**剥离 META-INF/*.SF / *.RSA / *.DSA。
    // 早期实现会「重打包即去签名」，结果 1.12 Forge 加载时抛
    // FMLFingerprintViolationEvent，iChun 的 Ding 收到该事件必 NPE，
    // 整包直接崩在 mod 加载阶段。签名 jar 现在一律在 repackJar 入口拦掉。
    final content = List<int>.from(item.content as List<int>);
    final f = ArchiveFile.bytes(name, content)
      ..compression = !_shouldStore(name) &&
              item.compression != CompressionType.none
          ? CompressionType.deflate
          : CompressionType.none;
    outArchive.addFile(f);
  }
  zhBytesByEntry.forEach((entry, zhBytes) {
    outArchive.addFile(ArchiveFile.bytes(entry, zhBytes));
  });
  // 写入汉化指纹：让下载/校验链路知道这个 jar 已被改写，
  // 不能再用原版清单的大小与 SHA1 去判定（否则会删掉汉化重下）。
  addMarkerToArchive(
    outArchive,
    LocalizedMarker(
      lang: zhBytesByEntry.keys.join(','),
      sourceName: File(jarPath).uri.pathSegments.last,
      sourceSize: _safeFileLength(jarPath),
      at: DateTime.now().toIso8601String(),
    ),
  );
  final outBytes = ZipEncoder().encode(outArchive);
  return (bytes: outBytes, signed: signed);
}

int _safeFileLength(String path) {
  try {
    return File(path).lengthSync();
  } catch (_) {
    return 0;
  }
}

/// 重打包 jar：把中文语言文件写入并输出新 jar，保留其余条目原样。
///
/// 返回 (outPath, backupPath, signed)；[backupMode] 优先于 [noBackup]，
/// 两者都不传时默认 [JarBackupMode.copyDisabled]（PCL 的 .disabled 格式）。
///
/// **带签名的 jar 一律不改写**：返回 [JarRepackResult.skippedSigned]，
/// 不产出文件、不做备份、不写台账。调用方应把语言文件改走汉化资源包
/// （`resourcepacks/mcworkshop_zh/assets/<modid>/lang/zh_cn.*`），
/// 资源包优先级高于 mod 自带资源，运行期覆盖同样生效且不碰签名。
JarRepackResult repackJar(
  String jarPath,
  String langEntry,
  List<int> zhBytes, {
  String? outDir,
  bool noBackup = false,
  JarBackupMode? backupMode,
  bool inPlace = false,
}) {
  if (hasSignature(jarPath)) {
    return JarRepackResult.skippedSigned(jarPath, langEntry);
  }
  final result = _repackJarCore(
    jarPath,
    {zhEntryName(langEntry): zhBytes},
    outDir: outDir,
    noBackup: noBackup,
    backupMode: backupMode,
    inPlace: inPlace,
  );
  _recordLedgerFor(result, langEntry, jarPath);
  return result;
}

/// 重打包并写入：把 [zhBytesByEntry]（zh 条目名 → 字节）一次性写进同一个新 jar。
///
/// 同步与 isolate 版共用的主体；不写台账（台账在 UI isolate 由调用方记录）。
JarRepackResult _repackJarCore(
  String jarPath,
  Map<String, List<int>> zhBytesByEntry, {
  String? outDir,
  bool noBackup = false,
  JarBackupMode? backupMode,
  bool inPlace = false,
}) {
  final dir = outDir ?? File(jarPath).parent.path;
  final base = File(jarPath).uri.pathSegments.last;
  final dot = base.lastIndexOf('.');
  final stem = dot < 0 ? base : base.substring(0, dot);
  final sep = Platform.pathSeparator;
  // 就地模式：汉化产物直接占用原文件名（不带 _zh_cn），原版另存 .disabled。
  final outPath = inPlace ? jarPath : '$dir$sep${stem}_zh_cn.jar';
  final built = _buildRepackedJarBytes(jarPath, zhBytesByEntry);
  final signed = built.signed;
  final outBytes = built.bytes;
  if (inPlace) {
    // 必须先备份原版、再覆盖写同名文件；否则原内容会被汉化产物冲掉，
    // 备份就变成汉化版了。已有 .disabled 一律复用（保留最初原版）。
    // inPlace 下 disableOriginal 与 copyDisabled 结果相同（原版存 .disabled、
    // 汉化占原名），但前者会在 .disabled 已存在时避让出 .disabled.N 造成多份备份，
    // 故归一为 copyDisabled；仅 noBackup/ none 被尊重。
    final mode = backupMode ??
        (noBackup ? JarBackupMode.none : JarBackupMode.copyDisabled);
    final effective = mode == JarBackupMode.disableOriginal
        ? JarBackupMode.copyDisabled
        : mode;
    final (backupPath, backupWarning) = _applyBackup(jarPath, effective);
    // fail-closed：就地模式 outPath == jarPath，备份没成功就绝不能覆盖，
    // 否则原版（唯一的英文原件）会被无声冲掉且无法还原。
    if (backupWarning != null) {
      throw BackupFailedException('$backupWarning；已中止写回，原版 jar 未改动');
    }
    File(outPath).writeAsBytesSync(outBytes);
    return JarRepackResult(outPath, backupPath, signed);
  }
  // 非就地模式输出独立文件，原文件不动，备份失败只回警告不阻断。
  File(outPath).writeAsBytesSync(outBytes);
  final (backupPath, backupWarning) = _applyBackup(
    jarPath,
    backupMode ??
        (noBackup ? JarBackupMode.none : JarBackupMode.copyDisabled),
  );
  return JarRepackResult(outPath, backupPath, signed,
      backupWarning: backupWarning);
}

/// 把「这个路径已汉化」记进台账，让后续下载校验 O(1) 认出它，
/// 不必每次打开 zip 找指纹。台账未初始化时静默跳过。
void _recordLedgerFor(JarRepackResult result, String lang, String sourceJar) {
  try {
    LocalizedLedger.instance?.record(
      result.outPath,
      lang: lang,
      sourceSize: _safeFileLength(sourceJar),
    );
  } catch (_) {
    // 台账只是加速与兜底，失败不影响汉化产物本身。
  }
}

/// repackJar 的 isolate 版本：整段解压+重压缩移出 UI isolate，
/// 大包不再冻结窗口（豆包 A3：73MB 包同步跑会白屏 5.5s）。
Future<JarRepackResult> repackJarAsync(
  String jarPath,
  String langEntry,
  List<int> zhBytes, {
  String? outDir,
  bool noBackup = false,
  JarBackupMode? backupMode,
  bool inPlace = false,
}) => repackJarMultiAsync(
  jarPath,
  {langEntry: zhBytes},
  outDir: outDir,
  noBackup: noBackup,
  backupMode: backupMode,
  inPlace: inPlace,
);

/// 一次性重打包并写入多个语言文件（多命名空间 JAR 的 isolate 版）。
///
/// [zhBytesByLang] 的键是**源语言条目**（如 `assets/a/lang/en_us.json`），
/// 内部换算成对应的 `zh_cn` 路径一起写进同一个 jar：旧实现按命名空间逐份
/// 重打包时，每份都从原 jar 重建，后写的会把先写的语言文件覆盖掉。
Future<JarRepackResult> repackJarMultiAsync(
  String jarPath,
  Map<String, List<int>> zhBytesByLang, {
  String? outDir,
  bool noBackup = false,
  JarBackupMode? backupMode,
  bool inPlace = false,
}) async {
  if (zhBytesByLang.isEmpty) {
    throw ArgumentError.value(zhBytesByLang, 'zhBytesByLang', '至少需要一个语言文件');
  }
  final firstLang = zhBytesByLang.keys.first;
  if (hasSignature(jarPath)) {
    // 与同步版同一道闸：签名 jar 不写回，改走资源包/跳过。
    return JarRepackResult.skippedSigned(jarPath, firstLang);
  }
  final lang = zhBytesByLang.keys.join(',');
  final entries = <String, List<int>>{
    for (final e in zhBytesByLang.entries) zhEntryName(e.key): e.value,
  };
  // 与 _repackJarCore 完全一致：备份/签名标记/store 优化全保留（签名 jar 已在上方拦掉）
  final result = await Isolate.run(
    () => _repackJarCore(
      jarPath,
      entries,
      outDir: outDir,
      noBackup: noBackup,
      backupMode: backupMode,
      inPlace: inPlace,
    ),
  );
  // 台账在 UI isolate 写：Isolate.run 里的单例不共享，那里写等于没写。
  _recordLedgerFor(result, lang, jarPath);
  return result;
}

/// 重打包结果
class JarRepackResult {
  final String outPath;
  final String? backupPath;
  final bool signed;
  /// 备份/禁用原版失败时的说明。仅非就地模式（输出独立文件、原文件不动）
  /// 会带回本警告；就地模式遇到备份失败会抛 BackupFailedException 并中止写回。
  final String? backupWarning;

  /// 因原 jar 带签名而**整包跳过**改写：没有产出文件、没有备份。
  ///
  /// 调用方看到 true 时不能把 [outPath] 当真实文件用（此处为空串）。
  final bool skippedSigned;

  /// 跳过原因（给 UI/日志直出的人话）。
  final String? skipReason;

  /// 本该写入的中文条目名，便于调用方把它落到汉化资源包里。
  final String? zhEntry;

  JarRepackResult(this.outPath, this.backupPath, this.signed,
      {this.backupWarning})
      : skippedSigned = false,
        skipReason = null,
        zhEntry = null;

  /// 签名 jar 跳过改写的固定结果。
  JarRepackResult.skippedSigned(String jarPath, String langEntry)
      : outPath = '',
        backupPath = null,
        signed = true,
        backupWarning = null,
        skippedSigned = true,
        skipReason =
            '${File(jarPath).uri.pathSegments.last} 带签名（META-INF/*.SF），'
                '改写会触发 Forge 指纹校验（1.12 的 Ding 会因此崩溃），已改为不改写',
        zhEntry = zhEntryName(langEntry);
}

/// 备份文件的带序号后缀：`xxx.jar.disabled.1` / `xxx.jar.backup.2`。
///
/// 这些名字是本文件自己造出来的：[_applyBackup] 的禁用模式在
/// `xxx.jar.disabled` 已存在时避让成 `.disabled.N`，[installToModsDir] 在应用
/// 汉化时也会把旧的 `.disabled` 挪成 `.disabled.N`。还原侧必须认识它们，
/// 否则用户只能手动改名。只认纯数字序号，避免把 `.disabled.bak` 之类
/// 用户手动改名的文件误当备份。
final RegExp _numberedBackupSuffix = RegExp(r'^\.(disabled|backup)\.(\d+)$');

/// `xxx.jar.disabled.N` 形式的文件名（用于扫描/拖入时过滤禁用文件）。
final RegExp _numberedDisabledJarName = RegExp(r'\.jar\.disabled\.\d+$');

/// 判断文件名是否是 PCL 的禁用 mod（含同名避让生成的序号备份）。
/// 目录扫描与拖入过滤共用，避免同一命名规则在两处各写一份。
bool isDisabledModFileName(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.jar.disabled') ||
      _numberedDisabledJarName.hasMatch(lower);
}

/// 列出 [jarPath] 同目录下所有**现存**的备份文件，按还原优先级排序。
///
/// 识别 `.disabled` 家族（PCL 标准 `xxx.jar.disabled` + 同名避让
/// `xxx.jar.disabled.N`）与 `.backup` 家族（旧版 `xxx.jar.backup` +
/// `xxx.jar.backup.N`）。排序规则：
/// 1. `.disabled` 家族整体优先于 `.backup` 家族（既有约定）；
/// 2. 同族内按**修改时间降序**——两处生成路径的「谁更新」并不一致：
///    [_applyBackup] 把新原版避让成 `.disabled.N`（序号文件更新），
///    [installToModsDir] 则把旧备份挤到 `.disabled.N`（固定名更新），
///    只有时间戳能同时判对；
/// 3. 时间戳相同或读不到时按序号降序，最后按路径兜底保证稳定。
///
/// 前缀必须精确等于 jar 文件名；目录不可读时静默退回固定名探测，不抛异常。
List<String> backupCandidates(String jarPath) {
  final sep = Platform.pathSeparator;
  final dirPath = File(jarPath).parent.path;
  final jarName = jarPath.replaceAll('\\', '/').split('/').last;
  final found = <({String path, int group, int seq, DateTime modified})>[];
  final seen = <String>{};

  void collect(String name) {
    if (!name.startsWith(jarName)) return;
    final suffix = name.substring(jarName.length);
    final int group;
    var seq = 0;
    if (suffix == '.disabled') {
      group = 0;
    } else if (suffix == '.backup') {
      group = 1;
    } else {
      final m = _numberedBackupSuffix.firstMatch(suffix);
      if (m == null) return;
      group = m.group(1) == 'disabled' ? 0 : 1;
      seq = int.tryParse(m.group(2)!) ?? 0;
    }
    final path = '$dirPath$sep$name';
    if (!seen.add(path)) return;
    // File.existsSync 对「同名目录」返回 false，不会把目录当备份文件。
    if (!File(path).existsSync()) return;
    DateTime modified;
    try {
      modified = File(path).statSync().modified;
    } catch (_) {
      modified = DateTime.fromMillisecondsSinceEpoch(0);
    }
    found.add((path: path, group: group, seq: seq, modified: modified));
  }

  collect('$jarName.disabled');
  collect('$jarName.backup');
  try {
    for (final entity in Directory(dirPath).listSync(followLinks: false)) {
      collect(entity.path.replaceAll('\\', '/').split('/').last);
    }
  } catch (_) {
    // 目录不可读 / 扫描中途被删：固定名已单独探测过，仍有可用结果
  }
  found.sort((a, b) {
    final g = a.group.compareTo(b.group);
    if (g != 0) return g;
    final t = b.modified.compareTo(a.modified); // 最近修改的优先
    if (t != 0) return t;
    final s = b.seq.compareTo(a.seq); // 时间戳相同时序号大的优先
    if (s != 0) return s;
    return a.path.compareTo(b.path);
  });
  return [for (final e in found) e.path];
}

/// 从备份覆盖回原 jar，返回 (ok, msg)。
///
/// 候选由 [backupCandidates] 统一提供（PCL `.disabled` / 避让序号
/// `.disabled.N` / 旧版 `.backup`）。新语义：**移动**——把备份文件改名回
/// 原文件名，备份本身被消耗（不再保留），与「禁用/还原」互斥开关一致。
/// 覆盖前若原 jar 已存在（如先翻译后还原），直接删除以让位给原版。
/// 某个候选移动失败时继续尝试下一个，全部失败才返回错误。
(bool, String) _restoreFromCandidates(String jarPath) {
  final candidates = backupCandidates(jarPath);
  if (candidates.isEmpty) {
    final name = jarPath.replaceAll('\\', '/').split('/').last;
    return (
      false,
      '未找到备份文件：$name.disabled、$name.disabled.N（N 为序号）'
          '或 $name.backup',
    );
  }
  String? lastError;
  for (final backup in candidates) {
    final target = File(jarPath);
    File? staged;
    var cleanupWarning = '';
    try {
      // 安全顺序：先把当前汉化版改名暂存，再把备份移回原名。
      // 绝不能「先删后改名」——中途失败会同时丢掉汉化产物和备份入口。
      if (target.existsSync()) {
        final baseTemp = '$jarPath.restore_tmp';
        var tempPath = baseTemp;
        var n = 1;
        while (File(tempPath).existsSync()) {
          tempPath = '$baseTemp.$n';
          n++;
        }
        target.renameSync(tempPath);
        staged = File(tempPath);
      }
      File(backup).renameSync(jarPath);
      if (staged != null) {
        if (deleteFileVerified(staged.path) != DeleteOutcome.deleted) {
          cleanupWarning =
              '（临时文件 ${staged.uri.pathSegments.last} 未能清理，请手动删除）';
        }
      }
      return (
        true,
        '已还原：${File(jarPath).uri.pathSegments.last}'
            '（${File(backup).uri.pathSegments.last} 已移回原文件，备份不再保留）'
            '$cleanupWarning',
      );
    } catch (e) {
      lastError = e.toString();
      // 回滚：备份没移成功就把暂存的汉化版放回原名，保证用户产物不丢。
      if (staged != null) {
        try {
          if (!target.existsSync()) {
            staged.renameSync(jarPath);
          } else {
            deleteFileVerified(staged.path);
          }
        } catch (_) {
          lastError = '$lastError；暂存文件 ${staged.path} 需手动处理';
        }
      }
    }
  }
  return (false, '还原失败：$lastError');
}

/// 一键还原：优先把 PCL 格式的 `jarPath.disabled` **移动**回原 jar，兼容
/// 同名避让生成的 `jarPath.disabled.N` 与旧版 `jarPath.backup`
/// （备份被消耗，不再保留）。返回 (ok, msg)。
(bool, String) restoreBackup(String jarPath) =>
    _restoreFromCandidates(jarPath);

/// 撤销一次还原：还原是「备份移回原名」，所以撤销要做两件事——
/// 把当前原版字节写回 `$jarPath.disabled`（复原备份），再把调用
/// [restoreBackup] 前快照的汉化字节写回原文件。这样磁盘状态完全回到还原前。
(bool, String) undoRestoreBackup(String jarPath, List<int> previousBytes) {
  try {
    final current = File(jarPath).readAsBytesSync();
    final disabled = '$jarPath.disabled';
    File(disabled).writeAsBytesSync(current);
    File(jarPath).writeAsBytesSync(previousBytes);
    return (true, '已撤销还原，原 jar 与 .disabled 备份均已恢复');
  } catch (e) {
    return (false, '撤销失败：$e');
  }
}

/// 批量撤销快照：还原前为每个 jar 记录「将被消耗的备份路径」与「汉化版字节」。
/// Flutter 版本 < 3 也可用普通类，避免 Record 语法兼容问题。
class UndoRestoreEntry {
  final String backupPath;
  final List<int> localizedBytes;
  const UndoRestoreEntry(this.backupPath, this.localizedBytes);
}

/// 撤销一次批量还原：把当前原版字节写回各自原本的备份路径（可能是
/// `.disabled` / `.disabled.N` / `.backup`），再把还原前的汉化字节写回原文件。
/// 单项失败不影响其余项，返回成功数；失败原因写入可选的 [errors] 供 UI 提示，
/// 不再用空 catch 静默吞掉。快照只在 SnackBar 有效期内持有，随它释放。
int undoRestoreBatch(
  Map<String, UndoRestoreEntry> snapshots, {
  List<String>? errors,
}) {
  var ok = 0;
  snapshots.forEach((jarPath, snap) {
    try {
      final current = File(jarPath).readAsBytesSync();
      File(snap.backupPath).writeAsBytesSync(current);
      File(jarPath).writeAsBytesSync(snap.localizedBytes);
      ok++;
    } catch (e) {
      errors?.add('${File(jarPath).uri.pathSegments.last}：$e');
    }
  });
  return ok;
}

/// [jarPath] 是否存在可还原的备份（含 `.disabled.N` 序号备份）。
/// 固定名先快速探测，避免批量页为每个 jar 都列一次目录。
bool hasBackup(String jarPath) {
  if (File('$jarPath.disabled').existsSync()) return true;
  if (File('$jarPath.backup').existsSync()) return true;
  return backupCandidates(jarPath).isNotEmpty;
}

/// 批量还原时单项的结果。
class BackupRestoreItem {
  final String jarPath;
  final bool ok;

  /// 备份来源说明或错误原因。
  final String msg;

  /// 没有备份文件、未做任何改动（不计入失败）。
  final bool skipped;

  const BackupRestoreItem(this.jarPath, this.ok, this.msg, this.skipped);
}

/// 批量还原的汇总结果。
class BackupRestoreResult {
  final List<BackupRestoreItem> items;
  const BackupRestoreResult(this.items);

  int get total => items.length;
  int get restored => items.where((e) => e.ok && !e.skipped).length;
  int get skipped => items.where((e) => e.skipped).length;
  int get failed => items.where((e) => !e.ok).length;
  int get succeeded => total - failed;
}

/// 批量把备份覆盖回原 jar：路径去重、单项失败不影响其余项。
///
/// 备份来源与 [restoreBackup] 一致（优先 `xxx.jar.disabled`，兼容旧
/// `xxx.jar.backup`）；**备份文件本身与汉化产物都不删除**。
/// 无备份的项记为 skipped（ok=true 但不改动），不算失败。
BackupRestoreResult restoreBackupBatch(Iterable<String> jarPaths) {
  final seen = <String>{};
  final out = <BackupRestoreItem>[];
  for (final path in jarPaths) {
    if (!seen.add(path)) continue;
    if (!hasBackup(path)) {
      out.add(
        BackupRestoreItem(
          path,
          true,
          '无备份可还原：${File(path).uri.pathSegments.last}',
          true,
        ),
      );
      continue;
    }
    final (ok, msg) = restoreBackup(path);
    out.add(BackupRestoreItem(path, ok, msg, false));
  }
  return BackupRestoreResult(out);
}

/// 还原硬编码写回前的备份：与 [restoreBackup] 共用同一套候选
/// （`xxx.jar.disabled` / `xxx.jar.disabled.N` / 旧版 `xxx.jar.backup`）。
/// 独立保留此入口供硬编码 tab 使用，行为与 [restoreBackup] 完全一致。
(bool, String) restoreHardcodedBackup(String jarPath) =>
    _restoreFromCandidates(jarPath);

/// 从汉化输出文件名推导原版 jar 名：demo_zh_cn.jar → demo.jar。
/// 无 `_zh_cn` 后缀时返回原名。
String stripZhSuffix(String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot < 0) return fileName;
  final stem = fileName.substring(0, dot);
  final ext = fileName.substring(dot);
  if (stem.endsWith('_zh_cn')) {
    return '${stem.substring(0, stem.length - 6)}$ext'; // 去掉 _zh_cn
  }
  return fileName;
}

/// 检查目标目录中是否已存在与 [srcPath] 冲突的 jar：
/// UI 层已改用 [applyLocalizedInPlace]（原目录应用），此函数保留为通用安装能力。
/// - 同名文件（含已禁用的 `xxx.jar.disabled` 及序号备份 `.disabled.N`）；
/// - 汉化输出 `xxx_zh_cn.jar` 时，原版 `xxx.jar`（含备份）也视为冲突。
bool modsTargetExists(String srcPath, String modsDir) {
  if (modsDir.isEmpty) return false;
  final sep = Platform.pathSeparator;
  final fileName = srcPath.replaceAll('\\', '/').split('/').last;
  final target = '$modsDir$sep$fileName';
  if (File(target).existsSync()) return true;
  if (hasBackup(target)) return true;
  final originalName = stripZhSuffix(fileName);
  if (originalName != fileName) {
    final orig = '$modsDir$sep$originalName';
    return File(orig).existsSync() || hasBackup(orig);
  }
  return false;
}

/// 把 [srcPath]（汉化后 jar 或下载的 mod）复制到指定目标目录。
///
/// 智能处理同名/原版冲突，配合 PCL 启动器的 mod 管理：
/// - 安装的是 `xxx_zh_cn.jar` 时，检测目标目录中是否有原版 `xxx.jar`（或
///   已禁用的 `xxx.jar.disabled`）：
///   [removeOriginal] 为 true → **只删除启用的原版 `xxx.jar`**，
///   同目录 `xxx.jar.disabled`（翻译时保留的原版备份）一律不动；
///   false → 把原版重命名为 `xxx.jar.disabled` 留在同一文件夹内
///   （PCL 会识别为「已禁用」状态，用户可在启动器里随时切换启用/禁用）。
/// - 非汉化文件（无 `_zh_cn` 后缀）目标已存在时：同上，重命名为
///   `xxx.jar.disabled` 或删除后覆盖。
/// - 源文件已在目标目录时（原地应用）：不复制、不删除自己，只处理原版。
/// - 返回 (ok, 目标路径或错误信息)。
(bool, String) installToModsDir(
  String srcPath,
  String modsDir, {
  bool removeOriginal = false,
}) {
  if (modsDir.isEmpty) {
    return (false, '未设置目标目录');
  }
  final dir = Directory(modsDir);
  if (!dir.existsSync()) {
    return (false, '目标目录不存在：$modsDir');
  }
  final sep = Platform.pathSeparator;
  final fileName = srcPath.split(sep).last;
  final target = '$modsDir$sep$fileName';
  final originalName = stripZhSuffix(fileName);
  final originalTarget = originalName == fileName
      ? target
      : '$modsDir$sep$originalName';
  try {
    // 1) 处理原版冲突（汉化 jar 与 mods 中已装原版/已禁用原版）
    var handledOriginal = false;
    var deletedEnabledOriginal = false;
    if (originalTarget != target) {
      final originalJar = File(originalTarget);
      final originalDisabled = File('$originalTarget.disabled');
      final hasEnabled = originalJar.existsSync();
      // 序号备份 .disabled.N 也算「已有原版备份」，与还原侧口径一致
      final hasDisabled = hasBackup(originalTarget);
      if (hasEnabled || hasDisabled) {
        handledOriginal = true;
        if (removeOriginal) {
          // 只删启用的原版 xxx.jar。.disabled 是翻译时保留的原版备份
          // （PCL 里显示为「已禁用」，也可用「还原备份」恢复），绝不删除。
          if (hasEnabled) {
            // 删除必须复查：安全软件会让 deleteSync 静默成功而 jar 仍在，
            // 接着写汉化版就会同名冲突，表现为「汉化失败」却查不出原因。
            if (deleteFileVerified(originalJar.path) ==
                DeleteOutcome.blocked) {
              return (
                false,
                '$originalTarget（启用中的原版删不掉，被系统拦截；'
                    '请关闭安全软件的文件保护后重试）'
              );
            }
            deletedEnabledOriginal = true;
          }
        } else {
          // 禁用原版：重命名为 .disabled 留在 mods 内，配合 PCL 管理
          if (hasEnabled) {
            if (hasDisabled) {
              // 已存在 .disabled（可能是硬编码写回时保留的原版备份）：
              // 先挪到带序号的备用名，避免 rename 覆盖造成数据丢失
              var n = 1;
              var alt = '$originalTarget.disabled.$n';
              while (File(alt).existsSync()) {
                n++;
                alt = '$originalTarget.disabled.$n';
              }
              originalDisabled.renameSync(alt);
            }
            originalJar.renameSync('$originalTarget.disabled');
          }
          // 仅有 .disabled 则保持不动
        }
      }
    }
    // 1.5) 源文件已在目标目录（原地应用汉化）：不复制、不覆盖自己
    if (File(srcPath).absolute.path == File(target).absolute.path) {
      final action = handledOriginal
          ? (removeOriginal
              ? (deletedEnabledOriginal
                  ? '原版已删除（.disabled 备份保留）'
                  : '原版已是 .disabled，备份保留')
              : '原版已重命名为 .disabled（PCL 中显示为已禁用）')
          : '汉化文件已在原目录，无需复制';
      return (true, '$target（$action）');
    }
    // 2) 目标同名冲突（非汉化文件重装）
    final existed = File(target).existsSync();
    if (existed && removeOriginal) {
      // 删除失败不必中断：copySync 是覆盖式写入，删不掉也能落盘。
      // 但落盘后必须复查，避免「报成功、文件还是旧的」。
      deleteFileVerified(target);
      File(srcPath).copySync(target);
      if (!File(target).existsSync()) {
        return (false, '$target（写入被系统拦截，替换未生效）');
      }
      return (true, '$target（已替换原版）');
    }
    if (existed) {
      // 与 _applyBackup 保持一致：绝不覆盖已有的 .disabled 备份，
      // 重名时避让成 .disabled.N（还原侧 backupCandidates 认识这个名字）。
      var disabled = '$target.disabled';
      var n = 1;
      while (File(disabled).existsSync()) {
        disabled = '$target.disabled.$n';
        n++;
      }
      File(target).renameSync(disabled);
      File(srcPath).copySync(target);
      final name = disabled.replaceAll('\\', '/').split('/').last;
      return (true, '$target（原版已重命名为 $name）');
    }
    // 3) 正常安装
    File(srcPath).copySync(target);
    if (handledOriginal) {
      final action = removeOriginal
          ? (deletedEnabledOriginal
              ? '已删除（.disabled 备份保留）'
              : '备份保留')
          : '已重命名为 .disabled（PCL 可切换）';
      return (true, '$target（原版 $originalName $action）');
    }
    return (true, target);
  } catch (e) {
    return (false, '应用汉化失败：$e');
  }
}

/// 检测汉化输出所在目录里是否存在需要处理的原版 jar
/// （含 .disabled 与序号备份 .disabled.N）。
///
/// 与 [modsTargetExists] 不同：这里不把「汉化文件自己」算作冲突，只看原版，
/// 因为汉化输出默认就生成在原 jar 同目录。
bool originalJarExists(String localizedJarPath) {
  final sep = Platform.pathSeparator;
  final dir = File(localizedJarPath).parent.path;
  final fileName = localizedJarPath.split(sep).last;
  final originalName = stripZhSuffix(fileName);
  if (originalName == fileName) return false;
  final original = '$dir$sep$originalName';
  return File(original).existsSync() || hasBackup(original);
}

/// 在原目录应用汉化 jar（无需任何 mods 目录设置）。
///
/// 汉化文件 `xxx_zh_cn.jar` 默认就生成在原 jar 同目录，因此「应用」只做一件事：
/// 把同目录的原版 `xxx.jar` 重命名为 `xxx.jar.disabled`（PCL 启动器识别为
/// 「已禁用」，可随时切回），或按 [removeOriginal] 只删除启用的 `xxx.jar`
/// （`.disabled` 备份保留）。汉化文件本身
/// 不复制、不改名、不移动。返回 (ok, 描述或错误信息)。
(bool, String) applyLocalizedInPlace(
  String localizedJarPath, {
  bool removeOriginal = false,
}) {
  if (!File(localizedJarPath).existsSync()) {
    return (false, '汉化文件不存在，请先完成汉化：$localizedJarPath');
  }
  final fileName = localizedJarPath.split(Platform.pathSeparator).last;
  if (stripZhSuffix(fileName) == fileName) {
    return (false, '请先完成汉化，生成 xxx_zh_cn.jar 后再应用');
  }
  if (!originalJarExists(localizedJarPath)) {
    return (
      true,
      '汉化文件已在原目录：${File(localizedJarPath).uri.pathSegments.last}'
          '（同目录无原版 jar，在 PCL 中启用它即可）',
    );
  }
  return installToModsDir(
    localizedJarPath,
    File(localizedJarPath).parent.path,
    removeOriginal: removeOriginal,
  );
}

/// 汉化输出同目录里「原版 jar」的状态。
enum OriginalJarState {
  /// `xxx.jar` 存在且启用，需要禁用或删除。
  enabled,

  /// 原版已是 `xxx.jar.disabled`（PCL 中显示为已禁用）。
  disabled,

  /// 同目录没有原版，汉化文件可直接在 PCL 中启用。
  none,

  /// 不是汉化输出（无 `_zh_cn` 后缀）或汉化文件不存在。
  invalid,
}

/// 判定 [localizedJarPath] 同目录原版 jar 的状态。
OriginalJarState originalJarState(String localizedJarPath) {
  final sep = Platform.pathSeparator;
  final fileName = localizedJarPath.split(sep).last;
  final originalName = stripZhSuffix(fileName);
  if (originalName == fileName) return OriginalJarState.invalid;
  if (!File(localizedJarPath).existsSync()) return OriginalJarState.invalid;
  final original = '${File(localizedJarPath).parent.path}$sep$originalName';
  if (File(original).existsSync()) return OriginalJarState.enabled;
  if (hasBackup(original)) return OriginalJarState.disabled;
  return OriginalJarState.none;
}

/// 批量应用时单项的结果。
class BatchApplyItem {
  final String path;
  final bool ok;
  final String msg;

  /// 本次确实改动了原版（禁用成 `.disabled` 或按删除模式删掉启用的 `xxx.jar`）。
  final bool changed;

  const BatchApplyItem(this.path, this.ok, this.msg, this.changed);
}

/// 批量应用汉化的汇总结果。
class BatchApplyResult {
  final List<BatchApplyItem> items;
  const BatchApplyResult(this.items);

  int get total => items.length;
  int get changed => items.where((e) => e.changed).length;
  int get failed => items.where((e) => !e.ok).length;
  int get succeeded => total - failed;
}

/// 批量在原目录应用汉化：逐项调用 [applyLocalizedInPlace]。
///
/// - 路径去重，单项失败不影响其余项（例如某个汉化文件被手工删掉了）；
/// - [removeOriginal] 为 true 时整批只删除启用的原版 `xxx.jar`
///   （`.disabled` 备份保留），false（默认）时整批禁用为 `xxx.jar.disabled`；
/// - 已禁用 / 无原版的项会被安全跳过（[applyLocalizedInPlace] 本身幂等）。
BatchApplyResult applyLocalizedBatch(
  Iterable<String> localizedJarPaths, {
  bool removeOriginal = false,
}) {
  final seen = <String>{};
  final out = <BatchApplyItem>[];
  for (final path in localizedJarPaths) {
    if (!seen.add(path)) continue;
    final before = originalJarState(path);
    final (ok, msg) = applyLocalizedInPlace(
      path,
      removeOriginal: removeOriginal,
    );
    final after = originalJarState(path);
    final changed = ok && before == OriginalJarState.enabled && after != before;
    out.add(BatchApplyItem(path, ok, msg, changed));
  }
  return BatchApplyResult(out);
}
