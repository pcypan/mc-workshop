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

  group('模型清单（下拉选择）', () {
    test('每个预设都有非空模型清单，model 取第一项', () {
      for (final p in kApiPresets) {
        expect(p.models, isNotEmpty, reason: '${p.id} 必须有可选模型');
        expect(p.model, p.models.first);
        for (final m in p.models) {
          expect(m.trim(), isNotEmpty, reason: '${p.id} 清单里不应有空模型名');
        }
        expect(p.models.toSet().length, p.models.length,
            reason: '${p.id} 清单不应有重复型号');
      }
    });

    test('DeepSeek 默认是 deepseek-flash，且清单不含已停用的 chat/reasoner 作首选', () {
      final p = presetById('deepseek')!;
      expect(p.model, 'deepseek-flash');
    });

    test('modelChoicesFor：当前型号在清单内 → 原样返回，不标 custom', () {
      final r = modelChoicesFor('openai', 'gpt-4o');
      expect(r.models, contains('gpt-4o'));
      expect(r.models.first, 'gpt-4o-mini', reason: '清单顺序不应因当前值而变');
      expect(r.includesCustom, isFalse);
    });

    test('modelChoicesFor：当前型号不在清单内 → 插到最前并标 custom', () {
      final r = modelChoicesFor('openai', 'gpt-5-preview');
      expect(r.includesCustom, isTrue);
      expect(r.models.first, 'gpt-5-preview',
          reason: '不在清单的值要排最前，否则 Dropdown 的 initialValue 会断言失败');
      expect(r.models, contains('gpt-4o-mini'));
    });

    test('modelChoicesFor：custom 预设 → 只保留当前型号', () {
      final r = modelChoicesFor('custom', 'my-model');
      expect(r.models, ['my-model']);
      expect(r.includesCustom, isTrue);

      final empty = modelChoicesFor('custom', '');
      expect(empty.models, isEmpty);
    });

    test('modelChoicesFor：空当前值不污染清单', () {
      final r = modelChoicesFor('glm', '   ');
      expect(r.includesCustom, isFalse);
      expect(r.models, presetById('glm')!.models);
    });

    test('硅基流动预设包含官方免费 chat 模型，且只在硅基下标注免费', () {
      final p = presetById('siliconflow')!;
      expect(p.models, containsAll(kSiliconFlowFreeChatModels));
      for (final id in kSiliconFlowFreeChatModels) {
        expect(presetModelLabel('siliconflow', id), '$id（免费）');
        expect(presetModelLabel('openai', id), id,
            reason: '别家服务商不能蹭硅基的免费标记');
      }
      expect(
        presetModelLabel('siliconflow', 'deepseek-ai/DeepSeek-V4.1-Flash'),
        'deepseek-ai/DeepSeek-V4.1-Flash',
        reason: '付费模型不能被标成免费',
      );
    });

    test('内置参考表把硅基免费模型记成 ¥0，刷新列表会显示「免费」', () {
      for (final id in kSiliconFlowFreeChatModels) {
        final ref = kModelReference[id];
        expect(ref, isNotNull, reason: '$id 应在参考表里，否则刷新后没有价格标注');
        expect(ref!.$1, 0.0, reason: '$id 输入价应为 0');
        expect(ref.$2, 0.0, reason: '$id 输出价应为 0');
      }
      expect(
        RemoteModel(id: 'Qwen/Qwen3-8B', inputPricePerM: 0, outputPricePerM: 0)
            .priceLabel,
        '免费',
      );
    });
  });
}
