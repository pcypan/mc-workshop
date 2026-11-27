/// 崩溃归因：把 crash-report / 日志尾部翻译成「人话原因 + 可执行建议」。
///
/// 纯 Dart、规则驱动，不联网。宁可少报也不误报：只有命中明确特征才给结论，
/// 命中不了就老实说「看日志」。
library;

import 'dart:io';

import 'prereq_components.dart';

class CrashCause {
  final String title;
  final String detail;
  final String suggestion;
  const CrashCause(this.title, this.detail, this.suggestion);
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

  const CrashDiagnosis({
    required this.crashed,
    required this.headline,
    required this.causes,
    required this.keyLines,
    required this.excerpt,
    this.prereq,
    this.missingModIds = const [],
  });

  static const clean = CrashDiagnosis(
    crashed: false,
    headline: '没有检测到崩溃',
    causes: [],
    keyLines: [],
    excerpt: '',
  );
}

/// 一条识别规则：正则 + 归因模板。
class _Rule {
  final RegExp pattern;
  final String title;
  final String suggestion;
  const _Rule(this.pattern, this.title, this.suggestion);
}

final List<_Rule> _rules = [
  _Rule(
    RegExp(r'java\.lang\.OutOfMemoryError', caseSensitive: false),
    '内存不足（OutOfMemoryError）',
    '把「最大内存」调到 4096–8192 MB；确认用的是 64 位 Java；整合包 mod 多时优先 6144 MB 以上。',
  ),
  _Rule(
    RegExp(r'UnsupportedClassVersionError', caseSensitive: false),
    'Java 版本过低',
    '该版本需要更高版本的 Java（1.20.5+ 用 Java 21，1.18–1.20.4 用 Java 17）。在启动设置里重新选择 Java。',
  ),
  _Rule(
    RegExp(r'Missing or unsupported mandatory dependencies|'
        r'Mod ID:\s*\S+.*Requested by',
        caseSensitive: false),
    '缺少前置模组 / 模组依赖不满足',
    '按崩溃报告里 "Mod ID ... Requested by" 的提示补齐前置模组，并确认所有 mod 都是同一 MC 版本 + 同一加载器。',
  ),
  _Rule(
    RegExp(r'Duplicate mods|DuplicateModsFoundException', caseSensitive: false),
    '模组重复安装',
    '同一个 mod 存在多个版本（常见于 .jar 和 .jar.disabled 之外的副本）。在「模组」列表里删掉旧版本，只留一个。',
  ),
  _Rule(
    RegExp(r'Mixin apply failed|MixinTransformerError|'
        r'InvalidMixinException|MixinApplyError',
        caseSensitive: false),
    'Mixin 注入失败（模组之间冲突）',
    '通常是两个 mod 改了同一个类。按崩溃报告里的 mixin 名定位，逐个禁用可疑 mod 二分排查。',
  ),
  _Rule(
    RegExp(r'java\.lang\.NoSuchMethodError|java\.lang\.NoSuchFieldError|'
        r'java\.lang\.NoClassDefFoundError|ClassNotFoundException',
        caseSensitive: false),
    '模组与游戏/加载器版本不匹配',
    '某个 mod 是按别的 MC 或加载器版本编译的。检查它的 mod 页面标注的版本范围，换成对应版本。',
  ),
  _Rule(
    RegExp(r'Pixel format not accelerated|Failed to create display|'
        r'GLFW error|OpenGL.*not supported|WGL: Failed',
        caseSensitive: false),
    '显卡驱动 / OpenGL 初始化失败',
    '更新显卡驱动；笔记本确认游戏用的是独显；远程桌面/虚拟机里常出现，需本机运行。',
  ),
  _Rule(
    RegExp(r'A fatal error has been detected by the Java Runtime Environment|'
        r'EXCEPTION_ACCESS_VIOLATION|SIGSEGV',
        caseSensitive: false),
    'JVM 底层崩溃（访问冲突）',
    '多为显卡驱动或本地库（natives）问题：更新驱动、删掉 versions/<实例>/natives 让启动器重新解压；仍崩可换一个 Java 版本。',
  ),
  _Rule(
    RegExp(r'java\.io\.FileNotFoundException|AccessDeniedException|'
        r'The process cannot access the file',
        caseSensitive: false),
    '文件被占用或无权限',
    '关掉同时打开该目录的软件（压缩软件、杀毒、另一个启动器）；不要把游戏装在需要管理员权限的目录。',
  ),
  _Rule(
    RegExp(r'Failed to download|Couldn.t download|Missing asset|'
        r'Unable to download',
        caseSensitive: false),
    '资源/依赖下载不完整',
    '在启动器里点「补全依赖」，或把下载源切到 BMCLAPI 镜像后重试。',
  ),
  _Rule(
    RegExp(r'Address already in use|Failed to bind to port',
        caseSensitive: false),
    '端口被占用',
    '关掉残留的 java.exe 进程（任务管理器）后重试。',
  ),
];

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

  for (final r in _rules) {
    final m = r.pattern.firstMatch(text);
    if (m == null) continue;
    if (!seen.add(r.title)) continue;
    final line = _lineAround(text, m.start);
    causes.add(CrashCause(r.title, line, r.suggestion));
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
  );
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
    ..writeln('===== MC 模组工坊 · 崩溃诊断信息 =====');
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
