/// 多供应商图像生成服务（文生图 / 图生图）。
///
/// 统一入参 [ImageApiConfig] + 文本提示词（+ 可选参考图），统一出参 PNG 字节。
/// 支持四家：硅基流动、智谱 GLM、通义万相（百炼）、OpenAI。
/// HTTP 客户端走 [newHttpClient]，测试可注入 MockClient，无需真实联网。
///
/// 各供应商差异：
/// - 硅基流动 / 智谱：同步接口，响应里是图片 URL（临时，需立刻下载）。
/// - 通义万相：异步任务制，先拿 task_id 再轮询，响应在 output.results[].image_url。
/// - OpenAI：同步，gpt-image-1 默认返回 b64_json。
/// 图生图：硅基流动用 image=base64 data URI；OpenAI 用 /images/edits multipart；
/// 通义万相用 wanx2.1-i2i-turbo + image_url；智谱 CogView 不支持编辑，给出提示。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'http_client.dart' show newHttpClient;

/// 图像 API 供应商预设。id 稳定持久化，模型名用户可覆盖。
class ImageApiPreset {
  final String id;
  final String label;
  final String baseUrl;
  final String t2iModel;
  final String i2iModel;
  final String note;

  const ImageApiPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.t2iModel,
    required this.i2iModel,
    this.note = '',
  });
}

const List<ImageApiPreset> kImageApiPresets = [
  ImageApiPreset(
    id: 'siliconflow',
    label: '硅基流动（推荐）',
    baseUrl: 'https://api.siliconflow.cn/v1',
    t2iModel: 'Kwai-Kolors/Kolors',
    i2iModel: 'Qwen/Qwen-Image-Edit-2509',
    note: '国内直连快，图生图用 Qwen-Image-Edit。生成图 URL 仅 1 小时有效，服务会立即下载。',
  ),
  ImageApiPreset(
    id: 'zhipu',
    label: '智谱 GLM（CogView 免费）',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    t2iModel: 'cogview-3-flash',
    i2iModel: '',
    note: 'cogview-3-flash 免费；CogView 不支持图生图，图生图请切换硅基流动。',
  ),
  ImageApiPreset(
    id: 'dashscope',
    label: '通义万相（阿里百炼）',
    baseUrl: 'https://dashscope.aliyuncs.com/api/v1',
    t2iModel: 'wanx2.1-t2i-turbo',
    i2iModel: 'wanx2.1-i2i-turbo',
    note: '异步任务制，出图稍慢；图生图参考图会以内联 base64 提交。',
  ),
  ImageApiPreset(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    t2iModel: 'gpt-image-1',
    i2iModel: 'gpt-image-1',
    note: '需可访问 OpenAI；gpt-image-1 返回 base64，无需二次下载。',
  ),
  ImageApiPreset(
    id: 'deepseek',
    label: 'DeepSeek（官方）',
    baseUrl: 'https://api.deepseek.com',
    t2iModel: '',
    i2iModel: '',
    note: 'DeepSeek 只提供文本模型（扩写性价比首选 deepseek-flash 在这家），不提供生图；备用生图请切到硅基流动等有图像接口的服务商。',
  ),
];

ImageApiPreset? imagePresetById(String id) {
  for (final p in kImageApiPresets) {
    if (p.id == id) return p;
  }
  return null;
}

/// 生图模型选项（生成模型下拉列表用）：模型 id + 展示名 + 说明。
class T2iModelOption {
  const T2iModelOption(this.model, this.label, this.note);

  final String model;
  final String label;
  final String note;
}

