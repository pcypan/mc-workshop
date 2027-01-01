/// 汉化工坊流程编排。
///
/// 目标：把现有底层能力（JAR 扫描、语言文件解析、术语预填、翻译缓存、
/// 占位符校验、资源包序列化）组合成一条「扫描Mod → 翻译 → 校对 → 导出资源包」
/// 的新手友好流程。与原「写回 JAR」的批量汉化不同，本模块默认只生成
/// 标准汉化资源包，不改动玩家 mods 目录里的原始文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'glossary_audit.dart' show GlossaryTermType;
import 'jar_collect.dart' show collectJarsFromDir;
import 'jar_utils.dart' show langNamespaceOfEntry, zhEntryName;
import 'lang_parser.dart' show LangMeta, serializeLangZh;
import 'localizer.dart' show LocalizationPrep, prepareLocalizationsInIsolate;
import 'placeholders.dart' show checkTranslationKeepsPlaceholders, hasCjk;
import 'quality.dart' show QualityReport, checkQuality;
import 'async_env.dart';

/// 与 engineToBackend 返回的后端函数签名保持一致。
typedef WorkshopTranslateBackend =
    Future<(Map<String, String>, List<String>)> Function(
      Map<String, String> flat,
    );

enum WorkshopEntryStatus { scanned, running, done, failed }

/// 增量翻译策略（借鉴 MineAI 的 Append/Skip/Force）：
/// - append：只翻未译条目，保留已有译文（默认，最省请求）
/// - skipCovered：已有译文覆盖率达阈值时整个 Mod 跳过，适合整合包小版本升级
/// - force：忽略已有译文，把全部条目重新翻译一遍，适合旧机翻质量差想重写
/// - retryFailed：只重试上次翻译失败的键（空译文/占位符丢失/网络异常），
///   不碰已成功写入的译文
enum WorkshopTranslateMode { append, skipCovered, force, retryFailed }

String workshopTranslateModeName(WorkshopTranslateMode mode) => switch (mode) {
  WorkshopTranslateMode.append => 'append',
  WorkshopTranslateMode.skipCovered => 'skipCovered',
  WorkshopTranslateMode.force => 'force',
  WorkshopTranslateMode.retryFailed => 'retryFailed',
};

WorkshopTranslateMode workshopTranslateModeFromName(String? name) =>
    switch (name) {
      'skipCovered' => WorkshopTranslateMode.skipCovered,
      'force' => WorkshopTranslateMode.force,
      'retryFailed' => WorkshopTranslateMode.retryFailed,
      _ => WorkshopTranslateMode.append,
    };

/// skipCovered 模式默认的覆盖率阈值：达到 90% 视为「翻得差不多」，跳过。
const double kWorkshopSkipCoverage = 0.9;

/// 一个待汉化 Mod 的状态与中间产物。
class WorkshopEntry {
  final String path;
  bool selected = true;
  WorkshopEntryStatus status;
  String detail;
  LocalizationPrep? prep;

  /// 同一 JAR 含多个语言命名空间时，记录该条目所属命名空间用于区分展示
  /// 与校对结果写回；单命名空间 JAR 保持 null，不改变原有显示。
  String? namespace;

  final Map<String, String> translations = {};
  List<String> warnings = [];
  int doneKeys = 0;
  int totalKeys = 0;
  int existingKeys = 0;
  int prefilledKeys = 0;
  int remainingKeys = 0;

  /// 翻译后对该 Mod 的中英对照做质检的结果（null 表示尚未质检）。
  QualityReport? qc;

  /// 翻译失败的键 → 原文（空译文 / 占位符丢失 / 后端异常）。
  /// 成功写入的键会被移除，可用于「仅重试失败项」。
  final Map<String, String> failedKeys = {};

  /// 最近一次翻译是否整体失败（后端抛异常，所有键都进了 failedKeys）。
  bool get allFailed => status == WorkshopEntryStatus.failed;

  /// 待人工校对的问题数（只算 error + warn，不含纯提示的 no_cjk / too_long）。
  int get qcActionable => qc == null
      ? 0
      : (qc!.summary.counts['error'] ?? 0) + (qc!.summary.counts['warn'] ?? 0);

  WorkshopEntry(
    this.path, {
    this.prep,
    this.status = WorkshopEntryStatus.scanned,
    this.detail = '',
  });

  String get name => path.split(Platform.pathSeparator).last;

