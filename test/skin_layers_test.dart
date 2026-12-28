/// 五期：绘制图层回归。
///
/// 覆盖：
///   - 纯函数：合成（顺序 / 可见 / 不透明度）、合并到下层、内层不透明归一、
///     主导色、内层掩码；
///   - 草稿存储：按层写 PNG + meta（名称 / 可见 / 锁定 / 不透明度 / 活动层），
///     读回逐层一致，覆盖保存时清掉多余旧层文件；
///   - 手绘页：新建 / 切换活动层 / 删除 / 合并 / 显隐 / 锁定拦截 / 撤销还原层状态 /
///     落笔只进活动层 / 导出内层不透明；
///   - 手绘页：草稿自动保存 → 重开页面恢复草稿 → 图层数量、顺序、可见性、像素一致。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';
import 'package:mc_localizer_flutter/ui/skin_draft_store.dart';
import 'package:mc_localizer_flutter/ui/skin_edit_layers.dart';
import 'package:mc_localizer_flutter/ui/skin_layers.dart';
import 'package:mc_localizer_flutter/ui/skin_paint_3d_view.dart';

/// 64×64×4 空缓冲，可选在 (x,y) 写一个像素。
Uint8List _buf({int x = -1, int y = -1, int r = 0, int g = 0, int b = 0, int a = 0}) {
  final out = Uint8List(64 * 64 * 4);
  if (x >= 0 && y >= 0) {
    final i = (y * 64 + x) * 4;
    out[i] = r;
    out[i + 1] = g;
    out[i + 2] = b;
    out[i + 3] = a;
  }
  return out;
}

int _alphaAt(Uint8List buf, int x, int y) => buf[(y * 64 + x) * 4 + 3];

SkinPaintEvent _ev(SkinPaintPhase phase, [int gx = 0, int gy = 0]) =>
    SkinPaintEvent(
      phase,
      phase == SkinPaintPhase.up
          ? null
          : SkinTexelHit(gx: gx, gy: gy, part: 'body', outer: false),
    );

