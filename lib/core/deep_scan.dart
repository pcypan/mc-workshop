/// 深度扫描（遗留兼容层）+ 加载器检测。
///
/// 历史说明：早期版本在此实现了 pack.mcmeta / advancements 的
/// title/description/display.Name 扫描 + KubeJS 字面量扫描，后来
/// [hardcoded_scan.dart] 做了覆盖面更广、可回写定位更精确的实现，导致
/// 字段白名单、判定规则、脚本正则两套并存。现已统一：
/// - 判定规则与字段/方法白名单统一放在 translatable_text.dart；
/// - jar 改写统一放在 jar_rewrite.dart；
/// - [deepScanJar] 委托给 hardcoded_scan.dart，不再自己解析 zip。
/// 保留本文件主要是为兼容既有调用与回归测试，新功能请勿再往这里加规则。
library;

import 'dart:convert';

import 'glossary.dart' show applyGlossaryFuzzy, getEffectiveGlossary;
import 'hardcoded_scan.dart'
    show HardcodedScanOptions, applyHardcodedRewrites, scanHardcoded;
import 'jar_utils.dart' show listAllEntries, readEntry;

export 'jar_rewrite.dart' show rewriteJarEntries;

/// 深度扫描结果（保持旧字段名，供兼容调用方使用）
class DeepScanResult {
  final bool ok;
  final String msg;
  final int scanned;
  final int translated;
  final int entriesModified;
  final bool signed;
  final List<String> warns;
  final bool preview;
  final List<(String, String, String, String)> changes;
  DeepScanResult({
    required this.ok,
    required this.msg,
    this.scanned = 0,
    this.translated = 0,
    this.entriesModified = 0,
    this.signed = false,
    this.warns = const [],
    this.preview = false,
    this.changes = const [],
  });
}

/// 深度扫描选项
class DeepScanOptions {
  Map<String, String> glossary = {};
  Set<String> glossaryIgnore = const {};
  bool useFuzzy = true;
  bool scanScripts = false;
  bool preview = false;
  DeepScanOptions();
}

/// 深度扫描 jar 内 lang 之外的硬编码显示文本并汉化。
///
/// 委托给 [scanHardcoded] + [applyHardcodedRewrites]：覆盖面更广（含
/// mods.toml / SNBT / 全 data+assets JSON），回写按字面量 span 保真替换。
/// 保留模糊术语表预填的旧行为。
Future<DeepScanResult> deepScanJar(
  String jarPath,
  Future<(Map<String, String>, List<String>)> Function(Map<String, String>)
  backendFn, {
  DeepScanOptions? options,
}) async {
  options ??= DeepScanOptions();
  final opt = HardcodedScanOptions()
    ..scanScripts = options.scanScripts
    ..scanSnbt = false
    ..scanClassConstants = false;

  final scan = scanHardcoded(jarPath, options: opt);
  if (!scan.ok) {
    return DeepScanResult(ok: false, msg: scan.msg, warns: scan.warns);
  }
  final selected = scan.rewritable;
  if (selected.isEmpty) {
    return DeepScanResult(ok: true, msg: scan.msg);
  }
  final flat = <String, String>{for (final h in selected) h.source: h.source};

  // 术语表：精确 + 模糊预填（沿用旧行为），剩余交给后端
  final effective = options.glossary.isNotEmpty
      ? getEffectiveGlossary(options.glossary, ignore: options.glossaryIgnore)
      : const <String, String>{};
  final (prefilled, remaining, _) = applyGlossaryFuzzy(
    flat,
    effective,
    useFuzzy: options.useFuzzy,
  );
  final translations = <String, String>{...prefilled};
  final warns = <String>[];
  if (remaining.isNotEmpty) {
    try {
      final (tr, w) = await backendFn(remaining);
      translations.addAll(tr);
      warns.addAll(w);
    } catch (e) {
      warns.add('深度扫描翻译失败：$e');
    }
  }

  final r = applyHardcodedRewrites(
    jarPath,
    selected,
    translations,
    glossary: options.glossary,
    preview: options.preview,
  );
  return DeepScanResult(
    ok: r.ok,
    msg: r.msg,
    scanned: flat.length,
    translated: r.translated,
    entriesModified: r.filesModified,
    signed: r.signed,
    warns: [...warns, ...r.warns],
    preview: r.preview,
    changes: r.changes,
  );
}

/// 加载器检测信息
class LoaderInfo {
  final List<String> loaders;
  List<String> mcVersions;
  String modName;
  LoaderInfo({
    required this.loaders,
    required this.mcVersions,
    required this.modName,
  });

  LoaderInfo copyWith({String? modName, List<String>? mcVersions}) {
    return LoaderInfo(
      loaders: loaders,
      mcVersions: mcVersions ?? this.mcVersions,
      modName: modName ?? this.modName,
    );
  }
}

/// 识别 mod 的加载器与 Minecraft 版本区间（尽力而为）。
LoaderInfo detectLoader(String jarPath) {
  final info = LoaderInfo(
    loaders: <String>[],
    mcVersions: <String>[],
    modName: '',
  );
  List<String> entries;
  try {
    entries = listAllEntries(jarPath);
  } catch (_) {
    return info;
  }

  // ---- Fabric ----
  for (final e in entries) {
    if (e.endsWith('fabric.mod.json')) {
      info.loaders.add('Fabric');
      try {
        final data = jsonDecode(
          utf8.decode(readEntry(jarPath, e)),
        ) as Map<String, dynamic>;
        info.modName =
            (data['name'] as String? ?? '') as String? ?? info.modName;
        final deps = data['depends'];
        if (deps is Map<String, dynamic>) {
          final mc = deps['minecraft'];
          if (mc != null) info.mcVersions.add('$mc');
        }
      } catch (_) {}
      break;
    }
  }

  // ---- NeoForge ----
  if (entries.any((e) => e.toLowerCase().endsWith('neoforge.mods.toml'))) {
    info.loaders.add('NeoForge');
  }

  // ---- Forge (mods.toml) ----
  for (final e in entries) {
    if (e == 'META-INF/mods.toml') {
      info.loaders.add('Forge');
      try {
        final txt = utf8.decode(readEntry(jarPath, e), allowMalformed: true);
        for (final m in RegExp(
          r'modId\s*=\s*"?minecraft"?\s*\n\s*version\s*=\s*"([^"]+)"',
        ).allMatches(txt)) {
          info.mcVersions.add(m.group(1) ?? '');
        }
        final mm = RegExp(r'displayName\s*=\s*"([^"]+)"').firstMatch(txt);
        if (mm != null && info.modName.isEmpty) {
          info.modName = mm.group(1) ?? '';
        }
      } catch (_) {}
      break;
    }
  }

  // ---- 纯数据包 / 资源包 ----
  if (info.loaders.isEmpty && entries.contains('pack.mcmeta')) {
    info.loaders.add('数据包/资源包');
  }

  // 去重并保持顺序
  final dedupLoaders = <String>[];
  for (final l in info.loaders) {
    if (!dedupLoaders.contains(l)) dedupLoaders.add(l);
  }
  info.loaders
    ..clear()
    ..addAll(dedupLoaders);
  final dedupMc = <String>[];
  for (final v in info.mcVersions) {
    if (!dedupMc.contains(v)) dedupMc.add(v);
  }
  info.mcVersions = dedupMc;
  return info;
}