/// 按服务商列出的文生图模型，第一个是默认推荐。
///
/// 重要：没有专门画「Minecraft 像素皮肤」的文生图模型。皮肤像素硬边主要靠
/// 内置技能 v4 的提示词 + 本地像素化（降采样+量化）实现；这里按「指令遵循强、
/// 能干净画出平涂色块角色、国内可用」排序，避免选到只会出写实照片的模型。
const Map<String, List<T2iModelOption>> kT2iModelOptions = {
  'siliconflow': [
    T2iModelOption(
      'Kwai-Kolors/Kolors',
      'Kolors（推荐）',
      '快手可图，对「平涂角色/像素风/色块」指令遵循好，支持负面词；国内直连',
    ),
    T2iModelOption(
      'Qwen/Qwen-Image',
      'Qwen-Image',
      '通义文生图，构图与文字指令理解更强；按量计费（约 0.3 元/张）',
    ),
    T2iModelOption(
      'black-forest-labs/FLUX.1-schnell',
      'FLUX.1-schnell',
      '出图快，细节好，但偏写实；需配合负面词压制渐变',
    ),
    T2iModelOption(
      'black-forest-labs/FLUX.1-dev',
      'FLUX.1-dev',
      'FLUX 高质量版，细节与构图更强；速度慢、偏写实，适合兜底精修',
    ),
    T2iModelOption(
      'Kwai-Kolors/Kolors-Vdag',
      'Kolors-Vdag',
      '可图增强版，对平涂角色和文字指令遵循更好；国内直连',
    ),
  ],
  'zhipu': [
    T2iModelOption(
      'cogview-3-flash',
      'CogView-3-Flash（推荐）',
      '免费、国内直连，卡通/平涂角色表现稳定；皮肤生成器首选',
    ),
    T2iModelOption(
      'cogview-4',
      'CogView-4',
      '智谱新一代，指令遵循更强；按量计费',
    ),
    T2iModelOption(
      'cogview-4-flash',
      'CogView-4-Flash',
      'CogView-4 快模型，卡通/平涂角色稳定、成本低',
    ),
  ],
  'dashscope': [
    T2iModelOption(
      'wanx2.1-t2i-turbo',
      '万相 2.1 Turbo（推荐）',
      '通义万相，_async 任务制，卡通/插画风稳定，出图快',
    ),
    T2iModelOption(
      'wanx2.1-t2i-plus',
      '万相 2.1 Plus',
      '画质更好，细节更丰富；按量计费',
    ),
    T2iModelOption(
      'wanx3.0-t2i-turbo',
      '万相 3.0 Turbo',
      '新一代快模型，平涂/插画风更稳；异步任务制',
    ),
  ],
  'openai': [
    T2iModelOption(
      'gpt-image-1',
      'gpt-image-1（推荐）',
      '指令遵循最强，能稳定画平涂像素角色；需可访问 OpenAI',
    ),
    T2iModelOption(
      'gpt-image-2',
      'gpt-image-2',
      '新一代出图，指令遵循更强；返回 base64',
    ),
    T2iModelOption(
      'dall-e-3',
      'DALL·E 3',
      '构图理解好，但偏插画写实；需配合负面词',
    ),
    T2iModelOption(
      'gpt-image-1-mini',
      'gpt-image-1-mini',
      'gpt-image-1 低成本版，适合批量试色；需可访问 OpenAI',
    ),
  ],
};

/// 某供应商的默认推荐生图模型；未知供应商回退到硅基 Kolors。
String defaultT2iModelFor(String provider) {
  final list = kT2iModelOptions[provider];
  if (list != null && list.isNotEmpty) return list.first.model;
  return kImageApiPresets.first.t2iModel;
}

/// 图像 API 运行时配置（不含敏感 Key 之外的东西；Key 由凭据库注入）。
class ImageApiConfig {
  final String provider;
  final String baseUrl;
  final String t2iModel;
  final String i2iModel;
  final String apiKey;

  const ImageApiConfig({
    required this.provider,
    required this.baseUrl,
    required this.t2iModel,
    required this.i2iModel,
    required this.apiKey,
  });

  ImageApiConfig copyWith({
    String? provider,
    String? baseUrl,
    String? t2iModel,
    String? i2iModel,
    String? apiKey,
  }) =>
      ImageApiConfig(
        provider: provider ?? this.provider,
        baseUrl: baseUrl ?? this.baseUrl,
        t2iModel: t2iModel ?? this.t2iModel,
        i2iModel: i2iModel ?? this.i2iModel,
        apiKey: apiKey ?? this.apiKey,
      );

  bool get configured =>
      apiKey.trim().isNotEmpty && baseUrl.trim().isNotEmpty;

  ImageApiPreset? get preset => imagePresetById(provider);

  /// 应用预设但保留用户已填的 Key。
  ImageApiConfig applyPreset(String id) {
    final p = imagePresetById(id);
    if (p == null) return this;
    return copyWith(
      provider: id,
      baseUrl: p.baseUrl,
      t2iModel: p.t2iModel,
      i2iModel: p.i2iModel,
    );
  }