  /// 展示名：多命名空间条目附带命名空间，避免同一 JAR 多行同名难以分辨。
  String get displayName => namespace == null ? name : '$name · $namespace';

  /// 条目唯一键：同一 JAR 的多个语言目标共享 path，必须再带上来源语言文件。
  String get key {
    final source = prep?.sourceEntry;
    return source == null ? path : '$path|$source';
  }

  String get statusText => switch (status) {
    WorkshopEntryStatus.scanned => '待翻译',
    WorkshopEntryStatus.running => '翻译中',
    WorkshopEntryStatus.done => '已处理',
    WorkshopEntryStatus.failed => '失败',
  };

  Map<String, String> get remaining =>
      prep?.remaining ?? const <String, String>{};

  int get coveredKeys => translations.length;

  double get coverage => totalKeys == 0 ? 0 : coveredKeys / totalKeys;
}

class WorkshopScanResult {
  final List<WorkshopEntry> entries;
  final int scannedJars;
  final int skippedLocalized;
  final int skippedDisabled;
  final int failed;
  final bool truncated;

  /// 非致命告警（如多命名空间 JAR 的某个次要语言目标解析失败被跳过）。
  final List<String> warnings;

  const WorkshopScanResult({
    required this.entries,
    this.scannedJars = 0,
    this.skippedLocalized = 0,
    this.skippedDisabled = 0,
    this.failed = 0,
    this.truncated = false,
    this.warnings = const [],
  });
}

class WorkshopTranslateResult {
  final int changedEntries;
  final int appliedKeys;
  final int rejectedKeys;

  /// skipCovered 模式下因覆盖率达标而跳过的 Mod 数。
  final int skippedEntries;

  /// force 模式下被覆盖重译的条目数（既有译文被新译文替换）。
  final int overwrittenKeys;

  /// 翻译后仍残留的失败键总数（可被「仅重试失败项」继续处理）。
  final int failedKeys;

  final List<String> warnings;

  const WorkshopTranslateResult({
    this.changedEntries = 0,
    this.appliedKeys = 0,
    this.rejectedKeys = 0,
    this.skippedEntries = 0,
    this.overwrittenKeys = 0,
    this.failedKeys = 0,
    this.warnings = const [],
  });
}

class WorkshopExportResult {
  final String path;
  final int fileCount;
  final int entryCount;
  final List<String> warnings;

  /// 若导出前目标文件已存在，会被备份到这个路径（未发生覆盖则为 null）。
  final String? backupPath;

  const WorkshopExportResult({
    required this.path,
    required this.fileCount,
    required this.entryCount,
    this.warnings = const [],
    this.backupPath,
  });
}

/// 扫描目录中的 Mod JAR，并提取每个 JAR 的语言文件信息。
///
/// 扫描失败（无语言文件、JAR 损坏、语言文件解析失败）不会中断整批，
/// 而是作为失败条目返回，方便界面展示和跳过。
Future<WorkshopScanResult> scanWorkshopDirectory(
  String inputPath, {
  required Map<String, String> glossary,
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
  void Function(int done, int total)? progressCb,
}) async {
  final collect = await collectJarsFromDir(inputPath);
  final jars = collect.jars;
  // 解压 + 解析 + 词库预填全部放到后台 isolate：词库只传一次，模糊索引在
  // worker 里只建一次，每个 JAR 的几十到上百毫秒不再占主线程。
  final outcomes = await prepareLocalizationsInIsolate(
    jars,
    glossary: glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
    progressCb: progressCb,
  );

  final entries = <WorkshopEntry>[];
  final warnings = <String>[];
  var failed = 0;
  for (var i = 0; i < jars.length; i++) {
    final jar = jars[i];
    final outcome = outcomes[i];
    final preps = outcome.preps;
    if (preps.isEmpty) {
      failed++;
      entries.add(
        WorkshopEntry(
          jar,
          status: WorkshopEntryStatus.failed,
          detail: '提取失败：${outcome.error}',
        ),
      );
      continue;
    }
    final jarName = jar.split(Platform.pathSeparator).last;
    for (final w in outcome.warnings) {
      warnings.add('$jarName：$w');
    }
    for (final prep in preps) {
      final namespace = langNamespaceOfEntry(prep.sourceEntry);
      final prefix = preps.length > 1
          ? '${namespace ?? prep.sourceEntry} · '
          : '';
      final entry = WorkshopEntry(jar, prep: prep)
        ..namespace = preps.length > 1 ? namespace : null
        ..totalKeys = prep.baseFlat.length
        ..existingKeys = prep.baseTranslations.length
        ..prefilledKeys = prep.prefilled.length
        ..remainingKeys = prep.remaining.length
        ..translations.addAll({...prep.baseTranslations, ...prep.prefilled});
      if (prep.remaining.isEmpty) {
        entry.status = WorkshopEntryStatus.done;
        entry.detail = '$prefix已有译名覆盖全部条目，可直接导出';
      } else {
        entry.status = WorkshopEntryStatus.scanned;
        entry.detail = '$prefix待翻译 ${prep.remaining.length} 条';
      }
      entries.add(entry);
    }
  }

  return WorkshopScanResult(
    entries: entries,
    scannedJars: collect.jars.length,
    skippedLocalized: collect.skippedLocalized,
    skippedDisabled: collect.skippedDisabled,
    failed: failed,
    truncated: collect.truncated,
    warnings: warnings,
  );
}

