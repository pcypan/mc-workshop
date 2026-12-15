// `toneK` / `highlightBoost` 的序列化往返。
//
// 为什么单独钉：这两个系数是渲染层乘数（`SkinRecipe.color` 取色出口），
// 早期注释写着「渲染期参数，不参与 JSON 序列化」。但 `normalizeRenderFields`
// 本身就是 `toJson → 改 json → fromJson`，不序列化就等于每次归一化都把
// 明暗配额清零——配方存盘、导出、再渲一遍，看到的和编辑时不是同一张。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

SkinRecipe _roundTrip(SkinRecipe r) =>
    SkinRecipe.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认值不写进 JSON（旧配方字节保持稳定）', () {
    const r = SkinRecipe();
    final j = r.toJson();
    expect(j.containsKey('toneK'), isFalse);
    expect(j.containsKey('highlightBoost'), isFalse);
  });

  test('非默认值写盘并能读回', () {
    const r = SkinRecipe(name: 'Crimson Tidecaller', toneK: 0.62, highlightBoost: 0.75);
    final j = r.toJson();
    expect(j['toneK'], 0.62);
    expect(j['highlightBoost'], 0.75);
    final back = _roundTrip(r);
    expect(back.toneK, 0.62);
    expect(back.highlightBoost, 0.75);
  });

  test('越界与非数被夹回安全区间，不抛异常', () {
    SkinRecipe parse(Object? v) =>
        SkinRecipe.fromJson({'toneK': v, 'highlightBoost': v});
    expect(parse(0.0).toneK, 0.2); // 乘 0 会把整张皮肤变纯黑
    expect(parse(9).toneK, 3.0);
    expect(parse('abc').toneK, 1.0);
    expect(parse(null).toneK, 1.0);
    expect(parse('0.5').toneK, 0.5); // 手改配方写成字符串也认
    expect(parse(null).highlightBoost, 0.0);
  });

  test('normalizeRenderFields 不再把配额清零', () {
    const r = SkinRecipe(name: 'Crimson Tidecaller', toneK: 0.62);
    final n = normalizeRenderFields(r);
    expect(n.toneK, 0.62);
    expect(n.shading, 'ramp');
  });

  test('存盘再读回，渲染出的像素逐字节相同', () async {
    // 这一条才是加序列化的目的：配方绕一圈 JSON 之后观感不能变。
    const r = SkinRecipe(
      name: 'Crimson Tidecaller',
      toneK: 0.62,
      highlightBoost: 0.4,
      shading: 'ramp',
      colorLimit: 12,
    );
    final a = await paintPixelSkin(r);
    final b = await paintPixelSkin(_roundTrip(r));
    expect(b.length, a.length);
    expect(b, a);
  });
}
