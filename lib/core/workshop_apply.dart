/// 汉化资源包「最后一公里」：把导出的 zip 装进游戏实例并自动启用。
///
/// 纯 Dart（仅 dart:io / dart:convert），便于单测。
///
/// 约定：
/// - 资源包放进 `<instance>/resourcepacks/<文件名>.zip`
/// - MC 的资源包 ID 为 `file/<文件名>.zip`（含扩展名，见 MC百科 Resource Pack Overrides）
/// - 启用列表写在 `<instance>/options.txt` 的 `resourcePacks:[...]` 行
/// - 修改 options.txt 前先留 `.mcworkshop.bak`，出问题可手动恢复
/// - 同名 zip 内容不同时先备份成 `.before_时间戳.zip`，不静默覆盖
library;

import 'dart:convert';
import 'dart:io';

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

/// 修改 options.txt 的资源包启用列表。
/// [remove] 为 true 时移除 [packId]，否则加入（并放到最后以覆盖其它包）。
({bool changed, List<String> warnings}) _updateOptionsFile(
  String instanceDir,
  String packId, {
  required bool remove,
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
  final had = packs.contains(packId);
  if (remove) {
    if (!had) return (changed: false, warnings: warnings);
    packs.removeWhere((p) => p == packId);
  } else {
    if (had) return (changed: false, warnings: warnings);
    // vanilla 必须在列表里，否则游戏可能丢掉原版资源。
    if (!packs.contains('vanilla')) packs.insert(0, 'vanilla');
    // 放在最后 => 资源包优先级最高，能覆盖先加载的包。
    packs.add(packId);
  }

  final newLine = 'resourcePacks:${jsonEncode(packs)}';
  if (index >= 0) {
    lines[index] = newLine;
  } else {
    lines.add(newLine);
  }
  try {
    f.writeAsStringSync(lines.join(eol));
    return (changed: true, warnings: warnings);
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

/// 把 [sourceZip] 应用到游戏实例 [instanceDir]。
///
/// 会创建 `resourcepacks` 目录、复制 zip、并把 `file/<文件名>` 追加进
/// options.txt 的启用列表。同名 zip 内容不同时先备份旧文件。
WorkshopApplyResult applyWorkshopPack({
  required String sourceZip,
  required String instanceDir,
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
  final packId = 'file/$name';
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

  final opt = _updateOptionsFile(instanceDir, packId, remove: false);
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

/// 从游戏实例移除汉化包：从 options.txt 取消启用，并把 zip 移到
/// `resourcepacks/.mcworkshop_disabled/` 保留（不直接删除）。
WorkshopApplyResult removeWorkshopPack({
  required String instanceDir,
  required String packFileName,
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
  final packId = 'file/$packFileName';
  final warnings = <String>[];
  final opt = _updateOptionsFile(instanceDir, packId, remove: true);
  warnings.addAll(opt.warnings);

  final dest = File(
    '$instanceDir${Platform.pathSeparator}resourcepacks'
    '${Platform.pathSeparator}$packFileName',
  );
  String? movedTo;
  if (dest.existsSync()) {
    final disabled = Directory(
      '$instanceDir${Platform.pathSeparator}resourcepacks'
      '${Platform.pathSeparator}$_disabledDirName',
    );
    if (!disabled.existsSync()) disabled.createSync(recursive: true);
    final target =
        '${disabled.path}${Platform.pathSeparator}'
        '$packFileName.${_stamp()}';
    try {
      dest.renameSync(target);
      movedTo = target;
    } catch (e) {
      warnings.add('汉化包文件移出 resourcepacks 失败：$e');
    }
  }

  return WorkshopApplyResult(
    packPath: dest.path,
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
}) {
  final dest = File(
    '$instanceDir${Platform.pathSeparator}resourcepacks'
    '${Platform.pathSeparator}$packFileName',
  );
  final warnings = <String>[];
  if (movedTo != null && movedTo.isNotEmpty) {
    try {
      final hidden = File(movedTo);
      if (hidden.existsSync()) {
        hidden.renameSync(dest.path);
      } else {
        warnings.add('隐藏备份不存在：$movedTo');
      }
    } catch (e) {
      warnings.add('移回资源包失败：$e');
    }
  }
  // 定点重新启用；不要用 options.txt.mcworkshop.bak 整体覆盖，那会丢掉
  // 用户在这期间对 options.txt 的其它改动。
  final opt = _updateOptionsFile(
    instanceDir,
    'file/$packFileName',
    remove: false,
  );
  warnings.addAll(opt.warnings);
  return WorkshopApplyResult(
    packPath: dest.path,
    packId: 'file/$packFileName',
    copied: false,
    optionsUpdated: opt.changed,
    warnings: warnings,
  );
}

/// 查询指定汉化包是否已在实例里启用。
bool isWorkshopPackApplied(String instanceDir, String packFileName) {
  try {
    final f = File('$instanceDir${Platform.pathSeparator}options.txt');
    if (!f.existsSync()) return false;
    final (parsed, _) = _parsePacks(_readLines(f.readAsStringSync()));
    return parsed?.contains('file/$packFileName') ?? false;
  } catch (_) {
    return false;
  }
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
ensureLocalizePackEnabled(String instanceDir) {
  final warnings = <String>[];
  try {
    final name = findOwnLocalizePack(instanceDir);
    if (name == null) return (changed: false, packName: null, warnings: warnings);
    final opt = _updateOptionsFile(instanceDir, 'file/$name', remove: false);
    warnings.addAll(opt.warnings);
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
