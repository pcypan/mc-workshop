/// 「下载 → 汉化 → 进游戏」一键链路的纯 Dart 编排。
///
/// 把一个已下载好 Mod 的游戏目录（.minecraft / mods）走完
/// 扫描 → 翻译 → 导出中文资源包 → 应用到实例 四步，
/// 全程不改动玩家原始 JAR，只生成一个可启用的资源包 zip。
/// 纯 Dart（仅依赖 core 内模块），便于单元测试。
library;

import 'dart:async';
import 'dart:io';

import 'app_config.dart';
import 'backend_factory.dart';
import 'ftb_quests.dart';
import 'modpack_hardcoded.dart';
import 'modpack_manuals.dart';
import 'openai_translate.dart' show ProgressCallback, TranslateCache;
import 'patchouli_books.dart';
import 'workshop_apply.dart';
import 'workshop_localizer.dart';

/// 一键链路的阶段，供 UI 显示进度。
enum OneClickStage { scanning, translating, exporting, applying, done }

String oneClickStageLabel(OneClickStage stage) => switch (stage) {
  OneClickStage.scanning => '正在扫描 Mod 语言文件…',
  OneClickStage.translating => '正在翻译…',
  OneClickStage.exporting => '正在生成中文资源包…',
  OneClickStage.applying => '正在把资源包装进游戏实例…',
  OneClickStage.done => '完成',
};

/// 一键链路结果。
class OneClickResult {
  final bool ok;

  /// 成功时的资源包路径（应用后位于实例 resourcepacks/ 内）。
  final String? packPath;

  /// 扫描到的 Mod 数 / 新译条数 / 校验拦截条数。
  final int modCount;
  final int appliedKeys;
  final int rejectedKeys;

  /// 需要用户留意但不阻断流程的提示（覆盖备份、占位符拦截等）。
  final List<String> warnings;

  /// 失败原因（[ok] 为 false 时非空）。
  final String? error;

  /// 当前停在哪个阶段（失败时用于定位）。
  final OneClickStage stage;

  const OneClickResult._({
    required this.ok,
    this.packPath,
    this.modCount = 0,
    this.appliedKeys = 0,
    this.rejectedKeys = 0,
    this.warnings = const [],
    this.error,
    required this.stage,
  });

  factory OneClickResult.success({
    required String packPath,
    required int modCount,
    required int appliedKeys,
    required int rejectedKeys,
    required List<String> warnings,
  }) => OneClickResult._(
    ok: true,
    packPath: packPath,
    modCount: modCount,
    appliedKeys: appliedKeys,
    rejectedKeys: rejectedKeys,
    warnings: warnings,
    stage: OneClickStage.done,
  );

  factory OneClickResult.failure(OneClickStage stage, String error) =>
      OneClickResult._(ok: false, stage: stage, error: error);
}

/// 把已经下载好的 Mod 一键汉化并装进游戏实例。
///
/// - [modsDir]：含 Mod JAR 的目录（.minecraft 根或 mods/ 均可，扫描会递归找 jar）。
/// - [instanceDir]：目标游戏实例目录（.minecraft 根，用于放 resourcepacks 与 options.txt）。
/// - [gameVersion]：用于推导资源包 pack_format。
/// - [backend]：可选；测试时注入假后端避免真实网络请求，生产留空按 [cfg] 构造。
/// - [onStage]：阶段回调，供 UI 更新进度文字。
/// - [onProgress]：翻译逐条进度 (已处理键数, 总键数)，供 UI 显示实时百分比。
/// - [applyToInstance]：默认 true 会把资源包装进实例并写 options.txt；
///   汉化工坊按需设为 false，只扫描→翻译→导出，不碰实例。
Future<OneClickResult> runOneClickLocalize({
  required AppConfig cfg,
  required String modsDir,
  required String instanceDir,
  required String gameVersion,
  WorkshopTranslateBackend? backend,
  void Function(OneClickStage stage)? onStage,
  void Function(int done, int total)? onProgress,
  bool applyToInstance = true,
}) async {
  try {
    return await _runOneClickLocalizeImpl(
      cfg: cfg,
      modsDir: modsDir,
      instanceDir: instanceDir,
      gameVersion: gameVersion,
      backend: backend,
      onStage: onStage,
      onProgress: onProgress,
      applyToInstance: applyToInstance,
    );
  } catch (e) {
    // 任何阶段抛出的异常统一转成失败结果，界面层无需再 try/catch。
    return OneClickResult.failure(OneClickStage.done, '一键汉化过程出错：$e');
  }
}

