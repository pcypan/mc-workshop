/// 「单文件 / 批量」入口的 jar 内长尾格式支持。
///
/// 整合包一键汉化早就覆盖了六类长尾格式，但单文件与批量只看
/// `assets/*/lang/`。本模块把其中**能在单个 jar 内闭环**的两类补上：
///
/// - **Patchouli 手册**：`assets/<mod>/patchouli_books/<book>/en_us/**.json`
///   里的书名、章节标题与正文。译文是 zh_cn JSON —— 写回 jar 或并入资源包
///   （与整合包链路一致，两者都支持）。
/// - **服务器插件文案**：jar 根有 `plugin.yml` / `bungee.yml` /
///   `velocity-plugin.json` 的插件，`messages.yml`、`config.yml` 一类 YAML
///   里的提示语。只能写回 jar（资源包对服务端无效）。
///
/// FTB / BQ / 脚本 / 光影是**目录级**形态（解包后的 `config/ftbquests`、
/// `kubejs/`、`shaderpacks/*.zip`），单个 jar 内没有落脚点，仍归整合包链路
/// 处理，见 [scanModpackManuals]。
library;

import 'jar_rewrite.dart';
import 'jar_utils.dart' show JarBackupMode;
import 'modpack_manuals.dart'
    show
        ModpackManualScanResult,
        ModpackManualTranslateResult,
        ModpackPluginJar,
        translateModpackManuals;
import 'ftb_quests.dart' show FtbQuestScanResult;
import 'patchouli_books.dart'
    show
        PatchouliScanResult,
        buildPatchouliResourcePackEntries,
        scanPatchouliBooks;
import 'glossary_audit.dart' show GlossaryTermType;
import 'server_plugin_l10n.dart'
    show
        ServerPluginJarScan,
        ServerPluginApplyResult,
        applyServerPluginTextsToJar,
        scanServerPluginJar;
import 'workshop_localizer.dart'
    show WorkshopTranslateBackend, exportWorkshopResourcePack;

/// 一个 jar 里能就地处理的长尾资产。
class JarLongTailScan {
  JarLongTailScan({
    required this.jarPath,
    required this.patchouli,
    required this.plugin,
  });

  final String jarPath;

  /// Patchouli 扫描结果（无手册时 `files` 为空）。
  final PatchouliScanResult patchouli;

  /// 服务器插件扫描结果；不像插件时为 null。
  final ServerPluginJarScan? plugin;

  String get jarName => jarPath.split(RegExp(r'[\\/]')).last;

  int get bookCount => patchouli.bookIds.length;
  int get patchouliFiles => patchouli.files.length;

  /// 已经自带 zh_cn 条目的手册文件数（官方/第三方中文，不再重复机翻）。
  int get patchouliWithZh =>
      patchouli.files.where((f) => f.hasZhEntry).length;
  int get patchouliPending => patchouli.files
      // 已经有 zh_cn 条目的手册按「已汉化」对待，不重复机翻。
      .where((f) => !f.hasZhEntry)
      .fold(0, (s, f) => s + f.spans.where((x) => x.translation.isEmpty).length);
  int get pluginTexts => plugin?.scan.texts.length ?? 0;
  int get pluginPending =>
      plugin?.scan.texts.where((t) => t.isEmpty).length ?? 0;

  bool get hasPatchouli => patchouli.files.isNotEmpty;
  bool get hasPlugin => plugin != null && pluginTexts > 0;
  bool get isEmpty => !hasPatchouli && !hasPlugin;

  /// 是否还有待翻内容（已全译的 jar 可跳过，省一次机翻往返）。
  bool get hasPending => patchouliPending > 0 || pluginPending > 0;