  Map<String, dynamic> toJson() => {
        'provider': provider,
        'baseUrl': baseUrl,
        't2iModel': t2iModel,
        'i2iModel': i2iModel,
      };

  factory ImageApiConfig.fromJson(Map<String, dynamic> d, String apiKey) {
    final id = d['provider'] is String ? d['provider'] as String : 'siliconflow';
    final preset = imagePresetById(id);
    String str(String key, String def) =>
        d[key] is String && (d[key] as String).trim().isNotEmpty
            ? d[key] as String
            : def;
    return ImageApiConfig(
      provider: preset != null ? id : (id.isEmpty ? 'custom' : id),
      baseUrl: str('baseUrl', preset?.baseUrl ?? ''),
      t2iModel: str('t2iModel', preset?.t2iModel ?? ''),
      i2iModel: str('i2iModel', preset?.i2iModel ?? ''),
      apiKey: apiKey,
    );
  }
}

/// 图像生成异常，带用户可读消息。
class ImageApiException implements Exception {
  final String message;
  const ImageApiException(this.message);

  @override
  String toString() => message;
}

/// 统一图像生成客户端。
class ImageApiClient {
  ImageApiClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 180),
    this.pollInterval = const Duration(seconds: 2),
    this.maxPolls = 40,
  }) : _client = client ?? newHttpClient();

  final http.Client _client;
  final Duration timeout;
  final Duration pollInterval;
  final int maxPolls;

  /// 文生图：返回 PNG 字节。
  Future<Uint8List> textToImage(
    ImageApiConfig cfg,
    String prompt, {
    String negativePrompt = '',
  }) async {
    _validate(cfg, prompt);
    final base = cfg.baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    switch (cfg.provider) {
      case 'dashscope':
        return _dashscopeGenerate(cfg, base, prompt, isEdit: false, source: null);
      case 'openai':
        return _openAiGenerate(cfg, base, prompt);
      case 'zhipu':
        return _zhipuGenerate(cfg, base, prompt);
      default:
        return _openAiStyleGenerate(
          cfg,
          base,
          prompt,
          negativePrompt: negativePrompt,
        );
    }
  }

  /// 图生图：返回 PNG 字节。
  Future<Uint8List> imageToImage(
    ImageApiConfig cfg,
    String prompt,
    Uint8List source, {
    String negativePrompt = '',
  }) async {
    _validate(cfg, prompt);
    if (cfg.provider == 'zhipu') {
      // 智谱的 CogView 只有文生图接口，没有 /images/edits。
      // 这里不能只说「暂不支持」，要给出**具体怎么改**，否则用户会以为是
      // Key 或网络问题，去反复重填 Key（实测日志里就是这样循环的）。
      throw const ImageApiException(
        '智谱 CogView 不支持图生图（没有 images/edits 接口）。'
        '请到「图像接口设置」把供应商切换为「硅基流动」，'
        '图生图模型填 Qwen/Qwen-Image-Edit-2509；或者直接用文生图。',
      );
    }
    final base = cfg.baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    switch (cfg.provider) {
      case 'dashscope':
        return _dashscopeGenerate(cfg, base, prompt,
            isEdit: true, source: source);
      case 'openai':
        return _openAiEdit(cfg, base, prompt, source);
      default:
        return _openAiStyleGenerate(
          cfg,
          base,
          prompt,
          negativePrompt: negativePrompt,
          source: source,
        );
    }
  }

  void _validate(ImageApiConfig cfg, String prompt) {
    if (!cfg.configured) {
      throw const ImageApiException('图像 API 未配置：请在皮肤生成器设置里填 API Key 和接口地址。');
    }
    if (prompt.trim().isEmpty) {
      throw const ImageApiException('提示词不能为空。');
    }
  }

  Map<String, String> _headers(ImageApiConfig cfg) => {
        'Authorization': 'Bearer ${cfg.apiKey.trim()}',
        'Content-Type': 'application/json',
      };

  /// 硅基流动 / 自定义 OpenAI 兼容接口（images/generations）。
  Future<Uint8List> _openAiStyleGenerate(
    ImageApiConfig cfg,
    String base,
    String prompt, {
    String negativePrompt = '',
    Uint8List? source,
  }) async {
    final isEdit = source != null;
    final model = isEdit
        ? (cfg.i2iModel.trim().isEmpty ? cfg.t2iModel : cfg.i2iModel.trim())
        : cfg.t2iModel;
    final body = <String, dynamic>{
      'model': model,
      'prompt': prompt,
      'image_size': '1024x1024',
    };
    if (negativePrompt.trim().isNotEmpty &&
        !model.contains('Qwen-Image-Edit')) {
      body['negative_prompt'] = negativePrompt;
    }
    if (isEdit) {
      // 硅基流动 image 字段接受 base64 data URI 或 URL。
      body['image'] =
          'data:image/png;base64,${base64Encode(source)}';
    }
    final resp = await _postJson(
      '$base/images/generations',
      _headers(cfg),
      body,
    );
    final map = _jsonMap(resp.body);
    _throwIfApiError(map);
    final url = _pickUrl(map);
    if (url == null) {
      // 少数兼容实现直接返回 b64。
      final b64 = _pickB64(map);
      if (b64 != null) return _decodeBase64Image(b64);
      throw ImageApiException('接口未返回图片地址：$resp.body');
    }
    return _download(url);
  }

  /// 智谱 CogView（images/generations，响应 data[].url）。
  Future<Uint8List> _zhipuGenerate(
    ImageApiConfig cfg,
    String base,
    String prompt,
  ) async {
    final body = <String, dynamic>{
      'model': cfg.t2iModel,
      'prompt': prompt,
      'n': 1,
      'size': '1024x1024',
    };
    final resp = await _postJson(
      '$base/images/generations',
      _headers(cfg),
      body,
    );
    final map = _jsonMap(resp.body);
    _throwIfApiError(map);
    final url = _pickUrl(map);
    if (url == null) {
      final b64 = _pickB64(map);
      if (b64 != null) return _decodeBase64Image(b64);
      throw ImageApiException('智谱接口未返回图片地址：$resp.body');
    }
    return _download(url);
  }

  /// OpenAI images/generations（gpt-image-1 默认返回 b64_json）。
  Future<Uint8List> _openAiGenerate(
    ImageApiConfig cfg,
    String base,
    String prompt,
  ) async {
    final body = <String, dynamic>{
      'model': cfg.t2iModel,
      'prompt': prompt,
      'n': 1,
      'size': '1024x1024',
    };
    final resp = await _postJson(
      '$base/images/generations',
      _headers(cfg),
      body,
    );
    return _extractOpenAiImage(resp.body);
  }

  /// OpenAI images/edits（multipart，参考图作为 file）。
  Future<Uint8List> _openAiEdit(
    ImageApiConfig cfg,
    String base,
    String prompt,
    Uint8List source,
  ) async {
    final req = http.MultipartRequest(
      'POST',
      Uri.parse('$base/images/edits'),
    );
    req.headers['Authorization'] = 'Bearer ${cfg.apiKey.trim()}';
    req.fields['model'] = cfg.i2iModel.trim().isEmpty
        ? cfg.t2iModel
        : cfg.i2iModel.trim();
    req.fields['prompt'] = prompt;
    req.fields['n'] = '1';
    req.fields['size'] = '1024x1024';
    req.files.add(
      http.MultipartFile.fromBytes(
        'image',
        source,
        filename: 'reference.png',
      ),
    );
    final streamed = await req.send().timeout(timeout);
    final resp = await http.Response.fromStream(streamed);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImageApiException(
        'OpenAI 图生图失败（${resp.statusCode}）：${_errorText(resp.body)}',
      );
    }
    return _extractOpenAiImage(resp.body);
  }

  /// 通义万相（百炼）：异步任务 + 轮询。文生图 / 图生图共用。
  Future<Uint8List> _dashscopeGenerate(
    ImageApiConfig cfg,
    String base,
    String prompt, {
    required bool isEdit,
    Uint8List? source,
  }) async {
    final model = isEdit ? cfg.i2iModel : cfg.t2iModel;
    if (model.trim().isEmpty) {
      throw const ImageApiException('未配置通义万相图生图模型。');
    }
    final input = <String, dynamic>{'prompt': prompt};
    if (isEdit && source != null) {
      input['image_url'] =
          'data:image/png;base64,${base64Encode(source)}';
    }
    final body = <String, dynamic>{
      'model': model,
      'input': input,
      'parameters': {'size': '1024x1024', 'n': 1},
    };
    final headers = _headers(cfg);
    headers['X-DashScope-Async'] = 'enable';
    final resp = await _postJson(
      '$base/services/aigc/image-generation/generation',
      headers,
      body,
    );
    final map = _jsonMap(resp.body);
    _throwIfApiError(map);
    final output = map['output'];
    final taskId = output is Map ? output['task_id'] : null;
    if (taskId is! String || taskId.isEmpty) {
      throw ImageApiException('通义万相未返回 task_id：$resp.body');
    }

    for (var i = 0; i < maxPolls; i++) {
      await Future<void>.delayed(pollInterval);
      final poll = await _client
          .get(
            Uri.parse('$base/tasks/$taskId'),
            headers: {'Authorization': 'Bearer ${cfg.apiKey.trim()}'},
          )
          .timeout(timeout);
      final pm = _jsonMap(poll.body);
      _throwIfApiError(pm);
      final po = pm['output'];
      if (po is Map) {
        final status = po['task_status'];
        if (status == 'SUCCEEDED') {
          final results = po['results'];
          if (results is List) {
            for (final r in results) {
              final url = r is Map ? r['image_url'] : null;
              if (url is String && url.isNotEmpty) return _download(url);
            }
          }
          throw ImageApiException('通义万相任务完成但无图片：$poll.body');
        }
        if (status == 'FAILED' || status == 'CANCELLED') {
          throw ImageApiException('通义万相任务失败：$poll.body');
        }
      }
    }
    throw const ImageApiException('通义万相出图超时，请稍后重试。');
  }

  Future<http.Response> _postJson(
    String url,
    Map<String, String> headers,
    Map<String, dynamic> body,
  ) async {
    final resp = await _client
        .post(
          Uri.parse(url),
          headers: headers,
          body: jsonEncode(body),
        )
        .timeout(timeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      // 401/403 的原始报文（「令牌已过期」「invalid api key」）对用户没有
      // 可操作信息，光看只会反复去重填 Key。这里补一句「该去改哪里」。
      final detail = _errorText(resp.body);
      final hint = switch (resp.statusCode) {
        401 || 403 => '（鉴权失败：请检查「图像接口设置」里的 API Key，'
            '确认它的归属与当前供应商一致）',
        404 => '（地址或模型名不对：请确认接口地址路径与模型名属于同一家供应商）',
        429 => '（触发限流：稍后再试，或降低并发）',
        _ => '',
      };
      throw ImageApiException(
        '图像接口失败（${resp.statusCode}）：$detail$hint',
      );
    }
    return resp;
  }

  Future<Uint8List> _download(String url) async {
    final resp = await _client.get(Uri.parse(url)).timeout(timeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw ImageApiException('下载生成图片失败（${resp.statusCode}）');
    }
    final bytes = resp.bodyBytes;
    if (bytes.length < 24 ||
        bytes[0] != 0x89 ||
        bytes[1] != 0x50 ||
        bytes[2] != 0x4E ||
        bytes[3] != 0x47) {
      throw const ImageApiException('接口返回的不是有效 PNG 图片。');
    }
    return Uint8List.fromList(bytes);
  }

  Future<Uint8List> _extractOpenAiImage(String body) async {
    final map = _jsonMap(body);
    _throwIfApiError(map);
    final data = map['data'];
    if (data is! List || data.isEmpty) {
      throw ImageApiException('OpenAI 接口未返回图片：$body');
    }
    final first = data.first;
    if (first is Map) {
      final b64 = first['b64_json'];
      if (b64 is String && b64.isNotEmpty) return _decodeBase64Image(b64);
      final url = first['url'];
      if (url is String && url.isNotEmpty) return _download(url);
    }
    throw ImageApiException('OpenAI 图片字段无法识别：$body');
  }

  Uint8List _decodeBase64Image(String b64) {
    try {
      final bytes = base64Decode(b64);
      if (bytes.length < 24 || bytes[0] != 0x89 || bytes[1] != 0x50) {
        throw const ImageApiException('接口返回的 base64 不是有效 PNG。');
      }
      return Uint8List.fromList(bytes);
    } on FormatException {
      throw const ImageApiException('接口返回的 base64 解码失败。');
    }
  }

  Map<String, dynamic> _jsonMap(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
      throw ImageApiException('接口响应不是 JSON 对象：$body');
    } on FormatException {
      throw ImageApiException('接口响应不是合法 JSON：$body');
    }
  }

  void _throwIfApiError(Map<String, dynamic> map) {
    final error = map['error'];
    if (error != null) {
      final msg = error is Map
          ? (error['message'] ?? error.toString())
          : error.toString();
      throw ImageApiException('接口错误：${diagnoseApiError(msg.toString())}');
    }
    final code = map['code'];
    final message = map['message'];
    if (code != null && message != null && code != 200) {
      throw ImageApiException(
        '接口错误（$code）：${diagnoseApiError(message.toString())}',
      );
    }
  }

  String? _pickUrl(Map<String, dynamic> map) {
    for (final key in ['images', 'data', 'results']) {
      final list = map[key];
      if (list is List && list.isNotEmpty) {
        final first = list.first;
        if (first is Map) {
          for (final k in ['url', 'image_url']) {
            final v = first[k];
            if (v is String && v.isNotEmpty) return v;
          }
        }
      }
    }
    final output = map['output'];
    if (output is Map) {
      final results = output['results'];
      if (results is List && results.isNotEmpty) {
        final first = results.first;
        if (first is Map && first['image_url'] is String) {
          return first['image_url'] as String;
        }
      }
    }
    return null;
  }

  String? _pickB64(Map<String, dynamic> map) {
    for (final key in ['images', 'data']) {
      final list = map[key];
      if (list is List && list.isNotEmpty) {
        final first = list.first;
        if (first is Map && first['b64_json'] is String) {
          return first['b64_json'] as String;
        }
      }
    }
    return null;
  }

  String _errorText(String body) {
    try {
      final m = jsonDecode(body);
      if (m is Map) {
        final e = m['error'];
        if (e is Map && e['message'] is String) return e['message'] as String;
        if (m['message'] is String) return m['message'] as String;
      }
    } catch (_) {}
    return body.length > 200 ? body.substring(0, 200) : body;
  }
}

