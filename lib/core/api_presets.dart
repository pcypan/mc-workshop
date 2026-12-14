/// OpenAI 兼容接口的供应商预设。
///
/// 这些供应商都走同一个 /chat/completions 协议，只是 baseUrl + 模型清单不同。
/// 每个预设带一份 `models`（第一个即默认模型），界面据此出下拉选择，
/// 用户仍可通过「自定义」手填任意模型名。
///
/// 维护原则：模型名随厂商更新，以官方文档为准；这里只列「确定可用且常用」的，
/// 不追求穷举——用户要冷门型号走「自定义」。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'http_client.dart' show newHttpClient;

class ApiPreset {
  final String id;
  final String label;
  final String baseUrl;
  final String note;

  /// 可选模型清单，**第一项是选中该预设时的默认模型**。
  final List<String> models;

  const ApiPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.models,
    this.note = '',
  });

  /// 默认模型（清单第一项）。
  String get model => models.isEmpty ? '' : models.first;
}

/// 所有内置预设（deepseek/openai 保持原有 id，向后兼容）。
const List<ApiPreset> kApiPresets = [
  ApiPreset(
    id: 'deepseek',
    label: 'DeepSeek（推荐）',
    baseUrl: 'https://api.deepseek.com/v1',
    // 官方已停用 deepseek-chat / deepseek-reasoner（2026-07-24）。
    // deepseek-flash = V4.1-Flash-1017（默认强模型），deepseek-v4-pro = V4-Pro-0813。
    models: ['deepseek-flash', 'deepseek-v4-pro'],
    note: '2026-11 起主推 deepseek-flash（V4.1-Flash-1017，支持图片）；V4-Pro 走最难推理。峰时（UTC 01-04/06-10）价格翻倍。',
  ),
  ApiPreset(
    id: 'kimi',
    label: 'Kimi / 月之暗面',
    baseUrl: 'https://api.moonshot.cn/v1',
    models: [
      'kimi-k3.1-pro',
      'kimi-k2.7-code',
      'kimi-k2.6',
      'moonshot-v1-128k',
      'moonshot-v1-32k',
      'moonshot-v1-8k',
    ],
    note: '2026 主推 K3.1/K2.7 系列；国际版 Key 请改用 https://api.moonshot.ai/v1',
  ),
  ApiPreset(
    id: 'glm',
    label: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    models: [
      // 官方模型总览 2026-12 确认免费：4.7-flash 是现行免费旗舰，
      // glm-4-flash 短名已下线，必须带 -250414 后缀。
      'glm-4.7-flash',
      'glm-4-flash-250414',
      'glm-4.6',
      'glm-4.5',
      'glm-4-air',
      'glm-4-plus',
    ],
    note: '路径是 /api/paas/v4 不是 /v1；4.7-flash 与 4-flash-250414 官方标「免费」。',
  ),
  ApiPreset(
    id: 'qwen',
    label: '通义千问（百炼）',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    models: [
      'qwen3.8-flash',
      'qwen3.8-max',
      'qwen3-max',
      'qwen-plus',
      'qwen-turbo',
    ],
    note: '百炼新用户每模型 100 万 token / 90 天免费额度（非永久免费），仅华北2地域。',
  ),
  ApiPreset(
    id: 'siliconflow',
    label: '硅基流动',
    baseUrl: 'https://api.siliconflow.cn/v1',
    models: [
      // 官方模型页 2026-12-14 确认：以下标「免费」的均为输入/输出 ¥0。
      'Qwen/Qwen2.5-7B-Instruct',
      'tencent/Hunyuan-MT-7B',
      'Qwen/Qwen3.5-4B',
      'Qwen/Qwen3-8B',
      'THUDM/GLM-Z1-9B-0414',
      'THUDM/GLM-4-9B-0414',
      'deepseek-ai/DeepSeek-R1-0528-Qwen3-8B',
      'Qwen/Qwen3-30B-A3B-Instruct-2507',
      'deepseek-ai/DeepSeek-V4.1-Flash',
      'deepseek-ai/DeepSeek-V3',
    ],
    note: '汉化默认 7B 免费；清单里带「免费」的模型由官方模型页确认 ¥0。做皮肤建议把「皮肤生成模型」单独选 V4.1 Flash，认角色/配色更稳。',
  ),
  ApiPreset(
    id: 'modelscope',
    label: '魔搭 ModelScope（每日免费）',
    baseUrl: 'https://api-inference.modelscope.cn/v1',
    // 2026-12-15 匿名 GET /v1/models 实测返回的现行 chat 型号。
    // 魔搭按「每日调用次数」免费（实名绑阿里云后每天约 2000 次、单模型更低），
    // 不是永久无限免费，prompt 额度有限，适合低频试用。
    models: [
      'Qwen/Qwen4-35B-A3B',
      'Qwen/Qwen3.8-Flash-Next',
      'moonshotai/Kimi-K3.1-Pro',
      'ZhipuAI/GLM-5.2',
      'deepseek-ai/DeepSeek-V4.1-Flash-1017',
      'stepfun-ai/Step-3.5-Flash',
      'meituan-longcat/LongCat-Flash-Lite',
    ],
    note: '免费层按每日调用次数计（实名绑阿里云后每天约 2000 次、单模型更低），非无限；模型清单会轮换，可用「刷新列表」拉最新的。',
  ),
  ApiPreset(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    models: [
      'gpt-6.2-sol',
      'gpt-6.2-astra',
      'gpt-6.1-terra',
      'gpt-6-luna',
      'gpt-4.1-mini',
      'gpt-4o-mini',
    ],
    note: '2026-11 起主推 GPT-6.2 Sol/Astra；GPT-4 系仍可用但已非最新。',
  ),
];

