/// 已装版本的 library 组件增删（PCL「版本设置 → 组件管理」对齐）。
///
/// 安全边界：
///  - 只读写 `versions/<id>/<id>.json` 原始文件，绝不用 VersionMeta.load()
///    的父子合并视图回写（那会把父版本的库固化进子版本）。
///  - 每次写盘前先备份，写入用「临时文件 + 原子改名」，失败自动回滚。
///  - 删除继承库不改父 json，而是在子 json 追加同 key 的无条件 deny 规则，
///    由 Mojang 规则引擎在启动时屏蔽。
///
/// 纯 Dart（dart:io / dart:convert），不依赖 Flutter，便于单测。
library;

import 'dart:convert';
import 'dart:io';

import '../core/safe_fs.dart';

import 'version_meta.dart' show Library, OsContext, rulesAllow;

/// 组件在合并视图中的状态。
enum ComponentStatus {
  /// 当前平台可用。
  enabled,

  /// 被子版本的无条件 deny 规则屏蔽（我们的「移除继承库」操作产生）。
  denied,

  /// 规则不允许当前平台（如仅 macOS 的库），不是我们屏蔽的。
  otherPlatform,
}

/// 组件展示条目。
class ComponentEntry {
  final String key;
  final String name;
  final String version;
  final String? classifier;

  /// true = 该库定义在父版本 json（通过 inheritsFrom 继承）。
  final bool inherited;
  final ComponentStatus status;
  final String? relativePath;
  final Map<String, dynamic> raw;

  const ComponentEntry({
    required this.key,
    required this.name,
    required this.version,
    this.classifier,
    required this.inherited,
    required this.status,
    this.relativePath,
    required this.raw,
  });

  bool get isDenied => status == ComponentStatus.denied;
}

/// 一次编辑的结果。
class ComponentEditResult {
  final bool ok;
  final String message;
  final String? backupPath;

  const ComponentEditResult._(this.ok, this.message, this.backupPath);

  factory ComponentEditResult.success(String message, String backupPath) =>
      ComponentEditResult._(true, message, backupPath);

  factory ComponentEditResult.failure(String message) =>
      ComponentEditResult._(false, message, null);
}

String _pad2(int v) => v.toString().padLeft(2, '0');

/// 读取版本 json 原始对象（不合并父）。损坏时抛 FormatException。
Map<String, dynamic> readVersionJson(String jsonPath) {
  final text = File(jsonPath).readAsStringSync();
  final decoded = jsonDecode(text);
  if (decoded is! Map) throw const FormatException('版本 json 顶层不是对象');
  return Map<String, dynamic>.from(decoded);
}

/// 解析 inheritsFrom 指向的父 json 路径；父不存在或循环时返回 null。
String? resolveParentJsonPath(String jsonPath) {
  try {
    final doc = readVersionJson(jsonPath);
    final parent = doc['inheritsFrom'] as String?;
    if (parent == null || parent.isEmpty || parent == doc['id']) return null;
    final versionsDir = Directory(jsonPath).parent.parent.path;
    final sep = Platform.pathSeparator;
    final p = '$versionsDir$sep$parent$sep$parent.json';
    return File(p).existsSync() ? p : null;
  } catch (_) {
    return null;
  }
}

bool _isHardDeny(Map<String, dynamic> lib) {
  final rules = lib['rules'];
  // 标准「仅某平台」写法是 [allow(os=osx), deny]，第二条也是无条件 deny，
  // 但它有前置 allow 规则。只有「单条无条件 deny」才是我们写入的屏蔽项。
  if (rules is! List || rules.length != 1) return false;
  final r = rules.first;
  return r is Map &&
      r['action'] == 'deny' &&
      r['os'] == null &&
      r['features'] == null;
}

String _keyToName(String key) {
  final parts = key.split(':');
  if (parts.length < 2) return key;
  final classifier = parts.length > 2 && parts[2].isNotEmpty ? ':${parts[2]}' : '';
  return '${parts[0]}:${parts[1]}:0$classifier';
}

