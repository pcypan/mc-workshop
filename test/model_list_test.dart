/// 模型列表拉取：响应形态、错误归因、**新→旧排序**、价格换算。
///
/// 排序与价格是这一版的重点：只拿名字 + 字母序会让界面第一屏全是旧型号
/// （`google/` `inclusionAI/` 被前缀顶到最前，`Qwen2.5` 排在 `Qwen3` 前），
/// 用户看到的就是「刷新的都是旧模型」。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/api_presets.dart';
import 'package:test/test.dart';

class _Mock extends http.BaseClient {
  _Mock(this.status, this.body);
  final int status;
  final String body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return http.StreamedResponse(
      Stream<Uint8List>.value(Uint8List.fromList(utf8.encode(body))),
      status,
      request: request,
    );
  }
}

Future<List<RemoteModel>> _fetch(int status, String body,
        {String base = 'https://api.deepseek.com/v1',
        String key = 'sk-test'}) =>
    fetchModelList(baseUrl: base, apiKey: key, client: _Mock(status, body));

void main() {
  group('fetchModelList 响应形态', () {
    test('OpenAI 风格 data[].id', () async {
      final list = await _fetch(200, jsonEncode({
        'object': 'list',
        'data': [
          {'id': 'deepseek-flash', 'object': 'model'},
          {'id': 'deepseek-chat', 'object': 'model'},
        ],
      }));
      expect(list.map((m) => m.id), containsAll(['deepseek-chat', 'deepseek-flash']));
    });

    test('models[] 形态（部分中转）', () async {
      final list = await _fetch(200, jsonEncode({
        'models': [
          {'name': 'glm-4-flash'},
          {'model': 'glm-4.6'},
        ],
      }));
      expect(list.map((m) => m.id), containsAll(['glm-4-flash', 'glm-4.6']));
    });

    test('纯字符串数组（无价格无时间，仍能返回）', () async {
      final list = await _fetch(200, jsonEncode(['a-model', 'b-model']));
      expect(list.map((m) => m.id), ['a-model', 'b-model']);
      expect(list.every((m) => !m.hasPrice), isTrue);
    });

    test('去重且保留信息更全的那条', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'x'},
          {'id': 'x', 'created': 1700000000, 'pricing': {'prompt': 0.0000002}},
        ],
      }));
      expect(list, hasLength(1));
      expect(list.first.created, 1700000000);
      expect(list.first.inputPricePerM, isNotNull);
    });
  });

  group('排序：最新在前', () {
    test('有 created 时按时间倒序', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'old-model', 'created': 1600000000},
          {'id': 'new-model', 'created': 1750000000},
          {'id': 'mid-model', 'created': 1700000000},
        ],
      }));
      expect(list.map((m) => m.id), ['new-model', 'mid-model', 'old-model']);
    });

    test('created == 0 视为「没有时间戳」，不能当成 1970 年', () {
      // 硅基流动官方响应示例就是 "created": 0。若当真会把全部模型判成最旧。
      const a = RemoteModel(id: 'x', created: 0);
      expect(a.sortKey(), inferModelRecency('x'));
    });

    test('同一厂商内按版本号倒序：Qwen3.5 在 Qwen2.5 之前', () {
      expect(
        inferModelRecency('Qwen/Qwen3.5-9B'),
        greaterThan(inferModelRecency('Qwen/Qwen2.5-7B-Instruct')),
      );
      expect(
        inferModelRecency('deepseek-ai/DeepSeek-V4-Flash'),
        greaterThan(inferModelRecency('deepseek-ai/DeepSeek-V3')),
      );
    });

    test('同版本内 Pro 与 Flash 视为同期（档位≠新旧）', () {
      // 实测 V4-Pro 与 V4-Flash 同为 2026-04 发布，是并行档位而非新旧关系。
      // 排序只衡量时间先后，所以两者分数应相等。
      expect(
        inferModelRecency('deepseek-ai/DeepSeek-V4-Pro'),
        inferModelRecency('deepseek-ai/DeepSeek-V4-Flash'),
      );
    });

    test('日期迭代后缀表示更晚，可超过同版本其它档', () {
      // V4-Flash 是 2026-04，V4-Flash-0731 是 2026-07 —— 后者确实更新。
      expect(
        inferModelRecency('deepseek-ai/DeepSeek-V4-Flash-0731'),
        greaterThan(inferModelRecency('deepseek-ai/DeepSeek-V4-Flash')),
      );
      expect(
        inferModelRecency('deepseek-ai/DeepSeek-V4-Flash-0731'),
        greaterThan(inferModelRecency('deepseek-ai/DeepSeek-V4-Pro')),
      );
    });

    test('端到端：同厂商内新的排前面', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'Qwen/Qwen2.5-7B-Instruct'},
          {'id': 'Qwen/Qwen3-8B'},
          {'id': 'Qwen/Qwen3.5-9B'},
        ],
      }));
      expect(list.map((m) => m.id).toList(), [
        'Qwen/Qwen3.5-9B',
        'Qwen/Qwen3-8B',
        'Qwen/Qwen2.5-7B-Instruct',
      ]);
    });

    test('跨厂商且查不到时间 → 保持服务端原始顺序，不硬比版本号', () async {
      // 用参考表里没有的假名，才能真正走到"无时间戳"这条兜底路径。
      // Qwen3.5 的 "3.5" 和 V4 的 "4" 尺度不可比，硬比会把 Qwen 顶到前面。
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'vendorx/zz-A-Flash'},
          {'id': 'vendory/zz-B-12B-it'},
          {'id': 'vendorz/zz-C-9B'},
        ],
      }));
      expect(list.map((m) => m.id).toList(), [
        'vendorx/zz-A-Flash',
        'vendory/zz-B-12B-it',
        'vendorz/zz-C-9B',
      ], reason: '跨厂商无真实时间时，尊重服务端返回顺序');
    });

    test('命中参考表时按真实发布月排序（跨厂商也可比）', () async {
      // 这一版排序的真实依据：参考表给了发布月，所以跨厂商也能正确比较。
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'Qwen/Qwen3.5-9B'}, // 202601
          {'id': 'google/gemma-4-12B-it'}, // 202606
          {'id': 'deepseek-ai/DeepSeek-V4-Flash'}, // 202604
        ],
      }));
      expect(list.map((m) => m.id).toList(), [
        'google/gemma-4-12B-it',
        'deepseek-ai/DeepSeek-V4-Flash',
        'Qwen/Qwen3.5-9B',
      ]);
    });

    test('参数量不被误当成版本号', () {
      // gemma-4-12B 的 12B 是参数，版本是 4。
      expect(
        inferModelRecency('google/gemma-4-12B-it'),
        inferModelRecency('google/gemma-4-31B-it'),
      );
    });
  });

  group('内置参考表：接口不给价格/时间时的兜底', () {
    test('硅基流动那条空壳响应也能显示价格', () async {
      // 官方 `/models` 真实返回就是这四个字段，created 还是 0。
      final list = await _fetch(200, jsonEncode({
        'object': 'list',
        'data': [
          {
            'id': 'deepseek-ai/DeepSeek-V4-Flash',
            'object': 'model',
            'created': 0,
            'owned_by': '',
          },
        ],
      }), base: 'https://api.siliconflow.cn/v1');
      final m = list.first;
      expect(m.hasPrice, isTrue, reason: '否则界面只能显示一堆裸名字');
      expect(m.priceLabel, contains('¥'));
    });

    test('接口给的价格优先，不被参考表覆盖', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {
            'id': 'deepseek-ai/DeepSeek-V4-Flash',
            'pricing': {'prompt': 0.000001, 'completion': 0.000002},
          },
        ],
      }));
      // 接口价 1e-6 × 1e6 × 7.1 = 7.1；参考表是 0.92，应取接口的。
      expect(list.first.inputPricePerM, closeTo(7.1, 0.01));
    });

    test('参考表里的发布月参与排序：新模型排前', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'Qwen/Qwen2.5-7B-Instruct'},
          {'id': 'Qwen/Qwen3.5-9B'},
          {'id': 'deepseek-ai/DeepSeek-V4-Flash'},
        ],
      }), base: 'https://api.siliconflow.cn/v1');
      // V4-Flash 是 2026-04，Qwen3.5-9B 是 2026-01，Qwen2.5 是 2024-09。
      expect(list.map((m) => m.id).toList(), [
        'deepseek-ai/DeepSeek-V4-Flash',
        'Qwen/Qwen3.5-9B',
        'Qwen/Qwen2.5-7B-Instruct',
      ]);
    });

    test('查不到参考表也不崩，只是没有价格', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': '某家/未知模型-xyz'},
        ],
      }));
      expect(list.first.hasPrice, isFalse);
      expect(list.first.priceLabel, isEmpty);
    });
  });

  group('价格换算', () {
    test('每 token 单价 ×1e6 ×汇率 → 每百万 token 人民币', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {
            'id': 'priced',
            'pricing': {'prompt': 0.0000002, 'completion': 0.0000006},
          },
        ],
      }));
      final m = list.first;
      // 0.0000002 × 1e6 = 0.2 美元/百万 → ×7.1 = 1.42 元
      expect(m.inputPricePerM, closeTo(1.42, 0.01));
      expect(m.outputPricePerM, closeTo(4.26, 0.01));
      expect(m.priceLabel, contains('输入'));
      expect(m.priceLabel, contains('输出'));
    });

    test('免费模型显式标注「免费」，不显示 ¥0.00', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {
            'id': 'free-one',
            'pricing': {'prompt': 0, 'completion': 0},
          },
        ],
      }));
      expect(list.first.priceLabel, '免费');
    });

    test('无 pricing 字段时 priceLabel 为空且不崩', () async {
      final list = await _fetch(200, jsonEncode({
        'data': [
          {'id': 'no-price'},
        ],
      }));
      expect(list.first.hasPrice, isFalse);
      expect(list.first.priceLabel, isEmpty);
    });
  });

  group('fetchModelList 错误归因', () {
    test('404 → 明确说「没有 /models 端点」，不返回空列表', () async {
      expect(
        () => _fetch(404, '{"error":"not found"}'),
        throwsA(isA<ModelListException>().having(
          (e) => e.message,
          'message',
          contains('/models 端点'),
        )),
      );
    });

    test('401 → 指向鉴权（Key 无效或不属于该地址）', () async {
      expect(
        () => _fetch(401, '{"error":"invalid api key"}'),
        throwsA(isA<ModelListException>().having(
          (e) => e.message,
          'message',
          allOf(contains('鉴权失败'), contains('不属于')),
        )),
      );
    });

    test('响应里没有模型名 → 报错而不是静默成功', () async {
      expect(
        () => _fetch(200, '{"foo":"bar"}'),
        throwsA(isA<ModelListException>().having(
          (e) => e.message,
          'message',
          contains('没有识别到模型名'),
        )),
      );
    });

    test('非法 JSON → 报错', () async {
      expect(
        () => _fetch(200, 'not json at all'),
        throwsA(isA<ModelListException>()),
      );
    });

    test('地址或 Key 为空 → 前置校验报错', () async {
      await expectLater(
        () => _fetch(200, '{}', base: ''),
        throwsA(isA<ModelListException>().having(
          (e) => e.message,
          'message',
          contains('接口地址为空'),
        )),
      );
      await expectLater(
        () => _fetch(200, '{}', key: '  '),
        throwsA(isA<ModelListException>().having(
          (e) => e.message,
          'message',
          contains('API Key 为空'),
        )),
      );
    });
  });
}