/// 根据已保存的 baseUrl / model 反推预设 id；无法识别返回 'custom'。
String presetIdFromUrlAndModel(String baseUrl, String model) {
  final b = baseUrl.toLowerCase().trim();
  final m = model.toLowerCase().trim();
  if (b.contains('deepseek')) return 'deepseek';
  if (b.contains('moonshot') || m.startsWith('kimi')) return 'kimi';
  if (b.contains('bigmodel') || m.startsWith('glm-')) return 'glm';
  if (b.contains('dashscope')) return 'qwen';
  if (b.contains('siliconflow')) return 'siliconflow';
  if (b.contains('modelscope')) return 'modelscope';
  if (b.contains('openai.com') || m.startsWith('gpt-')) return 'openai';
  return b.isEmpty ? 'deepseek' : 'custom';
}

/// 取预设；未知 id 返回 null。
ApiPreset? presetById(String id) {
  for (final p in kApiPresets) {
    if (p.id == id) return p;
  }
  return null;
}

/// 硅基流动官方模型页当前标注「免费」、且可用于 `/chat/completions` 的型号。
///
/// 只用于内置预设下拉的「（免费）」标注：换供应商或用户自填同名模型时
/// 不套用这个标记，避免把别家的收费型号误标成免费。价格仍以服务商为准。
const Set<String> kSiliconFlowFreeChatModels = {
  'Qwen/Qwen2.5-7B-Instruct',
  'Qwen/Qwen3.5-4B',
  'Qwen/Qwen3-8B',
  'THUDM/GLM-Z1-9B-0414',
  'THUDM/GLM-4-9B-0414',
  'tencent/Hunyuan-MT-7B',
  'deepseek-ai/DeepSeek-R1-0528-Qwen3-8B',
};

/// 各供应商官方标注为「永久免费 / 定价 ¥0」的 chat 型号。
///
/// 与 [kSiliconFlowFreeChatModels] 分开维护：硅基的免费是「定价 0」，
/// 智谱的 Flash 系也是官方模型总览明确标注的免费文本模型。
/// 这里只收录**长期免费**、不依赖新用户额度/每日次数的型号——
/// 限时活动（如 Xing4.1-Preview）和「注册赠额」一律不进，避免误导。
const Map<String, Set<String>> kFreeModelsByPreset = {
  'siliconflow': kSiliconFlowFreeChatModels,
  'glm': {
    'glm-4.7-flash',
    'glm-4-flash-250414',
  },
};

/// 这个预设 + 型号组合是否应该在下拉里标「免费」。
///
/// 魔搭 ModelScope 的免费是「每日调用次数」而非 ¥0 定价，语义不同，
/// 因此不在下拉里标「免费」二字，改由该预设的 note 说明额度规则。
bool isFreePresetModel(String presetId, String model) {
  final set = kFreeModelsByPreset[presetId];
  return set != null && set.contains(model.trim());
}

/// 下拉框展示文字：官方标「免费」的型号追加「（免费）」。
String presetModelLabel(String presetId, String model) =>
    isFreePresetModel(presetId, model) ? '$model（免费）' : model;

