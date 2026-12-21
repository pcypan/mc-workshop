// 直绘目录与三套配色的验收：自检 + 原色必须等于 Python 基线 + 导出 PNG 供人眼看。
//
// 跑法：flutter test --no-pub tools\direct_catalog_test.dart
// 产物：build/direct_ui/<角色>_<配色>.png（含 _cape）
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/direct_skin_catalog.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart'
    show encodeRgbaToPng;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('每个已定稿角色 × 每套配色都过自检', () async {
    final problems = <String>[];
    var rendered = 0;
    for (final e in kDirectSkins) {
      for (var i = 0; i < e.palettes.length; i++) {
        final pal = e.palettes[i];
        final paint = await renderDirect(e, palette: pal);
        final bad = checkDirectPaint(paint);
        if (bad != null) problems.add('${e.display}/${pal.label}：$bad');

        if (e.capeIr != null) {
          final cp = await renderDirect(e, palette: pal, cape: true);
          final cbad = checkDirectPaint(cp, cape: true);
          if (cbad != null) problems.add('${e.display}/${pal.label} 披风：$cbad');
        }

        // 原色那套（第 0 套）必须一像素不差地等于 Python 引擎的输出，
        // 这是整条直绘链的基线；破了说明目录层动了 IR 或改了取色规则。
        if (i == 0) {
          final ref = File('build/ir/${e.ir}.rgba');
          if (ref.existsSync()) {
            final py = ref.readAsBytesSync();
            if (py.length != paint.rgba.length) {
              problems.add('${e.display} 尺寸与基线不符');
            } else {
              var diff = 0;
              for (var k = 0; k < py.length; k++) {
                if (py[k] != paint.rgba[k]) diff++;
              }
              if (diff != 0) problems.add('${e.display} 原色偏离基线 $diff 字节');
            }
          }
        }

        final dir = Directory('build/direct_ui');
        if (!dir.existsSync()) dir.createSync(recursive: true);
        final png = await encodeRgbaToPng(paint.rgba, paint.width, paint.height);
        File('build/direct_ui/${e.id}_$i.png').writeAsBytesSync(png);
        if (e.capeIr != null) {
          final cp = await renderDirect(e, palette: pal, cape: true);
          final cpng =
              await encodeRgbaToPng(cp.rgba, cp.width, cp.height);
          File('build/direct_ui/${e.id}_${i}_cape.png')
              .writeAsBytesSync(cpng);
        }
        rendered++;
        // ignore: avoid_print
        print('OK ${e.display}/${pal.label} 覆盖 '
            '${paint.coverage.toStringAsFixed(3)}');
      }
    }
    // ignore: avoid_print
    print('共渲染 $rendered 套');
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
  test('名字匹配：长关键词优先，未收录的名字不许硬猜', () {
    expect(directSkinFor('迪迦奥特曼')?.id, 'ultraman-tiga');
    expect(directSkinFor('画一个迪迦')?.id, 'ultraman-tiga');
    // 「奥特曼」三个字只在初代身上，不能被别人的长名字抢走
    expect(directSkinFor('想做个奥特曼')?.id, 'ultraman-classic');
    expect(directSkinFor('杨戬')?.id, 'erlang-shen');
    expect(directSkinFor('二郎神')?.id, 'erlang-shen');
    expect(directSkinFor('孙悟空')?.id, 'sun-wukong');
    // 没收录的必须返回 null，让 UI 明说"还没做"，不能糊一个近似角色
    expect(directSkinFor('钢铁侠'), isNull);
    expect(directSkinFor(''), isNull);
  });
}