  /// 给人看的一句话摘要，用于单选文件后的状态行。
  String get label {
    final parts = <String>[];
    if (hasPatchouli) {
      final zh = patchouliWithZh;
      parts.add('Patchouli 手册 $bookCount 本（$patchouliFiles 个文件'
          '${zh > 0 ? '，其中 $zh 个已含官方中文' : ''}）');
    }
    if (hasPlugin) parts.add('服务器插件文案 $pluginTexts 条');
    return parts.isEmpty ? '无手册类内容' : parts.join(' · ');
  }

  /// 没有待译时的原因，给日志用（别把「已有官方中文」说成「已全译」）。
  String get skipReason => patchouliWithZh > 0
      ? '已含官方中文（$patchouliWithZh 个文件），跳过'
      : '已全译，跳过';
}

/// 扫一个 jar 的长尾资产。不会抛异常给 UI，读不动时按「无」处理。
JarLongTailScan scanJarLongTail(String jarPath) {
  PatchouliScanResult patchouli;
  try {
    patchouli = scanPatchouliBooks(jarPath);
  } catch (_) {
    patchouli = PatchouliScanResult(files: const [], bookIds: const {});
  }
  ServerPluginJarScan? plugin;
  try {
    final scan = scanServerPluginJar(jarPath);
    if (scan.looksLikePlugin && scan.scan.texts.isNotEmpty) plugin = scan;
  } catch (_) {
    plugin = null;
  }
  return JarLongTailScan(jarPath: jarPath, patchouli: patchouli, plugin: plugin);
}

/// 翻一个 jar 的长尾文案。
///
/// 复用整合包链路：[translateModpackManuals] 负责术语预填、Patchouli 宏还原、
/// 占位符双向校验，唯一区别是把目录级四类留空。
Future<ModpackManualTranslateResult> translateJarLongTail(
  JarLongTailScan scan,
  WorkshopTranslateBackend backend, {
  required Map<String, String> glossary,
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
  void Function(int done, int total)? progressCb,
}) {
  if (scan.isEmpty || !scan.hasPending) {
    return Future.value(const ModpackManualTranslateResult());
  }
  return translateModpackManuals(
    ModpackManualScanResult(
      patchouli: scan.patchouli,
      // 目录级四类在单 jar 场景没有对象，给空壳避免上层判空。
      ftb: const FtbQuestScanResult(),
      plugins: [
        if (scan.plugin != null)
          ModpackPluginJar(path: scan.jarPath, scan: scan.plugin!),
      ],
    ),
    backend,
    glossary: glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
    progressCb: progressCb,
  );
}

/// 写回结果。
class JarLongTailApplyResult {
  JarLongTailApplyResult({
    required this.patchouliEntries,
    required this.patchouliWrittenToJar,
    required this.pluginTextsWritten,
    required this.warnings,
  });

  /// Patchouli 的 zh_cn 资源包条目（写回 jar 模式下为空）。
  final Map<String, List<int>> patchouliEntries;
  final bool patchouliWrittenToJar;
  final int pluginTextsWritten;
  final List<String> warnings;

  bool get changed => patchouliWrittenToJar || pluginTextsWritten > 0;
  bool get hasResourcePackEntries => patchouliEntries.isNotEmpty;
}

