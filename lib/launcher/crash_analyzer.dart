/// 崩溃归因：把 crash-report / 日志尾部翻译成「人话原因 + 可执行建议」。
///
/// 纯 Dart、规则驱动，不联网。宁可少报也不误报：只有命中明确特征才给结论，
/// 命中不了就老实说「看日志」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'crash_patterns.dart' show crashPatterns;
import 'prereq_components.dart';

class CrashCause {
  final String title;
  final String detail;
  final String suggestion;
  const CrashCause(this.title, this.detail, this.suggestion);
}

/// JPMS 冲突里「谁在抢包」的分类，决定该去哪儿找元凶。
enum JpmsConflictKind {
  /// 版本 jar（自动模块名 `_1_20_1` 这类）与另一份提供 Minecraft 包的模块
  /// 同时导出同一个包——两份客户端 jar 重复，与 mod 无关。
  duplicateClientJar,

  /// 除版本 jar 外，还有 jar 自称 `minecraft` 模块（manifest 声明或内嵌游戏类）。
  foreignMinecraftModule,

  /// 两个第三方模块（库或 mod）抢同一个包，游戏本体没有参与。
  thirdParty,
}

/// 从 `java.lang.module.ResolutionException` 里解析出的冲突双方。
///
/// 之前只看「有没有冲突」，一律让人去 mods 里翻；实际最常见的
/// `Module _1_20_1 and minecraft export package ...` 是两份客户端 jar 重复，
/// mods 里翻到手软也找不到。这里把双方名字、被争抢的包、读取方都记下来。
class JpmsConflict {
  final String moduleA;
  final String moduleB;
  final String packageName;

  /// `to module X` 里的 X：谁在读取这个包（如 `jankson`），空 = 日志没给。
  final String reader;
  final JpmsConflictKind kind;

  const JpmsConflict({
    required this.moduleA,
    required this.moduleB,
    required this.packageName,
    this.reader = '',
    required this.kind,
  });

  /// 冲突双方的简短写法。
  String get pair => '$moduleA ↔ $moduleB';

  /// UI 上的一句话结论。
  String get headline => switch (kind) {
        JpmsConflictKind.duplicateClientJar =>
          '两份客户端 jar 同时提供 $packageName',
        JpmsConflictKind.foreignMinecraftModule =>
          '有 jar 自称 minecraft 模块，和游戏本体抢 $packageName',
        JpmsConflictKind.thirdParty =>
          '两个第三方模块都提供 $packageName，游戏本体未参与',
      };

  /// 处置方向，按分类给，避免一律让人去翻 mods。
  String get advice => switch (kind) {
        JpmsConflictKind.duplicateClientJar =>
          '两份客户端 jar 重复：版本目录里有一份 <mcVersion>.jar（被 JVM 当成自动模块 '
              '${_autoModuleHint()}），同时还有另一份提供 Minecraft 包的 jar 进了模块路径'
              '（Forge / NeoForge 的 client-extra，或整合包额外塞进 versions 的副本）。'
              '保留一份、删掉多余的即可，与 mod 无关，点「补全游戏文件」也不会好。',
        JpmsConflictKind.foreignMinecraftModule =>
          '除版本 jar 外还有 jar 自称 minecraft 模块（通常是整合包把游戏类一起打进了 jar，'
              '或 jar 的 MANIFEST.MF 写了 Automatic-Module-Name: minecraft）。'
              '点「定位 JPMS 冲突来源」会直接列出候选文件，换回原版 jar 即可。',
        JpmsConflictKind.thirdParty =>
          '两个第三方模块抢同一个包，与游戏本体无关。常见于同一个库被打进多个 mod，'
              '或 Forge 实例里混进了 Fabric 组件（如 jankson）。'
              '点「定位 JPMS 冲突来源」按模块名匹配出具体 jar，删掉重复的那一份。',
      };

  String _autoModuleHint() => moduleA.startsWith('_') ? moduleA : moduleB;
}

/// 版本 jar 的自动模块名：`1.20.1.jar` → `_1_20_1`。
/// 数字开头会被加下划线，点号换成下划线，因此形态是「下划线(可选) + 数字段」。
bool isVersionJarModuleName(String name) {
  final raw = name.startsWith('_') ? name.substring(1) : name;
  return RegExp(r'^\d+(?:[_.]\d+)+$').hasMatch(raw);
}

