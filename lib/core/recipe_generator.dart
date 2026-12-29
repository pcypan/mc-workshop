/// 皮肤配方生成器：让文本大模型输出结构化 JSON 皮肤配方，本地按 UV 精确绘制。
///
/// 这是复刻豆包 make_tiga_skin.py 流程的关键一环：豆包让模型写 PIL 脚本按 UV
/// 填色块；这里让模型输出更安全的 JSON（不执行模型生成的代码），由本地
/// pixel_skin_painter 按同样的 UV 坐标逐像素绘制。
///
/// 复用皮肤生成器里已填的图像 API Key / chat 兼容端点，不额外要 Key。
/// 失败抛 [RecipeGenException]，由调用方降级到原来的文生图流程。
library;

import 'dart:convert';
import 'dart:ui' show Color;

import 'package:http/http.dart' as http;

import 'chat_completion.dart';
import 'engines.dart';
import 'http_client.dart' show newHttpClient;
import 'image_api.dart' show ImageApiConfig;
import 'prompt_expander.dart' show PromptExpandConfig, isWeakExpandModel;
import 'skin_recipe.dart';

part 'recipe_prompts.dart';
part 'recipe_templates.dart';
part 'recipe_dilate.dart';
part 'recipe_normalize.dart';
part 'recipe_enrich.dart';
part 'recipe_colors.dart';
part 'recipe_chat.dart';

/// 配方生成异常。
class RecipeGenException implements Exception {
  final String message;
  const RecipeGenException(this.message);

  @override
  String toString() => message;
}

/// 观察**归一化之前**的原始配方，用于生成链路埋点。
///
/// 存在的理由：模型在哪些字段上「没给值」是提示词质量的核心指标，而这个信息
/// 只在 `normalizeRenderFields()` 执行**之前**存在——那一步会把缺失字段补全，
/// 补完就再也分不清「模型给了」和「代码兜底」。所以这里开一个只读回调，
/// 让调用方在补全前截获一份。
///
/// 刻意设计成纯数据回调而不是直接依赖日志模块：核心层保持零磁盘依赖，
/// 埋点要不要落盘、落哪里，由 UI 层决定。
typedef RawRecipeObserver = void Function(SkinRecipe raw);