/// 批量翻译已选条目。
///
/// [mode] 决定翻哪些条目：append 只翻未译、skipCovered 跳过已达覆盖阈值的
/// Mod、force 忽略已有译文全量重译。每条译文写入前都经过占位符双向校验；
/// 校验失败的条目保留原状态并写入 warnings，避免 `%s` / `§x` 被破坏。
///
/// 注意：force 模式需要调用方在构造 backend 时绕过翻译缓存（useCache=false），
/// 否则会命中旧译文，「强制重译」失去意义。
Future<WorkshopTranslateResult> translateWorkshopEntries(
  List<WorkshopEntry> entries,
  WorkshopTranslateBackend backend, {
  WorkshopTranslateMode mode = WorkshopTranslateMode.append,
  double skipCoverage = kWorkshopSkipCoverage,
  void Function(int done, int total)? progressCb,
}) async {
  final force = mode == WorkshopTranslateMode.force;
  final retryFailed = mode == WorkshopTranslateMode.retryFailed;
  final candidates = entries
      .where(
        (e) =>
            e.selected &&
            e.prep != null &&
            // retryFailed 允许整体失败的条目进入（它存的失败键正需要重试）；
            // 其余模式跳过整体失败条目，避免反复请求一直失败的源。
            (retryFailed || e.status != WorkshopEntryStatus.failed),
      )
      .toList();

  // 每个条目的待译源：force 用全部原文，retryFailed 用失败键，其余用未译条目。
  final sourcesFor = <WorkshopEntry, Map<String, String>>{};
  var skipped = 0;
  for (final entry in candidates) {
    if (!retryFailed &&
        mode == WorkshopTranslateMode.skipCovered &&
        entry.coverage >= skipCoverage) {
      // 覆盖达标：保留已有译文，整个 Mod 跳过，不占用请求。
      entry.qc = checkQuality(entry.prep!.baseFlat, entry.translations);
      entry.status = WorkshopEntryStatus.done;
      entry.detail =
          '已译 ${(entry.coverage * 100).toStringAsFixed(0)}%，'
          '达跳过阈值，未重新翻译';
      skipped++;
      continue;
    }
    // remaining 是「词库预填后剩下的键」，仍包含 JAR 里已有的中文译文；
    // 增量模式必须把已译键（含已有中文 + 词库预填）剔除，否则会把旧译文
    // 重新翻一遍并覆盖，既浪费请求也丢失用户校对过的译文。
    // 注意：级联 .. 会绑定到整个条件表达式，必须用显式分支隔离，
    // 否则 force 分支的 baseFlat 也会被误过滤。
    late final Map<String, String> src;
    if (retryFailed) {
      src = Map<String, String>.from(entry.failedKeys);
    } else if (force) {
      src = entry.prep!.baseFlat;
    } else {
      src = Map<String, String>.from(entry.remaining)
        ..removeWhere((k, _) => entry.translations.containsKey(k));
    }
    if (src.isEmpty && !force) continue;
    sourcesFor[entry] = src;
  }

  final total = sourcesFor.values.fold<int>(0, (sum, m) => sum + m.length);
  var done = 0;
  var changed = 0;
  var applied = 0;
  var rejected = 0;
  var overwritten = 0;

  if (sourcesFor.isEmpty) {
    final remainingFailed = entries.fold<int>(
      0,
      (sum, e) => sum + e.failedKeys.length,
    );
    return WorkshopTranslateResult(
      changedEntries: 0,
      appliedKeys: 0,
      rejectedKeys: 0,
      skippedEntries: skipped,
      overwrittenKeys: 0,
      failedKeys: remainingFailed,
      warnings: const [],
    );
  }

  // 所有 Mod 合并成一次后端调用：后端内部再按 token 切批 + maxWorkers 并发。
  // 旧实现逐 Mod await，大多数 Mod 只有 1 批，maxWorkers 等同失效，几百个 Mod
  // 会串行跑成小时级。同名 key 若在不同 Mod 原文不同，用合成 key 隔离。
  final merged = <String, String>{};
  final backendKeys = <WorkshopEntry, Map<String, String>>{};
  var dupSeq = 0;
  for (final entry in sourcesFor.keys) {
    final src = sourcesFor[entry]!;
    final mapping = <String, String>{};
    for (final source in src.entries) {
      var backendKey = source.key;
      final existing = merged[backendKey];
      if (existing != null && existing != source.value) {
        do {
          backendKey = '__mcw_${dupSeq++}__${source.key}';
        } while (merged.containsKey(backendKey));
      }
      merged[backendKey] = source.value;
      mapping[source.key] = backendKey;
    }
    backendKeys[entry] = mapping;
    entry.status = WorkshopEntryStatus.running;
    entry.detail = '翻译中 ${src.length} 条…';
    entry.warnings = const [];
  }

  Map<String, String> allTranslated = const {};
  List<String> backendWarnings = const [];
  Object? backendError;
  try {
    final (tr, warns) = await backend(merged);
    allTranslated = tr;
    backendWarnings = warns;
  } catch (e) {
    backendError = e;
  }

  var firstEntry = true;
  for (final entry in sourcesFor.keys) {
    final src = sourcesFor[entry]!;
    if (backendError != null) {
      // 后端整体失败：把本批所有源键都记入失败清单，供「仅重试失败项」使用。
      for (final source in src.entries) {
        entry.failedKeys[source.key] = source.value;
      }
      entry.status = WorkshopEntryStatus.failed;
      entry.detail = '翻译失败：$backendError（失败 ${src.length} 条，可重试）';
      entry.warnings = ['$backendError'];
    } else {
      final valid = <String, String>{};
      final problems = <String>[];
      final mapping = backendKeys[entry]!;
      for (final source in src.entries) {
        final zh = allTranslated[mapping[source.key]]?.trim() ?? '';
        if (zh.isEmpty) {
          problems.add('${source.key}：译文为空');
          entry.failedKeys[source.key] = source.value;
          continue;
        }
        // 后端超时/失败时会回填原文：原文不能当译文计入成功。
        // 仍写入 translations 让质检报告准确标成「译文=原文」，但不计 applied。
        if (zh == source.value) {
          problems.add('${source.key}：译文与原文相同');
          entry.failedKeys[source.key] = source.value;
          entry.translations[source.key] = zh;
          continue;
        }
        final placeholderIssues = checkTranslationKeepsPlaceholders(
          source.value,
          zh,
        );
        if (placeholderIssues.isNotEmpty) {
          problems.add('${source.key}：${placeholderIssues.join('；')}');
          entry.failedKeys[source.key] = source.value;
          continue;
        }
        valid[source.key] = zh;
        // 翻成功的键从失败清单移除（retryFailed 命中后即"治愈"）。
        entry.failedKeys.remove(source.key);
      }

      if (force) {
        overwritten += valid.keys
            .where((k) => entry.translations.containsKey(k))
            .length;
        entry.doneKeys = valid.length;
      } else {
        entry.doneKeys += valid.length;
      }
      entry.translations.addAll(valid);
      entry.warnings = [if (firstEntry) ...backendWarnings, ...problems];
      entry.qc = checkQuality(entry.prep!.baseFlat, entry.translations);
      entry.status = WorkshopEntryStatus.done;
      entry.detail = problems.isEmpty
          ? '${retryFailed ? '重试' : (force ? '重译' : '新译')} ${valid.length} 条'
          : '${retryFailed ? '重试' : (force ? '重译' : '新译')} ${valid.length} 条 · 校验失败 ${problems.length} 条';
      changed++;
      applied += valid.length;
      rejected += problems.length;
    }
    firstEntry = false;
    done += src.length;
    progressCb?.call(done, total);
  }

  final remainingFailed = entries.fold<int>(
    0,
    (sum, e) => sum + e.failedKeys.length,
  );
  return WorkshopTranslateResult(
    changedEntries: changed,
    appliedKeys: applied,
    rejectedKeys: rejected,
    skippedEntries: skipped,
    overwrittenKeys: overwritten,
    failedKeys: remainingFailed,
    warnings: backendError != null
        ? ['Mod 翻译后端失败：$backendError']
        : backendWarnings,
  );
}