/// 下拉框的候选模型清单。
///
/// 返回 `(预设可选模型, 当前自定义模型)`：
/// - 预设存在时，清单 = 预设 models；若 `currentModel` 不在清单里
///   （例如用户早先手填的、或厂商新增的），把它插到最前面，避免下拉框
///   因为「值不在 items 里」而抛断言。
/// - 预设为 `custom` / null 时，清单 = 仅当前模型（若非空）。
///
/// 这样「切到预设 → 出下拉」「手填型号 → 也能在下拉里显示为当前项」两种情况都成立。
({List<String> models, bool includesCustom}) modelChoicesFor(
  String presetId,
  String currentModel,
) {
  final preset = presetById(presetId);
  final cur = currentModel.trim();
  final list = <String>[...?preset?.models];
  var includesCustom = false;
  if (cur.isNotEmpty && !list.contains(cur)) {
    list.insert(0, cur);
    includesCustom = true;
  }
  return (models: list, includesCustom: includesCustom);
}

/// 从 `/models` 拉回来的单个模型条目。
///
/// 不只是名字：硅基流动等实现会在同一响应里给出 `pricing`（单位是「每 token 的
/// 美元价」，需要 ×1e6 才是我们习惯的「每百万 token」）和 `created` 时间戳。
/// 有了这两个字段，界面才能「按新→旧排序」并「直接显示费用」——
/// 只拿名字的话，用户看到的永远是一堆按字母序排列的旧模型。
class RemoteModel {
  /// 模型名（`Qwen/Qwen3.5-9B` 这种完整 id）。
  final String id;

  /// 输入（prompt）单价，**已换算成 ¥ / 百万 token**；无定价信息为 null。
  final double? inputPricePerM;

  /// 输出（completion）单价，同上。
  final double? outputPricePerM;

  /// 发布时间（Unix 秒），无则为 null。**0 视为"没有"**——硅基流动的
  /// `/models` 每个条目都返回 `"created": 0`，当成真实时间戳会让排序全乱。
  final int? created;

  /// 在服务端响应里的原始下标（越小 = 服务端排得越靠前）。
  ///
  /// 跨厂商且无时间戳时的兜底排序键：接口返回顺序通常就是上架顺序，
  /// 比从名字瞎猜可靠。
  final int originalIndex;

  const RemoteModel({
    required this.id,
    this.inputPricePerM,
    this.outputPricePerM,
    this.created,
    this.originalIndex = 0,
  });

  /// 是否有可显示的价格。
  bool get hasPrice => inputPricePerM != null || outputPricePerM != null;

  /// 「输入 ¥2.10 / 输出 ¥6.00 · 每百万 token」；无价格返回空串。
  ///
  /// 免费模型（价格为 0）要显式写「免费」，否则 ¥0.00 看起来像数据缺失。
  String get priceLabel {
    if (!hasPrice) return '';
    final i = inputPricePerM;
    final o = outputPricePerM;
    if ((i ?? 0) == 0 && (o ?? 0) == 0) return '免费';
    String fmt(double v) =>
        v == v.roundToDouble() ? v.toStringAsFixed(2) : v.toStringAsFixed(3);
    return '输入 ¥${i == null ? '?' : fmt(i)} / 输出 ¥${o == null ? '?' : fmt(o)}';
  }

  /// 排序键：优先用真实发布时间，没有就给一个「推断等级」。
  ///
  /// 为什么需要推断：不少中转接口不返回 `created`，而模型名本身携带版本信息
  /// （`Qwen2.5` < `Qwen3` < `Qwen3.5`、`DeepSeek-V3` < `DeepSeek-V4`）。
  /// 纯字母序会把 `Qwen2.5` 排在 `Qwen3` 前面、把 `google/` `inclusionAI/`
  /// 这类厂商前缀顶到最前，用户一眼看到的全是旧货。
  ///
  /// **`created == 0` 必须当作「没有时间戳」**：硅基流动官方文档的响应示例
  /// 就是这个值（`"created": 0`），当成真实的 1970 年时间戳会把所有模型
  /// 一起判成最旧，排序完全失效。
  int sortKey() {
    final c = created;
    if (c != null && c > 0) return c;
    return inferModelRecency(id);
  }
}