Future<OneClickResult> _runOneClickLocalizeImpl({
  required AppConfig cfg,
  required String modsDir,
  required String instanceDir,
  required String gameVersion,
  WorkshopTranslateBackend? backend,
  void Function(OneClickStage stage)? onStage,
  void Function(int done, int total)? onProgress,
  bool applyToInstance = true,
}) async {
  // 1) 扫描
  onStage?.call(OneClickStage.scanning);
  final scan = await scanWorkshopDirectory(
    modsDir,
    glossary: await cfg.effectiveGlossaryAsync(),
    useFuzzy: cfg.useFuzzy,
    termTypes: cfg.fuzzyTermTypes,
  );
  final usable = scan.entries.where((e) => e.prep != null).toList();
  if (usable.isEmpty) {
    return OneClickResult.failure(
      OneClickStage.scanning,
      '没有找到可汉化的 Mod（目录：$modsDir）。请确认 Mod 已下载且含语言文件。',
    );
  }

  // 2) 翻译（append：只翻未译，最省请求；复用用户缓存与词库）
  onStage?.call(OneClickStage.translating);
  final translateBackend = backend ?? await _defaultBackend(cfg);
  final tr = await translateWorkshopEntries(
    usable,
    translateBackend,
    progressCb: onProgress,
  );

  // 回填学习到的词条（与汉化工坊 UI 行为一致），失败不影响主流程。
  try {
    final learned = collectWorkshopLearnedTerms(usable);
    if (learned.isNotEmpty) {
      cfg.mergeBackGlossary(learned);
      // 词库后台落盘：十几万条同步写要半秒以上，卡在这里正好是用户切页的时机。
      unawaited(cfg.persistGlossaryInBackground().catchError((_) {}));
      cfg.saveConfig();
    }
  } catch (_) {
    // 词库回填是增强项，失败不阻断一键链路。
  }

  // 3) 导出中文资源包
  onStage?.call(OneClickStage.exporting);
  final out = cfg.workshopOutputDir.trim().isNotEmpty
      ? cfg.workshopOutputDir.trim()
      : defaultWorkshopPackName(cfg.dataDir);
  final dir = Directory(out).parent;
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final exported = await exportWorkshopResourcePack(
    usable,
    out,
    packFormat: workshopPackFormatForVersion(gameVersion),
  );

  // 4) 应用到实例（摊开成文件夹 + 写 options.txt 启用）。
  //    与整合包安装一致用文件夹形态（applyWorkshopPackAsFolder）：
  //    幂等、状态唯一，不会像 zip 那样越积越多份；
  //    旧的 zip 形态汉化包会被移进 .mcworkshop_disabled 备份（不删除）。
  //    applyToInstance=false 时只到导出为止，不碰实例（汉化工坊按需使用）。
  String resultPackPath = exported.path;
  final warnings = <String>[...exported.warnings];
  if (applyToInstance) {
    onStage?.call(OneClickStage.applying);
    final applied = await applyWorkshopPackAsFolderInIsolate(
      sourceZip: exported.path,
      instanceDir: instanceDir,
      mcVersion: gameVersion,
    );
    resultPackPath = applied.packPath;
    warnings.addAll(applied.warnings);
  }

  onStage?.call(OneClickStage.done);
  return OneClickResult.success(
    packPath: resultPackPath,
    modCount: _usableModCount(usable),
    appliedKeys: tr.appliedKeys,
    rejectedKeys: tr.rejectedKeys,
    warnings: warnings,
  );
}

/// 整合包「一键汉化」的阶段，供 UI 显示进度。
enum ModpackLocalizeStage { scanning, translating, exporting, done }

String modpackLocalizeStageLabel(ModpackLocalizeStage stage) => switch (stage) {
  ModpackLocalizeStage.scanning => '正在扫描整合包内的 Mod 与手册…',
  ModpackLocalizeStage.translating => '正在一键汉化 Mod 与手册…',
  ModpackLocalizeStage.exporting => '正在把汉化包内置进整合包…',
  ModpackLocalizeStage.done => '一键汉化完成',
};

/// 整合包一键汉化结果。
class ModpackLocalizeResult {
  final bool ok;
  final int modCount;
  final int appliedKeys;
  final int rejectedKeys;

  /// 内置到整合包 resourcepacks/ 里的汉化包路径。
  final String? packPath;
  final List<String> warnings;
  final String? error;
  final ModpackLocalizeStage stage;

