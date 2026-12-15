/// 手绘/编辑草稿的本地暂存：自动保存当前皮肤与披风 PNG，下次可恢复。
///
/// 放在应用支持目录的 `drafts/<slot>/` 下（不是临时目录），测试或平台不支持
/// path_provider 时所有操作静默返回，不影响编辑主流程。
///
/// 五期起：手绘页的绘制图层按层存成 `layer_<i>.png`（自下而上）并在
/// `meta.json` 里记名称 / 可见 / 锁定 / 不透明度 / 活动层下标；
/// `skin.png` 仍保留为合成图（向后兼容老草稿与皮肤编辑页那个 slot）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

/// 草稿里的单层信息（层序自下而上）。
class SkinDraftLayer {
  final String name;
  final bool visible;
  final bool locked;
  final double opacity;
  final Uint8List png;

  const SkinDraftLayer({
    required this.name,
    this.visible = true,
    this.locked = false,
    this.opacity = 1.0,
    required this.png,
  });
}

class SkinDraft {
  final Uint8List skinPng;
  final Uint8List? capePng;
  final int savedAt;

  /// 图层列表（自下而上）。为空表示老草稿 / 无图层信息。
  final List<SkinDraftLayer> layers;

  /// 活动图层下标（自下而上）。
  final int activeLayer;

  const SkinDraft({
    required this.skinPng,
    this.capePng,
    required this.savedAt,
    this.layers = const [],
    this.activeLayer = 0,
  });

  bool get hasCape => capePng != null && capePng!.isNotEmpty;
  bool get hasLayers => layers.isNotEmpty;
}