/// 从模型名推断「同厂商内的新旧等级」，越大越新。
///
/// **只用于同一厂商内部比较**——不同厂商的版本号尺度完全不可比：
/// `Qwen3.5` 的 "3.5" 和 `DeepSeek-V4` 的 "4" 毫无关系，硬比大小会把
/// Qwen 排到 DeepSeek 前面。跨厂商排序见 [compareModelRecency]，那里用
/// 「厂商分组 + 服务端原始顺序」来解决。
///
/// 只衡量**时间先后**，不衡量"能力档位"：`V4-Pro` 与 `V4-Flash` 是并行
/// 存在的两个档，不是新旧关系（实测两者同为 2026-04 发布）。真正的"更新"
/// 信号是版本号递增与 `-0731` 这类迭代后缀。
int inferModelRecency(String id) {
  final s = id.toLowerCase();
  var score = 0;

  // 取名字里第一处版本号。要覆盖三种写法：
  //   `Qwen3.5-9B`      → 3.5（紧贴字母，无分隔符）
  //   `DeepSeek-V4-Pro` → 4（前面是 `-`）
  //   `gemma-4-12B-it`  → 4
  // 用 `(?!\s*[bkm]\b)` 排除 `-12B` / `262k` 这类参数量与上下文尺寸。
  final m = RegExp(r'[v-]?(\d+(?:\.\d+)?)(?![0-9.])(?![bkm]\b)')
      .firstMatch(s);
  if (m != null) {
    final v = double.tryParse(m.group(1)!) ?? 0;
    // 只把 1~9 当版本号；更大的数基本是参数/上下文。
    if (v >= 1 && v < 10) score += (v * 100).round();
  }

  // 迭代后缀：`-0731` `-2507` `-0813` 是同一模型后补的日期版本，确实更晚。
  if (RegExp(r'-\d{4}\b').hasMatch(s)) score += 40;
  if (s.contains('exp')) score += 20;
  if (s.contains('preview')) score += 10;

  // 明确的「老世代」减分。
  if (s.contains('turbo') || s.contains('lite')) score -= 30;

  return score;
}

/// 取模型名的「厂商前缀」，用于把同一家的模型分到一组。
///
/// `deepseek-ai/DeepSeek-V4-Flash` → `deepseek-ai`
/// `Qwen/Qwen3.5-9B` → `qwen`
/// `deepseek-flash`（无前缀）→ `''`
String modelVendorPrefix(String id) {
  final i = id.indexOf('/');
  if (i <= 0) return '';
  return id.substring(0, i).toLowerCase();
}

/// 跨厂商排序比较器（新 → 旧）。
///
/// 分三层：
/// 1. 两边都有真实 `created` → 直接比时间，最可靠；
/// 2. 同一厂商 → 用 [inferModelRecency] 比版本；
/// 3. 跨厂商且无时间戳 → **保持服务端返回的原始顺序**。
///
/// 第 3 条是刻意的：厂商之间的"新"没法从名字判断，而接口返回顺序通常就是
/// 上架顺序。与其乱猜把 `Qwen3.5` 排到 `DeepSeek-V4` 前面，不如尊重服务端。
/// 用 `originalIndex` 做这个兜底键。
int compareModelRecency(RemoteModel a, RemoteModel b) {
  final ca = a.created;
  final cb = b.created;
  final ta = (ca != null && ca > 0) ? ca : null;
  final tb = (cb != null && cb > 0) ? cb : null;

  if (ta != null && tb != null) {
    final c = tb.compareTo(ta);
    if (c != 0) return c;
  }

  final va = modelVendorPrefix(a.id);
  final vb = modelVendorPrefix(b.id);
  if (va == vb) {
    final c = inferModelRecency(b.id).compareTo(inferModelRecency(a.id));
    if (c != 0) return c;
  }

  // 兜底：服务端原始顺序（越靠前越新）。
  final c = a.originalIndex.compareTo(b.originalIndex);
  return c != 0 ? c : a.id.compareTo(b.id);
}

