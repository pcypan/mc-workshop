/// 名字 → spec：让文本模型写 26 个字段，不写画法。
///
/// 这是「只输角色名」的最后一块。边界刻意卡在**模型写规格、不写渲染器**：
/// 模型产出的只有 spec（≈150 token/个），编译、绘制、校验全在本机。
///
/// 为什么不干脆让模型写整张皮肤的 ops：那等于每轮生成换一个渲染器，
/// 抽卡之间不可比、对拍没有基线、修一次要重写一份。现在这套，
/// 模型换了、提示词改了，画出来的东西仍然走同一台执行器。
///
/// 一次要 3 个变体而不是 1 个再换色：换色只能改"同一件甲换个颜色"，
/// 而抽卡真正需要分开的是造型决策（戴冠还是束发、甲片还是长袍）。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'chat_completion.dart';
import 'direct_skin_spec.dart';
import 'http_client.dart' show newHttpClient;
import 'prompt_expander.dart' show PromptExpandConfig;

/// 直绘规格的写作失败。带上原文，方便在日志里看到模型到底吐了什么。
class DirectSpecException implements Exception {
  const DirectSpecException(this.message, {this.raw});

  final String message;
  final String? raw;

  @override
  String toString() => message;
}

/// spec 的词表与硬规则。这段是**唯一**教模型怎么写的地方，改它等于改产品。
const String kDirectSpecSystem = r'''你是 Minecraft 64×64 皮肤规格设计师。你只输出 JSON，不解释、不写代码。

输出一个 JSON 数组，恰好 3 个对象。每个对象是一个角色规格，三个之间必须有**可见的造型差异**（不要只换颜色：头饰、衣着结构、披风有无都该分开），但都要认得出是同一个角色。

字段表（颜色一律 #RRGGBB，不要写颜色名）：
必填：base（甲/衣的主色）light（受光）dark（阴影）eye（眼睛）trim（镶边/束带）
head："general"=人， "monkey"=猴（会画猴脸、口鼻、耳）
face：肤色，人形填；不填取 light
third_eye：第三只眼颜色，没有就 null
headgear："none" 无头饰 / "band" 一条额带 / "crown" 冠（带三峰）/ "helmet" 整壳头盔（脸留窗）
gear：头饰与护腕的颜色
muzzle/ears：猴脸的口鼻色、耳色，非猴填 null
torso："plate" 甲片（分档）/ "robe" 长袍 / "bare" 素身
plate：甲片色，不填取 base
sash：腰间束带色，没有 null
skirt：下摆/战裙色，没有 null
hair：披发色（后脑+两侧），没有 null
beard：胡须色（上唇一行 + 下巴两行），没有 null。**长须老者/武将的标志**，有就填
bracers："plain" / "gold"（金护腕）
boots："plain" / "dark" / "gold"
stripe：装饰条色（战裙/腿侧/手臂），没有 null
cape/cape_trim/cape_style/cape_emblem：披风。cape 为 null 就没有披风。
  cape_style："plain" / "border"（描边）/ "emblem"（中间一个菱形徽记，需要 cape_emblem）

必须遵守的硬规则（违反就会画歪，这不是风格问题）：
1. 64×64 上每个面只有 8 或 4 像素宽。别设计细过 1px 的图案，1px 线条已经是最细。
2. 脸只有 8×8。眼睛占第 3-4 行、左右各 2px；第三只眼占第 2-3 行居中 2×2，绝不能放到第 0 行（会变成额头上一道横杠）。
3. 颜色不要用纯饱和（#FF0000 这类）。主色定中间调，light 比 base 亮 15-30%，dark 比 base 暗 20-35%，同一色相。
4. 甲片（torso=plate）时 trim 会画成胸下一道横带，所以 trim 要和 base 分开色。
5. 不要叠太多层：头饰 + 束带 + 下摆 + 护腕已经满，再加就糊成一团。
6. 三条候选里至少一条不要披风（披风会盖住背部设计）。
7. 角色的**可变标志**必须落到字段里，不要只靠配色：脸色/面纹写 face（关公是枣红脸，不是普通肤色）、长须写 beard、披发写 hair、第三只眼写 third_eye。

示例 1（人形、冠、三眼、披风）：
{"name":"杨戬","base":"#DCE2EC","light":"#F4F7FB","dark":"#A6AFC0","head":"general","face":"#F0DCC8","eye":"#3A4A6B","third_eye":"#E8B830","headgear":"crown","gear":"#D8B24A","muzzle":null,"ears":null,"torso":"plate","plate":"#EFF3FA","trim":"#D8B24A","sash":"#2F5FA8","skirt":"#C9D2E0","hair":"#2E2E36","bracers":"gold","boots":"dark","stripe":"#2F5FA8","cape":"#1E3E6E","cape_trim":"#D8B24A","cape_style":"emblem","cape_emblem":"#E8C24A","beard":null}

示例 2（猴脸、额带、无披风）：
{"name":"孙悟空","base":"#A97840","light":"#D8AC74","dark":"#6E4A22","head":"monkey","face":"#A97840","eye":"#FFD24A","third_eye":null,"headgear":"band","gear":"#E0B540","muzzle":"#F0DCBE","ears":"#C79A62","torso":"plate","plate":"#C9922C","trim":"#B4231C","sash":"#E0B540","skirt":"#C9922C","hair":null,"beard":null,"bracers":"gold","boots":"dark","stripe":"#6E4A22","cape":null,"cape_trim":null,"cape_style":"border","cape_emblem":null}

示例 3（枣红脸、长髯的老将，无披风）：
{"name":"关羽","base":"#2E6B4F","light":"#4C9A74","dark":"#1D4735","head":"general","face":"#8E3B2E","eye":"#241A16","third_eye":null,"headgear":"crown","gear":"#C9A227","muzzle":null,"ears":null,"torso":"plate","plate":"#2E6B4F","trim":"#C9A227","sash":"#8B2E2E","skirt":"#1D4735","hair":"#1A1A1A","beard":"#1A1A1A","bracers":"gold","boots":"dark","stripe":"#C9A227","cape":null,"cape_trim":null,"cape_style":"border","cape_emblem":null}''';

