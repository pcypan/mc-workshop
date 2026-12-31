/// 汉化资源包「最后一公里」：把导出的 zip 装进游戏实例并自动启用。
///
/// 只依赖 dart:io / dart:convert 与 archive（解压 zip），便于单测。
///
/// 约定：
/// - 资源包放进 `<instance>/resourcepacks/<文件名>.zip`
/// - MC 的资源包 ID 写法按版本分界（1.19.3 / 快照 22w42a 资源包系统重写）：
///   * 1.19.3 及以上：zip 为 `file/<文件名>.zip`，文件夹为 `file/<目录名>`
///   * 1.19.2 及以下（实测 1.12.2 / 1.18.1）：只认**裸名**，即
///     `<文件名>.zip` / `<目录名>`；写成 `file/...` 游戏照读 options.txt
///     但不会加载该包（实机验证：1.12.2 写 `file/mcworkshop_zh` 时资源重载
///     列表里没有它，任务书界面一直是英文；改成 `mcworkshop_zh` 立刻加载）。
///   统一由 [packIdForInstance] 按实例版本决定，调用方可传 `mcVersion`，
///   不传时从实例磁盘反推。
/// - 文件夹形态的资源包放进 `<instance>/resourcepacks/<目录名>/`，
///   由 [applyWorkshopPackAsFolder] 产出
/// - 启用列表写在 `<instance>/options.txt` 的 `resourcePacks:[...]` 行
/// - 修改 options.txt 前先留 `.mcworkshop.bak`，出问题可手动恢复
/// - 同名 zip 内容不同时先备份成 `.before_时间戳.zip`，不静默覆盖
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';

/// 后台 isolate 执行资源包应用时的回传结构：异常不直接抛（跨 isolate 会变
/// 成带 `RemoteError:` 前缀的字符串），回主线程再按原类型还原。
typedef _ApplyIsoOutcome = ({
  WorkshopApplyResult? result,
  String? message,
  String kind,
});

/// [applyWorkshopPack] 的后台 isolate 版本：复制 zip、解压/删除文件夹形态、
/// 读写 options.txt 都在后台跑，主线程不冻结。
Future<WorkshopApplyResult> applyWorkshopPackInIsolate({
  required String sourceZip,
  required String instanceDir,
  String? mcVersion,
}) async {
  final r = await Isolate.run<_ApplyIsoOutcome>(() {
    try {
      return (
        result: applyWorkshopPack(
          sourceZip: sourceZip,
          instanceDir: instanceDir,
          mcVersion: mcVersion,
        ),
        message: null,
        kind: '',
      );
    } on ArgumentError catch (e) {
      return (result: null, message: '${e.message}', kind: 'arg');
    } catch (e) {
      return (
        result: null,
        message: e is StateError ? e.message : '$e',
        kind: 'state',
      );
    }
  });
  if (r.result != null) return r.result!;
  if (r.kind == 'arg') throw ArgumentError(r.message);
  throw StateError(r.message ?? '应用汉化包失败');
}

/// [applyWorkshopPackAsFolder] 的后台 isolate 版本：整目录重建 + 解压 +
/// 清理旧 zip + 写 options.txt 全部不占主线程。
Future<WorkshopApplyResult> applyWorkshopPackAsFolderInIsolate({
  required String sourceZip,
  required String instanceDir,
  String folderName = kLocalizePackFolder,
  bool removeOwnZips = true,
  String? mcVersion,
}) async {
  final r = await Isolate.run<_ApplyIsoOutcome>(() {
    try {
      return (
        result: applyWorkshopPackAsFolder(
          sourceZip: sourceZip,
          instanceDir: instanceDir,
          folderName: folderName,
          removeOwnZips: removeOwnZips,
          mcVersion: mcVersion,
        ),
        message: null,
        kind: '',
      );
    } on ArgumentError catch (e) {
      return (result: null, message: '${e.message}', kind: 'arg');
    } catch (e) {
      return (
        result: null,
        message: e is StateError ? e.message : '$e',
        kind: 'state',
      );
    }
  });
  if (r.result != null) return r.result!;
  if (r.kind == 'arg') throw ArgumentError(r.message);
  throw StateError(r.message ?? '应用汉化包失败');
}

class WorkshopApplyResult {
  /// 实际放进实例 resourcepacks 的 zip 路径。
  final String packPath;

  /// MC 资源包 ID，形如 `file/MC汉化启动器汉化包.zip`。
  final String packId;

  /// 本次是否真的复制了 zip（内容相同则跳过）。
  final bool copied;

  /// 本次是否修改了 options.txt。
  final bool optionsUpdated;

  /// 被替换的旧 zip 备份路径，或卸载时被移走的文件路径。
  final String? backupPath;
  final List<String> warnings;

  const WorkshopApplyResult({
    required this.packPath,
    required this.packId,
    required this.copied,
    required this.optionsUpdated,
    this.backupPath,
    this.warnings = const [],
  });
}

const String _optionsBackupSuffix = '.mcworkshop.bak';
const String _disabledDirName = '.mcworkshop_disabled';