JpmsConflictKind _classifyJpmsPair(String a, String b) {
  final aVer = isVersionJarModuleName(a);
  final bVer = isVersionJarModuleName(b);
  final aMc = a.toLowerCase() == 'minecraft';
  final bMc = b.toLowerCase() == 'minecraft';
  if ((aMc && bVer) || (bMc && aVer)) return JpmsConflictKind.duplicateClientJar;
  if (aVer && bVer) return JpmsConflictKind.duplicateClientJar;
  if (aMc || bMc) return JpmsConflictKind.foreignMinecraftModule;
  return JpmsConflictKind.thirdParty;
}

/// 解析 JPMS 冲突日志，拿不到模块对时返回 null（不猜）。
JpmsConflict? parseJpmsConflict(String text) {
  const name = r'[A-Za-z0-9_.$-]+';
  // ① ResolutionException 标准写法（用户截图就是这种）：
  //    Module _1_20_1 and minecraft export package com.mojang.blaze3d.platform to module jankson
  var m = RegExp(
    'Modules?\\s+($name)\\s+and\\s+($name)\\s+export\\s+package\\s+([A-Za-z0-9_.\$]+)'
    '(?:\\s+to\\s+module\\s+($name))?',
    caseSensitive: false,
  ).firstMatch(text);
  if (m != null) {
    final a = m.group(1)!;
    final b = m.group(2)!;
    return JpmsConflict(
      moduleA: a,
      moduleB: b,
      packageName: m.group(3)!,
      reader: m.group(4) ?? '',
      kind: _classifyJpmsPair(a, b),
    );
  }
  // ② 另一种写法：Module A contains package P, module B exports package P to A
  m = RegExp(
    'Modules?\\s+($name)\\s+contains\\s+package\\s+([A-Za-z0-9_.\$]+),?\\s*'
    'module\\s+($name)\\s+exports\\s+package'
    '(?:\\s+[A-Za-z0-9_.\$]+\\s+to\\s+($name))?',
    caseSensitive: false,
  ).firstMatch(text);
  if (m != null) {
    final owner = m.group(1)!;
    final exporter = m.group(3)!;
    return JpmsConflict(
      moduleA: owner,
      moduleB: exporter,
      packageName: m.group(2)!,
      reader: m.group(4) != null && m.group(4) != owner ? m.group(4)! : '',
      kind: _classifyJpmsPair(owner, exporter),
    );
  }
  return null;
}

/// 崩溃页可直接点击的修复动作（PCL 的「可操作建议」）。
enum CrashActionKind {
  raiseMemory,
  switchJava,
  locateMod,
  repairFiles,
}

class CrashAction {
  final CrashActionKind kind;
  final String label;
  const CrashAction(this.kind, this.label);
}

class CrashDiagnosis {
  final bool crashed;
  final String headline;
  final List<CrashCause> causes;
  final List<String> keyLines;
  final String excerpt;
  /// 识别到「缺失前置组件」时给出组件信息与官方下载页，供 UI 渲染跳转按钮。
  final PrereqHint? prereq;

  /// 日志里提取到的缺失前置模组 modId（供 UI 一键跳下载页搜索）。
  final List<String> missingModIds;

  /// JPMS 冲突日志里的模块名（如 `xxx_1.20_1`），供扫描 jar 时加权匹配。
  final List<String> jpmsModules;

  /// JPMS 冲突的双方与分类；未命中或日志没给模块对时为空。
  final JpmsConflict? jpmsConflict;

  /// 可直接执行的修复动作；没有匹配到明确原因时为空。
  final List<CrashAction> actions;

  const CrashDiagnosis({
    required this.crashed,
    required this.headline,
    required this.causes,
    required this.keyLines,
    required this.excerpt,
    this.prereq,
    this.missingModIds = const [],
    this.jpmsModules = const [],
    this.jpmsConflict,
    this.actions = const [],
  });

  static const clean = CrashDiagnosis(
    crashed: false,
    headline: '没有检测到崩溃',
    causes: [],
    keyLines: [],
    excerpt: '',
  );
}

/// 规则从 crash_patterns.dart 读取（30+ 条），按优先级降序匹配。
/// 旧版内联的 11 条规则已全部迁移过去，行为保持一致。

/// 平台自身提供的 modId，不作为「缺失前置模组」列给用户下载。
const Set<String> _platformModIds = {
  'minecraft',
  'forge',
  'fabric',
  'fabricloader',
  'fabric-loader',
  'neoforge',
  'quilt',
  'quilt-loader',
  'java',
  'mcp',
  'loader',
};

