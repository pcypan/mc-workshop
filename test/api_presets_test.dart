// 阶段3：OpenAI 兼容供应商预设测试。
import 'package:mc_localizer_flutter/core/api_presets.dart';
import 'package:test/test.dart';

void main() {
  test('内置预设包含 DeepSeek/Kimi/智谱/通义/硅基流动/OpenAI', () {
    final ids = kApiPresets.map((p) => p.id).toSet();
    expect(ids, containsAll(['deepseek', 'kimi', 'glm', 'qwen', 'siliconflow', 'openai']));
  });

  test('各家 baseUrl 协议与关键路径正确', () {
    final byId = {for (final p in kApiPresets) p.id: p};
    expect(byId['deepseek']!.baseUrl, 'https://api.deepseek.com/v1');
    expect(byId['kimi']!.baseUrl, contains('moonshot'));
    expect(byId['glm']!.baseUrl, endsWith('/api/paas/v4'),
        reason: '智谱路径是 /api/paas/v4 不是 /v1');
    expect(byId['qwen']!.baseUrl, contains('compatible-mode'));
    expect(byId['siliconflow']!.baseUrl, contains('siliconflow'));
    for (final p in kApiPresets) {
      expect(p.baseUrl, startsWith('https://'));
      expect(p.model, isNotEmpty);
      expect(p.label, isNotEmpty);
    }
  });

  test('预设反推：从地址/模型识别各家，未知回退 custom', () {
    expect(presetIdFromUrlAndModel('https://api.deepseek.com/v1', 'deepseek-chat'), 'deepseek');
    expect(presetIdFromUrlAndModel('https://api.moonshot.cn/v1', 'kimi-k2'), 'kimi');
    expect(presetIdFromUrlAndModel('https://open.bigmodel.cn/api/paas/v4', 'glm-4'), 'glm');
    expect(presetIdFromUrlAndModel('https://dashscope.aliyuncs.com/compatible-mode/v1', 'qwen-plus'), 'qwen');
    expect(presetIdFromUrlAndModel('https://api.siliconflow.cn/v1', 'Qwen/Qwen2.5-7B-Instruct'), 'siliconflow');
    expect(presetIdFromUrlAndModel('https://api.openai.com/v1', 'gpt-4o-mini'), 'openai');
    expect(presetIdFromUrlAndModel('https://my.proxy.local/v1', 'weird-model'), 'custom');
    expect(presetIdFromUrlAndModel('', ''), 'deepseek', reason: '空配置默认 DeepSeek');
  });

  test('presetById 命中与未命中', () {
    expect(presetById('glm')!.label, contains('智谱'));
    expect(presetById('does-not-exist'), isNull);
  });

  test('切换预设即得到完整地址与模型（UI 依赖此行为）', () {
    for (final id in ['kimi', 'glm', 'qwen', 'siliconflow']) {
      final p = presetById(id)!;
      expect(p.baseUrl, isNotEmpty);
      expect(p.model, isNotEmpty);
      expect(presetIdFromUrlAndModel(p.baseUrl, p.model), id,
          reason: '$id 预设填入后应能被反推回自身');
    }
  });
}