/// 模型写规格的客户端。
class DirectSpecWriter {
  DirectSpecWriter({
    http.Client? client,
    this.timeout = const Duration(seconds: 60),
  }) : _client = client ?? newHttpClient();

  final http.Client _client;
  final Duration timeout;

  /// 角色名 → 3 个变体规格。
  ///
  /// [temperature] 默认 0.85：抽卡要的是"三张能分开"，不是"三次一模一样"。
  /// 但如果调用方要复现某一次的结果，传 0 并复用同一条消息即可。
  Future<List<DirectSpec>> writeVariants(
    PromptExpandConfig cfg,
    String character, {
    int count = 3,
    double temperature = 0.85,
  }) async {
    if (!cfg.configured) {
      throw const DirectSpecException('直绘需要文本模型：请先在皮肤生成器里填写 API Key。');
    }
    final name = character.trim();
    if (name.isEmpty) throw const DirectSpecException('角色名为空。');

    var maxTokens = 2048;
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': kDirectSpecSystem},
      {
        'role': 'user',
        'content': '角色：$name\n'
            '输出 $count 个变体的 JSON 数组（每条都完整，不要省略字段）。',
      },
    ];
    final thinking = thinkingParamsFor(cfg.baseUrl, model: cfg.model);
    late ChatChoiceView view;
    for (var attempt = 0; ; attempt++) {
      final resp = await postChatCompletionWithThinking(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        payload: {
          'model': cfg.model,
          'messages': messages,
          'temperature': temperature,
          'max_tokens': maxTokens,
        },
        thinkingParams: thinking,
        timeout: timeout,
        client: _client,
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw DirectSpecException(
          '直绘规格接口失败（${resp.statusCode}）：${chatCompletionError(resp)}',
        );
      }
      Map<String, dynamic> map;
      try {
        final decoded = jsonDecode(decodeChatBody(resp));
        if (decoded is! Map<String, dynamic>) {
          throw const DirectSpecException('直绘规格接口响应不是 JSON 对象。');
        }
        map = decoded;
      } on FormatException {
        throw const DirectSpecException('直绘规格接口响应不是合法 JSON。');
      }
      final choices = map['choices'];
      if (choices is! List || choices.isEmpty) {
        throw const DirectSpecException('直绘规格接口未返回内容。');
      }
      view = parseChatChoice(map);
      final needRetry =
          view.truncated || (view.content.trim().isEmpty && view.hasReasoning);
      if (!needRetry) break;
      if (attempt >= 1) {
        throw DirectSpecException(view.truncated
            ? '直绘规格被截断（max_tokens=$maxTokens 用尽）。'
            : '直绘规格返回空内容（思考耗尽预算）。');
      }
      maxTokens = maxTokens * 2 > 8192 ? 8192 : maxTokens * 2;
    }
    return parseSpecs(view.content, fallbackName: name);
  }

  void close() => _client.close();
}

/// 把模型吐的东西解析成规格列表。容忍代码块围栏、前后闲话、单对象。
///
/// 单独抽出来是为了可测：这条解析路径是"模型不听话"的唯一收口，
/// 它必须能吃下 ```json 围栏、能在只有 1 个对象时也能用、能把坏的那条
/// 单独剔掉而不是整个失败。
List<DirectSpec> parseSpecs(String content, {required String fallbackName}) {
  var text = content.trim();
  if (text.startsWith('```')) {
    final firstNl = text.indexOf('\n');
    if (firstNl > 0) text = text.substring(firstNl + 1);
    if (text.endsWith('```')) {
      text = text.substring(0, text.length - 3);
    }
    text = text.trim();
  }
  // 从第一个 [ 或 { 截到最后一个 ] 或 }：模型常在前后加解释。
  final start = text.indexOf(RegExp(r'[\[{]'));
  final endBracket = text.lastIndexOf(']');
  final endBrace = text.lastIndexOf('}');
  final end = endBracket > endBrace ? endBracket : endBrace;
  if (start < 0 || end <= start) {
    throw DirectSpecException('模型没给出 JSON。', raw: content);
  }
  final slice = text.substring(start, end + 1);
  dynamic decoded;
  try {
    decoded = jsonDecode(slice);
  } on FormatException catch (e) {
    throw DirectSpecException('模型输出的 JSON 解析失败：$e', raw: content);
  }

  final items = <Map<String, dynamic>>[];
  if (decoded is List) {
    for (final it in decoded) {
      if (it is Map<String, dynamic>) items.add(it);
    }
  } else if (decoded is Map<String, dynamic>) {
    items.add(decoded);
  }
  if (items.isEmpty) {
    throw DirectSpecException('模型输出的 JSON 里没有规格对象。', raw: content);
  }

  final out = <DirectSpec>[];
  final errors = <String>[];
  for (final it in items) {
    final m = Map<String, dynamic>.from(it);
    m['name'] ??= fallbackName;
    try {
      out.add(DirectSpec.fromJson(m));
    } catch (e) {
      // 一条坏的不拖垮整批：剩下几条照样能出图。
      errors.add('$e');
    }
  }
  if (out.isEmpty) {
    throw DirectSpecException('${items.length} 条规格全部不合法：${errors.join('；')}',
        raw: content);
  }
  return out;
}