  /// 手册类统计：Patchouli 本数 / FTB 任务文件数 / BQ 任务书文件数 /
  /// 光影包个数 / 脚本文件数 / 手册新译条数。
  final int manualBooks;
  final int manualFtbFiles;
  final int manualBqFiles;
  final int manualShaders;
  final int manualScriptFiles;
  final int manualTexts;

  /// 模组元数据文案（mods.toml / pack.mcmeta / jar 内 snbt）：
  /// 被改写的 jar 数与被替换处数。
  final int hardcodedJars;
  final int hardcodedTexts;

  /// 因 jar 带签名而跳过元数据写回的 jar 数（非失败；文案保持英文）。
  final int hardcodedSkipped;

  const ModpackLocalizeResult._({
    required this.ok,
    this.modCount = 0,
    this.appliedKeys = 0,
    this.rejectedKeys = 0,
    this.packPath,
    this.warnings = const [],
    this.error,
    required this.stage,
    this.manualBooks = 0,
    this.manualFtbFiles = 0,
    this.manualBqFiles = 0,
    this.manualShaders = 0,
    this.manualScriptFiles = 0,
    this.manualTexts = 0,
    this.hardcodedJars = 0,
    this.hardcodedTexts = 0,
    this.hardcodedSkipped = 0,
  });

  factory ModpackLocalizeResult.success({
    required int modCount,
    required int appliedKeys,
    required int rejectedKeys,
    required String packPath,
    required List<String> warnings,
    int manualBooks = 0,
    int manualFtbFiles = 0,
    int manualBqFiles = 0,
    int manualShaders = 0,
    int manualScriptFiles = 0,
    int manualTexts = 0,
    int hardcodedJars = 0,
    int hardcodedTexts = 0,
    int hardcodedSkipped = 0,
  }) => ModpackLocalizeResult._(
    ok: true,
    modCount: modCount,
    appliedKeys: appliedKeys,
    rejectedKeys: rejectedKeys,
    packPath: packPath,
    warnings: warnings,
    stage: ModpackLocalizeStage.done,
    manualBooks: manualBooks,
    manualFtbFiles: manualFtbFiles,
    manualBqFiles: manualBqFiles,
    manualShaders: manualShaders,
    manualScriptFiles: manualScriptFiles,
    manualTexts: manualTexts,
    hardcodedJars: hardcodedJars,
    hardcodedTexts: hardcodedTexts,
    hardcodedSkipped: hardcodedSkipped,
  );

  factory ModpackLocalizeResult.failure(
    ModpackLocalizeStage stage,
    String error,
  ) => ModpackLocalizeResult._(ok: false, stage: stage, error: error);
}