String _stamp() {
  final n = DateTime.now();
  String p2(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${p2(n.month)}${p2(n.day)}_'
      '${p2(n.hour)}${p2(n.minute)}${p2(n.second)}';
}

/// 统一按 \n 分行，并去掉每行末尾的 \r，使 \r\n / \n 混用也不会粘连。
List<String> _readLines(String text) {
  if (text.isEmpty) return <String>[];
  return text
      .split('\n')
      .map(
        (line) =>
            line.endsWith('\r') ? line.substring(0, line.length - 1) : line,
      )
      .toList();
}

/// 取原文件的主要换行风格；混用时统一成 \r\n（Windows 原生格式）。
String _eolOf(String text) => text.contains('\r\n') ? '\r\n' : '\n';

const String _packsKey = 'resourcePacks:';
const String _packsKeyLower = 'resourcepacks:';

/// 解析 options.txt 的 resourcePacks 行。
/// 容忍行首空格与大小写差异（`ResourcePacks:` / `  resourcePacks:`），
/// 命中后写回时统一为规范格式 `resourcePacks:`，避免生成第二条同名配置。
/// 返回 (条目列表, 行号)。packs 为 null 表示该行存在但格式无法解析。
(List<String>? packs, int index) _parsePacks(List<String> lines) {
  for (var i = 0; i < lines.length; i++) {
    final trimmed = lines[i].trimLeft();
    if (!trimmed.toLowerCase().startsWith(_packsKeyLower)) continue;
    final raw = trimmed.substring(_packsKey.length).trim();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return (decoded.map((e) => '$e').toList(), i);
      }
    } catch (_) {}
    return (null, i);
  }
  return (null, -1);
}

/// 若启用的是中文资源包，把缺失或英文的语言项切到 `zh_cn`。
///
/// 只主动处理 `en_*` 与空值；玩家显式选择的其它语言（例如 `ja_jp`）保留，
/// 避免工具越权覆盖明确的非英文选择。返回是否修改了 [lines]。
bool _ensureChineseLanguageLine(List<String> lines) {
  final langIndex = lines.indexWhere((line) {
    final trimmed = line.trimLeft().toLowerCase();
    return trimmed.startsWith('lang:');
  });
  if (langIndex < 0) {
    lines.add('lang:zh_cn');
    return true;
  }

  final line = lines[langIndex];
  final colon = line.indexOf(':');
  final code = colon >= 0 ? line.substring(colon + 1).trim() : '';
  if (code.isEmpty || code.toLowerCase().startsWith('en_')) {
    lines[langIndex] = 'lang:zh_cn';
    return true;
  }
  return false;
}

