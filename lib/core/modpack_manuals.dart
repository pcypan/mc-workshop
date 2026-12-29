/// 整合包一键汉化 · 手册类扫描与翻译编排。
///
/// 覆盖三类游戏内「手册」：
/// - Patchouli（帕秋莉手册）：jar 内 `assets/*/patchouli_books/**/en_us/*.json`；
///   译文生成 zh_cn 条目塞进内置资源包，由 MC 的 ResourceManager 覆盖加载，
///   **不改原 JAR**，与整合包一键链路的承诺一致。
/// - FTB Quests / Better Quests 任务书：解包目录 `config/ftbquests/**/*.snbt`；
///   资源包覆盖不到 config，写回解包副本（带 .disabled 备份），重打包随包分发。
/// - BetterQuesting / HQM 任务书：解包目录 `config/betterquesting/DefaultQuests.json`、
///   `config/hqm/*.json` 等 JSON 任务书，同样写回解包副本（带 .bak 备份）。
/// - 光影包（shaderpack zip）：解包目录 `shaderpacks/*.zip` 内的
///   `shaders/lang/en_us.lang`；重打包时把 zh_CN 语言文件写进 zip 本身（带 .disabled 备份）。
///   **绝不触碰 GLSL**。
/// - KubeJS / CraftTweaker 脚本：解包目录 `kubejs/**/*.js`、`scripts/**/*.zs` 里
///   显示文本类方法的字面量；按字面量区间替换，写回原脚本（带 .bak 备份）。
/// - 服务器插件：解包目录 `plugins/**.jar`（含 `server/plugins/`）内的
///   `plugin.yml` / `bungee.yml` / `velocity-plugin.json` 与消息类 YAML；
///   重写 jar（带 `.disabled` 备份），服务端包也能一键汉化。
///
/// 各类文本在这里汇总成一次 backend 调用，共享术语表预填、宏保护与占位符校验；
/// 翻译结果再按各自的唯一 key 回填到原 span。
library;

import 'dart:io';

import 'bq_quests.dart';
import 'ftb_quests.dart';
import 'glossary.dart' show applyGlossaryFuzzy;
import 'glossary_audit.dart' show GlossaryTermType;
import 'jar_collect.dart' show collectJarsFromDir;
import 'lang_parser.dart' show serializeLangZh;
import 'patchouli_books.dart';
import 'placeholders.dart' show checkTranslationKeepsPlaceholders;
import 'script_localizer.dart';
import 'server_plugin_l10n.dart';
import 'shader_localizer.dart';
import 'workshop_localizer.dart' show WorkshopTranslateBackend;

/// 手册待译项来源。
enum ModpackManualKind {
  patchouli,
  ftbQuests,
  bqQuests,
  shader,
  script,
  serverPlugin,
}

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

/// 整合包里的一个光影包（zip 或未压缩目录两种形态）。
class ModpackShaderPack {
  final String path;
  final ShaderLangFile lang;

  /// true 表示 `shaderpacks/<name>/` 目录形态，否则是单个 zip。
  final bool isDir;

  /// 本次翻译得到的 {langKey: 中文}，写回时与已有 zh 合并。
  final Map<String, String> translations = {};

  ModpackShaderPack({
    required this.path,
    required this.lang,
    this.isDir = false,
  });

  String get name => path.split(RegExp(r'[\\/]')).last;
}