/// 应用长尾译文。
///
/// [writePatchouliIntoJar] 为 false 时只产出资源包条目，交给
/// `exportTranslationResourcePack(extraEntries: ...)` 并入同一个包 ——
/// 这正是「资源包模式原 JAR 不动」的承诺，不能被失效。
///
/// 服务器插件无论哪种模式都就地写回（服务端不认资源包），
/// 备份口径与整合包链路一致：`copyDisabled` → 原包留 `.disabled` 可一键还原。
JarLongTailApplyResult applyJarLongTail(
  JarLongTailScan scan, {
  required bool writePatchouliIntoJar,
  JarBackupMode backupMode = JarBackupMode.copyDisabled,
}) {
  final warnings = <String>[];
  var entries = <String, List<int>>{};
  var patchouliInJar = false;

  if (scan.hasPatchouli) {
    // 只有「真有已翻译、且还没有 zh_cn」的文件才需要写；
    // 自带官方中文 / 一条都没翻出来的情况静默跳过，不刷无意义的警告。
    final needsApply = scan.patchouli.files.any(
      (f) => !f.hasZhEntry && f.spans.any((s) => s.translation.isNotEmpty),
    );
    if (needsApply) {
      try {
        final built = buildPatchouliResourcePackEntries(scan.patchouli.files);
        if (built.isEmpty) {
          warnings.add('手册文件里没有可回填的译文（${scan.jarName}）');
        } else if (writePatchouliIntoJar) {
          final r = rewriteJarEntries(scan.jarPath, built,
              backupMode: backupMode);
          if (r.skipped) {
            // 签名 jar：手册写不进 jar，退回资源包条目（调用方会合并导出）。
            entries = built;
            warnings.add('手册 jar 带签名，未写回 jar，手册译文已退回资源包条目（${scan.jarName}）');
          } else {
            patchouliInJar = true;
          }
        } else {
          entries = built;
        }
      } catch (e) {
        warnings.add('手册写回失败（${scan.jarName}）：$e');
      }
    }
  }

  var pluginTexts = 0;
  if (scan.hasPlugin && scan.plugin!.scan.texts.any((t) => !t.isEmpty)) {
    try {
      final ServerPluginApplyResult res = applyServerPluginTextsToJar(
        scan.jarPath,
        scan.plugin!.scan.texts,
        backupMode: backupMode,
      );
      pluginTexts = res.textsWritten;
      if (res.signedSkipped) {
        warnings.add(
          '插件 jar 带签名，已跳过写回（原 jar 未改动，文案保持英文）：${scan.jarName}',
        );
      }
      warnings.addAll(res.skipped.take(5));
    } catch (e) {
      warnings.add('服务器插件写回失败（${scan.jarName}）：$e');
    }
  }

  return JarLongTailApplyResult(
    patchouliEntries: entries,
    patchouliWrittenToJar: patchouliInJar,
    pluginTextsWritten: pluginTexts,
    warnings: warnings,
  );
}

/// 判断一个 jar 是否值得「只做长尾」（没有语言文件但插件文案可翻）。
///
/// 单文件页原先是「找不到 `assets/*/lang/` 就报错退出」，插件 jar 永远进不来。
bool jarPathLooksLikeLongTailOnly(String jarPath) {
  try {
    return !scanJarLongTail(jarPath).isEmpty;
  } catch (_) {
    return false;
  }
}

/// 纯长尾 jar 的资源包产物：zip 里只有 Patchouli 手册的 zh_cn 条目。
///
/// 这类 jar 没有 `assets/*/lang/`，资源包里除了手册什么都没有 —— 但**必须真的产出**
/// 一个 zip。旧实现把 [JarLongTailApplyResult.patchouliEntries] 算出来就丢了，
/// 界面显示「完成」而磁盘上没有任何变化。
///
/// 返回 null 表示这个 jar 没有手册条目可导出（纯插件 jar，或手册全带官方中文）；
/// 插件文案由 [applyJarLongTail] 就地写回，资源包无法承载。
Future<String?> exportLongTailResourcePack(
  JarLongTailScan scan,
  String outPath, {
  required int packFormat,
  Map<String, List<int>> extraEntries = const {},
}) async {
  // [extraEntries] 由调用方传入已算好的手册条目（如 applyJarLongTail 的
  // patchouliEntries）；不传则按「只导资源包、不写 jar」现算一份。
  var entries = extraEntries;
  if (entries.isEmpty) {
    entries = applyJarLongTail(scan, writePatchouliIntoJar: false)
        .patchouliEntries;
  }
  if (entries.isEmpty) return null;
  final result = await exportWorkshopResourcePack(
    const [],
    outPath,
    packFormat: packFormat,
    extraEntries: entries,
  );
  return result.path;
}