/// 从条目里整理可用于「回填我的词库」的新词。
///
/// 只收集已翻译成中文的条目；上层调用 AppConfig.mergeBackGlossary 时会
/// 再执行一次「不覆盖用户手改词条」的保护。
Map<String, String> collectWorkshopLearnedTerms(List<WorkshopEntry> entries) {
  final learned = <String, String>{};
  for (final entry in entries) {
    final prep = entry.prep;
    if (prep == null) continue;
    for (final source in prep.baseFlat.entries) {
      final zh = entry.translations[source.key]?.trim() ?? '';
      if (zh.isNotEmpty && hasCjk(zh)) learned[source.key] = zh;
    }
  }
  return learned;
}

/// 根据 MC 版本推导**资源包** pack_format（resource pack，不是数据包）。
///
/// 采用 Minecraft Wiki「Creating a resource pack」的正式版对照；注意资源包
/// 与数据包 pack_format 是两套不同的数字，早期版本这里混淆过（1.20.4 曾
/// 错写为 26，正确是 22），会导致游戏提示「资源包版本不兼容」。
/// 无法识别时回退到 22（1.20.3~1.20.4），这是当前中文整合包最常见的格式。
int workshopPackFormatForVersion(String version) {
  final v = version.trim().toLowerCase();
  if (v.isEmpty) return 22;
  // 1.21.x：34(1.21~1.21.1) / 42(1.21.2~1.21.3) / 46(1.21.4) /
  // 55(1.21.5) / 63(1.21.6) / 64(1.21.7~1.21.8)
  if (v.startsWith('1.21.9') || v.startsWith('1.21.10')) return 69;
  if (v.startsWith('1.21.11')) return 75;
  if (v.startsWith('1.21.7') || v.startsWith('1.21.8')) return 64;
  if (v.startsWith('1.21.6')) return 63;
  if (v.startsWith('1.21.5')) return 55;
  if (v.startsWith('1.21.4')) return 46;
  if (v.startsWith('1.21.2') || v.startsWith('1.21.3')) return 42;
  if (v.startsWith('1.21')) return 34;
  // 1.20.x：15(1.20~1.20.1) / 18(1.20.2) / 22(1.20.3~1.20.4) /
  // 32(1.20.5~1.20.6)
  if (v.startsWith('1.20.5') || v.startsWith('1.20.6')) return 32;
  if (v.startsWith('1.20.3') || v.startsWith('1.20.4')) return 22;
  if (v.startsWith('1.20.2')) return 18;
  if (v.startsWith('1.20')) return 15;
  // 1.19.x：9(1.19~1.19.2) / 12(1.19.3) / 13(1.19.4)
  if (v.startsWith('1.19.4')) return 13;
  if (v.startsWith('1.19.3')) return 12;
  if (v.startsWith('1.19')) return 9;
  if (v.startsWith('1.18')) return 8;
  if (v.startsWith('1.17')) return 7;
  if (v.startsWith('1.16')) return 6;
  if (v.startsWith('1.15')) return 5;
  if (v.startsWith('1.13') || v.startsWith('1.14')) return 4;
  if (v.startsWith('1.12')) return 3;
  return 22;
}

