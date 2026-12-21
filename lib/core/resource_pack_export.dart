/// 把单文件 / 批量页的翻译结果导出为标准资源包 ZIP。
///
/// 复用汉化工坊已经验证过的 `exportWorkshopResourcePack`：不碰原 JAR、
/// 不生成 `.disabled`，删除/移除资源包即可恢复原状。这里只负责把
/// `LocalizationPrep + 最终译文` 适配成 WorkshopEntry，并汇总统计。
library;

import 'dart:io';

import 'glossary.dart' show mergeTranslationsIntoGlossary;
import 'localizer.dart'
    show
        LocalizationPrep,
        UntranslatedEntry,
        countTranslatedKeys,
        findUntranslatedKeys;
import 'workshop_localizer.dart'
    show
        WorkshopEntry,
        WorkshopExportResult,
        exportWorkshopResourcePack;

/// 一个待导出条目：原始 JAR 路径 + 解析中间产物 + 最终完整译文。
class ResourcePackExportItem {
  final String jarPath;
  final LocalizationPrep prep;
  final Map<String, String> translations;

  const ResourcePackExportItem({
    required this.jarPath,
    required this.prep,
    required this.translations,
  });
}

/// 资源包导出结果：路径与统计口径对齐 LocalizeResult，UI 可直接复用。
class ResourcePackExportOutcome {
  final String path;
  final int totalKeys;
  final int prefilledKeys;
  final int translatedKeys;
  final List<UntranslatedEntry> untranslated;
  final Map<String, String>? mergedGlossary;
  final List<String> warnings;
  final int fileCount;
  final int entryCount;
  final String? backupPath;

  const ResourcePackExportOutcome({
    required this.path,
    required this.totalKeys,
    required this.prefilledKeys,
    required this.translatedKeys,
    required this.untranslated,
    required this.mergedGlossary,
    required this.warnings,
    required this.fileCount,
    required this.entryCount,
    required this.backupPath,
  });
}

/// 导出资源包。
///
/// [glossary] 是用户词库；[mergeBackToGlossary] 为 true 时按既有铁律只做
/// 增量合并，绝不整体替换、绝不覆盖用户手改词条。
Future<ResourcePackExportOutcome> exportTranslationResourcePack(
  List<ResourcePackExportItem> items,
  String outputPath, {
  required int packFormat,
  Map<String, String> glossary = const {},
  bool mergeBackToGlossary = true,
  String packName = 'MC 汉化启动器汉化包',
  String description = '由 MC 汉化启动器生成 · 标准资源包，原 JAR 未改动',
  /// 附加条目（条目路径 → 字节），例如 Patchouli 手册的 zh_cn JSON。
  /// 与语言文件同处一个 zip，原 JAR 依旧不动。
  Map<String, List<int>> extraEntries = const {},
}) async {
  final entries = <WorkshopEntry>[];
  var totalKeys = 0;
  var prefilledKeys = 0;
  var translatedKeys = 0;
  final untranslated = <UntranslatedEntry>[];
  Map<String, String>? finalGlossary;

  for (final item in items) {
    final prep = item.prep;
    final entry = WorkshopEntry(item.jarPath, prep: prep);
    entry.translations.addAll(item.translations);
    entries.add(entry);

    totalKeys += prep.baseFlat.length;
    prefilledKeys += prep.prefilled.length;
    translatedKeys += countTranslatedKeys(
      item.translations,
      prep.baseTranslations,
      prep.prefilled,
    );
    untranslated.addAll(findUntranslatedKeys(prep.baseFlat, item.translations));
    if (mergeBackToGlossary) {
      // mergeTranslationsIntoGlossary 只返回 delta；这里累积多条目 delta，
      // 并把已学到的词条并入下一轮底子，避免重复收录。
      final baseForThis = <String, String>{
        ...glossary,
        ...?finalGlossary,
      };
      final delta = mergeTranslationsIntoGlossary(
        baseForThis,
        prep.baseFlat,
        item.translations,
      );
      finalGlossary ??= <String, String>{};
      finalGlossary.addAll(delta);
    }
  }

  final WorkshopExportResult result = await exportWorkshopResourcePack(
    entries,
    outputPath,
    packFormat: packFormat,
    packName: packName,
    description: description,
    extraEntries: extraEntries,
  );

  return ResourcePackExportOutcome(
    path: result.path,
    totalKeys: totalKeys,
    prefilledKeys: prefilledKeys,
    translatedKeys: translatedKeys,
    untranslated: untranslated,
    mergedGlossary: finalGlossary,
    warnings: result.warnings,
    fileCount: result.fileCount,
    entryCount: result.entryCount,
    backupPath: result.backupPath,
  );
}

/// 单文件导出位置：与汉化工坊共用 workshop 目录，避免散落在 mods 目录。
String defaultSinglePackPath(String dataDir) =>
    '$dataDir${Platform.pathSeparator}workshop${Platform.pathSeparator}'
    'MC汉化启动器_单文件汉化包.zip';

/// 批量导出位置。
String defaultBatchPackPath(String dataDir) =>
    '$dataDir${Platform.pathSeparator}workshop${Platform.pathSeparator}'
    'MC汉化启动器_批量汉化包.zip';
