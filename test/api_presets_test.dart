// 阶段3：OpenAI 兼容供应商预设测试。
import 'package:mc_localizer_flutter/core/api_presets.dart';
import 'package:test/test.dart';

void main() {
  test('内置预设包含 DeepSeek/Kimi/智谱/通义/硅基/魔搭/OpenAI', () {
    final ids = kApiPresets.map((p) => p.id).toSet();
    expect(ids, containsAll([
      'deepseek', 'kimi', 'glm', 'qwen', 'siliconflow', 'modelscope', 'openai'
    ]));
  });

  test('各家 baseUrl 协议与关键路径正确', () {
    final byId = {for (final p in kApiPresets) p.id: p};
    expect(byId['deepseek']!.baseUrl, 'https://api.deepseek.com/v1');
    expect(byId['kimi']!.baseUrl, contains('moonshot'));
    expect(byId['glm']!.baseUrl, endsWith('/api/paas/v4'),
        reason: '智谱路径是 /api/paas/v4 不是 /v1');
    expect(byId['qwen']!.baseUrl, contains('compatible-mode'));
    expect(byId['siliconflow']!.baseUrl, contains('siliconflow'));
    expect(byId['modelscope']!.baseUrl, contains('modelscope.cn'));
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
    expect(presetIdFromUrlAndModel('https://api-inference.modelscope.cn/v1', 'Qwen/Qwen4-35B-A3B'), 'modelscope');
    expect(presetIdFromUrlAndModel('https://api.openai.com/v1', 'gpt-6.2-sol'), 'openai');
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
      final r = modelChoicesFor('openai', 'gpt-4o-mini');
      expect(r.models, contains('gpt-4o-mini'));
      expect(r.models.first, 'gpt-6.2-sol', reason: '清单顺序不应因当前值而变');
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

    test('智谱 Flash 系标免费，且只在智谱下标注；魔搭不标免费（每日额度非 ¥0）', () {
      final glm = presetById('glm')!;
      for (final id in const ['glm-4.7-flash', 'glm-4-flash-250414']) {
        expect(glm.models, contains(id));
        expect(presetModelLabel('glm', id), '$id（免费）');
        expect(presetModelLabel('openai', id), id,
            reason: '别家服务商不能蹭智谱的免费标记');
      }
      // glm-4-flash 短名已下线，不在清单里。
      expect(glm.models, isNot(contains('glm-4-flash')));
      // 魔搭是每日次数免费，语义不同于 ¥0 定价，不在下拉标「免费」。
      for (final id in presetById('modelscope')!.models) {
        expect(presetModelLabel('modelscope', id), id);
      }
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

    test('每个预设的下拉模型都必须有价格兜底（历史保留型号除外）', () {
      // 防的是「清单里写 Step-3.5-Flash、价表里录 Step-5-Preview」这类手误：
      // 少一条就只影响价格标注，肉眼很难发现，但用户下拉看到的是空价。
      //
      // 例外：moonshot-v1-* 是月之暗面第一代按上下文长度定价的老型号，
      // 官方已停售、不再维护报价，清单里保留只为兼容老配置。
      const noPriceAllowed = {
        'moonshot-v1-8k',
        'moonshot-v1-32k',
        'moonshot-v1-128k',
      };
      for (final p in kApiPresets) {
        for (final m in p.models) {
          if (noPriceAllowed.contains(m)) continue;
          expect(
            kModelReference.containsKey(m),
            isTrue,
            reason: '供应商 ${p.id} 的型号 $m 没有价格兜底，'
                '刷新列表后该行会没有价格/免费标注',
          );
        }
      }
    });

    test('参考价表里的魔搭条目与官方下拉清单对得上', () {
      // 只看新增的魔搭：它是这轮唯一一个新供应商，最容易出现「清单写了
      // Step-3.5-Flash、价表录成 Step-5-Preview」这种复制手误。
      // 全表不做孤儿检查——参考价表本来就含上百条历史/硅基全量型号，
      // 不只为下拉服务。
      final scope = presetById('modelscope')!.models;
      for (final id in scope) {
        expect(kModelReference.containsKey(id), isTrue,
            reason: '魔搭型号 $id 缺价格兜底');
      }
      // 反向：stepfun 是这轮唯一新录、且只属于魔搭的前缀，清单外不应有残留。
      // （LongCat/GLM 等前缀同时存在于硅基清单，不能按前缀反查。）
      final extra = kModelReference.keys
          .where((id) =>
              id.startsWith('stepfun-ai/') &&
              kModelReference[id]!.$3 >= 202601 &&
              !scope.contains(id))
          .toList();
      expect(extra, isEmpty, reason: '魔搭价表里有清单外的残留条目：$extra');
    });
  });
}