/// 整合包「一键汉化」：扫描解包目录 → 翻译 → 把中文资源包内置到
/// `<unpackDir>/resourcepacks/`，随后「一键重打包」会把它一起打进整合包，
/// 安装后自带汉化，朋友无需单独装汉化包。
///
/// 与 [runOneClickLocalize] 的区别：后者导出后应用到当前实例的 options.txt；
/// 本函数只把资源包放进整合包目录，不碰任何游戏实例。
Future<ModpackLocalizeResult> runModpackOneClickLocalize({
  required AppConfig cfg,
  required String unpackDir,
  required String gameVersion,
  WorkshopTranslateBackend? backend,
  void Function(ModpackLocalizeStage stage)? onStage,

  /// Mod 翻译逐条进度：(已处理键数, 总键数)，由底层 translateWorkshopEntries 透传，
  /// 供 UI 显示 Mod 翻译的实时百分比进度（不含手册类）。
  void Function(int done, int total)? onProgress,

  /// 手册类（Patchouli / FTB Quests）翻译逐条进度：(已处理文本数, 总文本数)。
  /// 与 [onProgress] 分开上报，UI 才能把 Mod 与手册显示成两条独立进度条。
  void Function(int done, int total)? onManualProgress,

  /// 扫描到手册类时的提示：一次给出 Patchouli 本数、FTB / BQ 任务书文件数与待译条数。
  /// UI 据此显示「手册类翻译」进度条与数量，让手册翻译不再无提示。
  void Function(ModpackManualSummary summary)? onManualScan,

  /// 模组元数据文案（mods.toml / pack.mcmeta / jar 内 snbt）处理进度：
  /// (已处理 jar 数, jar 总数, 当前 jar 名)。
  void Function(int done, int total, String name)? onHardcodedProgress,

  /// 流水线细粒度日志：阶段开始/完成、元数据写回进度等。
  void Function(String message)? onLog,

  /// Mod 翻译后端的批次进度：(已完成批次数, 总批次数)。
  /// 与 onProgress（按词条结算、total 恒为词条数）分开上报，避免两套口径
  /// 混在一起导致界面进度条倒退。
  void Function(int done, int total)? onModBatchProgress,
}) async {
  try {
    onStage?.call(ModpackLocalizeStage.scanning);
    final scan = await scanWorkshopDirectory(
      unpackDir,
      glossary: await cfg.effectiveGlossaryAsync(),
      useFuzzy: cfg.useFuzzy,
      termTypes: cfg.fuzzyTermTypes,
    );
    final usable = scan.entries.where((e) => e.prep != null).toList();
    // 手册类扫描：Patchouli（jar 内）+ FTB / BQ 任务书（config 内）。
    final manuals = await scanModpackManuals(unpackDir);
    if (usable.isEmpty && manuals.isEmpty) {
      return ModpackLocalizeResult.failure(
        ModpackLocalizeStage.scanning,
        '整合包目录里没有可汉化的 Mod 或手册（目录：$unpackDir）。'
        '请确认已解包且 mods/ 内含带语言文件的 JAR。',
      );
    }

    final manualTexts = manuals.buildTexts();
    // 扫描到手册类就上报数量，UI 在翻译阶段显示独立的「手册类翻译」进度条。
    if (manualTexts.isNotEmpty) {
      onManualScan?.call(
        ModpackManualSummary(
          books: manuals.bookCount,
          ftbFiles: manuals.ftbFileCount,
          bqFiles: manuals.bqFileCount,
          shaders: manuals.shaderPackCount,
          scripts: manuals.scriptFileCount,
          pluginJars: manuals.pluginJarCount,
          texts: manualTexts.length,
        ),
      );
    }

    onStage?.call(ModpackLocalizeStage.translating);
    // 后端进度回调随阶段切换：Mod / 手册阶段分别落到各自的进度条上，
    // 这样合并成一次长请求后界面仍能按批次实时更新，而不是一直停在 0%。
    void Function(int, int)? activeBackendProgress;
    final translateBackend =
        backend ??
        await _defaultBackend(
          cfg,
          progressCb: (d, t) => activeBackendProgress?.call(d, t),
        );
    // Mod 与手册进度分开上报：两条进度条各自 0~1，互不干扰。
    // onProgress 只覆盖 Mod 段，onManualProgress 只覆盖手册段，
    // 不再像旧版那样合并成一条，导致手册翻译无可见进度。
    var modBatchLogged = 0;
    activeBackendProgress = (d, t) {
      onModBatchProgress?.call(d, t);
      if (d == 1 || d == t || d - modBatchLogged >= 25) {
        modBatchLogged = d;
        onLog?.call('Mod 翻译批次 $d/$t 完成…');
      }
    };
    onLog?.call('开始翻译 Mod 词条（${usable.length} 个 Mod）…');
    // onProgress 的契约是「词条口径、单调、最终 done==total」（见
    // one_click_flow_test）：条目级结算负责推进与收口。后端批次进度通过
    // onModBatchProgress 单独回调给界面，两套口径不再混用导致进度条倒退。
    // 翻译期间的批次动态同时写入 onLog。
    final translateResult = await translateWorkshopEntries(
      usable,
      translateBackend,
      progressCb: (d, t) => onProgress?.call(d, t),
    );
    onLog?.call(
      'Mod 词条翻译完成：新译 ${translateResult.appliedKeys} 条，'
      '校验失败 ${translateResult.rejectedKeys} 条',
    );
    var manualBatchLogged = 0;
    activeBackendProgress = (d, t) {
      onManualProgress?.call(d, t);
      if (d == 1 || d == t || d - manualBatchLogged >= 25) {
        manualBatchLogged = d;
        onLog?.call('手册翻译批次 $d/$t 完成…');
      }
    };
    if (manualTexts.isNotEmpty) {
      onLog?.call('开始翻译手册类（待译 ${manualTexts.length} 条）…');
    }
    final manualResult = await translateModpackManuals(
      manuals,
      translateBackend,
      glossary: await cfg.effectiveGlossaryAsync(),
      useFuzzy: cfg.useFuzzy,
      termTypes: cfg.fuzzyTermTypes,
      progressCb: (d, t) => onManualProgress?.call(d, t),
    );
    if (manualTexts.isNotEmpty) {
      onLog?.call(
        '手册类翻译完成：成功 ${manualResult.appliedTexts} 条，'
        '拒绝 ${manualResult.rejectedTexts} 条',
      );
    }
    activeBackendProgress = null;

    // 回填学习到的词条（与汉化工坊 UI 行为一致），失败不影响主流程。
    try {
      final learned = collectWorkshopLearnedTerms(usable);
      if (learned.isNotEmpty) {
        cfg.mergeBackGlossary(learned);
        // 同上一键链路：词库写盘放后台，避免收尾时卡住界面。
        unawaited(cfg.persistGlossaryInBackground().catchError((_) {}));
        cfg.saveConfig();
      }
    } catch (_) {}

    onStage?.call(ModpackLocalizeStage.exporting);
    // Patchouli 的 zh_cn 走资源包覆盖（不改 jar）；FTB SNBT 写回解包副本。
    final appliedManuals = await applyModpackManuals(manuals);
    // 模组元数据类硬编码（模组列表描述、内置资源包简介、jar 内 snbt / 脚本）：
    // 资源包覆盖不到，只能改 jar 内的文本文件。只动 json/toml/snbt/script，
    // 不碰 class 常量池；每个 jar 写回前强制备份 *.jar.disabled。
    final hardcoded = await (() async {
      try {
        onLog?.call('开始处理模组元数据（模组列表描述 / 内置资源包简介 / jar 内 snbt）…');
        final r = await applyModpackHardcodedTexts(
          modsDir: '$unpackDir${Platform.pathSeparator}mods',
          backend: translateBackend,
          glossary: await cfg.effectiveGlossaryAsync(),
          onJar: (d, t, name) {
            onHardcodedProgress?.call(d, t, name);
            if (d <= 2 || d == t || d % 25 == 0) {
              onLog?.call('模组元数据写回 $d/$t：$name');
            }
          },
        );
        onLog?.call(
          '模组元数据完成：${r.jars} 个包 / ${r.translated} 处'
          '${r.signedSkipped > 0 ? '（跳过签名包 ${r.signedSkipped} 个）' : ''}',
        );
        return r;
      } catch (e) {
        // 这一步只影响「模组列表 / 内置资源包简介」这类元数据文案，
        // 失败不该让整个一键汉化报废：记一条告警继续走。
        return ModpackHardcodedResult(warnings: ['模组元数据文案处理失败：$e']);
      }
    })();
    // 内置到解包根的 resourcepacks/（解包时 overrides 已提升到根，
    // 重打包会把整个目录打回去，因此这里放根下即可随包分发）。
    final rpDir = '$unpackDir${Platform.pathSeparator}resourcepacks';
    const packName = 'MC汉化启动器_整合包汉化包.zip';
    final out = '$rpDir${Platform.pathSeparator}$packName';
    final exported = await exportWorkshopResourcePack(
      usable,
      out,
      packFormat: workshopPackFormatForVersion(gameVersion),
      packName: 'MC 汉化启动器汉化包 · 整合包内置',
      extraEntries: appliedManuals.resourcePackEntries,
    );
    // 把启用行写进解包根的 options.txt：重打包会把它一起带走，第三方启动器
    // 装完即是「已启用」。不写的话包在、列表里没有，玩家只会看到英文。
    // 作者原有的 options.txt 只改 resourcePacks 一行，其它设置不动。
    final optEnable = enablePackInOptions(
      unpackDir,
      packName,
      mcVersion: gameVersion,
    );

    onStage?.call(ModpackLocalizeStage.done);
    return ModpackLocalizeResult.success(
      modCount: _usableModCount(usable),
      appliedKeys: translateResult.appliedKeys + manualResult.appliedTexts,
      rejectedKeys: translateResult.rejectedKeys + manualResult.rejectedTexts,
      packPath: exported.path,
      warnings: [
        ...translateResult.warnings,
        ...exported.warnings,
        ...manualResult.warnings,
        ...appliedManuals.warnings,
        ...optEnable.warnings,
        ...hardcoded.warnings,
      ],
      hardcodedJars: hardcoded.jars,
      hardcodedTexts: hardcoded.translated,
      hardcodedSkipped: hardcoded.signedSkipped,
      manualBooks: manuals.bookCount,
      manualFtbFiles: appliedManuals.ftbFilesWritten,
      manualBqFiles: appliedManuals.bqFilesWritten,
      manualShaders: appliedManuals.shaderPacksWritten,
      manualScriptFiles: appliedManuals.scriptFilesWritten,
      manualTexts: manualResult.appliedTexts,
    );
  } catch (e) {
    return ModpackLocalizeResult.failure(
      ModpackLocalizeStage.done,
      '整合包一键汉化出错：$e',
    );
  }
}