/// 扫 `shaderpacks/`，只收带 en_us 语言文件、且有缺口的包（zip + 目录）。
///
/// 没有 `shaders/lang/en_us.lang` 的光影包直接跳过——绝不能去翻 GLSL。
Future<List<ModpackShaderPack>> scanShaderPacks(String unpackDir) async {
  final dir = Directory('$unpackDir${Platform.pathSeparator}shaderpacks');
  if (!dir.existsSync()) return const [];
  final out = <ModpackShaderPack>[];
  var index = 0;
  for (final e in dir.listSync(followLinks: false)) {
    index++;
    // 光影包 zip 常在几十 MB，readAsBytesSync 会长时间占住主线程；
    // 逐包之间让出一帧，界面才画得动进度。
    if (index % 2 == 0) await Future<void>.delayed(Duration.zero);
    try {
      if (e is File) {
        if (!e.path.toLowerCase().endsWith('.zip')) continue;
        final lang = scanShaderLangFromZip(e.readAsBytesSync());
        if (lang == null || lang.remaining.isEmpty) continue;
        out.add(ModpackShaderPack(path: e.path, lang: lang));
      } else if (e is Directory) {
        final lang = scanShaderLangFromDir(e.path);
        if (lang == null || lang.remaining.isEmpty) continue;
        out.add(ModpackShaderPack(path: e.path, lang: lang, isDir: true));
      }
    } catch (_) {
      // 坏 zip / 读不了的目录跳过，不打断整包流水线。
    }
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}

/// 解包目录里的一个服务器插件 jar（含已抽取的待译文案）。
class ModpackPluginJar {
  final String path;
  final ServerPluginJarScan scan;

  ModpackPluginJar({required this.path, required this.scan});

  String get name => path.split(RegExp(r'[\\/]')).last;

  /// 该 jar 里还有没翻的条目。
  bool get hasPending => scan.scan.texts.any((t) => t.isEmpty);

  /// 该 jar 里有没有已翻好的条目（写回阶段用）。
  bool get hasTranslated => scan.scan.texts.any((t) => !t.isEmpty);
}

/// 扫解包目录里的服务器插件 jar。
///
/// 只认任意层级里名为 `plugins` 的目录（含 `server/plugins/`），
/// 且 jar 根上要有 `plugin.yml` / `bungee.yml` / `velocity-plugin.json`；
/// `mods/` 下的普通 Mod 不会被误当成插件重复处理。
///
/// [instanceLayout] 为 true 时只查实例根下的 `plugins/` 与 `server/plugins/`，
/// 不再整棵递归——真实 `.minecraft` 根还有 libraries / assets / versions，
/// 整棵遍历既慢又可能误扫依赖缓存。
Future<List<ModpackPluginJar>> scanServerPluginJars(
  String root, {
  bool instanceLayout = false,
}) async {
  final dir = Directory(root);
  if (!dir.existsSync()) return const [];
  final base = dir.absolute.path.replaceAll('\\', '/').toLowerCase();
  final pluginDirs = <String>[];
  if (instanceLayout) {
    final sep = Platform.pathSeparator;
    for (final rel in ['plugins', 'server${sep}plugins']) {
      final candidate = '$root$sep$rel';
      if (Directory(candidate).existsSync()) pluginDirs.add(candidate);
    }
  } else {
    try {
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is! Directory) continue;
        final norm = e.absolute.path.replaceAll('\\', '/');
        final rel = norm.toLowerCase().startsWith(base)
            ? norm.substring(base.length).toLowerCase()
            : norm.toLowerCase();
        if (rel.contains('/mods/')) continue;
        if (rel.split('/').last != 'plugins') continue;
        pluginDirs.add(e.path);
      }
    } catch (_) {
      // 目录读不了就当作没有插件，不打断整包流水线。
    }
  }
  final out = <ModpackPluginJar>[];
  final seen = <String>{};
  var index = 0;
  for (final pd in pluginDirs) {
    final collect = await collectJarsFromDir(pd);
    for (final jar in collect.jars) {
      if (!seen.add(jar)) continue;
      index++;
      // 与 Patchouli 扫描同理：扫描插件 jar 也是同步解压，别占满事件循环。
      if (index % 4 == 0) await Future<void>.delayed(Duration.zero);
      try {
        final scan = scanServerPluginJar(jar);
        if (!scan.looksLikePlugin) continue;
        if (scan.scan.texts.isEmpty) continue;
        out.add(ModpackPluginJar(path: jar, scan: scan));
      } catch (_) {
        // 坏 jar 跳过。
      }
    }
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}

/// 手册类扫描汇总：一次把各类数量交给 UI，避免回调参数越加越长。
class ModpackManualSummary {
  /// Patchouli 手册本数。
  final int books;

  /// FTB Quests 任务文件数。
  final int ftbFiles;

  /// BetterQuesting / HQM 任务书文件数。
  final int bqFiles;

  /// 光影包个数。
  final int shaders;

  /// 脚本文件个数。
  final int scripts;

  /// 服务器插件 jar 个数（`plugins/` 下的服务端包）。
  final int pluginJars;

  /// 待译文本总数（各类合计）。
  final int texts;

  const ModpackManualSummary({
    required this.books,
    required this.ftbFiles,
    required this.bqFiles,
    this.shaders = 0,
    this.scripts = 0,
    this.pluginJars = 0,
    required this.texts,
  });

  int get questFiles => ftbFiles + bqFiles;