/// 从崩溃日志里提取明确声明为「缺失/需要」的前置模组 modId。
///
/// Forge/NeoForge 典型写法：`Mod ID: 'architectury', Requested by: ...`；
/// Fabric/Quilt 常见写法：`Mod 'xxx' requires 'yyy'`。只取有明确缺失
/// 上下文的 ID，不把日志里随便出现的 modId 都当成缺失。
List<String> extractMissingModIds(String text) {
  final out = <String>{};
  void add(String? raw) {
    if (raw == null) return;
    final id = raw.trim().toLowerCase();
    if (id.isEmpty || _platformModIds.contains(id)) return;
    out.add(id);
  }

  // Forge / NeoForge 的 mandatory dependencies 段
  final section = RegExp(
    r'Missing or unsupported mandatory dependencies([\s\S]{0,2000})',
    caseSensitive: false,
  ).firstMatch(text);
  if (section != null) {
    for (final m in RegExp(
      r'Mod ID:\s*["\x27]?([A-Za-z0-9_.-]+)["\x27]?',
      caseSensitive: false,
    ).allMatches(section.group(1)!)) {
      add(m.group(1));
    }
  }

  // Fabric / Quilt：requires / required mod / missing mod
  for (final m in RegExp(
    r'(?:requires|required\s+mod|missing\s+mod)\s*["\x27]?([A-Za-z0-9_.-]+)["\x27]?',
    caseSensitive: false,
  ).allMatches(text)) {
    add(m.group(1));
  }
  return out.toList();
}

/// 从 JPMS 报错里提取"另一个模块"的名字。
///
/// 典型：`Module minecraft contains package net.minecraft.client, module xxx_1.20_1
/// exports package net.minecraft.client to minecraft`。
/// 第一个 `minecraft` 是游戏本体，真正要找的是 `exports package` 前面的那个。
List<String> extractJpmsModules(String text) {
  final out = <String>{};
  final re = RegExp(
    r'module\s+([A-Za-z0-9_.$-]+)\s+exports\s+package',
    caseSensitive: false,
  );
  for (final m in re.allMatches(text)) {
    final id = m.group(1)?.trim();
    if (id == null || id.isEmpty) continue;
    final lower = id.toLowerCase();
    if (_platformModIds.contains(lower) || lower == 'minecraft') continue;
    out.add(id);
  }
  // 有些日志只写 "Module X contains package ..."，没有 exports 段。
  if (out.isEmpty) {
    final m = RegExp(
      r'Module\s+([A-Za-z0-9_.$-]+)\s+contains\s+package',
      caseSensitive: false,
    ).firstMatch(text);
    final id = m?.group(1)?.trim();
    if (id != null && id.toLowerCase() != 'minecraft') out.add(id);
  }
  return out.toList();
}