/// 实例汉化的阶段，供界面显示进度。
enum InstanceLocalizeStage { scanning, translating, exporting, applying, done }

String instanceLocalizeStageLabel(InstanceLocalizeStage stage) =>
    switch (stage) {
      InstanceLocalizeStage.scanning => '正在扫描所选内容…',
      InstanceLocalizeStage.translating => '正在翻译所选内容…',
      InstanceLocalizeStage.exporting => '正在写回文件并生成资源包…',
      InstanceLocalizeStage.applying => '正在把汉化包装入实例…',
      InstanceLocalizeStage.done => '实例汉化完成',
    };

/// 实例汉化的勾选范围：Mod 语言文件 + 各类任务书 / 手册。
class InstanceLocalizeSelection {
  final bool mods;
  final bool patchouli;
  final bool ftbQuests;
  final bool bqQuests;
  final bool shader;
  final bool script;
  final bool serverPlugin;

  const InstanceLocalizeSelection({
    this.mods = true,
    this.patchouli = true,
    this.ftbQuests = true,
    this.bqQuests = true,
    this.shader = true,
    this.script = true,
    this.serverPlugin = true,
  });

  const InstanceLocalizeSelection.none()
    : mods = false,
      patchouli = false,
      ftbQuests = false,
      bqQuests = false,
      shader = false,
      script = false,
      serverPlugin = false;