  bool get isEmpty =>
      books == 0 &&
      questFiles == 0 &&
      shaders == 0 &&
      scripts == 0 &&
      pluginJars == 0;

  /// 「Patchouli 2 本 · 任务书 3 份（FTB 2 · BQ 1） · 光影 1 个 · 脚本 12 个 ·
  /// 服务器插件 4 个」摘要。
  String get label {
    final parts = <String>[];
    if (books > 0) parts.add('Patchouli $books 本');
    if (questFiles > 0) {
      final detail = [
        if (ftbFiles > 0) 'FTB $ftbFiles',
        if (bqFiles > 0) 'BQ $bqFiles',
      ].join(' · ');
      parts.add('任务书 $questFiles 份${detail.isEmpty ? '' : '（$detail）'}');
    }
    if (shaders > 0) parts.add('光影 $shaders 个');
    if (scripts > 0) parts.add('脚本 $scripts 个');
    if (pluginJars > 0) parts.add('服务器插件 $pluginJars 个');
    return parts.isEmpty ? '无手册类' : parts.join(' · ');
  }
}

/// 扫描结果：保留各模块的原生结构，便于复用各自的写回函数。
class ModpackManualScanResult {
  final PatchouliScanResult patchouli;
  final FtbQuestScanResult ftb;

  /// BetterQuesting / HQM 的 JSON 任务书（已抽取文案）。
  final List<BqQuestFileScan> bq;

  /// `shaderpacks/*.zip` 里带 en_us 语言文件的光影包。
  final List<ModpackShaderPack> shaders;

  /// `kubejs/` / `scripts/` 里有命中文案的脚本文件。
  final List<ScriptFileScan> scripts;

  /// `plugins/` 下的服务器插件 jar（已抽取文案）。
  final List<ModpackPluginJar> plugins;

  const ModpackManualScanResult({
    required this.patchouli,
    required this.ftb,
    this.bq = const [],
    this.shaders = const [],
    this.scripts = const [],
    this.plugins = const [],
  });

  int get bookCount => patchouli.bookIds.length;

  /// 涉及的文件数（Patchouli JSON + FTB SNBT + BQ JSON + 光影 zip + 脚本 + 插件 jar）。
  int get fileCount =>
      patchouli.files.length +
      ftb.files.length +
      bq.length +
      shaders.length +
      scripts.length +
      plugins.length;

  /// Patchouli 手册条目数（按书统计，供 UI 显示）。
  int get patchouliFileCount => patchouli.files.length;

  /// FTB 任务文件数。
  int get ftbFileCount => ftb.files.length;

  /// BetterQuesting / HQM 任务书文件数。
  int get bqFileCount => bq.length;

  /// 光影包个数。
  int get shaderPackCount => shaders.length;

  /// 脚本文件个数。
  int get scriptFileCount => scripts.length;

  /// 服务器插件 jar 个数。
  int get pluginJarCount => plugins.length;

  /// 任务书文件总数（FTB + BQ），供 UI 合并显示。
  int get questFileCount => ftbFileCount + bqFileCount;

  bool get isEmpty => fileCount == 0;

  /// 汇总去重后的待译文本（中文与 ID 已在各模块过滤）。
  List<ModpackManualText> buildTexts() {
    final out = <ModpackManualText>[];
    for (final file in patchouli.files) {
      for (final s in file.spans) {
        if (s.translation.isNotEmpty) continue;
        final (safe, macros) = protectPatchouliMacros(s.source);
        out.add(
          ModpackManualText(
            key: 'p|${file.entryName}|${s.path.join('/')}',
            kind: ModpackManualKind.patchouli,
            owner: file.entryName,
            source: safe,
            macros: macros,
          ),
        );
      }
    }
    for (final file in ftb.files) {
      for (final s in file.spans) {
        if (s.translation.isNotEmpty) continue;
        out.add(
          ModpackManualText(
            key: 'f|${file.path}|${s.start}',
            kind: ModpackManualKind.ftbQuests,
            owner: file.path,
            source: s.source,
          ),
        );
      }
    }
    for (final file in bq) {
      for (final t in file.texts) {
        if (!t.isEmpty) continue;
        out.add(
          ModpackManualText(
            key: 'q|${file.path}|${t.displayPath}',
            kind: ModpackManualKind.bqQuests,
            owner: file.path,
            source: t.source,
          ),
        );
      }
    }
    for (final pack in shaders) {
      for (final e in pack.lang.remaining.entries) {
        out.add(
          ModpackManualText(
            key: 's|${pack.path}|${e.key}',
            kind: ModpackManualKind.shader,
            owner: pack.name,
            source: e.value,
          ),
        );
      }
    }
    for (final file in scripts) {
      for (final h in file.hits) {
        if (!h.isEmpty) continue;
        out.add(
          ModpackManualText(
            key: 'j|${file.path}|${h.start}',
            kind: ModpackManualKind.script,
            owner: file.path,
            source: h.source,
          ),
        );
      }
    }
    for (final jar in plugins) {
      for (final t in jar.scan.scan.texts) {
        if (!t.isEmpty) continue;
        out.add(
          ModpackManualText(
            key: 'v|${jar.path}|${t.file}|${t.line}|${t.path}',
            kind: ModpackManualKind.serverPlugin,
            owner: jar.name,
            source: t.source,
          ),
        );
      }
    }
    return out;
  }
}

