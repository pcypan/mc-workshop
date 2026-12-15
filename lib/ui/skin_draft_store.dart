/// 手绘/编辑草稿的本地暂存：自动保存当前皮肤与披风 PNG，下次可恢复。
///
/// 放在应用支持目录的 `drafts/<slot>/` 下（不是临时目录），测试或平台不支持
/// path_provider 时所有操作静默返回，不影响编辑主流程。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

class SkinDraft {
  final Uint8List skinPng;
  final Uint8List? capePng;
  final int savedAt;

  const SkinDraft({required this.skinPng, this.capePng, required this.savedAt});

  bool get hasCape => capePng != null && capePng!.isNotEmpty;
}

class SkinDraftStore {
  static Future<Directory?> _dir(String slot) async {
    try {
      final base = await getApplicationSupportDirectory();
      final d = Directory(
          '${base.path}${Platform.pathSeparator}drafts${Platform.pathSeparator}$slot');
      if (!d.existsSync()) d.createSync(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  /// 保存草稿。任一 PNG 为空时不写，避免覆盖已有有效草稿。
  static Future<bool> save({
    required Uint8List? skinPng,
    Uint8List? capePng,
    String slot = 'manual',
  }) async {
    if (skinPng == null || skinPng.isEmpty) return false;
    final d = await _dir(slot);
    if (d == null) return false;
    try {
      final sep = Platform.pathSeparator;
      await File('${d.path}${sep}skin.png').writeAsBytes(skinPng, flush: true);
      final capeFile = File('${d.path}${sep}cape.png');
      if (capePng != null && capePng.isNotEmpty) {
        await capeFile.writeAsBytes(capePng, flush: true);
      } else if (capeFile.existsSync()) {
        await capeFile.delete();
      }
      await File('${d.path}${sep}meta.json').writeAsString(
        jsonEncode({'savedAt': DateTime.now().millisecondsSinceEpoch}),
        flush: true,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<SkinDraft?> load({String slot = 'manual'}) async {
    final d = await _dir(slot);
    if (d == null) return null;
    try {
      final sep = Platform.pathSeparator;
      final skinFile = File('${d.path}${sep}skin.png');
      if (!skinFile.existsSync()) return null;
      final skin = await skinFile.readAsBytes();
      if (skin.isEmpty) return null;
      Uint8List? cape;
      final capeFile = File('${d.path}${sep}cape.png');
      if (capeFile.existsSync()) {
        final bytes = await capeFile.readAsBytes();
        if (bytes.isNotEmpty) cape = bytes;
      }
      var savedAt = 0;
      final meta = File('${d.path}${sep}meta.json');
      if (meta.existsSync()) {
        try {
          final m = jsonDecode(await meta.readAsString());
          if (m is Map && m['savedAt'] is int) savedAt = m['savedAt'] as int;
        } catch (_) {}
      }
      return SkinDraft(skinPng: skin, capePng: cape, savedAt: savedAt);
    } catch (_) {
      return null;
    }
  }

  static Future<void> clear({String slot = 'manual'}) async {
    final d = await _dir(slot);
    if (d == null) return;
    try {
      final sep = Platform.pathSeparator;
      for (final name in ['skin.png', 'cape.png', 'meta.json']) {
        final f = File('${d.path}$sep$name');
        if (f.existsSync()) await f.delete();
      }
    } catch (_) {}
  }
}