String defaultWorkshopPackName(String dataDir) =>
    '$dataDir${Platform.pathSeparator}workshop${Platform.pathSeparator}'
    'MC汉化启动器汉化包.zip';

/// 导出标准汉化资源包 zip。
///
/// 不修改任何原始 JAR；同一命名空间路径冲突时跳过后者并写入 warnings。
/// 资源包导出任务：只携带序列化所需的纯数据，跨 isolate 传递。
class _ResourcePackJob {
  final String zhPath;
  final Map<String, String> baseFlat;
  final LangMeta meta;
  final Map<String, String> translations;
  final Map<String, String> extraZh;
  const _ResourcePackJob({
    required this.zhPath,
    required this.baseFlat,
    required this.meta,
    required this.translations,
    required this.extraZh,
  });
}

/// 在后台 isolate 里逐条序列化语言文件并压成 zip 字节。
/// 大整合包几十个语言文件时逐条编码 + ZipEncoder 可占主线程数百毫秒。
({List<int> encoded, int fileCount}) _buildResourcePackBytesInIsolate(
  List<_ResourcePackJob> jobs,
  Map<String, List<int>> extraEntries,
  int packFormat,
  String description,
) {
  final archive = Archive();
  final meta = jsonEncode({
    'pack': {'pack_format': packFormat, 'description': description},
  });
  final metaBytes = utf8.encode(meta);
  archive.addFile(ArchiveFile('pack.mcmeta', metaBytes.length, metaBytes));

  var fileCount = 0;
  for (final job in jobs) {
    final bytes = serializeLangZh(
      job.baseFlat,
      job.meta,
      job.translations,
      extra: job.extraZh,
    );
    archive.addFile(ArchiveFile(job.zhPath, bytes.length, bytes));
    fileCount++;
  }
  for (final extra in extraEntries.entries) {
    archive.addFile(ArchiveFile(extra.key, extra.value.length, extra.value));
    fileCount++;
  }
  final encoded = ZipEncoder().encode(archive);
  return (encoded: encoded, fileCount: fileCount);
}