  Set<ModpackManualKind> get manualKinds => {
    if (patchouli) ModpackManualKind.patchouli,
    if (ftbQuests) ModpackManualKind.ftbQuests,
    if (bqQuests) ModpackManualKind.bqQuests,
    if (shader) ModpackManualKind.shader,
    if (script) ModpackManualKind.script,
    if (serverPlugin) ModpackManualKind.serverPlugin,
  };

  bool get hasAnything => mods || manualKinds.isNotEmpty;

  InstanceLocalizeSelection copyWith({
    bool? mods,
    bool? patchouli,
    bool? ftbQuests,
    bool? bqQuests,
    bool? shader,
    bool? script,
    bool? serverPlugin,
  }) => InstanceLocalizeSelection(
    mods: mods ?? this.mods,
    patchouli: patchouli ?? this.patchouli,
    ftbQuests: ftbQuests ?? this.ftbQuests,
    bqQuests: bqQuests ?? this.bqQuests,
    shader: shader ?? this.shader,
    script: script ?? this.script,
    serverPlugin: serverPlugin ?? this.serverPlugin,
  );
}

/// 实例汉化结果。
class InstanceLocalizeResult {
  final bool ok;
  final int modCount;
  final int appliedKeys;
  final int rejectedKeys;

  /// 生成并装入实例的资源包路径；只写回任务书 / 脚本等、无需资源包时为 null。
  final String? packPath;
  final List<String> warnings;
  final String? error;
  final InstanceLocalizeStage stage;

  /// 各类手册处理统计。
  final int manualBooks;
  final int manualFtbFiles;
  final int manualBqFiles;
  final int manualShaders;
  final int manualScriptFiles;
  final int manualPluginJars;
  final int manualTexts;

  const InstanceLocalizeResult._({
    required this.ok,
    this.modCount = 0,
    this.appliedKeys = 0,
    this.rejectedKeys = 0,
    this.packPath,
    this.warnings = const [],
    this.error,
    required this.stage,
    this.manualBooks = 0,
    this.manualFtbFiles = 0,
    this.manualBqFiles = 0,
    this.manualShaders = 0,
    this.manualScriptFiles = 0,
    this.manualPluginJars = 0,
    this.manualTexts = 0,
  });

  factory InstanceLocalizeResult.success({
    required int modCount,
    required int appliedKeys,
    required int rejectedKeys,
    String? packPath,
    required List<String> warnings,
    int manualBooks = 0,
    int manualFtbFiles = 0,
    int manualBqFiles = 0,
    int manualShaders = 0,
    int manualScriptFiles = 0,
    int manualPluginJars = 0,
    int manualTexts = 0,
  }) => InstanceLocalizeResult._(
    ok: true,
    modCount: modCount,
    appliedKeys: appliedKeys,
    rejectedKeys: rejectedKeys,
    packPath: packPath,
    warnings: warnings,
    stage: InstanceLocalizeStage.done,
    manualBooks: manualBooks,
    manualFtbFiles: manualFtbFiles,
    manualBqFiles: manualBqFiles,
    manualShaders: manualShaders,
    manualScriptFiles: manualScriptFiles,
    manualPluginJars: manualPluginJars,
    manualTexts: manualTexts,
  );

