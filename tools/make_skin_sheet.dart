// 把指定皮肤拼成一张对照图，供人工目视检查画质。
//
// 用法：
//   MC_SHEET_FILES="a.png,b.png" MC_SHEET_OUT="Output/sample.png" \
//     flutter test tools/make_skin_sheet.dart
//
// 不指定 MC_SHEET_FILES 时，读取 tools/replacement_recipes.json 的全部条目。
//
// 每格把 64×64 皮肤原图最近邻放大后贴在棋盘底上，下方标名字。
// 展开图看不出 3D 效果，但足够判断配色、花纹、明暗层次——渲染 bug 通常
// 表现为整块平色、色阶断裂或图案错位，这些在展开图上一眼就能看出来。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _load(String path) async {
  final bytes = File(path).readAsBytesSync();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

void main() {
  test('拼皮肤对照图', () async {
    final env = Platform.environment;
    final srcDir = env['MC_SHEET_SRC'] ?? 'assets/builtin_skins';
    final outPath = env['MC_SHEET_OUT'] ?? 'Output/skin_sheet.png';
    final scale = int.tryParse(env['MC_SHEET_SCALE'] ?? '') ?? 5;
    final cols = int.tryParse(env['MC_SHEET_COLS'] ?? '') ?? 5;

    final List<MapEntry<String, String>> entries;
    final raw = env['MC_SHEET_FILES'];
    if (raw != null && raw.trim().isNotEmpty) {
      entries = [
        for (final f in raw.split(','))
          if (f.trim().isNotEmpty)
            MapEntry(f.trim(), f.trim().replaceAll('.png', '')),
      ];
    } else {
      // 默认读替换皮肤那 100 条；要拼别的批次用 MC_SHEET_MANIFEST 指定。
      final manifestPath =
          env['MC_SHEET_MANIFEST'] ?? 'tools/replacement_recipes.json';
      final manifest = File(manifestPath);
      final text = manifest.readAsStringSync();
      final list = _parseSimpleList(text);
      entries = list;
    }

    final cell = 64 * scale;
    final labelH = 26;
    final pad = 8;
    final colCount = cols < entries.length ? cols : entries.length;
    final rows = (entries.length + colCount - 1) ~/ colCount;
    final w = colCount * (cell + pad) + pad;
    final h = rows * (cell + labelH + pad) + pad;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..color = const ui.Color(0xFF282C34),
    );

    var ok = 0;
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final p = File('$srcDir/${e.key}');
      if (!p.existsSync()) continue;
      final img = await _load(p.path);
      final cx = (pad + (i % colCount) * (cell + pad)).toDouble();
      final cy = (pad + (i ~/ colCount) * (cell + labelH + pad)).toDouble();

      // 棋盘底，便于看透明区域
      final blockPx = 8.0;
      for (var by = 0; by < cell; by += blockPx.toInt()) {
        for (var bx = 0; bx < cell; bx += blockPx.toInt()) {
          final even = ((bx ~/ blockPx.toInt()) + (by ~/ blockPx.toInt())) % 2 == 0;
          canvas.drawRect(
            ui.Rect.fromLTWH(cx + bx, cy + by, blockPx, blockPx),
            ui.Paint()
              ..color = even
                  ? const ui.Color(0xFF484C54)
                  : const ui.Color(0xFF3C4048),
          );
        }
      }

      canvas.drawImageRect(
        img,
        ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        ui.Rect.fromLTWH(cx, cy, cell.toDouble(), cell.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.none,
      );
      ok++;
    }

    final picture = recorder.endRecording();
    final rendered = await picture.toImage(w, h);
    final bd = await rendered.toByteData(format: ui.ImageByteFormat.png);
    final out = File(outPath);
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(bd!.buffer.asUint8List());
    // ignore: avoid_print
    print('已输出 $outPath  （$ok/${entries.length} 张，'
        '${colCount}×$rows 网格，每格 ${cell}px）');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// 极简解析：从 replacement_recipes.json 里按出现顺序取 file 与 name。
/// 不引 jsonDecode 是为了避免与 recipes 的泛型结构纠缠（这里只要两个字段）。
List<MapEntry<String, String>> _parseSimpleList(String text) {
  final result = <MapEntry<String, String>>[];
  final fileRe = RegExp(r'"file"\s*:\s*"([^"]+)"');
  final nameRe = RegExp(r'"name"\s*:\s*"([^"]+)"');
  final files = fileRe.allMatches(text).map((m) => m.group(1)!).toList();
  final names = nameRe.allMatches(text).map((m) => m.group(1)!).toList();
  // 每条配方里 file 与 name 各出现一次且顺序一致；顶层 recipe.name 会在
  // name 之后重复一次，但这里只取前 files.length 个 name 即可。
  for (var i = 0; i < files.length && i < names.length; i++) {
    result.add(MapEntry(files[i], names[i]));
  }
  return result;
}
