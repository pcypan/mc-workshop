/// 整合包一键汉化 · 手册类扫描与翻译编排。
///
/// 覆盖两类游戏内「手册」：
/// - Patchouli（帕秋莉手册）：jar 内 `assets/*/patchouli_books/**/en_us/*.json`；
///   译文生成 zh_cn 条目塞进内置资源包，由 MC 的 ResourceManager 覆盖加载，
///   **不改原 JAR**，与整合包一键链路的承诺一致。
/// - FTB Quests / Better Quests 任务书：解包目录 `config/ftbquests/**/*.snbt`；
///   资源包覆盖不到 config，写回解包副本（带 .disabled 备份），重打包随包分发。
///
/// 两种文本在这里汇总成一次 backend 调用，共享术语表预填、宏保护与占位符校验；
/// 翻译结果再按各自的唯一 key 回填到原 span。
library;

import 'ftb_quests.dart';
import 'glossary.dart' show applyGlossaryFuzzy;
import 'glossary_audit.dart' show GlossaryTermType;
import 'jar_collect.dart' show collectJarsFromDir;
import 'patchouli_books.dart';
import 'placeholders.dart' show checkTranslationKeepsPlaceholders;
import 'workshop_localizer.dart' show WorkshopTranslateBackend;

/// 手册待译项来源。
enum ModpackManualKind { patchouli, ftbQuests }

/// 一条汇总后的手册待译文本。
class ModpackManualText {
  /// backend 用的唯一 key（`p|<entry>|<path>` / `f|<file>|<start>`）。
  final String key;
  final ModpackManualKind kind;
  final String owner;

  /// 送翻译的文本（Patchouli 宏已替换为私用区字符）。
  final String source;

  /// Patchouli 宏列表（送翻译前抽出的 `$(...)`），其它来源为空。
  final List<String> macros;

  const ModpackManualText({
    required this.key,
    required this.kind,
    required this.owner,
    required this.source,
    this.macros = const [],
  });
}

/// 扫描结果：保留两个模块的原生结构，便于复用各自的写回函数。
class ModpackManualScanResult {
  final PatchouliScanResult patchouli;
  final FtbQuestScanResult ftb;

  const ModpackManualScanResult({required this.patchouli, required this.ftb});

  int get bookCount => patchouli.bookIds.length;

  /// 涉及的文件数（Patchouli JSON + FTB SNBT）。
  int get fileCount => patchouli.files.length + ftb.files.length;

  /// Patchouli 手册条目数（按书统计，供 UI 显示）。
  int get patchouliFileCount => patchouli.files.length;

  /// FTB 任务文件数。
  int get ftbFileCount => ftb.files.length;

  bool get isEmpty => fileCount == 0;

  /// 汇总去重后的待译文本（中文与 ID 已在各模块过滤）。
  List<ModpackManualText> buildTexts() {
    final out = <ModpackManualText>[];
    for (final file in patchouli.files) {
      for (final s in file.spans) {
        if (s.translation.isNotEmpty) continue;
        final (safe, macros) = protectPatchouliMacros(s.source);
        out.add(ModpackManualText(
          key: 'p|${file.entryName}|${s.path.join('/')}',
          kind: ModpackManualKind.patchouli,
          owner: file.entryName,
          source: safe,
          macros: macros,
        ));
      }
    }
    for (final file in ftb.files) {
      for (final s in file.spans) {
        if (s.translation.isNotEmpty) continue;
        out.add(ModpackManualText(
          key: 'f|${file.path}|${s.start}',
          kind: ModpackManualKind.ftbQuests,
          owner: file.path,
          source: s.source,
        ));
      }
    }
    return out;
  }
}

/// 扫描解包目录中的手册类文本。仅扫描，不做任何写回。
///
/// [unpackDir] 是整合包解包后的临时目录（overrides 已提升到根）。
Future<ModpackManualScanResult> scanModpackManuals(String unpackDir) async {
  final collect = await collectJarsFromDir(unpackDir);
  final files = <PatchouliBookFile>[];
  final bookIds = <String>{};
  for (final jar in collect.jars) {
    final one = scanPatchouliBooks(jar);
    files.addAll(one.files);
    bookIds.addAll(one.bookIds);
  }
  files.sort((a, b) => a.entryName.compareTo(b.entryName));
  return ModpackManualScanResult(
    patchouli: PatchouliScanResult(files: files, bookIds: bookIds),
    ftb: scanFtbQuests(unpackDir),
  );
}

/// 手册翻译结果。
class ModpackManualTranslateResult {
  final int appliedTexts;
  final int rejectedTexts;
  final int prefilledTexts;
  final List<String> warnings;

  const ModpackManualTranslateResult({
    this.appliedTexts = 0,
    this.rejectedTexts = 0,
    this.prefilledTexts = 0,
    this.warnings = const [],
  });
}