  factory InstanceLocalizeResult.failure(
    InstanceLocalizeStage stage,
    String error,
  ) => InstanceLocalizeResult._(ok: false, stage: stage, error: error);
}

/// 对启动器里的一个游戏实例执行「按勾选范围一键汉化」。
///
/// 行为与一键汉化一致：扫描所选内容 → 翻译 → 写回/导出资源包 → 应用到实例。
/// - [instanceDir] 必须是最终生效的游戏目录（版本隔离时是 `versions/<id>`）。
/// - Mod 语言文件与 Patchouli 手册通过 `resourcepacks/mcworkshop_zh/` 资源包生效，
///   不改原 JAR；FTB/BQ 任务书、光影、脚本与服务器插件就地写回（各自保留备份）。
/// - 未勾选的类别既不会扫描也不会改写。
Future<InstanceLocalizeResult> runInstanceOneClickLocalize({
  required AppConfig cfg,
  required String instanceDir,
  required String gameVersion,
  required InstanceLocalizeSelection selection,
  WorkshopTranslateBackend? backend,
  void Function(InstanceLocalizeStage stage)? onStage,
  void Function(int done, int total)? onProgress,
  void Function(int done, int total)? onManualProgress,
  void Function(String message)? onLog,
}) async {
  try {
    return await _runInstanceOneClickLocalizeImpl(
      cfg: cfg,
      instanceDir: instanceDir,
      gameVersion: gameVersion,
      selection: selection,
      backend: backend,
      onStage: onStage,
      onProgress: onProgress,
      onManualProgress: onManualProgress,
      onLog: onLog,
    );
  } catch (e) {
    return InstanceLocalizeResult.failure(
      InstanceLocalizeStage.done,
      '实例汉化过程出错：$e',
    );
  }
}