/// 向 OpenAI 兼容接口请求可用模型列表（`GET {baseUrl}/models`）。
///
/// 这是**元数据接口**，不消耗推理额度。各家实现不一：
/// - DeepSeek / 硅基流动 / 通义(兼容模式) / OpenAI 都实现了，返回
///   `{"data":[{"id":"...", "created":..., "pricing":{...}}, ...]}`；
/// - 智谱的 `/models` 支持情况不稳定，未实现时返回 404；
/// - 少数中转实现返回 `{"models":[...]}` 或直接给字符串数组。
///
/// 三类形态都兼容，识别不出来就抛异常说明原因 —— 不返回空列表冒充成功，
/// 否则界面上「刷新成功但一个模型都没有」比直接报错更让人困惑。
///
/// 返回结果**已按新→旧排序**：有 `created` 用真实时间，没有就用
/// [inferModelRecency] 从名字推断。这样界面第一屏就是最新型号，
/// 不用在下拉里翻到第 40 项才找到能用的。
Future<List<RemoteModel>> fetchModelList({
  required String baseUrl,
  required String apiKey,
  http.Client? client,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final base = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
  if (base.isEmpty) {
    throw const ModelListException('接口地址为空，请先在设置里填写。');
  }
  if (apiKey.trim().isEmpty) {
    throw const ModelListException('API Key 为空，请先在设置里填写。');
  }
  final ownsClient = client == null;
  final c = client ?? newHttpClient();
  http.Response resp;
  try {
    resp = await c
        .get(
          Uri.parse('$base/models'),
          headers: {
            'Authorization': 'Bearer ${apiKey.trim()}',
            'Content-Type': 'application/json',
          },
        )
        .timeout(timeout);
  } catch (e) {
    throw ModelListException('请求 $base/models 失败：$e');
  } finally {
    if (ownsClient) c.close();
  }

  if (resp.statusCode == 401 || resp.statusCode == 403) {
    throw const ModelListException('鉴权失败（401/403）：Key 无效或不属于这个接口地址。');
  }
  if (resp.statusCode == 404) {
    throw ModelListException(
      '该接口没有 /models 端点（404）。$base 可能不支持模型列表，'
      '请直接使用已配置的模型名。',
    );
  }
  if (resp.statusCode < 200 || resp.statusCode >= 300) {
    throw ModelListException('接口返回 ${resp.statusCode}：${_brief(resp.body)}');
  }

  final body = utf8.decode(resp.bodyBytes, allowMalformed: true);
  dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw ModelListException('响应不是合法 JSON：${_brief(body)}');
  }

  final found = <RemoteModel>[];
  void add(String id, Map? item) {
    // 接口给了就用接口的；没给查内置参考表。两边都没有就留 null，
    // 界面显示「—」而不是编一个数字。
    var inp = item == null ? null : _priceFrom(item, const ['prompt', 'input']);
    var out =
        item == null ? null : _priceFrom(item, const ['completion', 'output']);
    var created = item == null ? null : _createdFrom(item);

    final ref = _lookupReference(id);
    if (ref != null) {
      inp ??= ref.$1;
      out ??= ref.$2;
      // 参考表里的 yyyyMM 折成时间戳，只用于排序，不会显示成日期。
      created ??= _yyyymmToEpoch(ref.$3);
    }

    found.add(
      RemoteModel(
        id: id,
        inputPricePerM: inp,
        outputPricePerM: out,
        created: created,
        originalIndex: found.length,
      ),
    );
  }

  void collect(dynamic list) {
    if (list is! List) return;
    for (final item in list) {
      if (item is String && item.trim().isNotEmpty) {
        add(item.trim(), null);
      } else if (item is Map) {
        // 常见键：id / model / name
        final v = item['id'] ?? item['model'] ?? item['name'];
        if (v is! String || v.trim().isEmpty) continue;
        add(v.trim(), item);
      }
    }
  }

  if (decoded is List) {
    collect(decoded);
  } else if (decoded is Map) {
    collect(decoded['data']);
    if (found.isEmpty) collect(decoded['models']);
  }

  if (found.isEmpty) {
    throw ModelListException('响应里没有识别到模型名：${_brief(body)}');
  }

  // 同名去重时保留信息更全的那条（价格/时间不全覆盖全的）。
  final byId = <String, RemoteModel>{};
  for (final m in found) {
    final prev = byId[m.id];
    if (prev == null) {
      byId[m.id] = m;
    } else if (!prev.hasPrice && m.hasPrice || prev.created == null) {
      byId[m.id] = m;
    }
  }

  // 新 → 旧，规则见 compareModelRecency。
  final list = byId.values.toList()..sort(compareModelRecency);
  return list;
}

/// 从模型条目的 `pricing` 里取某一档单价，换算成 **¥ / 百万 token**。
///
/// 单位处理（这一步错了价格会差 100 万倍，必须写清楚）：
/// - 硅基流动 / narev 风格：`pricing.prompt = 2.1e-7` 表示「每 token 0.21 微美元」，
///   ×1e6 得到每百万 token 的美元价，再 × 汇率得到人民币。
/// - 也有中转直接给「每百万 token」的数（>0.0001 视为已是每百万价），不再乘。
double? _priceFrom(Map item, List<String> keys) {
  final p = item['pricing'];
  if (p is Map) {
    for (final k in keys) {
      final v = p[k];
      final d = _toDouble(v);
      if (d == null) continue;
      // 小于 0.01 的一律视作「每 token 价」，放大到每百万。
      final perM = d < 0.01 ? d * 1e6 : d;
      return perM * _usdToCny;
    }
  }
  // 有些实现把价格平铺在条目上：input_price / price_per_m 等。
  for (final k in const ['input_price', 'output_price', 'price_per_m']) {
    final d = _toDouble(item[k]);
    if (d != null) return (d < 0.01 ? d * 1e6 : d) * _usdToCny;
  }
  return null;
}