/// 把草稿保存时间戳格式化成一句人话，供恢复横幅显示（已含「保存」二字）。
///
/// 规则：1 分钟内「刚刚保存」；1 小时内「N 分钟前保存」；当天「今天 HH:mm 保存」；
/// 昨天「昨天 HH:mm 保存」；今年「M 月 D 日 HH:mm 保存」；更早「YYYY-MM-DD HH:mm 保存」。
/// [savedAtMs] ≤ 0（老草稿没写 meta）或时钟回拨时返回空串，横幅就不显示时间。
String formatDraftSavedAt(int savedAtMs, {DateTime? now}) {
  if (savedAtMs <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(savedAtMs);
  final n = now ?? DateTime.now();
  final diff = n.difference(t);
  if (diff.isNegative || diff.inSeconds < 60) return '刚刚保存';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前保存';
  final hm = '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  if (day == today) return '今天 $hm 保存';
  if (day == DateTime(n.year, n.month, n.day).subtract(const Duration(days: 1))) {
    return '昨天 $hm 保存';
  }
  if (t.year == n.year) return '${t.month} 月 ${t.day} 日 $hm 保存';
  final md = '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';
  return '${t.year}-$md $hm 保存';
}

/// 草稿距今是否已算「较早前」（默认 7 天）：较早的草稿很可能是别的皮肤留下的，
/// 恢复会覆盖当前底图，横幅里要额外提醒一句。
bool isStaleDraft(int savedAtMs, {DateTime? now}) {
  if (savedAtMs <= 0) return false;
  final t = DateTime.fromMillisecondsSinceEpoch(savedAtMs);
  final n = now ?? DateTime.now();
  return n.difference(t) >= const Duration(days: 7);
}

/// 恢复草稿横幅的整句文案：
/// `发现上次自动保存的草稿（2 层 · 含披风 · 12 分钟前保存）`，
/// 较早前保存时句尾追加 ` · 较早前保存，恢复会覆盖当前底图`。
String draftBannerText({
  required int savedAtMs,
  int layerCount = 0,
  bool hasCape = false,
  DateTime? now,
  String kind = '草稿',
}) {
  final bits = <String>[];
  if (layerCount > 0) bits.add('$layerCount 层');
  if (hasCape) bits.add('含披风');
  final when = formatDraftSavedAt(savedAtMs, now: now);
  if (when.isNotEmpty) bits.add(when);
  final head = bits.isEmpty
      ? '发现上次自动保存的$kind'
      : '发现上次自动保存的$kind（${bits.join(' · ')}）';
  return isStaleDraft(savedAtMs, now: now)
      ? '$head · 较早前保存，恢复会覆盖当前底图'
      : head;
}

class SkinDraftStore {
  /// 测试用：覆盖草稿根目录（默认走 path_provider）。
  @visibleForTesting
  static Directory? debugDirOverride;

  static Future<Directory?> _dir(String slot) async {
    try {
      final base = debugDirOverride ?? await getApplicationSupportDirectory();
      final d = Directory(
          '${base.path}${Platform.pathSeparator}drafts${Platform.pathSeparator}$slot');
      if (!d.existsSync()) d.createSync(recursive: true);
      return d;
    } catch (_) {
      return null;
    }
  }

  /// 保存草稿。任一 PNG 为空时不写，避免覆盖已有有效草稿。
  ///
  /// [layers] 非空时逐层写 `layer_<i>.png` 并写进 meta；[activeLayer] 为活动层下标。
  static Future<bool> save({
    required Uint8List? skinPng,
    Uint8List? capePng,
    String slot = 'manual',
    List<SkinDraftLayer>? layers,
    int activeLayer = 0,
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

      // 图层文件
      final layerFiles = <String>[];
      final layerMeta = <Map<String, dynamic>>[];
      if (layers != null && layers.isNotEmpty) {
        for (var i = 0; i < layers.length; i++) {
          final l = layers[i];
          final fname = 'layer_$i.png';
          await File('${d.path}$sep$fname').writeAsBytes(l.png, flush: true);
          layerFiles.add(fname);
          layerMeta.add({
            'name': l.name,
            'visible': l.visible,
            'locked': l.locked,
            'opacity': l.opacity,
            'file': fname,
          });
        }
      }
      // 清掉上一次多出来的层文件
      for (final ent in d.listSync()) {
        if (ent is! File) continue;
        final n = ent.uri.pathSegments.isEmpty
            ? ''
            : ent.uri.pathSegments.last;
        if (n.startsWith('layer_') &&
            n.endsWith('.png') &&
            !layerFiles.contains(n)) {
          try {
            ent.deleteSync();
          } catch (_) {}
        }
      }

      await File('${d.path}${sep}meta.json').writeAsString(
        jsonEncode({
          'savedAt': DateTime.now().millisecondsSinceEpoch,
          if (layerMeta.isNotEmpty) 'activeLayer': activeLayer,
          if (layerMeta.isNotEmpty) 'layers': layerMeta,
        }),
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
      var active = 0;
      var layers = <SkinDraftLayer>[];
      final meta = File('${d.path}${sep}meta.json');
      if (meta.existsSync()) {
        try {
          final m = jsonDecode(await meta.readAsString());
          if (m is Map) {
            if (m['savedAt'] is int) savedAt = m['savedAt'] as int;
            if (m['activeLayer'] is int) active = m['activeLayer'] as int;
            final ls = m['layers'];
            if (ls is List && ls.isNotEmpty) {
              final parsed = <SkinDraftLayer>[];
              var ok = true;
              for (final e in ls) {
                if (e is! Map || e['file'] is! String) {
                  ok = false;
                  break;
                }
                final f = File('${d.path}$sep${e['file']}');
                if (!f.existsSync()) {
                  ok = false;
                  break;
                }
                final bytes = await f.readAsBytes();
                parsed.add(SkinDraftLayer(
                  name: (e['name'] is String) ? e['name'] as String : '图层',
                  visible: e['visible'] != false,
                  locked: e['locked'] == true,
                  opacity: (e['opacity'] is num)
                      ? (e['opacity'] as num).toDouble()
                      : 1.0,
                  png: bytes,
                ));
              }
              if (ok && parsed.isNotEmpty) {
                layers = parsed;
                if (active < 0 || active >= layers.length) active = 0;
              }
            }
          }
        } catch (_) {}
      }
      return SkinDraft(
        skinPng: skin,
        capePng: cape,
        savedAt: savedAt,
        layers: layers,
        activeLayer: active,
      );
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
      for (final ent in d.listSync()) {
        if (ent is! File) continue;
        final n = ent.uri.pathSegments.isEmpty ? '' : ent.uri.pathSegments.last;
        if (n.startsWith('layer_') && n.endsWith('.png')) {
          try {
            await ent.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}