void main() {
  group('skin_layers 纯函数', () {
    test('内层掩码：头部正面是内层，帽子叠加区是外层', () {
      expect(isInnerSkinCell(8, 8), isTrue); // 头·前（内层）
      expect(isInnerSkinCell(0, 8), isTrue); // 头·右（内层）
      expect(isInnerSkinCell(40, 8), isFalse); // 头部外层（帽子）
      expect(isInnerSkinCell(0, 0), isFalse); // 头部左上角是 UV 空白区，不属于内层
      expect(isInnerSkinCell(-1, 0), isFalse);
      expect(isInnerSkinCell(64, 0), isFalse);
    });

    test('合成：单层满不透明度逐字节等于原层', () {
      final p = _buf(x: 3, y: 4, r: 10, g: 20, b: 30, a: 255);
      final out = compositeSkinLayers([
        SkinLayer(id: 'a', name: 'a', pixels: p),
      ]);
      expect(out, equals(p));
      // 返回的是拷贝，不是同一引用
      expect(identical(out, p), isFalse);
    });

    test('合成：自下而上 source-over，顺序 / 可见 / 不透明度都生效', () {
      // (1,0) 的像素在偏移 4
      final red = SkinLayer(
          id: 'b', name: 'b', pixels: _buf(x: 1, y: 0, r: 255, a: 255));
      final blue = SkinLayer(
          id: 't',
          name: 't',
          pixels: _buf(x: 1, y: 0, b: 255, a: 255));

      // 上层不透明蓝盖住红
      var out = compositeSkinLayers([red, blue]);
      expect(out.sublist(4, 8), [0, 0, 255, 255]);

      // 上层换到下面：红色盖住蓝
      out = compositeSkinLayers([blue, red]);
      expect(out.sublist(4, 8), [255, 0, 0, 255]);

      // 上层隐藏：只剩红
      blue.visible = false;
      out = compositeSkinLayers([red, blue]);
      expect(out.sublist(4, 8), [255, 0, 0, 255]);

      // 上层 50% 不透明度叠在红上：紫 (~128,0,128)
      blue.visible = true;
      blue.opacity = 0.5;
      out = compositeSkinLayers([red, blue]);
      expect(out[4], inInclusiveRange(127, 129));
      expect(out[5], 0);
      expect(out[6], inInclusiveRange(127, 129));
      expect(out[7], 255);

      // 半透明层叠在透明上：颜色不变，alpha 减半
      final top = SkinLayer(
          id: 'x', name: 'x', pixels: _buf(x: 2, y: 0, r: 200, g: 100, b: 50, a: 255), opacity: 0.5);
      out = compositeSkinLayers([top]);
      expect(out.sublist(8, 12), [200, 100, 50, inInclusiveRange(127, 129)]);

      // 全部隐藏 → 全透明
      top.visible = false;
      out = compositeSkinLayers([top]);
      expect(out.every((v) => v == 0), isTrue);
    });

    test('合并到下层：像素等于两层合成，且不改原缓冲', () {
      final belowPx = _buf(x: 1, y: 0, r: 255, a: 255);
      final topPx = _buf(x: 1, y: 0, b: 255, a: 255);
      final below = SkinLayer(id: 'b', name: 'b', pixels: belowPx);
      final top = SkinLayer(id: 't', name: 't', pixels: topPx, opacity: 0.5);
      final merged = mergeLayerPixels(below, top);
      expect(merged[4], inInclusiveRange(127, 129));
      expect(merged[7], 255);
      // 原缓冲不动
      expect(belowPx[4], 255);
      expect(topPx[6], 255);
      // 隐藏的上层合并 = 下层原样
      top.visible = false;
      expect(mergeLayerPixels(below, top), equals(belowPx));
    });

    test('内层不透明归一：内层补平、外层保留透明、半透明压平', () {
      final buf = Uint8List(64 * 64 * 4);
      // 内层 (8,8) 半透明红
      var i = (8 * 64 + 8) * 4;
      buf[i] = 255;
      buf[i + 3] = 128;
      // 内层 (20,20) 保留全透明
      // 外层帽子 (40,8) 全透明（不能被补）
      // 外层 (41,8) 半透明（保持半透明）
      i = (8 * 64 + 41) * 4;
      buf[i] = 10;
      buf[i + 3] = 100;

      final out = normalizeInnerOpaque(buf, fallbackRgb: 0x102030);
      // 半透明内层：红按 128/255 叠到兜底 (16,32,48) → 约 (136,16,24)，alpha=255
      final p = (8 * 64 + 8) * 4;
      expect(out[p + 3], 255);
      expect(out[p], greaterThan(120));
      expect(out[p + 1], lessThan(40));
      // 透明内层：填兜底色且不透明
      final q = (20 * 64 + 20) * 4;
      expect(out.sublist(q, q + 4), [0x10, 0x20, 0x30, 255]);
      // 外层透明格保持透明
      expect(out[(8 * 64 + 40) * 4 + 3], 0);
      // 外层半透明格原样
      final o = (8 * 64 + 41) * 4;
      expect(out[o + 3], 100);
      expect(out[o], 10);
      // 原缓冲不被修改
      expect(buf[p + 3], 128);
      // 归一后内层全部不透明
      expect(innerAllOpaque(out), isTrue);
      expect(innerAllOpaque(buf), isFalse);
    });

    test('内层不透明归一：不给兜底色时取图里最常见的不透明色', () {
      final buf = Uint8List(64 * 64 * 4);
      // 三个同色不透明像素 + 一个别的颜色
      for (final (x, y) in [(1, 1), (2, 1), (3, 1)]) {
        final i = (y * 64 + x) * 4;
        buf[i] = 0xAA;
        buf[i + 1] = 0xBB;
        buf[i + 2] = 0xCC;
        buf[i + 3] = 255;
      }
      expect(dominantOpaqueRgb(buf), 0xAABBCC);
      final out = normalizeInnerOpaque(buf);
      final q = (30 * 64 + 30) * 4;
      expect(out.sublist(q, q + 4), [0xAA, 0xBB, 0xCC, 255]);

      // 全透明图：退回默认色
      expect(dominantOpaqueRgb(Uint8List(64 * 64 * 4)), 0x3A6EA5);
    });
  });

  group('SkinDraftStore 按层保存', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('skin_layers_draft');
      SkinDraftStore.debugDirOverride = tmp;
    });
    tearDown(() {
      SkinDraftStore.debugDirOverride = null;
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('保存后读回：层数、顺序、名称、可见、锁定、不透明度、像素、活动层一致', () async {
      final pngA = Uint8List.fromList([1, 2, 3, 4]);
      final pngB = Uint8List.fromList([9, 8, 7, 6, 5]);
      final ok = await SkinDraftStore.save(
        skinPng: Uint8List.fromList([7, 7]),
        capePng: Uint8List.fromList([8, 8]),
        slot: 'manual',
        layers: [
          SkinDraftLayer(
              name: '图层 1', visible: true, locked: true, opacity: 0.75, png: pngA),
          SkinDraftLayer(
              name: '图层 2', visible: false, locked: false, opacity: 0.3, png: pngB),
        ],
        activeLayer: 1,
      );
      expect(ok, isTrue);
      final d = await SkinDraftStore.load(slot: 'manual');
      expect(d, isNotNull);
      expect(d!.layers.length, 2);
      expect(d.activeLayer, 1);
      expect(d.layers[0].name, '图层 1');
      expect(d.layers[0].locked, isTrue);
      expect(d.layers[0].visible, isTrue);
      expect(d.layers[0].opacity, closeTo(0.75, 1e-9));
      expect(d.layers[0].png, equals(pngA));
      expect(d.layers[1].name, '图层 2');
      expect(d.layers[1].visible, isFalse);
      expect(d.layers[1].locked, isFalse);
      expect(d.layers[1].opacity, closeTo(0.3, 1e-9));
      expect(d.layers[1].png, equals(pngB));
      expect(d.hasLayers, isTrue);

      // 覆盖保存成 1 层：多余的 layer_1.png 要被清掉
      await SkinDraftStore.save(
        skinPng: Uint8List.fromList([7, 7]),
        slot: 'manual',
        layers: [
          SkinDraftLayer(name: '唯一层', png: pngA),
        ],
        activeLayer: 0,
      );
      final d2 = await SkinDraftStore.load(slot: 'manual');
      expect(d2!.layers.length, 1);
      expect(d2.layers[0].name, '唯一层');
      expect(File('${tmp.path}${Platform.pathSeparator}drafts${Platform.pathSeparator}manual${Platform.pathSeparator}layer_1.png').existsSync(), isFalse);

      // 清除：层文件一并删掉
      await SkinDraftStore.clear(slot: 'manual');
      expect(await SkinDraftStore.load(slot: 'manual'), isNull);
      expect(File('${tmp.path}${Platform.pathSeparator}drafts${Platform.pathSeparator}manual${Platform.pathSeparator}layer_0.png').existsSync(), isFalse);
    });

    test('老格式草稿（无 layers 字段）读回 layers 为空，不报错', () async {
      final dir = Directory(
          '${tmp.path}${Platform.pathSeparator}drafts${Platform.pathSeparator}manual');
      dir.createSync(recursive: true);
      File('${dir.path}${Platform.pathSeparator}skin.png')
          .writeAsBytesSync([1, 2, 3]);
      File('${dir.path}${Platform.pathSeparator}meta.json')
          .writeAsStringSync('{"savedAt":123}');
      final d = await SkinDraftStore.load(slot: 'manual');
      expect(d, isNotNull);
      expect(d!.hasLayers, isFalse);
      expect(d.activeLayer, 0);
      expect(d.savedAt, 123);
    });
  });

  group('手绘页图层接线', () {
    Future<void> pumpPage(WidgetTester tester,
        {bool debugAllow3dPaint = true, List<String>? warns, Key? key}) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: ManualSkinPainterPage(
          key: key,
          debugAllow3dPaint: debugAllow3dPaint,
          onWarn: warns?.add,
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> openLayers(WidgetTester tester) async {
      // 宽屏（≥1150）布局图层面板常驻；窄屏用工具栏 chip 展开。两种都兼容。
      final t = find.byKey(const Key('manual_layers_toggle'));
      if (t.evaluate().isNotEmpty) {
        await tester.ensureVisible(t);
        await tester.tap(t);
        await tester.pumpAndSettle();
      }
    }

    Future<void> enable3dPaint(WidgetTester tester) async {
      final t = find.byKey(const Key('manual_3d_toggle'));
      await tester.ensureVisible(t);
      await tester.tap(t);
      await tester.pumpAndSettle();
      final chip = find.byKey(const Key('manual_3d_paint'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
    }

    Future<void> stroke(dynamic st, int gx, int gy) async {
      st.debugFeed3dPaint(_ev(SkinPaintPhase.down, gx, gy));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.up));
    }

    Future<void> flushTimers(WidgetTester tester) async {
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
    }

    /// 标题栏上有双层手势（拖动/双击最大化），单击要等双击判定超时（~300ms）才触发。
    Future<void> tapAppBar(WidgetTester tester, String key) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
    }

    testWidgets('图层面板：新建 / 切换活动层 / 撤销还原层状态 / 重做', (tester) async {
      await pumpPage(tester);
      await openLayers(tester);
      expect(find.byKey(const Key('manual_layers_panel')), findsOneWidget);
      expect(find.byKey(const Key('manual_layer_row_0')), findsOneWidget);
      expect(find.byKey(const Key('manual_layer_row_1')), findsNothing);
      // 只有一层时删除禁用
      expect(
          tester.widget<OutlinedButton>(find.byKey(const Key('manual_layer_delete'))).onPressed,
          isNull);

      await tester.tap(find.byKey(const Key('manual_layer_add')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('manual_layer_row_1')), findsOneWidget);
      dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      expect(st.debugLayerNames, ['图层 1', '图层 2']);
      expect(st.debugActiveLayer, 1);

      // 切换活动层到底层
      await tester.ensureVisible(find.byKey(const Key('manual_layer_select_0')));
      await tester.tap(find.byKey(const Key('manual_layer_select_0')));
      await tester.pumpAndSettle();
      expect(st.debugActiveLayer, 0);

      // 撤销：回到新建前的 1 层
      await tapAppBar(tester, 'manual_undo_appbar');
      expect(st.debugLayerNames, ['图层 1']);
      expect(st.debugActiveLayer, 0);
      // 重做：恢复 2 层
      await tapAppBar(tester, 'manual_redo_appbar');
      expect(st.debugLayerNames, ['图层 1', '图层 2']);
      await flushTimers(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('落笔只进活动层；隐藏层合成里消失；锁定层拦笔并提示', (tester) async {
      final warns = <String>[];
      await pumpPage(tester, warns: warns);
      await openLayers(tester);
      await tester.tap(find.byKey(const Key('manual_layer_add')));
      await tester.pumpAndSettle();
      await enable3dPaint(tester);

      dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      expect(st.debugActiveLayer, 1);

      // 在活动层（图层 2）落笔
      await stroke(st, 20, 20);
      await tester.pump(const Duration(milliseconds: 200));
      var layers = st.debugLayerPixels as List<Uint8List>;
      expect(_alphaAt(layers[1], 20, 20), greaterThan(0), reason: '活动层应有像素');
      expect(_alphaAt(layers[0], 20, 20), 0, reason: '底层不应被写入');
      expect(_alphaAt(st.debugCompositeSkin as Uint8List, 20, 20), greaterThan(0));

      // 隐藏图层 2：合成里消失，但层里像素还在
      await tester.ensureVisible(find.byKey(const Key('manual_layer_vis_1')));
      await tester.tap(find.byKey(const Key('manual_layer_vis_1')));
      await tester.pumpAndSettle();
      expect(st.debugLayerVisible, [true, false]);
      expect(_alphaAt(st.debugCompositeSkin as Uint8List, 20, 20), 0);
      expect(_alphaAt((st.debugLayerPixels as List<Uint8List>)[1], 20, 20),
          greaterThan(0));

      // 再显示回来：合成又有了
      await tester.tap(find.byKey(const Key('manual_layer_vis_1')));
      await tester.pumpAndSettle();
      expect(_alphaAt(st.debugCompositeSkin as Uint8List, 20, 20), greaterThan(0));

      // 锁定图层 2：落笔被拦下并提示
      await tester.ensureVisible(find.byKey(const Key('manual_layer_lock_1')));
      await tester.tap(find.byKey(const Key('manual_layer_lock_1')));
      await tester.pumpAndSettle();
      expect(st.debugLayerLocked, [false, true]);
      warns.clear();
      await stroke(st, 30, 30);
      await tester.pump(const Duration(milliseconds: 200));
      expect(warns.any((w) => w.contains('已锁定')), isTrue,
          reason: '锁定层应有提示：$warns');
      layers = st.debugLayerPixels as List<Uint8List>;
      expect(_alphaAt(layers[1], 30, 30), 0);
      expect(_alphaAt(st.debugCompositeSkin as Uint8List, 30, 30), 0);

      // 解锁 → 切到底层 → 落笔进底层，不进上层
      await tester.tap(find.byKey(const Key('manual_layer_lock_1')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('manual_layer_select_0')));
      await tester.tap(find.byKey(const Key('manual_layer_select_0')));
      await tester.pumpAndSettle();
      expect(st.debugActiveLayer, 0);
      await stroke(st, 40, 40);
      await tester.pump(const Duration(milliseconds: 200));
      layers = st.debugLayerPixels as List<Uint8List>;
      expect(_alphaAt(layers[0], 40, 40), greaterThan(0));
      expect(_alphaAt(layers[1], 40, 40), 0);

      await flushTimers(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('合并到下层：像素并进底层、层数减一、撤销可还原', (tester) async {
      await pumpPage(tester);
      await openLayers(tester);
      await tester.tap(find.byKey(const Key('manual_layer_add')));
      await tester.pumpAndSettle();
      await enable3dPaint(tester);
      dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      await stroke(st, 20, 20);
      await tester.pump(const Duration(milliseconds: 200));

      await tester.ensureVisible(find.byKey(const Key('manual_layer_merge')));
      await tester.tap(find.byKey(const Key('manual_layer_merge')));
      await tester.pumpAndSettle();
      expect(st.debugLayerNames, ['图层 1']);
      expect(st.debugActiveLayer, 0);
      var layers = st.debugLayerPixels as List<Uint8List>;
      expect(_alphaAt(layers[0], 20, 20), greaterThan(0), reason: '合并后像素进底层');

      // 撤销：回到两层，像素还在上层
      await tapAppBar(tester, 'manual_undo_appbar');
      expect(st.debugLayerNames, ['图层 1', '图层 2']);
      layers = st.debugLayerPixels as List<Uint8List>;
      expect(_alphaAt(layers[1], 20, 20), greaterThan(0));
      expect(_alphaAt(layers[0], 20, 20), 0);

      await flushTimers(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('导出：合成所有可见层，内层透明被补成不透明、外层保持透明',
        (tester) async {
      ManualPaintResult? result;
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('go_manual'),
                onPressed: () async {
                  result = await Navigator.of(ctx).push<ManualPaintResult>(
                    MaterialPageRoute(
                      builder: (_) =>
                          const ManualSkinPainterPage(debugAllow3dPaint: true),
                    ),
                  );
                },
                child: const Text('go'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const Key('go_manual')));
      await tester.pumpAndSettle();

      await openLayers(tester);
      await tester.tap(find.byKey(const Key('manual_layer_add')));
      await tester.pumpAndSettle();
      await enable3dPaint(tester);
      dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      await stroke(st, 20, 20);
      await tester.pump(const Duration(milliseconds: 200));

      // 隐藏上层（只剩底层：全空）→ 合成只剩底层
      await tester.ensureVisible(find.byKey(const Key('manual_layer_vis_1')));
      await tester.tap(find.byKey(const Key('manual_layer_vis_1')));
      await tester.pumpAndSettle();
      expect(_alphaAt(st.debugCompositeSkin as Uint8List, 20, 20), 0);

      // 导出缓冲：内层全不透明、外层仍透明
      final exportBuf = st.debugExportSkinBuffer as Uint8List;
      expect(innerAllOpaque(exportBuf), isTrue);
      expect(exportBuf[(8 * 64 + 40) * 4 + 3], 0, reason: '外层帽子区应保持透明');

      // 走真实保存：拿到 ManualPaintResult 并解码校验
      await tester.tap(find.byKey(const Key('manual_save')));
      // 标题栏双击判定超时后 onTap 才触发 → 导出编码走引擎异步 → 循环等结果
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 25 && result == null; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(result, isNotNull, reason: '保存后应带着结果返回上一页');
      final decoded = await tester.runAsync(
          () async => decodeLayerPng(result!.png, SkinEditLayer.skin));
      expect(decoded, isNotNull);
      expect(innerAllOpaque(decoded!), isTrue);
      expect(decoded[(8 * 64 + 40) * 4 + 3], 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('草稿自动保存 → 重开页面恢复：层数、顺序、可见性、像素逐层一致',
        (tester) async {
      final tmp = Directory.systemTemp.createTempSync('skin_layers_ui_draft');
      SkinDraftStore.debugDirOverride = tmp;
      addTearDown(() {
        SkinDraftStore.debugDirOverride = null;
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });

      await pumpPage(tester);
      await openLayers(tester);
      await tester.tap(find.byKey(const Key('manual_layer_add')));
      await tester.pumpAndSettle();
      await enable3dPaint(tester);
      dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      await stroke(st, 20, 20);
      await tester.pump(const Duration(milliseconds: 200));

      // 锁定底层，便于验证属性也能恢复
      await tester.ensureVisible(find.byKey(const Key('manual_layer_lock_0')));
      await tester.tap(find.byKey(const Key('manual_layer_lock_0')));
      await tester.pumpAndSettle();
      expect(st.debugLayerLocked, [true, false]);
      expect(st.debugActiveLayer, 1);

      // 等草稿防抖落盘（编码走真实事件循环 → runAsync 让引擎完成）
      SkinDraft? loaded;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        loaded = await tester.runAsync<SkinDraft?>(
            () => SkinDraftStore.load(slot: 'manual'));
        if (loaded != null && loaded.hasLayers) break;
      }
      expect(loaded, isNotNull, reason: '应已写出草稿');
      expect(loaded!.hasLayers, isTrue, reason: '草稿应带分层信息');
      expect(loaded.layers.length, 2);
      expect(loaded.activeLayer, 1);
      expect(loaded.layers[0].name, '图层 1');
      expect(loaded.layers[0].locked, isTrue);
      expect(loaded.layers[1].name, '图层 2');
      expect(loaded.layers[1].locked, isFalse);

      // 模拟重启：新页面（无 initialPng）→ 读回草稿 → 点恢复
      await tester.pumpWidget(MaterialApp(
        home: ManualSkinPainterPage(
          key: UniqueKey(),
          debugAllow3dPaint: true,
        ),
      ));
      Finder banner() => find.byKey(const Key('manual_draft_banner'));
      for (var i = 0; i < 20 && banner().evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pumpAndSettle();
      }
      expect(banner(), findsOneWidget, reason: '重开后应发现上次草稿');

      dynamic st2 = tester.state(find.byType(ManualSkinPainterPage));
      expect(st2.debugLayerNames, ['图层 1'], reason: '恢复前还是默认单层');
      await tester.ensureVisible(find.byKey(const Key('manual_restore_draft')));
      await tester.tap(find.byKey(const Key('manual_restore_draft')));
      // _restoreDraft 解码 PNG 走引擎异步
      for (var i = 0; i < 25; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump();
        if ((st2.debugLayerNames as List).length == 2) break;
      }
      await tester.pumpAndSettle();
      expect(st2.debugLayerNames, ['图层 1', '图层 2']);
      expect(st2.debugLayerVisible, [true, true]);
      expect(st2.debugLayerLocked, [true, false]);
      expect(st2.debugActiveLayer, 1);
      final layers = st2.debugLayerPixels as List<Uint8List>;
      expect(_alphaAt(layers[1], 20, 20), greaterThan(0), reason: '上层像素应逐格恢复');
      expect(_alphaAt(layers[0], 20, 20), 0);

      await flushTimers(tester);
      expect(tester.takeException(), isNull);
    });
  });
}