/// 修改 options.txt 的资源包启用列表。
/// [remove] 为 true 时移除 [packId]，否则加入（并放到最后以覆盖其它包）。
/// [ensureChineseLanguage] 仅用于玩家显式应用汉化包：补齐/纠正语言项；
/// 启动前的幂等兜底不应反复覆盖玩家在游戏内手动切换的语言。
({bool changed, List<String> warnings}) _updateOptionsFile(
  String instanceDir,
  String packId, {
  required bool remove,
  bool ensureChineseLanguage = false,
}) {
  final warnings = <String>[];
  final f = File('$instanceDir${Platform.pathSeparator}options.txt');
  String text = '';
  if (f.existsSync()) {
    text = f.readAsStringSync();
    // 只备份一次：后续修改不覆盖原始备份，保证「一键恢复」始终可用。
    final bak = File('${f.path}$_optionsBackupSuffix');
    if (!bak.existsSync()) {
      try {
        bak.writeAsBytesSync(f.readAsBytesSync());
      } catch (_) {}
    }
  }
  final eol = _eolOf(text);
  final lines = _readLines(text);
  final (parsed, index) = _parsePacks(lines);

  if (index >= 0 && parsed == null) {
    warnings.add(
      'options.txt 的 resourcePacks 行格式无法识别，已保留原样；'
      '请在游戏「选项 → 资源包」里手动${remove ? '关闭' : '启用'}汉化包。',
    );
    return (changed: false, warnings: warnings);
  }

  final packs = parsed ?? <String>['vanilla'];
  final langChanged = ensureChineseLanguage && !remove && _ensureChineseLanguageLine(lines);
  var packChanged = true;
  // 同一个资源包在 options.txt 里有两种写法：老版本裸名、1.19.3+ 的 `file/名`。
  // 反过来的一种写法一并清掉：旧版本曾把 `file/mcworkshop_zh` 写进 1.12.2
  // 的 options.txt（游戏不认），升级后重写启用列表时顺手自愈，不留坏条目。
  final alt = packId.startsWith('file/') ? packId.substring(5) : 'file/$packId';
  final hadAlt = packs.contains(alt);
  if (remove) {
    if (!packs.contains(packId) && !hadAlt) {
      return (changed: false, warnings: warnings);
    }
    packs.removeWhere((p) => p == packId || p == alt);
  } else {
    if (packs.contains(packId) && !hadAlt) {
      packChanged = false;
      if (!langChanged) return (changed: false, warnings: warnings);
    } else {
      // vanilla 必须在列表里，否则游戏可能丢掉原版资源。
      if (!packs.contains('vanilla')) packs.insert(0, 'vanilla');
      packs.removeWhere((p) => p == alt);
      // 放在最后 => 资源包优先级最高，能覆盖先加载的包。
      if (!packs.contains(packId)) packs.add(packId);
    }
  }

  if (packChanged) {
    final newLine = 'resourcePacks:${jsonEncode(packs)}';
    if (index >= 0) {
      lines[index] = newLine;
    } else {
      lines.add(newLine);
    }
  }
  try {
    f.writeAsStringSync(lines.join(eol));
    return (changed: packChanged || langChanged, warnings: warnings);
  } catch (e) {
    warnings.add('写入 options.txt 失败（$e）；请在游戏内手动${remove ? '关闭' : '启用'}汉化包。');
    return (changed: false, warnings: warnings);
  }
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 资源包 ID 的 `file/` 前缀自 MC 1.19.3（首个快照 22w42a）资源包系统重写
/// 起才被识别；更早的版本只认裸名。分界来自本机多实例实测：
/// 1.12.2 / 1.18.1 实例的 options.txt 是 `Sonomagy TC6 v1.6.zip` 这类裸名，
/// 1.20.1 / 1.21.1 实例是 `file/MandalasGUI...zip`、`file/mcworkshop_zh`。
const String kFilePackPrefixMinVersion = '1.19.3';

/// MC 版本号是否为 1.19.3 及以上（含 22w42a 起的快照），即资源包 ID
/// 是否要写 `file/` 前缀。无法识别时按老格式返回 false（宁可裸名也别写
/// 一个老版本不认的 ID）。
bool mcVersionUsesFilePackId(String version) {
  final v = version.trim();
  if (v.isEmpty) return false;
  // 快照：22w42a 是 1.19.3 的首个快照。
  final snap = RegExp(r'^(\d{2})w(\d{2})[a-z]$').firstMatch(v);
  if (snap != null) {
    final year = int.parse(snap.group(1)!);
    final week = int.parse(snap.group(2)!);
    return year > 22 || (year == 22 && week >= 42);
  }
  // 正式版 / 带加载器后缀：`1.19.3`、`1.20`、`1.12.2-forge-14.23.5.2860`。
  final m = RegExp(r'^v?(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(v);
  if (m != null) {
    final major = int.parse(m.group(1)!);
    final minor = int.parse(m.group(2)!);
    final patch = m.group(3) == null ? 0 : int.parse(m.group(3)!);
    if (major != 1) return major > 1;
    if (minor != 19) return minor > 19;
    return patch >= 3;
  }
  return false;
}

/// 从版本目录里的 `<id>.json` 取 MC 版本：优先 `inheritsFrom`（Forge/NeoForge
/// 等加载器实例的 json 会把纯 MC 版本写在这），否则 `clientVersion` / `id`。
String? _mcVersionFromVersionJson(String jsonPath) {
  try {
    final f = File(jsonPath);
    if (!f.existsSync()) return null;
    final j = jsonDecode(f.readAsStringSync());
    if (j is! Map) return null;
    for (final k in ['inheritsFrom', 'clientVersion', 'id']) {
      final s = j[k];
      if (s is String && s.trim().isNotEmpty) return s.trim();
    }
  } catch (_) {}
  return null;
}

/// 从实例目录反推 MC 版本；读不到返回空串。
///
/// 认这些来源：
/// 1. 包根 `.mcworkshop-pack.json` 的 `mcVersion`（本工具装的自包含整合包）；
/// 2. 版本目录 `<dir>/<目录名>.json`（`versions/<id>/` 布局）；
/// 3. 包根 `<dir>/versions/<id>/<id>.json`（自包含整合包的版本目录）。
String detectInstanceMcVersion(String instanceDir) {
  final sep = Platform.pathSeparator;
  try {
    final meta = File('$instanceDir$sep.mcworkshop-pack.json');
    if (meta.existsSync()) {
      final j = jsonDecode(meta.readAsStringSync());
      if (j is Map) {
        final v = j['mcVersion'];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
    }
  } catch (_) {}
  try {
    final dir = Directory(instanceDir);
    if (!dir.existsSync()) return '';
    final norm = instanceDir
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    final base = norm.split('/').last;
    final direct = _mcVersionFromVersionJson('$instanceDir$sep$base.json');
    if (direct != null) return direct;
    final versionsDir = Directory('$instanceDir${sep}versions');
    if (versionsDir.existsSync()) {
      String? fallback;
      for (final e in versionsDir.listSync(followLinks: false)) {
        if (e is! Directory) continue;
        final segs = e.uri.pathSegments.where((s) => s.isNotEmpty).toList();
        if (segs.isEmpty) continue;
        final id = segs.last;
        final f = File('${e.path}$sep$id.json');
        if (!f.existsSync()) continue;
        try {
          final j = jsonDecode(f.readAsStringSync());
          if (j is! Map) continue;
          final inh = j['inheritsFrom'];
          if (inh is String && inh.trim().isNotEmpty) return inh.trim();
          final v = j['clientVersion'] ?? j['id'];
          if (v is String && v.trim().isNotEmpty) {
            fallback ??= v.trim();
          }
        } catch (_) {}
      }
      if (fallback != null) return fallback;
    }
  } catch (_) {}
  return '';
}

/// 实例在 options.txt 里使用的资源包 ID：老版本（<1.19.3）为裸 [name]，
/// 新版本为 `file/<name>`。[mcVersion] 为空时从实例磁盘 + options.txt
/// 现有写法反推。
String packIdForInstance(String instanceDir, String name, {String? mcVersion}) {
  final raw = name.startsWith('file/') ? name.substring(5) : name;
  return _instanceUsesFilePackId(instanceDir, mcVersion)
      ? 'file/$raw'
      : raw;
}

bool _looksLikeMcVersion(String v) =>
    RegExp(r'^v?\d+\.\d+').hasMatch(v) ||
    RegExp(r'^\d{2}w\d{2}[a-z]$').hasMatch(v);

bool _instanceUsesFilePackId(String instanceDir, String? mcVersion) {
  final given = (mcVersion ?? '').trim();
  // 调用方传进来的可能是版本 id（如 `1.20.1-forge-47.4.0`），也可能是测试桩
  // 或自定义实例名（如 `test`）。不认识的值按「未知」继续往下探测，不能当成老版本。
  if (given.isNotEmpty && _looksLikeMcVersion(given)) {
    return mcVersionUsesFilePackId(given);
  }
  final detected = detectInstanceMcVersion(instanceDir);
  if (detected.isNotEmpty && _looksLikeMcVersion(detected)) {
    return mcVersionUsesFilePackId(detected);
  }
  // 磁盘上读不到版本（如 `.minecraft` 根）：看 options.txt 现有条目写法反推。
  try {
    final (packs, _) = _readEnabledPacks(instanceDir);
    if (packs != null) {
      var hasFile = false;
      var hasBare = false;
      final sep = Platform.pathSeparator;
      final rp = '$instanceDir${sep}resourcepacks';
      for (final p in packs) {
        final lower = p.toLowerCase();
        if (lower == 'vanilla' || lower == 'mod_resources') continue;
        if (lower.startsWith('file/')) {
          hasFile = true;
          continue;
        }
        // 裸 `.zip`，或 resourcepacks 下确实存在同名文件/目录的裸条目。
        if (lower.endsWith('.zip') ||
            File('$rp$sep$p').existsSync() ||
            Directory('$rp$sep$p').existsSync()) {
          hasBare = true;
        }
      }
      if (hasFile) return true;
      if (hasBare) return false;
    }
  } catch (_) {}
  // 完全无从判断时按现代格式（保持旧行为）。
  return true;
}

/// 在 [dir] 的 options.txt 里启用一个资源包（[packNameOrId] 可带可不带 `file/`）。
///
/// 用途是「打包前就把启用行写进包里」：整合包重打包会把解包根整个打回去，
/// 第三方启动器装完就是启用状态；否则包在 `resourcepacks/` 里、启用列表里
/// 没有它，玩家看到的是英文。
///
/// 显式启用中文包时会顺带补齐/纠正 `lang:zh_cn`，其它设置原样保留；
/// options.txt 不存在时创建最小文件，其余键由游戏补默认值。
///
/// 资源包 ID 按 [dir] 对应版本决定（[mcVersion] 为空时自动推断）：1.19.3 以下
/// 写裸名，否则写 `file/<名>`。
({bool changed, List<String> warnings}) enablePackInOptions(
  String dir,
  String packNameOrId, {
  String? mcVersion,
  bool ensureChineseLanguage = true,
}) {
  final id = packIdForInstance(dir, packNameOrId, mcVersion: mcVersion);
  return _updateOptionsFile(
    dir,
    id,
    remove: false,
    ensureChineseLanguage: ensureChineseLanguage,
  );
}

/// 把 [sourceZip] 应用到游戏实例 [instanceDir]。
///
/// 会创建 `resourcepacks` 目录、复制 zip、并把资源包 ID 追加进 options.txt
/// 的启用列表（1.19.3+ 为 `file/<文件名>`，更早版本为裸 `<文件名>`）。
/// 同名 zip 内容不同时先备份旧文件。
WorkshopApplyResult applyWorkshopPack({
  required String sourceZip,
  required String instanceDir,
  String? mcVersion,
}) {
  final src = File(sourceZip);
  if (!src.existsSync()) {
    throw ArgumentError('资源包文件不存在：$sourceZip');
  }
  final name = src.uri.pathSegments.last;
  if (!name.toLowerCase().endsWith('.zip')) {
    throw ArgumentError('资源包必须是 .zip 文件：$name');
  }
  final inst = Directory(instanceDir);
  // 非法/不可访问路径下 existsSync 可能直接抛 FileSystemException，
  // 统一成明确的参数错误，避免界面层收到无法解释的底层异常。
  var instExists = false;
  try {
    instExists = inst.existsSync();
  } catch (_) {}
  if (!instExists) {
    throw ArgumentError('游戏实例目录不存在或不可访问：$instanceDir');
  }

  final rp = Directory('$instanceDir${Platform.pathSeparator}resourcepacks');
  if (!rp.existsSync()) rp.createSync(recursive: true);
  final dest = File('${rp.path}${Platform.pathSeparator}$name');
  final packId = packIdForInstance(instanceDir, name, mcVersion: mcVersion);
  final warnings = <String>[];
  var copied = false;
  String? backupPath;

  if (dest.existsSync()) {
    if (!_sameBytes(src.readAsBytesSync(), dest.readAsBytesSync())) {
      backupPath = '${dest.path}.before_${_stamp()}';
      dest.copySync(backupPath);
      src.copySync(dest.path);
      copied = true;
      warnings.add('实例里原有的同名资源包已备份：$backupPath');
    }
  } else {
    src.copySync(dest.path);
    copied = true;
  }

  final opt = _updateOptionsFile(instanceDir, packId, remove: false, ensureChineseLanguage: true);
  warnings.addAll(opt.warnings);

  return WorkshopApplyResult(
    packPath: dest.path,
    packId: packId,
    copied: copied,
    optionsUpdated: opt.changed,
    backupPath: backupPath,
    warnings: warnings,
  );
}

/// 文件夹形态汉化包在 `resourcepacks/` 下的固定目录名。
///
/// 用 ASCII 而不是中文：部分启动器/旧版本对非 ASCII 目录名处理不一致，
/// 中文只放在包内 `pack.mcmeta` 的 description 里。
const String kLocalizePackFolder = 'mcworkshop_zh';

/// zip 条目名是否可疑（绝对路径 / 盘符 / `..` 穿越）。
bool _unsafeEntryName(String name) {
  if (name.isEmpty) return true;
  if (name.startsWith('/')) return true;
  if (RegExp(r'^[A-Za-z]:').hasMatch(name)) return true;
  for (final seg in name.split('/')) {
    if (seg == '..') return true;
  }
  return false;
}

/// 把 zip 解到 [destDir]（覆盖写）。返回写入文件数与告警。
({int files, List<String> warnings}) _extractZipToDirectory(
  String zipPath,
  String destDir,
) {
  final warnings = <String>[];
  final bytes = File(zipPath).readAsBytesSync();
  final archive = ZipDecoder().decodeBytes(bytes, verify: false);
  var files = 0;
  for (final entry in archive) {
    if (!entry.isFile) continue;
    final name = entry.name.replaceAll('\\', '/');
    if (_unsafeEntryName(name)) {
      warnings.add('已跳过可疑 zip 路径：${entry.name}');
      continue;
    }
    final out = File(
      '$destDir${Platform.pathSeparator}'
      '${name.replaceAll('/', Platform.pathSeparator)}',
    );
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(entry.content);
    files++;
  }
  return (files: files, warnings: warnings);
}

/// 把 [sourceZip] 解压成文件夹形态装进实例：`resourcepacks/<folderName>/`。
///
/// 与 [applyWorkshopPack] 的区别是「不复制 zip、摊开成目录」，换来三件事：
/// 1. 幂等——再次应用即整目录重建，不会像 zip 那样越积越多份（旧包的
///    已删键也不会残留在实例里继续生效）；
/// 2. 增量——后续导出侧可以只覆盖变化的条目；
/// 3. 状态唯一——资源包 ID 由目录名唯一确定（1.19.3+ 为 `file/<folderName>`，
///    更早版本为裸 `<folderName>`），不用靠 mtime 猜「哪个 zip 是最新的」。
///
/// 装完会顺手清掉实例里本工具产出的旧 zip（[kOwnPackPrefixes]），并把它
/// 从 options.txt 启用列表里摘掉：两份包叠着启用时覆盖顺序不确定，表现为
/// 「部分模组忽中忽英」。第三方汉化包不在清理范围内。
WorkshopApplyResult applyWorkshopPackAsFolder({
  required String sourceZip,
  required String instanceDir,
  String folderName = kLocalizePackFolder,
  bool removeOwnZips = true,
  String? mcVersion,
}) {
  final src = File(sourceZip);
  if (!src.existsSync()) {
    throw ArgumentError('资源包文件不存在：$sourceZip');
  }
  final zipName = src.uri.pathSegments.last;
  if (!zipName.toLowerCase().endsWith('.zip')) {
    throw ArgumentError('资源包必须是 .zip 文件：$zipName');
  }
  if (folderName.trim().isEmpty ||
      folderName.contains('..') ||
      folderName.contains('/') ||
      folderName.contains(r'\')) {
    throw ArgumentError('文件夹名不合法：$folderName');
  }
  final inst = Directory(instanceDir);
  var instExists = false;
  try {
    instExists = inst.existsSync();
  } catch (_) {}
  if (!instExists) {
    throw ArgumentError('游戏实例目录不存在或不可访问：$instanceDir');
  }

  final rp = Directory('$instanceDir${Platform.pathSeparator}resourcepacks');
  if (!rp.existsSync()) rp.createSync(recursive: true);
  final target = Directory(
    '${rp.path}${Platform.pathSeparator}$folderName',
  );
  // 幂等：整目录重建。只覆盖不清理的话，上一版包里已被删掉的键会留在
  // 磁盘上继续生效，汉化看似「改了没反应」。
  if (target.existsSync()) {
    try {
      target.deleteSync(recursive: true);
    } catch (e) {
      throw StateError('清理旧汉化资源包失败（游戏可能正在运行）：$e');
    }
  }
  target.createSync(recursive: true);

  final warnings = <String>[];
  final extracted = _extractZipToDirectory(src.path, target.path);
  warnings.addAll(extracted.warnings);
  if (extracted.files == 0) {
    try {
      target.deleteSync(recursive: true);
    } catch (_) {}
    throw StateError('资源包解压后没有任何文件：$sourceZip');
  }

  if (removeOwnZips) {
    for (final e in rp.listSync(followLinks: false)) {
      if (e is! File) continue;
      final oldName = e.uri.pathSegments.last;
      final lower = oldName.toLowerCase();
      if (!lower.endsWith('.zip') || lower.contains('.before_')) continue;
      if (!kOwnPackPrefixes.any(oldName.startsWith)) continue;
      final opt = _updateOptionsFile(
        instanceDir,
        packIdForInstance(instanceDir, oldName, mcVersion: mcVersion),
        remove: true,
      );
      warnings.addAll(opt.warnings);
      // 不再直接删除：与 removeWorkshopPack 口径一致，移进
      // `resourcepacks/.mcworkshop_disabled/` 留底，万一整合包作者把包放在
      // 别处、或玩家手动恢复，文件还在。只有移动失败才退化为删除。
      final disabled = Directory(
        '${rp.path}${Platform.pathSeparator}$_disabledDirName',
      );
      final hidden =
          '${disabled.path}${Platform.pathSeparator}$oldName.${_stamp()}';
      try {
        if (!disabled.existsSync()) disabled.createSync(recursive: true);
        e.renameSync(hidden);
        warnings.add(
          '已移除旧的 zip 形态汉化包（改用文件夹形态）：$oldName'
          '（移到隐藏备份目录，未删除）',
        );
      } catch (err) {
        warnings.add('旧 zip 形态汉化包移走失败（游戏可能正在运行）：$oldName · $err');
      }
    }
  }

  final packId = packIdForInstance(instanceDir, folderName, mcVersion: mcVersion);
  final opt = _updateOptionsFile(instanceDir, packId, remove: false, ensureChineseLanguage: true);
  warnings.addAll(opt.warnings);

  return WorkshopApplyResult(
    packPath: target.path,
    packId: packId,
    copied: true,
    optionsUpdated: opt.changed,
    warnings: warnings,
  );
}

/// 从游戏实例移除汉化包：从 options.txt 取消启用，并把 zip / 文件夹移到
/// `resourcepacks/.mcworkshop_disabled/` 保留（不直接删除）。
///
/// 两种形态都认：[packFileName] 是 zip 名（`MC模组工坊_xxx.zip`）时移 zip；
/// 是文件夹名（`mcworkshop_zh`）时整目录移走。ID 规则与启用时一致
/// （1.19.3+ 为 `file/<名>`，更早版本为裸名）。
WorkshopApplyResult removeWorkshopPack({
  required String instanceDir,
  required String packFileName,
  String? mcVersion,
}) {
  final inst = Directory(instanceDir);
  // 非法/不可访问路径下 existsSync 可能直接抛 FileSystemException，
  // 统一成明确的参数错误，避免界面层收到无法解释的底层异常。
  var instExists = false;
  try {
    instExists = inst.existsSync();
  } catch (_) {}
  if (!instExists) {
    throw ArgumentError('游戏实例目录不存在或不可访问：$instanceDir');
  }
  final packId = packIdForInstance(instanceDir, packFileName, mcVersion: mcVersion);
  final warnings = <String>[];
  final opt = _updateOptionsFile(instanceDir, packId, remove: true);
  warnings.addAll(opt.warnings);

  final sep = Platform.pathSeparator;
  final zipPath = '$instanceDir${sep}resourcepacks$sep$packFileName';
  final dest = File(zipPath);
  String? movedTo;
  final disabled = Directory(
    '$instanceDir${sep}resourcepacks$sep$_disabledDirName',
  );
  void ensureDisabled() {
    if (!disabled.existsSync()) disabled.createSync(recursive: true);
  }

  if (dest.existsSync()) {
    ensureDisabled();
    final target = '${disabled.path}$sep$packFileName.${_stamp()}';
    try {
      dest.renameSync(target);
      movedTo = target;
    } catch (e) {
      warnings.add('汉化包文件移出 resourcepacks 失败：$e');
    }
  } else {
    // 文件夹形态：`resourcepacks/<目录名>/` 整目录移进备份。
    final dir = Directory(zipPath);
    if (dir.existsSync()) {
      ensureDisabled();
      final target = '${disabled.path}$sep$packFileName.${_stamp()}';
      try {
        dir.renameSync(target);
        movedTo = target;
      } catch (e) {
        warnings.add('汉化包文件夹移出 resourcepacks 失败：$e');
      }
    }
  }

  return WorkshopApplyResult(
    packPath: zipPath,
    packId: packId,
    copied: false,
    optionsUpdated: opt.changed,
    backupPath: movedTo,
    warnings: warnings,
  );
}

/// 撤销 [removeWorkshopPack]：把隐藏备份移回 resourcepacks，并重新启用。
///
/// [movedTo] 来自 [WorkshopApplyResult.backupPath]；为空表示移除时只改了
/// options.txt，没有移走文件，此时只需重新启用。
WorkshopApplyResult undoRemoveWorkshopPack({
  required String instanceDir,
  required String packFileName,
  required String? movedTo,
  String? mcVersion,
}) {
  final sep = Platform.pathSeparator;
  final destPath = '$instanceDir${sep}resourcepacks$sep$packFileName';
  final warnings = <String>[];
  if (movedTo != null && movedTo.isNotEmpty) {
    try {
      final hiddenFile = File(movedTo);
      final hiddenDir = Directory(movedTo);
      if (hiddenFile.existsSync()) {
        hiddenFile.renameSync(destPath);
      } else if (hiddenDir.existsSync()) {
        // 文件夹形态：整目录移回。
        hiddenDir.renameSync(destPath);
      } else {
        warnings.add('隐藏备份不存在：$movedTo');
      }
    } catch (e) {
      warnings.add('移回资源包失败：$e');
    }
  }
  // 定点重新启用；不要用 options.txt.mcworkshop.bak 整体覆盖，那会丢掉
  // 用户在这期间对 options.txt 的其它改动。
  final packId = packIdForInstance(instanceDir, packFileName, mcVersion: mcVersion);
  final opt = _updateOptionsFile(instanceDir, packId, remove: false, ensureChineseLanguage: true);
  warnings.addAll(opt.warnings);
  return WorkshopApplyResult(
    packPath: destPath,
    packId: packId,
    copied: false,
    optionsUpdated: opt.changed,
    warnings: warnings,
  );
}

/// 查询指定汉化包是否已在实例里启用（按实例版本对应的 ID 写法判断）。
bool isWorkshopPackApplied(
  String instanceDir,
  String packFileName, {
  String? mcVersion,
}) {
  try {
    final (parsed, _) = _readEnabledPacks(instanceDir);
    final id = packIdForInstance(instanceDir, packFileName, mcVersion: mcVersion);
    return parsed?.contains(id) ?? false;
  } catch (_) {
    return false;
  }
}

/// 读 options.txt 的启用列表；文件不存在或解析失败返回 null 条目。
(List<String>? packs, int index) _readEnabledPacks(String instanceDir) {
  final f = File('$instanceDir${Platform.pathSeparator}options.txt');
  if (!f.existsSync()) return (null, -1);
  return _parsePacks(_readLines(f.readAsStringSync()));
}

/// 本工具产出的汉化包文件名前缀。改名过一次，两个都认；
/// 第三方汉化包（如「Xaero世界地图汉化」）不在其中，不会被自动启用。
const List<String> kOwnPackPrefixes = ['MC模组工坊_', 'MC汉化启动器_'];

/// 在 `<instance>/resourcepacks/` 里找本工具最近生成的那个汉化包。
///
/// 跳过 `xxx.before_时间戳.zip` 这类被替换下来的旧包；目录形式的包不参与
/// （本工具只产出 zip）。找不到返回 null。
String? findOwnLocalizePack(String instanceDir) {
  try {
    final dir = Directory('$instanceDir${Platform.pathSeparator}resourcepacks');
    if (!dir.existsSync()) return null;
    File? best;
    DateTime? bestAt;
    for (final e in dir.listSync(followLinks: false)) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last;
      final lower = name.toLowerCase();
      if (!lower.endsWith('.zip') || lower.contains('.before_')) continue;
      if (!kOwnPackPrefixes.any(name.startsWith)) continue;
      final at = e.lastModifiedSync();
      if (bestAt == null || at.isAfter(bestAt)) {
        best = e;
        bestAt = at;
      }
    }
    return best?.uri.pathSegments.last;
  } catch (_) {
    return null;
  }
}

/// 找出实例里本工具汉化包的资源包 ID（1.19.3+ 为 `file/<名>`，更早版本
/// 为裸名），两种形态都认：
///
/// 1. 文件夹形态（[applyWorkshopPackAsFolder] 产物）：目录 +
///    `pack.mcmeta` 同时存在才算，避免把玩家自己建的空目录当成包；
/// 2. zip 形态（[applyWorkshopPack] 产物，旧实例）：取 mtime 最新的那个。
///
/// 两种形态**同时存在**时，不能只看「文件夹优先」：启动兜底
/// [ensureLocalizePackEnabled] 会拿这里返回的 ID 去启用，如果玩家在游戏里
/// 手动点掉了文件夹包、却还启用着旧 zip，文件夹优先会把 zip 那个旧包重新
/// 启用上，出现「部分模组忽中忽英」。所以并存时先看 options.txt 里
/// 实际启用的是哪一个，都没启用才按文件夹优先。
String? findOwnLocalizePackId(String instanceDir, {String? mcVersion}) {
  try {
    final sep = Platform.pathSeparator;
    final rp = Directory('$instanceDir${sep}resourcepacks');
    if (!rp.existsSync()) return null;
    String? folderId;
    final folder = Directory('${rp.path}$sep$kLocalizePackFolder');
    if (folder.existsSync() &&
        File('${folder.path}${sep}pack.mcmeta').existsSync()) {
      folderId = packIdForInstance(
        instanceDir,
        kLocalizePackFolder,
        mcVersion: mcVersion,
      );
    }
    final zipName = findOwnLocalizePack(instanceDir);
    final zipId = zipName == null
        ? null
        : packIdForInstance(instanceDir, zipName, mcVersion: mcVersion);
    if (folderId != null && zipId != null) {
      final (packs, _) = _readEnabledPacks(instanceDir);
      if (packs != null) {
        final folderOn = packs.contains(folderId);
        final zipOn = packs.contains(zipId);
        if (folderOn != zipOn) return folderOn ? folderId : zipId;
      }
      return folderId;
    }
    return folderId ?? zipId;
  } catch (_) {
    return null;
  }
}

/// 启动前兜底：把实例里本工具的汉化包补进 options.txt 启用列表。
///
/// 为什么必须有这一步（实测踩到过）：
/// 1. 汉化只导出 zip、没点「应用」时，包躺在 `resourcepacks/` 里但从未启用，
///    玩家看到的中文全是整合包自带/模组自带，误以为信息类模组翻不动；
/// 2. 游戏**运行中**写 options.txt，退出时会被内存里的设置整体覆写，
///    刚启用的一行静默丢失；
/// 3. 玩家可能在游戏「资源包」界面手动点掉了它。
///
/// 启动瞬间是唯一可靠的时机：此时游戏还没读 options.txt，写完立刻被读取。
/// 永不抛异常——启动流程不能因为兜底失败而中断。
({bool changed, String? packName, List<String> warnings})
ensureLocalizePackEnabled(String instanceDir, {String? mcVersion}) {
  final warnings = <String>[];
  try {
    final packId = findOwnLocalizePackId(instanceDir, mcVersion: mcVersion);
    if (packId == null) {
      return (changed: false, packName: null, warnings: warnings);
    }
    // 启动前兜底只补资源包启用行，不覆盖玩家可能在游戏内手动选择的语言。
    final opt = _updateOptionsFile(instanceDir, packId, remove: false, ensureChineseLanguage: false);
    warnings.addAll(opt.warnings);
    // 对外仍回「包名」：文件夹形态去掉 file/ 前缀，日志与老口径一致。
    final name = packId.startsWith('file/') ? packId.substring(5) : packId;
    return (changed: opt.changed, packName: name, warnings: warnings);
  } catch (e) {
    warnings.add('自动启用汉化资源包失败：$e');
    return (changed: false, packName: null, warnings: warnings);
  }
}

/// 剔除 options.txt 里指向「实例内不存在文件」的资源包条目。
///
/// 场景：整合包作者在 `overrides/options.txt` 里写了 `resourcePacks` 列表，
/// 但漏带了列表里引用的 zip（实测 TheFool 写了 7 条 `resources/xxx.zip`，
/// 包内 `resourcepacks/` 下根本没有 `resources/` 子目录）。装完启动时
/// 游戏会对每个不存在的包报错刷屏，玩家还要手动去「资源包」页逐个关掉。
///
/// 判定规则（与 MC 的资源包 ID 规则一致）：
/// - `vanilla` / `mod_resources` 是内置条目，恒保留；
/// - `file/<名>` → `<instance>/resourcepacks/<名>`；
/// - `resources/<名>`、纯 `<名>` → 先按 `<instance>/resourcepacks/<名>`
///   找，再按 `<instance>/resourcepacks/resources/<名>` 找（作者常把
///   `resources/` 当成资源包内的子目录前缀写，两种都可能）；
/// - 目录形式的资源包（同名目录存在）同样视为有效。
///
/// 只删「确认不存在」的条目；路径解析异常 / 文件系统出错时一律保留原样，
/// 宁可留一条无效条目，也不要误删玩家真正启用的包。
///
/// 返回值：被剔除的条目列表（空表示没改动）。
List<String> pruneMissingResourcePacks(String instanceDir) {
  final removed = <String>[];
  try {
    final sep = Platform.pathSeparator;
    final f = File('$instanceDir${sep}options.txt');
    if (!f.existsSync()) return removed;
    final text = f.readAsStringSync();
    final eol = _eolOf(text);
    final lines = _readLines(text);
    final (parsed, index) = _parsePacks(lines);
    if (index < 0 || parsed == null || parsed.isEmpty) return removed;

    final rpRoot = Directory('$instanceDir${sep}resourcepacks');
    bool exists(String name) {
      if (name.isEmpty) return false;
      final candidates = <String>[
        '${rpRoot.path}$sep$name',
        // 作者常把 `resources/` 写成包内子目录前缀，两处都认。
        '${rpRoot.path}${sep}resources$sep$name',
      ];
      for (final c in candidates) {
        final norm = c.replaceAll('/', sep);
        if (File(norm).existsSync() || Directory(norm).existsSync()) return true;
      }
      return false;
    }

    final kept = <String>[];
    for (final p in parsed) {
      final lower = p.toLowerCase();
      if (lower == 'vanilla' || lower == 'mod_resources') {
        kept.add(p);
        continue;
      }
      var name = p;
      if (lower.startsWith('file/')) name = p.substring(5);
      final slashName = name.replaceAll('\\', '/');
      final lowerName = slashName.toLowerCase();
      // 只有看起来像磁盘文件的条目才做存在性校验：
      // - `file/xxx.zip` / 带路径的 `resources/xxx.zip` / 以 .zip 结尾；
      // - 模组注入的内置资源包在 options.txt 里常是显示名（如 `fabric`、
      //   `Moonlight Mods Dynamic Assets`）或命名空间 id（`modid:pack`），
      //   实例目录里当然找不到文件，不能当缺失条目删掉。
      final pathLike = lower.startsWith('file/') ||
          slashName.contains('/') ||
          lowerName.endsWith('.zip');
      if (!pathLike) {
        kept.add(p);
        continue;
      }
      // 统一成正斜杠后按 basename 查；`resources/x.zip` 与 `x.zip` 都能命中。
      final base = slashName.split('/').last;
      if (base.isEmpty) {
        removed.add(p);
        continue;
      }
      if (exists(name) || exists(base)) {
        kept.add(p);
      } else {
        removed.add(p);
      }
    }
    if (removed.isEmpty) return removed;
    // vanilla 必须在列表里，否则游戏会丢掉原版资源。
    if (!kept.contains('vanilla')) kept.insert(0, 'vanilla');
    lines[index] = 'resourcePacks:${jsonEncode(kept)}';
    try {
      // 与其它 options.txt 改写一致：先留一次备份，出问题可手动恢复。
      final bak = File('${f.path}$_optionsBackupSuffix');
      if (!bak.existsSync()) bak.writeAsBytesSync(f.readAsBytesSync());
      f.writeAsStringSync(lines.join(eol));
    } catch (_) {
      // 写盘失败时不改磁盘状态，但已剔除的条目回传出去意义不大，清空。
      return <String>[];
    }
    return removed;
  } catch (_) {
    return removed;
  }
}