/// 把接口原始错误翻译成「用户该做什么」。
///
/// 各家报错措辞不统一，但语义只有几类。实测最容易踩的是两种：
/// ① Key 有效但**不属于这个供应商**（拿智谱的 Key 去调硅基流动，或反过来），
///    两家都回 401，报文一个是中文「令牌已过期或验证不正确」、一个是英文
///    「invalid api key」，用户根本分不清是自己填错了还是 Key 过期了。
/// ② 模型名与供应商不匹配（例如把 Qwen 的模型名填到智谱地址下），
///    常表现为 400/404「model not found」，但被笼统报成「接口错误」。
///
/// 这里做的是**纯字符串归因**，不改异常类型，也不吞原始报文。
String diagnoseApiError(String raw) {
  final s = raw.toLowerCase();
  // 鉴权类
  if (s.contains('401') ||
      s.contains('unauthorized') ||
      s.contains('invalid api key') ||
      s.contains('api key') && s.contains('invalid') ||
      s.contains('令牌') ||
      s.contains('验证不正确') ||
      s.contains('authentication')) {
    return '$raw —— 这是鉴权失败。请检查「图像接口设置」里的 API Key：'
        '它必须是**当前所选供应商**签发的 Key（拿 A 家的 Key 去调 B 家一律 401），'
        '且未过期、未欠费。';
  }
  // 模型不存在 / 无权使用
  if (s.contains('model') &&
      (s.contains('not found') ||
          s.contains('does not exist') ||
          s.contains('invalid') ||
          s.contains('no permission') ||
          s.contains('不支持'))) {
    return '$raw —— 这是模型不可用。请确认模型名属于当前供应商：'
        '智谱只有 cogview 系列（不支持图生图），'
        'Qwen/Qwen-Image-Edit 系列属于硅基流动。';
  }
  // 余额 / 限流
  if (s.contains('insufficient') || s.contains('balance') || s.contains('欠费')) {
    return '$raw —— 账户余额不足，请充值后重试。';
  }
  if (s.contains('rate limit') || s.contains('429') || s.contains('限流')) {
    return '$raw —— 触发限流，请稍后重试或降低并发。';
  }
  return raw;
}