/// 把手册文本按唯一 key 回填到 Patchouli / FTB 的 span。
///
/// - 先做术语表预填，只对剩余文本调用 backend；
/// - Patchouli 译文还原宏（`$(l:...)` 等送翻译前被保护）；
/// - 占位符双向校验失败的条目不回填，计入 rejected。
Future<ModpackManualTranslateResult> translateModpackManuals(
  ModpackManualScanResult scan,
  WorkshopTranslateBackend backend, {
  required Map<String, String> glossary,
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
  void Function(int done, int total)? progressCb,
}) async {
  final texts = scan.buildTexts();
  if (texts.isEmpty) return const ModpackManualTranslateResult();

  final flat = <String, String>{for (final t in texts) t.key: t.source};
  // 与语言文件一致：精确 + 模糊预填，只把剩余文本送后端。
  late final Map<String, String> prefilled;
  late final Map<String, String> remaining;
  if (useFuzzy) {
    final r = applyGlossaryFuzzy(
      flat,
      glossary,
      useFuzzy: true,
      termTypes: termTypes,
    );
    prefilled = r.$1;
    remaining = r.$2;
  } else {
    // 关闭模糊时仍走精确预填（applyGlossaryFuzzy 内部即精确先行）。
    final r = applyGlossaryFuzzy(
      flat,
      glossary,
      useFuzzy: false,
      termTypes: termTypes,
    );
    prefilled = r.$1;
    remaining = r.$2;
  }

  final translations = <String, String>{
    for (final e in prefilled.entries) e.key: e.value.trim(),
  };
  final warnings = <String>[];
  var rejected = 0;

  if (remaining.isNotEmpty) {
    final (backendTr, backendWarnings) = await backend(remaining);
    warnings.addAll(backendWarnings);
    var done = 0;
    for (final t in texts) {
      final src = remaining[t.key];
      if (src == null) continue;
      done++;
      final zh = (backendTr[t.key] ?? '').trim();
      if (zh.isEmpty) {
        rejected++;
        warnings.add('手册 ${t.owner}：译文为空（${t.source}）');
        continue;
      }
      final finalZh = t.macros.isEmpty
          ? zh
          : restorePatchouliMacros(zh, t.macros);
      final issues = checkTranslationKeepsPlaceholders(t.source, finalZh);
      if (issues.isNotEmpty) {
        rejected++;
        warnings.add('手册 ${t.owner}：${issues.join('；')}（${t.source}）');
        continue;
      }
      translations[t.key] = finalZh;
      progressCb?.call(done, remaining.length);
    }
    if (done < remaining.length) {
      // 极端情况下 key 对不上，仍要把进度推满，避免 UI 卡在 99%。
      progressCb?.call(remaining.length, remaining.length);
    }
  }

  // 按 key 回填到各自的 span。
  final patchouliByKey = <String, PatchouliText>{};
  for (final file in scan.patchouli.files) {
    for (final s in file.spans) {
      patchouliByKey['p|${file.entryName}|${s.path.join('/')}'] = s;
    }
  }
  final ftbByKey = <String, FtbTextSpan>{};
  for (final file in scan.ftb.files) {
    for (final s in file.spans) {
      ftbByKey['f|${file.path}|${s.start}'] = s;
    }
  }
  for (final e in translations.entries) {
    final zh = e.value;
    final p = patchouliByKey[e.key];
    if (p != null) {
      p.translation = zh;
      continue;
    }
    final f = ftbByKey[e.key];
    if (f != null) f.translation = zh;
  }

  return ModpackManualTranslateResult(
    appliedTexts: translations.length,
    rejectedTexts: rejected,
    prefilledTexts: prefilled.length,
    warnings: warnings,
  );
}

/// 整合包手册写回结果。
class ModpackManualApplyResult {
  /// Patchouli zh_cn 资源包条目（交给 exportWorkshopResourcePack 的 extraEntries）。
  final Map<String, List<int>> resourcePackEntries;

  /// FTB SNBT 写回的文件数。
  final int ftbFilesWritten;

  /// FTB SNBT 写回的文本数。
  final int ftbTextsWritten;

  final List<String> warnings;

  const ModpackManualApplyResult({
    this.resourcePackEntries = const {},
    this.ftbFilesWritten = 0,
    this.ftbTextsWritten = 0,
    this.warnings = const [],
  });
}

/// 生成手册的落地产物：
/// - Patchouli → zh_cn 资源包条目（不写 jar）；
/// - FTB Quests → 写回解包目录的 SNBT（原文件备份为 .disabled）。
Future<ModpackManualApplyResult> applyModpackManuals(
  ModpackManualScanResult scan,
) async {
  final warnings = <String>[];
  final entries = buildPatchouliResourcePackEntries(scan.patchouli.files);

  final alreadyZh = patchouliFilesWithExistingZh(scan.patchouli.files);
  if (alreadyZh.isNotEmpty) {
    warnings.add(
      '有 ${alreadyZh.length} 个手册文件自带 zh_cn，内置汉化包会优先覆盖它们',
    );
  }

  final ftb = await applyFtbTranslations(scan.ftb.files);
  warnings.addAll(ftb.warnings);

  return ModpackManualApplyResult(
    resourcePackEntries: entries,
    ftbFilesWritten: ftb.filesWritten,
    ftbTextsWritten: ftb.textsWritten,
    warnings: warnings,
  );
}
