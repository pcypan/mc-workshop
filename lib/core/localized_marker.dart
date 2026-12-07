/// 汉化指纹：告诉下载/校验链路「这个 jar 是汉化产物，别拿原版清单的
/// 大小和 SHA1 去校验它」。
///
/// 为什么必须有：1.7.29 的「更新·重译」用 `inPlace: true` 原地覆盖 jar，
/// 文件名不变而内容变了。任何按清单哈希校验的路径都会把汉化判成
/// 「哈希不符」并删掉重下，等于汉化全丢（历史问题：CF 整合包在第三方
/// 启动器里汉化全丢）。
///
/// 三重识别，成本从低到高：
///   1. 文件名 `_zh_cn` 后缀 / 同目录 `.disabled` 备份（零成本启发式）
///   2. 台账 `userdata/localized_index.json`（O(1)，随应用走）
///   3. jar 内 [kLocalizedMarkerEntry]（要读 zip，只在 1、2 都没命中时）
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

/// 写进 jar 的标记条目。刻意放在 META-INF 下：不影响 mod 加载，
/// 也不会被 Forge/Fabric 当成资源文件。
const String kLocalizedMarkerEntry = 'META-INF/mcworkshop-localized.json';

/// 台账文件名（位于 [AppConfig.dataDir] 下）。
const String kLocalizedLedgerFile = 'localized_index.json';

/// 汉化产物附带的身份信息。
class LocalizedMarker {
  /// 写入的是哪个语言条目，例如 `assets/examplemod/lang/zh_cn.json`。
  final String lang;

  /// 汉化前的原版文件名（`inPlace` 模式下用于追溯）。
  final String sourceName;

  /// 汉化前的原版字节数。只用于诊断，不参与校验。
  final int sourceSize;

  /// 写入时间（ISO8601）。
  final String at;

  const LocalizedMarker({
    this.lang = '',
    this.sourceName = '',
    this.sourceSize = 0,
    this.at = '',
  });

  Map<String, dynamic> toJson() => {
        'by': 'mcworkshop',
        'lang': lang,
        'sourceName': sourceName,
        'sourceSize': sourceSize,
        'at': at,
      };

  static LocalizedMarker? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final by = '${raw['by'] ?? ''}';
    if (by != 'mcworkshop') return null;
    return LocalizedMarker(
      lang: '${raw['lang'] ?? ''}',
      sourceName: '${raw['sourceName'] ?? ''}',
      sourceSize: int.tryParse('${raw['sourceSize'] ?? 0}') ?? 0,
      at: '${raw['at'] ?? ''}',
    );
  }
}

/// 把标记条目追加进待写入的 archive（重打包时调用）。
void addMarkerToArchive(Archive out, LocalizedMarker marker) {
  out.addFile(
    ArchiveFile.bytes(
      kLocalizedMarkerEntry,
      utf8.encode(jsonEncode(marker.toJson())),
    ),
  );
}

/// 从 jar 里读标记。
///
/// 会整包解码，成本与文件大小成正比——调用方应先用 [looksHandled]
/// 的零成本分支判断，只有在台账没记录、文件名又看不出来时才走这里。
LocalizedMarker? readMarkerFromJar(String jarPath) {
  try {
    final f = File(jarPath);
    if (!f.existsSync()) return null;
    final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
    for (final item in archive.files) {
      if (item.name == kLocalizedMarkerEntry) {
        return LocalizedMarker.fromJson(
          jsonDecode(utf8.decode(item.content)),
        );
      }
    }
  } catch (_) {
    // 损坏的 zip / 无权限：当作没有标记，让上层按原版逻辑处理。
  }
  return null;
}

bool hasMarkerInJar(String jarPath) => readMarkerFromJar(jarPath) != null;

