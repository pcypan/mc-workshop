/// 按 Minecraft 64×64 UV 坐标精确绘制皮肤（豆包 make_tiga_skin.py 的 Dart 版）。
///
/// 与「文生图拆件」的本质区别：这里是按 UV 坐标一个像素一个像素填色块，
/// 头(8,8) / 身(20,20) / 右臂(44,20) / 左臂(36,52) / 右腿(4,20) / 左腿(20,52)
/// 六面齐全，边缘硬朗、配色统一、背面镜像对称——效果等同手绘像素皮肤。
///
/// 全程离线，只依赖 dart:ui 的像素缓冲与 PNG 编码，不联网、不调用任何模型。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/skin_recipe.dart';
import '../core/skin_uv_layout.dart';

// 块表与「块 → 面」公式已统一到 core/skin_uv_layout.dart；
// 这里 re-export，老的 `import 'pixel_skin_painter.dart' show kOuterBlocks`
// 一律照旧可用，但真源只有一份。
export '../core/skin_uv_layout.dart'
    show SkinFace, kBaseBlocks, kOuterBlocks, kSkinParts, skinFaceRect, skinFaceRectOf;


// 绘制器按 pass 拆成多个 part：所有文件同属这一个库（同一份私有作用域），
// 拆文件只为可维护，不改变任何绘制行为。各 part 的边界按原有书写顺序切，
// 不重排代码——这样拆分前后同一组配方产出的 PNG 逐字节一致。
part 'pixel_skin_buffer.dart';
part 'pixel_skin_tone_shading.dart';
part 'pixel_skin_bake.dart';
part 'pixel_skin_detail.dart';
part 'pixel_skin_outer_wear.dart';
part 'pixel_skin_outer_draw.dart';
part 'pixel_skin_pattern.dart';
part 'pixel_skin_head.dart';
part 'pixel_skin_face.dart';
part 'pixel_skin_body.dart';