/// 扫描解包目录中的手册类文本。仅扫描，不做任何写回。
///
/// [unpackDir] 是整合包解包后的临时目录（overrides 已提升到根）。
/// [kinds] 非空时只扫描指定类别，未选类别直接返回空结果、不做磁盘 IO；
/// [instanceLayout] 用于真实游戏实例目录：Patchouli 只扫 `mods/*.jar`、
/// 服务器插件只查根下 `plugins/` 与 `server/plugins/`，避免误扫 `.minecraft`
/// 里的 libraries / assets / versions 拖慢或误判。
Future<ModpackManualScanResult> scanModpackManuals(
  String unpackDir, {
  Set<ModpackManualKind>? kinds,
  bool instanceLayout = false,
}) async {
  final wanted = kinds ?? ModpackManualKind.values.toSet();
  final files = <PatchouliBookFile>[];
  final bookIds = <String>{};
  if (wanted.contains(ModpackManualKind.patchouli)) {
    final jarRoot = instanceLayout
        ? '$unpackDir${Platform.pathSeparator}mods'
        : unpackDir;
    final collect = await collectJarsFromDir(jarRoot);
    var index = 0;
    for (final jar in collect.jars) {
      index++;
      // scanPatchouliBooks 是同步解压 + JSON 解析：单个 jar 几百毫秒，
      // 几百个连续跑会把事件循环占满（实测 123 个 jar 冻结 UI 35 秒）。
      // 每 4 个让出一帧，保证进度条与窗口消息能处理。
      if (index % 4 == 0) await Future<void>.delayed(Duration.zero);
      final one = scanPatchouliBooks(jar);
      files.addAll(one.files);
      bookIds.addAll(one.bookIds);
    }
    files.sort((a, b) => a.entryName.compareTo(b.entryName));
  }
  // FTB / BQ / 脚本三段仍是同步目录遍历，但体量远小于 jar 扫描；
  // 每段之间让出一帧，避免几段连起来又凑成一次长冻结。
  await Future<void>.delayed(Duration.zero);
  final ftb = wanted.contains(ModpackManualKind.ftbQuests)
      ? scanFtbQuests(unpackDir)
      : const FtbQuestScanResult();
  await Future<void>.delayed(Duration.zero);
  final bq = wanted.contains(ModpackManualKind.bqQuests)
      ? scanBqQuestsDir(unpackDir)
      : const <BqQuestFileScan>[];
  final shaders = wanted.contains(ModpackManualKind.shader)
      ? await scanShaderPacks(unpackDir)
      : const <ModpackShaderPack>[];
  await Future<void>.delayed(Duration.zero);
  final scripts = wanted.contains(ModpackManualKind.script)
      ? scanScriptDir(unpackDir)
      : const <ScriptFileScan>[];
  final plugins = wanted.contains(ModpackManualKind.serverPlugin)
      ? await scanServerPluginJars(unpackDir, instanceLayout: instanceLayout)
      : const <ModpackPluginJar>[];
  return ModpackManualScanResult(
    patchouli: PatchouliScanResult(files: files, bookIds: bookIds),
    ftb: ftb,
    bq: bq,
    shaders: shaders,
    scripts: scripts,
    plugins: plugins,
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
    Map<String, String> backendTr = const {};
    try {
      final (tr, backendWarnings) = await backend(remaining);
      backendTr = tr;
      warnings.addAll(backendWarnings);
    } catch (e) {
      warnings.add('手册翻译调用失败：$e');
    }
    var emptyCount = 0;
    var sameAsSourceCount = 0;
    for (final t in texts) {
      final src = remaining[t.key];
      if (src == null) continue;
      final zh = (backendTr[t.key] ?? '').trim();
      if (zh.isEmpty) {
        rejected++;
        emptyCount++;
        continue;
      }
      // 超时/失败时后端会回填原文；原文不能当译文写进 SNBT。
      if (zh == t.source) {
        rejected++;
        sameAsSourceCount++;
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
    }
    if (emptyCount > 0) {
      warnings.add('手册翻译：译文为空 $emptyCount 条，已跳过写回');
    }
    if (sameAsSourceCount > 0) {
      warnings.add(
        '手册翻译：译文与原文相同 $sameAsSourceCount 条'
        '（疑似批次失败回填，已跳过写回）',
      );
    }
    // 真正耗时的请求由后端 progressCb 实时上报；这里只负责把进度收口到 100%。
    progressCb?.call(remaining.length, remaining.length);
  } else if (texts.isNotEmpty) {
    // 全部命中术语表，直接推满进度。
    progressCb?.call(texts.length, texts.length);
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
  final bqByKey = <String, BqQuestText>{};
  for (final file in scan.bq) {
    for (final t in file.texts) {
      bqByKey['q|${file.path}|${t.displayPath}'] = t;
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
    if (f != null) {
      f.translation = zh;
      continue;
    }
    final q = bqByKey[e.key];
    if (q != null) {
      q.translation = zh;
      continue;
    }
    // 光影：key 形如 `s|<zipPath>|<langKey>`，回填到对应包的 translations。
    if (e.key.startsWith('s|')) {
      final body = e.key.substring(2);
      final sep = body.indexOf('|');
      if (sep <= 0) continue;
      final packPath = body.substring(0, sep);
      final langKey = body.substring(sep + 1);
      for (final pack in scan.shaders) {
        if (pack.path == packPath) {
          pack.translations[langKey] = zh;
          break;
        }
      }
      continue;
    }
    // 脚本：key 形如 `j|<file>|<start>`，按字面量起点回填。
    if (e.key.startsWith('j|')) {
      final body = e.key.substring(2);
      final sep = body.lastIndexOf('|');
      if (sep <= 0) continue;
      final filePath = body.substring(0, sep);
      final start = int.tryParse(body.substring(sep + 1));
      if (start == null) continue;
      for (final file in scan.scripts) {
        if (file.path != filePath) continue;
        for (final h in file.hits) {
          if (h.start == start) {
            h.translation = zh;
            break;
          }
        }
        break;
      }
      continue;
    }
    // 服务器插件：key 形如 `v|<jar>|<file>|<line>|<keyPath>`。
    if (e.key.startsWith('v|')) {
      final body = e.key.substring(2);
      final parts = body.split('|');
      if (parts.length < 4) continue;
      final line = int.tryParse(parts[2]);
      if (line == null) continue;
      final jarPath = parts[0];
      final fileRel = parts[1];
      final keyPath = parts.sublist(3).join('|');
      for (final jar in scan.plugins) {
        if (jar.path != jarPath) continue;
        for (final t in jar.scan.scan.texts) {
          if (t.file == fileRel && t.line == line && t.path == keyPath) {
            t.translation = zh;
            break;
          }
        }
        break;
      }
    }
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

  /// BetterQuesting / HQM 写回的 JSON 文件数与文本数。
  final int bqFilesWritten;
  final int bqTextsWritten;

  /// 光影包写回的个数与文本数。
  final int shaderPacksWritten;
  final int shaderTextsWritten;

  /// 脚本写回的文件数与文本数。
  final int scriptFilesWritten;
  final int scriptTextsWritten;

  /// 服务器插件 jar 写回数与文本数。
  final int pluginJarsWritten;
  final int pluginTextsWritten;

  final List<String> warnings;

  const ModpackManualApplyResult({
    this.resourcePackEntries = const {},
    this.ftbFilesWritten = 0,
    this.ftbTextsWritten = 0,
    this.bqFilesWritten = 0,
    this.bqTextsWritten = 0,
    this.shaderPacksWritten = 0,
    this.shaderTextsWritten = 0,
    this.scriptFilesWritten = 0,
    this.scriptTextsWritten = 0,
    this.pluginJarsWritten = 0,
    this.pluginTextsWritten = 0,
    this.warnings = const [],
  });
}

/// 生成手册的落地产物：
/// - Patchouli → zh_cn 资源包条目（不写 jar）；
/// - FTB Quests → 写回解包目录的 SNBT（原文件备份为 .disabled）；
/// - BetterQuesting / HQM → 写回解包目录的 JSON（原文件备份为 .bak）。
Future<ModpackManualApplyResult> applyModpackManuals(
  ModpackManualScanResult scan,
) async {
  final warnings = <String>[];
  final entries = buildPatchouliResourcePackEntries(scan.patchouli.files);

  final alreadyZh = patchouliFilesWithExistingZh(scan.patchouli.files);
  if (alreadyZh.isNotEmpty) {
    warnings.add('有 ${alreadyZh.length} 个手册文件自带 zh_cn，内置汉化包会优先覆盖它们');
  }

  final ftb = await applyFtbTranslations(scan.ftb.files);
  warnings.addAll(ftb.warnings);

  var bqFiles = 0;
  var bqTexts = 0;
  for (final file in scan.bq) {
    if (file.texts.every((t) => t.isEmpty)) continue;
    try {
      final res = applyBqQuestTextsToFile(file.path, file.texts);
      if (res.changed) {
        bqFiles++;
        bqTexts += res.textsWritten;
      }
      warnings.addAll(res.skipped.take(5));
    } catch (e) {
      warnings.add('任务书写回失败（${file.path}）：$e');
    }
  }

  var shaderPacks = 0;
  var shaderTexts = 0;
  for (final pack in scan.shaders) {
    if (pack.translations.isEmpty) continue;
    final merged = <String, String>{
      ...pack.lang.prefilled,
      ...pack.translations,
    };
    try {
      if (pack.isDir) {
        final zhFile = File(
          '${pack.path}/${zhLangPath(pack.lang.path).replaceAll('\\', '/')}',
        );
        zhFile.parent.createSync(recursive: true);
        if (zhFile.existsSync()) {
          final bak = File('${zhFile.path}.bak');
          if (!bak.existsSync()) bak.writeAsBytesSync(zhFile.readAsBytesSync());
        }
        final bytes = serializeLangZh(
          pack.lang.parsed.flat,
          pack.lang.parsed.meta,
          merged,
        );
        zhFile.writeAsBytesSync(bytes);
      } else {
        final file = File(pack.path);
        final original = file.readAsBytesSync();
        final rebuilt = buildLocalizedShaderZip(original, pack.lang, merged);
        final bak = File('${pack.path}.disabled');
        if (!bak.existsSync()) bak.writeAsBytesSync(original);
        file.writeAsBytesSync(rebuilt);
      }
      shaderPacks++;
      shaderTexts += pack.translations.length;
    } catch (e) {
      warnings.add('光影包写回失败（${pack.name}）：$e');
    }
  }

  var scriptFiles = 0;
  var scriptTexts = 0;
  for (final file in scan.scripts) {
    if (file.hits.every((h) => h.isEmpty)) continue;
    try {
      final res = applyScriptTextsToFile(file.path, file.hits);
      if (res.changed) {
        scriptFiles += res.filesWritten;
        scriptTexts += res.textsWritten;
      }
      warnings.addAll(res.skipped.take(5));
    } catch (e) {
      warnings.add('脚本写回失败（${file.path}）：$e');
    }
  }

  var pluginJars = 0;
  var pluginTexts = 0;
  for (final jar in scan.plugins) {
    if (!jar.hasTranslated) continue;
    try {
      final res = applyServerPluginTextsToJar(jar.path, jar.scan.scan.texts);
      if (res.changed) {
        pluginJars++;
        pluginTexts += res.textsWritten;
      }
      warnings.addAll(res.skipped.take(5));
    } catch (e) {
      warnings.add('服务器插件写回失败（${jar.name}）：$e');
    }
  }

  return ModpackManualApplyResult(
    resourcePackEntries: entries,
    ftbFilesWritten: ftb.filesWritten,
    ftbTextsWritten: ftb.textsWritten,
    bqFilesWritten: bqFiles,
    bqTextsWritten: bqTexts,
    shaderPacksWritten: shaderPacks,
    shaderTextsWritten: shaderTexts,
    scriptFilesWritten: scriptFiles,
    scriptTextsWritten: scriptTexts,
    pluginJarsWritten: pluginJars,
    pluginTextsWritten: pluginTexts,
    warnings: warnings,
  );
}