/// [reportPath] 为空时只看 [logTail]。
CrashDiagnosis analyzeCrash({
  String? reportPath,
  String logTail = '',
  int exitCode = 0,
  bool userStopped = false,
}) {
  if (userStopped) {
    return const CrashDiagnosis(
      crashed: false,
      headline: '游戏已由用户停止',
      causes: [],
      keyLines: [],
      excerpt: '',
    );
  }
  var text = logTail;
  if (reportPath != null && File(reportPath).existsSync()) {
    try {
      text = '${File(reportPath).readAsStringSync()}\n$text';
    } catch (_) {}
  }
  final crashed = exitCode != 0 ||
      text.contains('Minecraft Crash Report') ||
      text.contains('A fatal error has been detected');

  if (!crashed) return CrashDiagnosis.clean;

  final causes = <CrashCause>[];
  final seen = <String>{};

  // 前置组件缺失是最明确、也最能直接给出解决方案的一类，优先识别并置顶。
  final prereq = detectMissingPrereq(exitCode, text);
  if (prereq != null) {
    causes.add(CrashCause(
      '缺少前置组件：${prereq.component.name}',
      prereq.evidence,
      '${prereq.component.reason} 点击下方按钮前往官方页面下载安装后重试。',
    ));
    seen.add('缺少前置组件：${prereq.component.name}');
  }

  // 按优先级降序匹配：内存/Java/前置缺失这类高价值原因排在前面。
  final ordered = [...crashPatterns]
    ..sort((a, b) => b.priority.compareTo(a.priority));
  // JPMS 冲突先解析双方：命中规则时用它替换掉泛泛的「去 mods 里翻」。
  final jpmsConflict = parseJpmsConflict(text);
  for (final r in ordered) {
    final m = r.pattern.firstMatch(text);
    if (m == null) continue;
    if (!seen.add(r.id)) continue;
    var line = _lineAround(text, m.start);
    var suggestion = r.suggestion;
    if (r.id == 'jpms_module_conflict' && jpmsConflict != null) {
      // 结论放在原始日志行之后，用户既能看到证据，也能看到判定。
      line = '$line\n→ ${jpmsConflict.headline}（${jpmsConflict.pair}'
          '${jpmsConflict.reader.isEmpty ? '' : '，读取方 ${jpmsConflict.reader}'}）';
      suggestion = jpmsConflict.advice;
    }
    causes.add(CrashCause(r.title, line, suggestion));
  }

  final keyLines = <String>[];
  for (final line in const LineSplitterShim().split(text)) {
    final t = line.trimRight();
    if (t.isEmpty) continue;
    if (t.contains('Minecraft Crash Report') ||
        t.contains('Description:') ||
        t.startsWith('java.') ||
        t.contains('Caused by:') ||
        t.contains('Exception') ||
        t.contains('Error:')) {
      if (!keyLines.contains(t) && t.length < 400) keyLines.add(t);
      if (keyLines.length >= 12) break;
    }
  }

  final excerpt = _excerpt(text);
  final missingModIds = extractMissingModIds(text);
  final jpmsModules = extractJpmsModules(text);
  final actions = _actionsFor(causes, text);
  // 定位动作的文案按冲突类型给：客户端重复时让人「去 mods 里找 Mod」是误导。
  if (jpmsConflict != null) {
    final i = actions.indexWhere((a) => a.kind == CrashActionKind.locateMod);
    if (i >= 0) {
      actions[i] = CrashAction(
        CrashActionKind.locateMod,
        switch (jpmsConflict.kind) {
          JpmsConflictKind.duplicateClientJar => '定位重复的客户端 jar',
          JpmsConflictKind.foreignMinecraftModule => '定位冒名的 minecraft 模块',
          JpmsConflictKind.thirdParty => '定位冲突的模块 jar',
        },
      );
    }
  }
  final headline = prereq != null
      ? '启动失败：缺少前置组件 ${prereq.component.name}'
      : causes.isEmpty
          ? '游戏异常退出（退出码 $exitCode），未匹配到已知特征，请看下面的日志摘录'
          : '检测到 ${causes.length} 个可能原因：${causes.first.title}';

  return CrashDiagnosis(
    crashed: true,
    headline: headline,
    causes: causes,
    keyLines: keyLines,
    excerpt: excerpt,
    prereq: prereq,
    missingModIds: missingModIds,
    jpmsModules: jpmsModules,
    jpmsConflict: jpmsConflict,
    actions: actions,
  );
}

/// 把已命中的原因翻译成 UI 上的一键动作。
List<CrashAction> _actionsFor(List<CrashCause> causes, String text) {
  final out = <CrashAction>[];
  void add(CrashActionKind kind, String label) {
    if (!out.any((a) => a.kind == kind)) out.add(CrashAction(kind, label));
  }

  final titles = causes.map((c) => c.title).join(' ');
  final lower = text.toLowerCase();

  if (titles.contains('内存') ||
      lower.contains('outofmemoryerror') ||
      lower.contains('gc overhead') ||
      lower.contains('native thread')) {
    add(CrashActionKind.raiseMemory, '调高内存分配');
  }
  if (titles.contains('Java') ||
      titles.contains('class') ||
      text.contains('UnsupportedClassVersionError') ||
      text.contains('Unsupported major.minor version') ||
      lower.contains('jvm')) {
    add(CrashActionKind.switchJava, '切换 / 下载 Java');
  }
  if (titles.contains('模组') ||
      titles.contains('Mod') ||
      titles.contains('Mixin') ||
      titles.contains('重复') ||
      text.contains('DuplicateModsFoundException') ||
      text.contains('Mixin apply failed') ||
      lower.contains('modloadingexception')) {
    add(CrashActionKind.locateMod, '定位可疑 Mod');
  }
  if (titles.contains('下载') ||
      titles.contains('文件') ||
      titles.contains('引导') ||
      titles.contains('存档') ||
      titles.contains('区块') ||
      text.contains('Failed to download') ||
      text.contains('Missing asset') ||
      text.contains('Could not find or load main class')) {
    add(CrashActionKind.repairFiles, '补全游戏文件');
  }
  return out;
}

/// 从日志文件 / 日志压缩包中读取文本并交给 [analyzeCrash]。
/// 支持 .log / .txt / .zip（zip 内只取 .log / .txt）。
Future<CrashDiagnosis> analyzeCrashArchive(String path) async {
  final f = File(path);
  if (!f.existsSync()) throw StateError('日志文件不存在：$path');
  final lower = path.toLowerCase();
  if (!lower.endsWith('.zip')) {
    return analyzeCrash(
      logTail: utf8.decode(f.readAsBytesSync(), allowMalformed: true),
      exitCode: 1,
    );
  }
  final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
  final parts = <String>[];
  for (final entry in archive.files) {
    if (entry.isFile &&
        (entry.name.toLowerCase().endsWith('.log') ||
            entry.name.toLowerCase().endsWith('.txt'))) {
      final raw = entry.content;
      parts.add(utf8.decode(raw, allowMalformed: true));
    }
  }
  return analyzeCrash(logTail: parts.join('\n'), exitCode: 1);
}

