/// OpenAI 兼容接口的供应商预设。
///
/// 这些供应商都走同一个 /chat/completions 协议，只是 baseUrl + 默认模型不同。
/// 模型名会随厂商更新，用户可在界面上自行修改；这里只给一个开箱可用的通用值。
library;

class ApiPreset {
  final String id;
  final String label;
  final String baseUrl;
  final String model;
  final String note;

  const ApiPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.model,
    this.note = '',
  });
}

/// 所有内置预设（deepseek/openai 保持原有 id，向后兼容）。
const List<ApiPreset> kApiPresets = [
  ApiPreset(
    id: 'deepseek',
    label: 'DeepSeek（推荐）',
    baseUrl: 'https://api.deepseek.com/v1',
    // 官方已停用 deepseek-chat / deepseek-reasoner（2026-07），现用 deepseek-flash（V4.1 Flash）。
    model: 'deepseek-flash',
  ),
  ApiPreset(
    id: 'kimi',
    label: 'Kimi / 月之暗面',
    baseUrl: 'https://api.moonshot.cn/v1',
    model: 'moonshot-v1-8k',
    note: '国际版 Key 请改用 https://api.moonshot.ai/v1',
  ),
  ApiPreset(
    id: 'glm',
    label: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    model: 'glm-4-flash',
    note: '注意路径是 /api/paas/v4，不是 /v1',
  ),
  ApiPreset(
    id: 'qwen',
    label: '通义千问（百炼）',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen-plus',
  ),
  ApiPreset(
    id: 'siliconflow',
    label: '硅基流动',
    baseUrl: 'https://api.siliconflow.cn/v1',
    model: 'Qwen/Qwen2.5-7B-Instruct',
  ),
  ApiPreset(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    model: 'gpt-4o-mini',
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