/// 备份版本 json，返回备份文件路径（带时间戳，可并存多份）。
String backupVersionJson(String jsonPath) {
  final f = File(jsonPath);
  if (!f.existsSync()) throw StateError('版本 json 不存在：$jsonPath');
  final now = DateTime.now();
  final ts = '${now.year}${_pad2(now.month)}${_pad2(now.day)}-'
      '${_pad2(now.hour)}${_pad2(now.minute)}${_pad2(now.second)}';
  var backup = '$jsonPath.components.bak.$ts';
  // 同一秒内连续备份（例如先改组件、再恢复备份）会撞名覆盖，
  // 导致「恢复前的当前内容」丢失。撞名时追加序号并存多份。
  for (var i = 2; File(backup).existsSync(); i++) {
    backup = '$jsonPath.components.bak.$ts-$i';
  }
  f.copySync(backup);
  return backup;
}

/// 写回版本 json：先备份 → 写临时文件 → 原子改名；失败则从备份回滚。
String _writeJsonWithBackup(String path, Map<String, dynamic> doc) {
  final backup = backupVersionJson(path);
  final content = const JsonEncoder.withIndent('  ').convert(doc);
  final tmp = '$path.components.tmp';
  final tf = File(tmp);
  tf.writeAsStringSync(content, flush: true);
  final original = File(path);
  try {
    // 原文件必须先真正消失，rename 才能落位。删除可能被安全软件静默吞掉，
    // 此时不能硬 rename（会失败并走入回滚），要报明确原因。
    if (original.existsSync() &&
        deleteFileVerified(path) == DeleteOutcome.blocked) {
      throw const FileSystemException('原版本 json 删不掉，已放弃写入以免丢数据');
    }
    tf.renameSync(path);
  } catch (e) {
    try {
      File(backup).copySync(path);
    } catch (_) {
      // 回滚也失败时保留备份文件，用户仍可手工恢复。
    }
    rethrow;
  }
  return backup;
}

/// 列出合并后的组件，标注来源与屏蔽状态。
/// [parentJsonPath] 传 null 时自动从 inheritsFrom 解析。
List<ComponentEntry> listComponents(
  String jsonPath, {
  String? parentJsonPath,
}) {
  final self = readVersionJson(jsonPath);
  final resolved = parentJsonPath ?? resolveParentJsonPath(jsonPath);
  final parent = resolved != null && File(resolved).existsSync()
      ? readVersionJson(resolved)
      : null;

  // 与启动侧 VersionMeta 的合并口径保持一致：
  // 1) 按 identityKey（变体键 + 版本）收集，父子不同版本的同一变体都保留；
  // 2) 「移除继承库」写入的无条件 deny 只表示屏蔽，不应顶掉同变体的实体库；
  // 3) 同变体（key）归为一组展示一条：优先当前平台可用的实体项（与启动侧
  //    规则过滤后的实际生效条目一致），否则最后一条（可能是 deny / 其他平台）。
  final byIdentity = <String, _Slot>{};
  void collect(Map<String, dynamic> doc, bool inherited) {
    final libs = doc['libraries'];
    if (libs is! List) return;
    for (final l in libs) {
      if (l is! Map) continue;
      final raw = Map<String, dynamic>.from(l);
      final lib = Library.fromJson(raw);
      if (lib.key.isEmpty) continue;
      byIdentity[lib.identityKey] =
          _Slot(lib: lib, inherited: inherited, raw: raw);
    }
  }

  if (parent != null) collect(parent, true);
  collect(self, false);

  // 按变体键归组，组内保持收集顺序（父在前、子在后）。
  final groups = <String, List<_Slot>>{};
  for (final s in byIdentity.values) {
    groups.putIfAbsent(s.lib.key, () => []).add(s);
  }

  // 先排组（组内第一条的名称 + 版本），再按组展开；同组内按收集顺序。
  final sortedKeys = groups.keys.toList()
    ..sort((a, b) {
      final ga = groups[a]!.first.lib;
      final gb = groups[b]!.first.lib;
      final byName = ga.name.toLowerCase().compareTo(gb.name.toLowerCase());
      if (byName != 0) return byName;
      return ga.version.compareTo(gb.version);
    });

  final out = <ComponentEntry>[];
  for (final key in sortedKeys) {
    final candidates = groups[key]!;
    final entities = candidates.where((s) => !_isHardDeny(s.raw)).toList();
    // 同组里选当前平台可用的那条展示（与启动侧过滤后的实际生效条目一致）；
    // 都不可用时退回最后一条（标为 otherPlatform）。
    final winOk =
        entities.where((s) => s.lib.allows(OsContext.windows, const {})).toList();
    final s = winOk.isNotEmpty
        ? winOk.last
        : (entities.isNotEmpty ? entities.last : candidates.last);
    final status = _isHardDeny(s.raw)
        ? ComponentStatus.denied
        : (s.lib.allows(OsContext.windows, const {})
            ? ComponentStatus.enabled
            : ComponentStatus.otherPlatform);
    out.add(ComponentEntry(
      key: key,
      name: s.lib.name,
      version: s.lib.version,
      classifier: s.lib.classifier,
      inherited: s.inherited,
      status: status,
      relativePath: s.lib.relativePath,
      raw: s.raw,
    ));
  }
  return out;
}

