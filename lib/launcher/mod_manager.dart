/// mods 目录管理：列表、启用/禁用、元数据与汉化状态识别。
///
/// 禁用命名规则与汉化器备份完全一致：`xxx.jar` ↔ `xxx.jar.disabled`
/// （已存在时顺延 `.disabled.2`、`.disabled.3`…），这样「启动器禁用」
/// 和「汉化器备份还原」看到的是同一套文件，不会互相打架。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';

/// jar 元数据读取的容错解码：部分中文整合包的 jar 用 GBK 文件名且无 UTF-8
/// 标志，严格 UTF-8 解码会抛 FormatException。latin1 兜底保证 ASCII 路径
/// 无损、非 UTF-8 字节不致崩。
Archive _decodeJarTolerant(InputFileStream input) =>
    ZipDecoder(filenameEncoding: latin1).decodeStream(input);

class ModEntry {
  final String fileName;
  final String path;
  final bool enabled;
  final int sizeBytes;
  final String modId;
  final String modName;
  final String modVersion;
  final String loaderKind; // Fabric / Forge / NeoForge / 未知
  final bool hasZhCn; // jar 内是否有非空中文语言文件

  /// MC百科查到的中文名（可选，异步补齐；查不到为空）。
  final String zhName;

  const ModEntry({
    required this.fileName,
    required this.path,
    required this.enabled,
    required this.sizeBytes,
    required this.modId,
    required this.modName,
    required this.modVersion,
    required this.loaderKind,
    required this.hasZhCn,
    this.zhName = '',
  });

  /// 界面展示名：中文名 > jar 元数据名 > 去禁用后缀的文件名。
  String get displayName {
    if (zhName.isNotEmpty) return zhName;
    if (modName.isNotEmpty) return modName;
    return enabledNameOf(fileName) ?? fileName;
  }

  ModEntry copyWithZhName(String name) => ModEntry(
        fileName: fileName,
        path: path,
        enabled: enabled,
        sizeBytes: sizeBytes,
        modId: modId,
        modName: modName,
        modVersion: modVersion,
        loaderKind: loaderKind,
        hasZhCn: hasZhCn,
        zhName: name,
      );

  /// 局部更新条目字段（启用/禁用、移到回收目录后同步文件名与路径）。
  ModEntry copyWith({
    String? fileName,
    String? path,
    bool? enabled,
    int? sizeBytes,
    String? modId,
    String? modName,
    String? modVersion,
    String? loaderKind,
    bool? hasZhCn,
    String? zhName,
  }) =>
      ModEntry(
        fileName: fileName ?? this.fileName,
        path: path ?? this.path,
        enabled: enabled ?? this.enabled,
        sizeBytes: sizeBytes ?? this.sizeBytes,
        modId: modId ?? this.modId,
        modName: modName ?? this.modName,
        modVersion: modVersion ?? this.modVersion,
        loaderKind: loaderKind ?? this.loaderKind,
        hasZhCn: hasZhCn ?? this.hasZhCn,
        zhName: zhName ?? this.zhName,
      );
}

/// 是否是「已禁用」的 mod 文件名。
bool isDisabledName(String name) =>
    RegExp(r'\.jar\.disabled(\.\d+)?$', caseSensitive: false).hasMatch(name);

/// 从禁用文件名还原出启用后的名字；不是禁用名返回 null。
String? enabledNameOf(String name) {
  final m = RegExp(
    r'^(.*\.jar)\.disabled(?:\.\d+)?$',
    caseSensitive: false,
  ).firstMatch(name);
  return m?.group(1);
}

/// 扫描 mods 目录。[readMeta] 为 false 时跳过 jar 解析（更快，只要列表）。
List<ModEntry> listMods(String modsDir, {bool readMeta = true}) {
  final dir = Directory(modsDir);
  if (!dir.existsSync()) return const [];
  final sep = Platform.pathSeparator;
  final out = <ModEntry>[];
  for (final e in dir.listSync()) {
    if (e is! File) continue;
    final name = e.path.split(sep).last;
    final lower = name.toLowerCase();
    if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled') &&
        !RegExp(r'\.jar\.disabled\.\d+$').hasMatch(lower)) {
      continue;
    }
    final enabled = !isDisabledName(name);
    var size = 0;
    try {
      size = e.lengthSync();
    } catch (_) {}
    var meta = const _JarMeta();
    if (readMeta) {
      try {
        meta = _readJarMeta(e.path);
      } catch (_) {}
    }
    out.add(
      ModEntry(
        fileName: name,
        path: e.path,
        enabled: enabled,
        sizeBytes: size,
        modId: meta.id,
        modName: meta.name,
        modVersion: meta.version,
        loaderKind: meta.loader,
        hasZhCn: meta.hasZhCn,
      ),
    );
  }
  out.sort((a, b) {
    if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
    return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
  });
  return out;
}

/// 在独立 isolate 里扫描 mods 目录（读 jar 元数据，耗时）。
///
/// 关键：闭包必须在**顶层函数**里创建。若直接写在 State 的 async 方法内
/// （`Isolate.run(() => listMods(dir))`），序列化闭包时会连带捕获 `this`
/// （State 间接持有不可发送的 `WidgetsFlutterBinding`），导致
/// 「读取 mods 失败: object is unsendable」。顶层闭包只捕获 [dir]（String，
/// 可发送），彻底避开这个陷阱。
Future<List<ModEntry>> loadModsInIsolate(String dir) =>
    Isolate.run(() => listMods(dir));