/// 美元 → 人民币的换算系数。
///
/// 用固定值而非实时汇率：这是**展示用的量级参考**，不是账单。
/// 精确到分没有意义，用户关心的是「这个是 2 块还是 20 块」。
/// 硅基等国内平台对国内用户直接以人民币计价，此处按 7.1 估算。
const double _usdToCny = 7.1;

/// 内置参考价 / 发布时间表。
///
/// **为什么必须有这张表**：硅基流动等国内平台的 `/models` 只返回
/// `{id, object, created, owned_by}` —— 没有价格，`created` 还固定给 0。
/// 光靠接口拿不到「多少钱」「何时发布」，界面上就只能显示一堆裸名字。
///
/// 这张表是**离线兜底**：接口给了真实 `pricing` / `created` 就用接口的，
/// 没给才查这里。价格按官方定价页抄录（2026-12 快照），单位 ¥/百万 token，
/// 只求量级准确——用户要判断的是「这个贵不贵」，不是对账。
///
/// 维护方式：新增型号时按 `'模型名': (输入价, 输出价, 发布年月yyyyMM)` 追加一行，
/// 查不到就走纯名字推断，不会崩。
const Map<String, (double, double, int)> kModelReference = {
  // ---- DeepSeek（硅基 / 官方） ----
  'deepseek-ai/DeepSeek-V4-Pro': (10.7, 22.3, 202604),
  'deepseek-ai/DeepSeek-V4-Pro-0813': (9.4, 28.1, 202608),
  'deepseek-ai/DeepSeek-V4-Flash': (0.92, 1.99, 202604),
  'deepseek-ai/DeepSeek-V4-Flash-0731': (1.56, 4.69, 202607),
  'deepseek-ai/DeepSeek-V4-Flash-Vision-Exp': (3.12, 9.37, 202608),
  'deepseek-ai/DeepSeek-V3.2': (1.92, 2.98, 202512),
  'deepseek-ai/DeepSeek-V3.1': (1.92, 7.1, 202508),
  'deepseek-ai/DeepSeek-V3.1-Terminus': (1.92, 7.1, 202509),
  'deepseek-ai/DeepSeek-V3': (1.78, 7.1, 202412),
  'deepseek-ai/DeepSeek-R1': (3.55, 15.5, 202501),
  'deepseek-ai/DeepSeek-R1-0528-Qwen3-8B': (0.0, 0.0, 202505), // 硅基官方免费（2026-12-14）
  'deepseek-ai/DeepSeek-V4.1-Flash': (1.07, 4.26, 202609),
  'deepseek-ai/DeepSeek-V4.1-Flash-1017': (1.07, 4.26, 202610),
  'deepseek-flash': (1.07, 4.26, 202609), // V4.1-Flash-1017，峰时翻倍
  'deepseek-v4-pro': (4.43, 13.28, 202608), // V4-Pro-0813 谷时 $0.66/$1.98 × 6.7057（峰时翻倍）
  'deepseek-chat': (1.78, 7.1, 202412), // 官方 2026-07 停用，保留仅为旧价参考
  'deepseek-reasoner': (3.55, 15.5, 202501),
  // ---- Qwen（硅基 / 百炼 / 魔搭） ----
  'Qwen/Qwen4-35B-A3B': (0.0, 0.0, 202612), // 魔搭额度内免费（按每日次数，非 ¥0 定价）
  'Qwen/Qwen3.8-Flash-Next': (0.0, 0.0, 202607), // 魔搭额度内免费
  'Qwen/Qwen3.6-35B-A3B': (1.7, 12.8, 202606),
  'Qwen/Qwen3.6-27B': (2.13, 22.7, 202604),
  'Qwen/Qwen3.5-122B-A10B': (1.85, 14.8, 202603),
  'Qwen/Qwen3.5-35B-A3B': (1.7, 12.8, 202602),
  'Qwen/Qwen3.5-27B': (1.78, 14.2, 202602),
  'Qwen/Qwen3.5-9B': (0.71, 1.07, 202601),
  'Qwen/Qwen3.5-4B': (0.0, 0.0, 202603), // 硅基官方免费（2026-12-14）
  'Qwen/Qwen3-Coder-480B-A35B-Instruct': (1.78, 7.1, 202507),
  'Qwen/Qwen3-Coder-30B-A3B-Instruct': (0.5, 1.99, 202507),
  'Qwen/Qwen3-30B-A3B-Instruct-2507': (0.64, 2.13, 202507),
  'Qwen/Qwen3-30B-A3B': (0.5, 1.99, 202504),
  'Qwen/Qwen3-14B': (0.5, 1.99, 202504),
  'Qwen/Qwen3-8B': (0.0, 0.0, 202504), // 硅基官方免费（2026-12-14）
  'Qwen/Qwen2.5-72B-Instruct': (2.0, 2.0, 202409),
  'Qwen/Qwen2.5-32B-Instruct': (1.07, 1.07, 202409),
  'Qwen/Qwen2.5-14B-Instruct': (0.57, 0.57, 202409),
  'Qwen/Qwen2.5-7B-Instruct': (0.0, 0.0, 202409), // 硅基官方免费（2026-12-14）
  'qwen3-max': (2.4, 9.6, 202509),
  // 3.8 系按百炼上一代同档位估的参考价（flash 对齐 plus 档、max 对齐 3-max 档），
  // 官方调价后以控制台报价为准；这里只负责「别让下拉空着价」。
  'qwen3.8-flash': (0.8, 2.0, 202608),
  'qwen3.8-max': (2.4, 9.6, 202608),
  'qwen-plus': (0.8, 2.0, 202406),
  'qwen-turbo': (0.3, 0.6, 202406),
  // ---- GLM（智谱） ----
  'zai-org/GLM-5.3': (9.9, 31.2, 202608),
  'zai-org/GLM-5.3-Flash': (1.07, 3.55, 202608),
  'zai-org/GLM-5.2': (9.2, 29.0, 202606),
  'zai-org/GLM-5.1': (8.4, 26.6, 202604),
  'zai-org/GLM-5': (6.7, 18.1, 202602),
  'glm-5.3': (9.9, 31.2, 202608),
  'THUDM/GLM-Z1-9B-0414': (0.0, 0.0, 202504), // 硅基官方免费（2026-12-14）
  'THUDM/GLM-4-9B-0414': (0.0, 0.0, 202504), // 硅基官方免费（2026-12-14）
  'glm-4.7-flash': (0.0, 0.0, 202511), // 智谱官方免费（模型总览标注）
  'glm-4.6': (4.3, 17.6, 202510),
  'glm-4.5': (2.9, 11.4, 202507),
  'glm-4-flash': (0.0, 0.0, 202408), // 短名已下线，调用路由到 4.7-flash
  'glm-4-flash-250414': (0.0, 0.0, 202504), // 智谱官方免费
  'glm-4-air': (0.7, 0.7, 202408),
  'glm-4-plus': (3.5, 3.5, 202408),
  // ---- Kimi / MiniMax / 其它 ----
  // 魔搭在售型号（2026-12-15 匿名 GET /v1/models 实测），按 Kimi 官方牌价对齐。
  'moonshotai/Kimi-K3.1-Pro': (13.0, 68.0, 202609), // 官方国内牌价 ¥13/¥68
  // 魔搭在额度内不计费，但这里填的是「官方牌价」——价格表是全局按 model id
  // 索引的，同名模型可能同时出现在硅基/官方预设下，一律写 0 会让别家预设
  // 白蹭「免费」标签（Qwen3.8-27B 就是这么被误伤的，已删）。魔搭的免费
  // 由预设 note 说明，不靠价格表表达。
  'ZhipuAI/GLM-5.2': (9.2, 29.0, 202606),
  'meituan-longcat/LongCat-Flash-Lite': (0.0, 0.0, 202602), // 魔搭额度内免费
  'kimi-k3.1-pro': (19.2, 95.9, 202609), // 与魔搭同型号牌价对齐，官方调价后以官网为准
  'kimi-k2.7-code': (6.1, 27.0, 202606), // 与硅基同型号牌价对齐
  'kimi-k2.6': (5.5, 24.1, 202604), // 与硅基同型号牌价对齐
  'moonshotai/Kimi-K2.7-Code': (6.1, 27.0, 202606),
  'moonshotai/Kimi-K2.6': (5.5, 24.1, 202604),
  'moonshotai/Kimi-K2.5': (3.2, 16.0, 202602),
  'MiniMaxAI/MiniMax-M3': (2.1, 8.5, 202606),
  'MiniMaxAI/MiniMax-M2.5': (2.1, 8.4, 202512),
  'google/gemma-4-31B-it': (5.3, 7.1, 202606),
  'google/gemma-4-26B-A4B-it': (1.0, 2.8, 202606),
  'google/gemma-4-12B-it': (0.71, 2.13, 202606),
  'openai/gpt-oss-120b': (1.07, 4.26, 202508),
  'openai/gpt-oss-20b': (0.28, 1.28, 202508),
  'ByteDance-Seed/Seed-OSS-36B-Instruct': (1.49, 4.05, 202508),
  'stepfun-ai/Step-3.5-Flash': (0.71, 2.13, 202604),
  'tencent/Hy3': (0.94, 3.75, 202607),
  'tencent/Hunyuan-MT-7B': (0.0, 0.0, 202509), // 硅基官方免费（2026-12-14）
  'tencent/Hynyuan-A13B-Instruct': (1.0, 4.05, 202506),
  'inclusionAI/Ling-flash-2.0': (1.0, 4.05, 202510),
  'meituan-longcat/LongCat-2.0': (5.3, 20.9, 202606),
  // ---- OpenAI 官方（2026-11 起 GPT-6.2 系）----
  // 汇率按中国外汇交易中心 2026-12-14 中间价 1 USD = 6.7057 CNY 换算（此前误用 7.1）。
  'gpt-6.2-sol': (13.41, 67.06, 202611),      // $2 / $10
  'gpt-6.2-astra': (53.65, 268.23, 202611),   // $8 / $40
  'gpt-6.1-terra': (6.71, 33.53, 202610),     // $1 / $5
  'gpt-6-luna': (0.67, 3.35, 202609),         // $0.1 / $0.5
  'gpt-4o': (16.76, 67.06, 202405),           // $2.5 / $10
  'gpt-4o-mini': (1.04, 3.98, 202407),        // $0.15 / $0.6
  'gpt-4.1': (13.41, 53.65, 202504),          // $2 / $8
  'gpt-4.1-mini': (2.68, 10.73, 202504),      // $0.4 / $1.6
  'o4-mini': (7.38, 29.51, 202504),           // $1.1 / $4.4
};