/// 汉化台账：`path → 记录`，落盘在 `userdata/localized_index.json`。
///
/// 作用是在「原地汉化、文件名没变」时提供一个 O(1) 的判断依据，
/// 避免每次校验都去开 zip 找标记。台账丢了也只是退化成读 zip，不会误判。
class LocalizedLedger {
  LocalizedLedger._(this._file);

  static LocalizedLedger? _instance;

  /// 由应用启动时注入数据目录；未初始化时 [instance] 为 null，
  /// 所有判断退化为文件名启发式 + 读 zip。
  static LocalizedLedger init(String dataDir) {
    final sep = Platform.pathSeparator;
    final ledger = LocalizedLedger._(File('$dataDir$sep$kLocalizedLedgerFile'));
    _instance = ledger;
    return ledger;
  }

  static LocalizedLedger? get instance => _instance;

  final File _file;
  Map<String, Map<String, dynamic>>? _cache;

  static String _key(String path) =>
      path.replaceAll('\\', '/').toLowerCase();

  Map<String, Map<String, dynamic>> get _data {
    final cached = _cache;
    if (cached != null) return cached;
    final out = <String, Map<String, dynamic>>{};
    try {
      if (_file.existsSync()) {
        final raw = jsonDecode(_file.readAsStringSync());
        if (raw is Map) {
          raw.forEach((k, v) {
            if (v is Map) out['$k'] = Map<String, dynamic>.from(v);
          });
        }
      }
    } catch (_) {
      // 台账损坏就当空的，不影响主流程。
    }
    return _cache = out;
  }

  bool contains(String jarPath) => _data.containsKey(_key(jarPath));

  void record(
    String jarPath, {
    String lang = '',
    int sourceSize = 0,
  }) {
    _data[_key(jarPath)] = {
      'lang': lang,
      'size': sourceSize,
      'at': DateTime.now().toIso8601String(),
    };
    _flush();
  }

  void forget(String jarPath) {
    if (_data.remove(_key(jarPath)) != null) _flush();
  }

  void _flush() {
    try {
      _file.parent.createSync(recursive: true);
      _file.writeAsStringSync(jsonEncode(_data));
    } catch (_) {
      // 台账写不进去不影响下载与汉化本身。
    }
  }
}

/// 目标路径是否已被「汉化过 / 原版已被禁用」，从而不该再按原版清单校验。
///
/// 判定顺序（成本从低到高）：
///   1. 同目录存在 `<stem>_zh_cn.jar`（另存模式的汉化产物）
///   2. 同目录存在 `<name>.disabled`（应用汉化后禁用了原版）
///   3. 台账记录过这个路径（原地汉化、文件名没变）
///   4. jar 内 [kLocalizedMarkerEntry]（兜底，最贵）
///
/// [deep] 为 false 时跳过第 4 步，供批量校验走快速路径。
bool looksHandled(String jarPath, {bool deep = true}) {
  final normalized = jarPath.replaceAll('\\', '/');
  final name = normalized.split('/').last;
  if (name.isEmpty) return false;
  final lower = name.toLowerCase();

  // 自己就是汉化产物。
  if (lower.endsWith('_zh_cn.jar')) return true;

  final dir = normalized.substring(0, normalized.length - name.length);
  final sep = Platform.pathSeparator;

  // 1. 同目录已有汉化文件。
  if (lower.endsWith('.jar')) {
    final stem = lower.substring(0, lower.length - 4);
    final sibling = '$dir${stem}_zh_cn.jar';
    try {
      if (File(sibling.replaceAll('/', sep)).existsSync()) return true;
    } catch (_) {}
  }

  // 2. 原版已被禁用/备份。
  try {
    if (File('${jarPath.replaceAll('/', sep)}.disabled').existsSync()) {
      return true;
    }
  } catch (_) {}

  // 3. 台账。
  if (LocalizedLedger.instance?.contains(jarPath) == true) return true;

  // 4. jar 内标记。
  if (deep) return hasMarkerInJar(jarPath);
  return false;
}