class _JarMeta {
  final String id;
  final String name;
  final String version;
  final String loader;
  final bool hasZhCn;
  const _JarMeta({
    this.id = '',
    this.name = '',
    this.version = '',
    this.loader = '未知',
    this.hasZhCn = false,
  });
}

/// 只解压需要的几个小 entry（中央目录定位，内容惰性读取）。
_JarMeta _readJarMeta(String jarPath) {
  InputFileStream? input;
  try {
    input = InputFileStream(jarPath);
    final archive = _decodeJarTolerant(input);
    String? fabricJson;
    String? modsToml;
    String? neoToml;
    String? mcmodInfo;
    var hasZh = false;
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final n = f.name.replaceAll('\\', '/');
      final lower = n.toLowerCase();
      if (lower == 'fabric.mod.json') {
        fabricJson = _text(f);
      } else if (lower == 'meta-inf/mods.toml') {
        modsToml = _text(f);
      } else if (lower == 'meta-inf/neoforge.mods.toml') {
        neoToml = _text(f);
      } else if (lower == 'mcmod.info') {
        mcmodInfo = _text(f);
      } else if (lower.endsWith('lang/zh_cn.json') ||
          lower.endsWith('lang/zh_cn.lang')) {
        if (!hasZh) {
          final t = _text(f);
          hasZh = RegExp(r'[\u4e00-\u9fff]').hasMatch(t);
        }
      }
    }

    if (fabricJson != null) {
      final j = _tryJson(fabricJson);
      return _JarMeta(
        id: '${j['id'] ?? ''}',
        name: '${j['name'] ?? ''}',
        version: '${j['version'] ?? ''}',
        loader: 'Fabric',
        hasZhCn: hasZh,
      );
    }
    final toml = neoToml ?? modsToml;
    if (toml != null) {
      return _JarMeta(
        id: _tomlValue(toml, 'modId'),
        name: _tomlValue(toml, 'displayName'),
        version: _tomlValue(toml, 'version'),
        loader: neoToml != null ? 'NeoForge' : 'Forge',
        hasZhCn: hasZh,
      );
    }
    if (mcmodInfo != null) {
      final t = mcmodInfo.trim();
      final arr = t.startsWith('[') ? _tryJsonList(t) : const [];
      if (arr.isNotEmpty && arr.first is Map) {
        final m = Map<String, dynamic>.from(arr.first as Map);
        return _JarMeta(
          id: '${m['modid'] ?? ''}',
          name: '${m['name'] ?? ''}',
          version: '${m['version'] ?? ''}',
          loader: 'Forge',
          hasZhCn: hasZh,
        );
      }
    }
    return _JarMeta(loader: '未知', hasZhCn: hasZh);
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }
}

String _text(ArchiveFile f) {
  try {
    final c = f.content;
    return utf8.decode(c, allowMalformed: true);
    return '';
  } catch (_) {
    return '';
  }
}

Map<String, dynamic> _tryJson(String s) {
  try {
    final v = jsonDecode(s);
    return v is Map ? Map<String, dynamic>.from(v) : {};
  } catch (_) {
    return {};
  }
}

List<dynamic> _tryJsonList(String s) {
  try {
    final v = jsonDecode(s);
    return v is List ? v : const [];
  } catch (_) {
    return const [];
  }
}

/// toml 里取 `key="value"`（只要第一个，够用且不引入 toml 依赖）。
String _tomlValue(String toml, String key) {
  final m = RegExp('$key\\s*=\\s*"([^"]*)"').firstMatch(toml);
  var v = m?.group(1) ?? '';
  // Forge 的 ${file.jarVersion} 占位符没有实际意义，别把它显示给用户。
  if (v.contains(r'${')) v = '';
  return v;
}

/// 启用/禁用 mod。返回操作后的新路径（失败抛异常，由 UI 提示）。
String setModEnabled(ModEntry mod, bool enable) {
  final sep = Platform.pathSeparator;
  final dir = File(mod.path).parent.path;
  final name = mod.fileName;
  if (enable) {
    final target = enabledNameOf(name);
    if (target == null) return mod.path; // 本来就是启用状态
    final dst = '$dir$sep$target';
    if (File(dst).existsSync()) {
      throw Exception('$target 已存在，不能把备份改名回去（请先处理同名文件）');
    }
    File(mod.path).renameSync(dst);
    return dst;
  } else {
    if (isDisabledName(name)) return mod.path;
    var n = 1;
    var dst = '$dir$sep$name.disabled';
    while (File(dst).existsSync()) {
      n++;
      dst = '$dir$sep$name.disabled.$n';
    }
    File(mod.path).renameSync(dst);
    return dst;
  }
}

/// 「删除」= 移到 mods/.trash/（不真删，避免误操作丢模组）。
/// 返回移动后的路径。
String trashMod(ModEntry mod) {
  final sep = Platform.pathSeparator;
  final dir = File(mod.path).parent.path;
  final trash = Directory('$dir$sep.trash')..createSync(recursive: true);
  var dst = '${trash.path}$sep${mod.fileName}';
  var n = 1;
  while (File(dst).existsSync()) {
    n++;
    dst = '${trash.path}$sep${mod.fileName}.$n';
  }
  File(mod.path).renameSync(dst);
  return dst;
}