/// 查内置参考表；命中返回 (输入价, 输出价, 发布年月)，否则 null。
///
/// 先精确匹配，再按「去掉厂商前缀」匹配一次——用户可能从别处复制到
/// 不带前缀的短名（`GLM-5.3` vs `zai-org/GLM-5.3`）。
(double, double, int)? _lookupReference(String id) {
  final hit = kModelReference[id];
  if (hit != null) return hit;
  final slash = id.lastIndexOf('/');
  if (slash >= 0 && slash + 1 < id.length) {
    return kModelReference[id.substring(slash + 1)];
  }
  return null;
}

/// 把参考表里的 `yyyyMM`（如 202608）折成 Unix 秒，只用于排序。
///
/// 刻意只取到「月」：官方定价页给的就是发布月，编造具体日期比模糊更坏。
int _yyyymmToEpoch(int yyyymm) {
  final y = yyyymm ~/ 100;
  final m = yyyymm % 100;
  if (y < 1970 || m < 1 || m > 12) return 0;
  return DateTime.utc(y, m, 1).millisecondsSinceEpoch ~/ 1000;
}

int? _createdFrom(Map item) {
  int? norm(int n) {
    if (n <= 0) return null; // 0 / 负数都是"没给"，不是 1970 年
    return n > 1e12 ? (n ~/ 1000) : n; // 兼容毫秒时间戳
  }

  for (final k in const ['created', 'created_at', 'release_date']) {
    final v = item[k];
    if (v is int) return norm(v);
    if (v is String) {
      final n = int.tryParse(v);
      if (n != null) return norm(n);
      final dt = DateTime.tryParse(v);
      if (dt != null) return dt.millisecondsSinceEpoch ~/ 1000;
    }
  }
  return null;
}

double? _toDouble(dynamic v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

String _brief(String s) => s.length > 160 ? '${s.substring(0, 160)}…' : s;

/// 拉取模型列表的失败原因（与 ImageApiException 分开，便于界面区分）。
class ModelListException implements Exception {
  final String message;
  const ModelListException(this.message);
  @override
  String toString() => message;
}