class _Slot {
  final Library lib;
  final bool inherited;
  final Map<String, dynamic> raw;
  const _Slot({required this.lib, required this.inherited, required this.raw});
}

/// 添加或覆盖一条 library（按 group:artifact:classifier 去重）。
/// 若原来有 deny 屏蔽项，会被实体项替换，使组件重新生效。
ComponentEditResult addLibraryComponent(
  String jsonPath,
  Map<String, dynamic> lib,
) {
  final name = lib['name'];
  if (name is! String || name.trim().isEmpty) {
    return ComponentEditResult.failure('组件坐标不能为空');
  }
  try {
    final doc = readVersionJson(jsonPath);
    final libs = (doc['libraries'] as List?) ?? <dynamic>[];
    final newLib = Map<String, dynamic>.from(lib);
    final newObj = Library.fromJson(newLib);
    final key = newObj.key;
    if (key.isEmpty) {
      return ComponentEditResult.failure(
        '组件坐标格式错误，应为 group:artifact:version',
      );
    }
    final idKey = newObj.identityKey;

    final updated = <dynamic>[];
    var replaced = false;
    for (final item in libs) {
      if (item is! Map) {
        updated.add(item);
        continue;
      }
      final m = Map<String, dynamic>.from(item);
      final cur = Library.fromJson(m);
      // 只替换同一坐标（identityKey）的旧项，以及同变体的 deny 屏蔽项，
      // 使被屏蔽的组件重新生效；同变体其他版本的实体库要保留
      // （例如 1.12.2 的 lwjgl 2.9.4 与仅 osx 的 2.9.2），否则会误删。
      if (cur.identityKey == idKey || (cur.key == key && _isHardDeny(m))) {
        if (!replaced) {
          updated.add(newLib);
          replaced = true;
        }
        continue;
      }
      updated.add(m);
    }
    if (!replaced) updated.add(newLib);
    doc['libraries'] = updated;
    final backup = _writeJsonWithBackup(jsonPath, doc);
    return ComponentEditResult.success('已添加组件 $name', backup);
  } catch (e) {
    return ComponentEditResult.failure('添加失败：$e');
  }
}

