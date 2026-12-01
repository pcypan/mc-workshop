/// 内置皮肤目录服务：从 assets 读取清单与 PNG，去重导入本地皮肤库。
///
/// 内置皮肤是随安装包分发的静态资源，不依赖任何网络；来源与授权边界见
/// `assets/builtin_skins/SOURCE.md`。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import 'skin_service.dart';

/// 英文名大小写不敏感匹配；[query] 为空时视为匹配全部。
/// 用于皮肤管理页的搜索框，本地皮肤与内置皮肤共用同一套规则。
bool skinNameMatches(String name, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return name.toLowerCase().contains(q);
}

class BuiltinSkin {
  final String file;
  final String name;
  final String model;
  final String category;
  final String source;
  final String credit;

  /// 可选披风 PNG（64×32），仅生成器原创皮肤里有；空串表示无披风。
  final String cape;

  const BuiltinSkin({
    required this.file,
    required this.name,
    required this.model,
    required this.category,
    required this.source,
    required this.credit,
    this.cape = '',
  });

  factory BuiltinSkin.fromJson(Map<String, dynamic> j) => BuiltinSkin(
        file: (j['file'] as String?) ?? '',
        name: (j['name'] as String?) ?? '',
        model: (j['model'] as String?) ?? 'classic',
        category: (j['category'] as String?) ?? '',
        source: (j['source'] as String?) ?? '',
        credit: (j['credit'] as String?) ?? '',
        cape: (j['cape'] as String?) ?? '',
      );

  SkinModel get skinModel => SkinModelX.fromWire(model);

  String get assetPath => 'assets/builtin_skins/$file';

  String get capeAssetPath => 'assets/builtin_skins/$cape';
}

class BuiltinSkinCatalog {
  static const String manifestAsset = 'assets/builtin_skins/manifest.json';

  static List<BuiltinSkin>? _cache;

  static Future<List<BuiltinSkin>> load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final raw = await rootBundle.loadString(manifestAsset);
    final decoded = jsonDecode(raw);
    if (decoded is! List) throw const FormatException('内置皮肤清单格式错误');
    final result = <BuiltinSkin>[];
    for (final item in decoded) {
      if (item is! Map<String, dynamic>) continue;
      final skin = BuiltinSkin.fromJson(item);
      if (skin.file.isNotEmpty) result.add(skin);
    }
    _cache = result;
    return result;
  }

  static void resetCacheForTesting() => _cache = null;

  static Future<Uint8List> readPng(BuiltinSkin skin) async {
    final data = await rootBundle.load(skin.assetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// 读取可选披风；无披风时返回 null。
  static Future<Uint8List?> readCape(BuiltinSkin skin) async {
    if (skin.cape.isEmpty) return null;
    final data = await rootBundle.load(skin.capeAssetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  /// 把一张内置皮肤导入皮肤库。
  /// 若库里已有同 SHA256 的条目（此前导入过），直接返回该条目，避免重复落盘。
  /// 生成器原创皮肤可能带 64×32 披风，一并落盘并随 Yggdrasil 下发。
  static Future<SkinEntry> importInto(SkinLibrary lib, BuiltinSkin skin) async {
    final bytes = await readPng(skin);
    final id = skinHash(bytes);
    for (final e in lib.entries) {
      if (e.id != id) continue;
      // 老库可能已按同 SHA 导入过这张皮肤，但当时清单没有 cape 字段。
      // 直接 return 会永远缺披风；这里补挂披风文件与元数据。
      final capeBytes = skin.cape.isEmpty ? null : await readCape(skin);
      if (capeBytes != null) {
        if (e.capeFileName.isEmpty) {
          // 老库已导入但当时清单没有 cape 字段：补挂披风。
          final capeFileName =
              '${e.fileName.replaceAll('.png', '')}_cape.png';
          final capeFile =
              File('${lib.rootDir}${Platform.pathSeparator}$capeFileName');
          if (!capeFile.existsSync()) await capeFile.writeAsBytes(capeBytes);
          await lib.attachCape(id, capeFileName);
          return lib.entries.firstWhere((x) => x.id == id);
        }
        // 清单里的披风贴图重绘过（例如修正 UV 面）时同步更新已落盘的副本。
        final capeFile =
            File('${lib.rootDir}${Platform.pathSeparator}${e.capeFileName}');
        if (!capeFile.existsSync() ||
            !_sameBytes(await capeFile.readAsBytes(), capeBytes)) {
          await capeFile.writeAsBytes(capeBytes);
        }
      }
      return e;
    }
    final capeBytes = await readCape(skin);
    return lib.importBytes(
      bytes,
      name: skin.name,
      model: skin.skinModel,
      source: 'builtin',
      capeBytes: capeBytes,
    );
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