Future<WorkshopExportResult> exportWorkshopResourcePack(
  List<WorkshopEntry> entries,
  String outputPath, {
  required int packFormat,
  String packName = 'MC 汉化启动器汉化包',
  String description = '由 MC 汉化启动器 · 汉化工坊生成',

  /// 附加资源包条目（entryName → 字节），例如 Patchouli 手册的 zh_cn JSON。
  /// 与语言文件共用同一 zip，且同样参与路径冲突去重。
  Map<String, List<int>> extraEntries = const {},
}) async {
  final addedPaths = <String>{};
  final warnings = <String>[];
  final jobs = <_ResourcePackJob>[];
  var entryCount = 0;

  for (final entry in entries) {
    if (!entry.selected || entry.prep == null) continue;
    final prep = entry.prep!;
    final zhPath = zhEntryName(prep.sourceEntry);
    if (!addedPaths.add(zhPath)) {
      warnings.add('资源包路径冲突：$zhPath（${entry.name}），已跳过');
      continue;
    }
    jobs.add(
      _ResourcePackJob(
        zhPath: zhPath,
        baseFlat: prep.baseFlat,
        meta: prep.meta,
        translations: entry.translations,
        extraZh: prep.extraZh,
      ),
    );
    entryCount++;
  }

  final extraJobs = <String, List<int>>{};
  for (final extra in extraEntries.entries) {
    if (!addedPaths.add(extra.key)) {
      warnings.add('资源包路径冲突：${extra.key}（附加条目），已跳过');
      continue;
    }
    extraJobs[extra.key] = extra.value;
  }

  // 序列化 + 压缩放后台，避免导出大整合包时界面卡死。
  final built = await runCpuTask(
    () => _buildResourcePackBytesInIsolate(
      jobs,
      extraJobs,
      packFormat,
      description,
    ),
  );
  final encoded = built.encoded;
  final fileCount = built.fileCount;
  final out = File(outputPath);
  await out.parent.create(recursive: true);

  // 目标已存在时先备份，避免同名导出静默覆盖用户之前的汉化包。
  String? backupPath;
  if (out.existsSync()) {
    final stamp = DateTime.now();
    String p2(int n) => n.toString().padLeft(2, '0');
    final suffix =
        '${stamp.year}${p2(stamp.month)}${p2(stamp.day)}_'
        '${p2(stamp.hour)}${p2(stamp.minute)}${p2(stamp.second)}';
    final dot = outputPath.lastIndexOf('.');
    final backup = dot > 0
        ? '${outputPath.substring(0, dot)}.before_$suffix${outputPath.substring(dot)}'
        : '$outputPath.before_$suffix';
    try {
      await out.copy(backup);
      backupPath = backup;
      warnings.add('原文件已备份：$backup');
    } catch (_) {
      warnings.add('备份原文件失败，仍将继续导出（原文件会被覆盖）');
    }
  }
  await out.writeAsBytes(encoded);

  return WorkshopExportResult(
    path: outputPath,
    fileCount: fileCount,
    entryCount: entryCount,
    warnings: warnings,
    backupPath: backupPath,
  );
}