String _lineAround(String text, int index) {
  final start = text.lastIndexOf('\n', index);
  final end = text.indexOf('\n', index);
  final s = start < 0 ? 0 : start + 1;
  final e = end < 0 ? text.length : end;
  final line = text.substring(s, e).trim();
  return line.length > 300 ? '${line.substring(0, 300)}…' : line;
}

/// 摘录：优先取崩溃报告头部，其次日志最后 60 行。
String _excerpt(String text) {
  final i = text.indexOf('---- Minecraft Crash Report ----');
  if (i >= 0) {
    final seg = text.substring(i);
    final lines = const LineSplitterShim().split(seg);
    return lines.take(80).join('\n');
  }
  final lines = const LineSplitterShim().split(text);
  final start = lines.length > 60 ? lines.length - 60 : 0;
  return lines.sublist(start).join('\n');
}

/// 把诊断结果 + 运行环境拼成一段可直接复制的纯文本，方便用户反馈 bug。
///
/// 全部环境参数由调用方传入，函数本身不读平台/时间/文件，便于单测。
/// [recentLog] 是最近的日志行（可选），会附在末尾帮助排障。
String buildDiagnosticReport(
  CrashDiagnosis diag, {
  required String appVersion,
  String timestamp = '',
  String mcVersion = '',
  String loader = '',
  String javaVersion = '',
  int javaMajor = 0,
  int maxMemoryMb = 0,
  List<String> recentLog = const [],
}) {
  final b = StringBuffer()
    ..writeln('===== MC 汉化启动器 · 崩溃诊断信息 =====');
  if (timestamp.isNotEmpty) b.writeln('时间: $timestamp');
  b
    ..writeln('启动器版本: ${appVersion.isEmpty ? '未知' : 'v$appVersion'}')
    ..writeln('游戏版本: ${mcVersion.isEmpty ? '未选择' : mcVersion}')
    ..writeln('加载器: ${loader.isEmpty ? '未知' : loader}')
    ..writeln(
      'Java: ${javaVersion.isEmpty ? '未探测' : javaVersion}'
      '${javaMajor > 0 ? '（major $javaMajor）' : ''}',
    )
    ..writeln('最大内存: ${maxMemoryMb > 0 ? '$maxMemoryMb MB' : '未设置'}')
    ..writeln()
    ..writeln('[诊断结果] ${diag.headline}');
  if (diag.prereq != null) {
    final comp = diag.prereq!.component;
    b
      ..writeln('缺失前置组件: ${comp.name}（${diag.prereq!.evidence}）')
      ..writeln('需要下载的文件: ${diag.prereq!.missingFiles.join('、')}')
      ..writeln('官方下载页: ${comp.url}');
  }
  if (diag.missingModIds.isNotEmpty) {
    b
      ..writeln()
      ..writeln('缺失的前置模组: ${diag.missingModIds.join('、')}')
      ..writeln('可在软件内「资源下载」页按 modId 搜索安装。');
  }

  if (diag.causes.isNotEmpty) {
    b..writeln()..writeln('[可能原因 ${diag.causes.length} 项]');
    var i = 0;
    for (final cause in diag.causes) {
      i++;
      b
        ..writeln('$i. ${cause.title}')
        ..writeln('   日志: ${cause.detail}')
        ..writeln('   建议: ${cause.suggestion}');
    }
  }
  if (diag.keyLines.isNotEmpty) {
    b..writeln()..writeln('[关键日志行]');
    for (final line in diag.keyLines) {
      b.writeln('  $line');
    }
  }
  if (recentLog.isNotEmpty) {
    b..writeln()..writeln('[最近日志（末尾 ${recentLog.length} 行）]');
    for (final line in recentLog) {
      b.writeln('  $line');
    }
  }
  if (diag.excerpt.isNotEmpty) {
    b
      ..writeln()
      ..writeln('[崩溃报告摘录]')
      ..writeln(diag.excerpt);
  }
  return b.toString();
}

/// 极简按行切分（避免为了一个 split 引入 dart:convert 的额外依赖说明）。
class LineSplitterShim {
  const LineSplitterShim();
  List<String> split(String s) => s.split(RegExp(r'\r\n|\r|\n'));
}