/// 移除一条 library。
///
/// - 本版本 json 里的实体项直接删除；
/// - 若父版本仍有同 key 的库，默认追加无条件 deny 项屏蔽父库（不改父 json）；
/// - 已经处于屏蔽状态的条目点「恢复」时传 [unblock: true]，只删 deny 项。
ComponentEditResult removeLibraryComponent(
  String jsonPath,
  String key, {
  String? name,
  bool denyIfInherited = true,
  bool unblock = false,
}) {
  try {
    final doc = readVersionJson(jsonPath);
    final libs = (doc['libraries'] as List?) ?? <dynamic>[];

    var inParent = false;
    if (!unblock) {
      final parentPath = resolveParentJsonPath(jsonPath);
      if (parentPath != null) {
        final parent = readVersionJson(parentPath);
        final plibs = parent['libraries'];
        if (plibs is List) {
          for (final l in plibs) {
            if (l is Map &&
                Library.fromJson(Map<String, dynamic>.from(l)).key == key) {
              inParent = true;
              break;
            }
          }
        }
      }
    }

    final updated = <dynamic>[];
    var removed = false;
    for (final item in libs) {
      if (item is! Map) {
        updated.add(item);
        continue;
      }
      final m = Map<String, dynamic>.from(item);
      final cur = Library.fromJson(m);
      if (cur.key != key) {
        updated.add(m);
        continue;
      }
      final deny = _isHardDeny(m);
      if (unblock) {
        // 恢复：只删 deny 项，实体项保留。
        if (deny) {
          removed = true;
        } else {
          updated.add(m);
        }
        continue;
      }
      // 移除：删无条件生效的实体项；带平台规则的条目（仅在别的平台生效）
      // 不算被移除，否则会把规则互斥的同变体条目连带删掉。
      if (!deny && rulesAllow(cur.rules)) {
        removed = true;
      } else {
        updated.add(m);
      }
    }

    if (!unblock && inParent && denyIfInherited) {
      final already = updated.any((l) {
        if (l is! Map) return false;
        final m = Map<String, dynamic>.from(l);
        return Library.fromJson(m).key == key && _isHardDeny(m);
      });
      if (!already) {
        updated.add({
          'name': name ?? _keyToName(key),
          'rules': [
            {'action': 'deny'},
          ],
        });
      }
    } else if (unblock) {
      // 恢复父库：删掉所有 deny 项后，父版本库自然重新出现。
      updated.removeWhere((l) {
        if (l is! Map) return false;
        final m = Map<String, dynamic>.from(l);
        return Library.fromJson(m).key == key && _isHardDeny(m);
      });
    }

    doc['libraries'] = updated;
    final backup = _writeJsonWithBackup(jsonPath, doc);
    final verb = unblock
        ? (removed ? '已恢复' : '没有需要恢复的屏蔽项')
        : (removed ? (inParent ? '已屏蔽继承组件' : '已移除组件') : '组件已更新');
    return ComponentEditResult.success('$verb（$key）', backup);
  } catch (e) {
    return ComponentEditResult.failure('操作失败：$e');
  }
}

/// 从备份恢复版本 json。返回是否成功。
///
/// 与弹窗承诺一致：**先把当前内容备份**，再用备份覆盖。若中途失败，
/// 从刚才的备份回滚，避免「旧的没了、新的也没写进去」的数据丢失。
bool restoreVersionJsonBackup(String jsonPath, String backupPath) {
  String? currentBackup;
  try {
    final content = File(backupPath).readAsStringSync();
    if (jsonDecode(content) is! Map) return false;
    final original = File(jsonPath);
    if (original.existsSync()) currentBackup = backupVersionJson(jsonPath);
    final tmp = '$jsonPath.components.restore.tmp';
    File(tmp).writeAsStringSync(content, flush: true);
    if (original.existsSync() &&
        deleteFileVerified(jsonPath) == DeleteOutcome.blocked) {
      return false;
    }
    File(tmp).renameSync(jsonPath);
    return true;
  } catch (_) {
    // 回滚：把刚才备份的当前内容写回去。失败也保留备份文件供手工恢复。
    if (currentBackup != null) {
      try {
        File(currentBackup).copySync(jsonPath);
      } catch (_) {}
    }
    return false;
  }
}