Future<InstanceLocalizeResult> _runInstanceOneClickLocalizeImpl({
  required AppConfig cfg,
  required String instanceDir,
  required String gameVersion,
  required InstanceLocalizeSelection selection,
  WorkshopTranslateBackend? backend,
  void Function(InstanceLocalizeStage stage)? onStage,
  void Function(int done, int total)? onProgress,
  void Function(int done, int total)? onManualProgress,
  void Function(String message)? onLog,
}) async {
  if (!selection.hasAnything) {
    return InstanceLocalizeResult.failure(
      InstanceLocalizeStage.scanning,
      '请先勾选至少一项要汉化的内容。',
    );
  }
  if (!Directory(instanceDir).existsSync()) {
    return InstanceLocalizeResult.failure(
      InstanceLocalizeStage.scanning,
      '选中的实例目录不存在：$instanceDir',
    );
  }

  onStage?.call(InstanceLocalizeStage.scanning);
  final sep = Platform.pathSeparator;
  final modsDir = '$instanceDir${sep}mods';
  var usable = <WorkshopEntry>[];
  if (selection.mods) {
    final scan = await scanWorkshopDirectory(
      modsDir,
      glossary: await cfg.effectiveGlossaryAsync(),
      useFuzzy: cfg.useFuzzy,
      termTypes: cfg.fuzzyTermTypes,
    );
    usable = scan.entries.where((e) => e.prep != null).toList();
  }

  final manualKinds = selection.manualKinds;
  var manuals = ModpackManualScanResult(
    patchouli: PatchouliScanResult(),
    ftb: const FtbQuestScanResult(),
  );
  if (manualKinds.isNotEmpty) {
    manuals = await scanModpackManuals(
      instanceDir,
      kinds: manualKinds,
      instanceLayout: true,
    );
  }
  final manualTexts = manuals.buildTexts();
  if (usable.isEmpty && manualTexts.isEmpty) {
    return InstanceLocalizeResult.failure(
      InstanceLocalizeStage.scanning,
      '所选项目中没有需要汉化的内容，请调整勾选项或确认实例已安装对应内容。',
    );
  }

  onStage?.call(InstanceLocalizeStage.translating);
  final translateBackend = backend ?? await _defaultBackend(cfg);

  var modResult = const WorkshopTranslateResult();
  if (usable.isNotEmpty) {
    onLog?.call(
      '开始翻译 Mod 语言文件（${_usableModCount(usable)} 个 JAR，'
      '${usable.length} 个语言目标）…',
    );
    modResult = await translateWorkshopEntries(
      usable,
      translateBackend,
      progressCb: (d, t) => onProgress?.call(d, t),
    );
    onLog?.call(
      'Mod 语言文件翻译完成：新译 ${modResult.appliedKeys} 条，'
      '校验失败 ${modResult.rejectedKeys} 条',
    );
    // 回填学习到的词条，失败不影响主流程。
    try {
      final learned = collectWorkshopLearnedTerms(usable);
      if (learned.isNotEmpty) {
        cfg.mergeBackGlossary(learned);
        unawaited(cfg.persistGlossaryInBackground().catchError((_) {}));
        cfg.saveConfig();
      }
    } catch (_) {}
  }

  var manualResult = const ModpackManualTranslateResult();
  if (manualTexts.isNotEmpty) {
    onLog?.call('开始翻译任务书 / 手册（待译 ${manualTexts.length} 条）…');
    manualResult = await translateModpackManuals(
      manuals,
      translateBackend,
      glossary: await cfg.effectiveGlossaryAsync(),
      useFuzzy: cfg.useFuzzy,
      termTypes: cfg.fuzzyTermTypes,
      progressCb: (d, t) => onManualProgress?.call(d, t),
    );
    onLog?.call(
      '任务书 / 手册翻译完成：成功 ${manualResult.appliedTexts} 条，'
      '拒绝 ${manualResult.rejectedTexts} 条',
    );
  }

  onStage?.call(InstanceLocalizeStage.exporting);
  // 手册写回：Patchouli 生成资源包条目；FTB/BQ/光影/脚本/插件就地写回并保留备份。
  final appliedManuals = await applyModpackManuals(manuals);
  final warnings = <String>[
    ...modResult.warnings,
    ...manualResult.warnings,
    ...appliedManuals.warnings,
  ];

  final needsPack =
      usable.isNotEmpty || appliedManuals.resourcePackEntries.isNotEmpty;
  String? resultPackPath;
  if (needsPack) {
    final out = cfg.workshopOutputDir.trim().isNotEmpty
        ? cfg.workshopOutputDir.trim()
        : defaultWorkshopPackName(cfg.dataDir);
    final dir = Directory(out).parent;
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final exported = await exportWorkshopResourcePack(
      usable,
      out,
      packFormat: workshopPackFormatForVersion(gameVersion),
      packName: 'MC 汉化启动器汉化包 · 实例',
      extraEntries: appliedManuals.resourcePackEntries,
    );
    warnings.addAll(exported.warnings);

    onStage?.call(InstanceLocalizeStage.applying);
    final applied = await applyWorkshopPackAsFolderInIsolate(
      sourceZip: exported.path,
      instanceDir: instanceDir,
      mcVersion: gameVersion,
    );
    resultPackPath = applied.packPath;
    warnings.addAll(applied.warnings);
  } else {
    onLog?.call('无需生成资源包：所选内容已直接写回实例文件。');
  }

  onStage?.call(InstanceLocalizeStage.done);
  return InstanceLocalizeResult.success(
    modCount: _usableModCount(usable),
    appliedKeys: modResult.appliedKeys + manualResult.appliedTexts,
    rejectedKeys: modResult.rejectedKeys + manualResult.rejectedTexts,
    packPath: resultPackPath,
    warnings: warnings,
    manualBooks: manuals.bookCount,
    manualFtbFiles: appliedManuals.ftbFilesWritten,
    manualBqFiles: appliedManuals.bqFilesWritten,
    manualShaders: appliedManuals.shaderPacksWritten,
    manualScriptFiles: appliedManuals.scriptFilesWritten,
    manualPluginJars: appliedManuals.pluginJarsWritten,
    manualTexts: manualResult.appliedTexts,
  );
}

/// 统计实际产生语言目标的 Mod 数：同一 JAR 拆成多个命名空间时只算一个 Mod。
///
/// 注意这不是目录收集到的全部 JAR 数：无语言文件或解析失败的 JAR 不会进入
/// [usable]，因此也不计入这里的结果口径。
int _usableModCount(List<WorkshopEntry> usable) =>
    usable.map((e) => e.path).toSet().length;

/// 按用户配置构造翻译后端（与 workshop_tab 的 _translate 保持一致）。
Future<WorkshopTranslateBackend> _defaultBackend(
  AppConfig cfg, {
  ProgressCallback? progressCb,
}) async {
  final engine = buildEngine(cfg.backend, cfg.engine);
  final cache = await TranslateCache.loadAsync(cfg.cachePath);
  return engineToBackend(
    engine,
    cfg.engine,
    cache: cache,
    useCache: cfg.useCache,
    progressCb: progressCb,
  );
}
