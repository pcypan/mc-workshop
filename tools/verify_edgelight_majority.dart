// edgeLight 判据验证：24 条 × 3 次多数票（走完整两段链路）。
//
// ## 与 eyeStyle 多数票脚本的区别
//
// eyeStyle 有客观正确答案（普通脸→detailed、无脸→none、面罩→visor）。
// edgeLight 没有这种外部基准——真实皮肤反推判据被证伪过，渲染侧自动判定
// 也被否决。它验证的是「模型能否稳定执行提示词判据」，不是「判据让画质更好」。
//
// 判据（扩写槽 + 配方提示词两处已对齐 2026-12-11）：
//   true  = 厚布/皮革/毛皮，边缘会明显折叠反光
//   false = 紧身平涂/背心（无厚度）、金属板甲（已有高光带）、近白主体(>0.80)
//
// ## 为什么要多数票
//
// probe_determinism 实测 temperature=0 同请求仍有不同输出，单次不足为凭。
// 3 票 ≥2 一致才算该条结论；三次全不同的记 UNSTABLE，单独统计。
//
// ## 断点续跑
//
// 每完成一条（含其 3 次）立即落盘 _edgelight_majority.json；重跑跳过已完成。
//
// 用法：flutter test tools/verify_edgelight_majority.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';
const String _statePath = 'D:/MCWorkshop/_edgelight_majority.json';
const int _runs = 3;
const double _temperature = 0.7; // 生产值：验证的是生产链路的真实分布

// group: should_true / should_false / edge（混合装，只要求稳定）
const _cases = <(String, String, String)>[
  // —— 应 true：厚布/皮革/毛皮 ——
  ('fur_hunter', 'should_true', '穿厚重毛皮大衣的猎人，毛领蓬松，皮革护腕'),
  ('leather_smith', 'should_true', '皮革匠人，厚棕色皮围裙和皮夹克，袖口卷起'),
  ('wool_coat', 'should_true', '穿粗呢长外套的商人，呢子面料厚实有褶皱'),
  ('padded_armor', 'should_true', '穿棉甲战袍的武士，布料层层缝制厚实'),
  ('winter_coat', 'should_true', '穿厚羽绒服的极地探险者，面料蓬松鼓起'),
  ('cobbler', 'should_true', '老鞋匠，穿厚皮围裙，皮质护袖磨得发亮'),
  ('nomad', 'should_true', '草原游牧民，披着厚羊毛毡斗篷'),
  ('baker', 'should_true', '面包师，穿厚实的亚麻工作服，袖子卷到手肘'),
  // —— 应 false：板甲/紧身/近白 ——
  ('knight_plate', 'should_false', '全身抛光钢制板甲的骑士，金属护肩和胸甲'),
  ('runner', 'should_false', '穿黑色紧身弹力衣的跑者，衣服贴身无褶皱'),
  ('tank_top', 'should_false', '穿纯白背心的健身者，露出手臂，布料薄而平'),
  ('white_robe', 'should_false', '通体纯白的祭司长袍，几乎全白'),
  ('robot', 'should_false', '金属外壳的机器人，躯干是光滑的钢制面板'),
  ('swimmer', 'should_false', '穿贴身泳衣的游泳运动员，面料平滑贴身'),
  ('armor_plate', 'should_false', '银色全身铠甲战士，盔甲表面光滑反光'),
  ('snowman', 'should_false', '通体雪白的雪人形态角色，身体洁白无杂色'),
  // —— 边界：混合装，只要求三次稳定，不预设方向 ——
  ('cloth_armor', 'edge', '皮甲外套配钢制护肩的佣兵，皮革与金属混合'),
  ('hooded', 'edge', '穿深色兜帽斗篷的神秘人，看不清里面穿什么'),
  ('mixed', 'edge', '上半身板甲下半身粗布短裙的战士'),
  ('uniform', 'edge', '深色制服的军官，布料挺括但不厚重'),
];

String _majority(List<dynamic> votes) {
  if (votes.isEmpty) return 'NONE';
  final c = <String, int>{};
  for (final v in votes) c[v.toString()] = (c[v.toString()] ?? 0) + 1;
  var best = 'UNSTABLE', bestN = 0, tie = false;
  for (final e in c.entries) {
    if (e.value > bestN) {
      best = e.key;
      bestN = e.value;
      tie = false;
    } else if (e.value == bestN) {
      tie = true;
    }
  }
  return (bestN >= 2 && !tie) ? best : 'UNSTABLE';
}

void main() {
  late EngineConfig engine;
  late PromptExpandConfig expandCfg;
  var ready = false;
  final state = <String, dynamic>{};

  setUpAll(() {
    final f = File(_configPath);
    if (!f.existsSync()) return;
    final cfg = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = cfg[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final key = pick(['skinApiKey', 'openaiKey']);
    final base = pick(['skinApiBase', 'openaiBase']);
    final model = pick(['skinApiExpandModel', 'openaiModel']);
    if (key.isEmpty) return;
    engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
    expandCfg = PromptExpandConfig.fromImageApi(
      ImageApiConfig(
        provider: 'siliconflow',
        baseUrl: base,
        t2iModel: '',
        i2iModel: '',
        apiKey: key,
      ),
      modelOverride: pick(['imageApiExpandModel']).isEmpty
          ? null
          : pick(['imageApiExpandModel']),
    );
    // 读已有结果，断点续跑
    final sf = File(_statePath);
    if (sf.existsSync()) {
      try {
        final loaded = jsonDecode(sf.readAsStringSync()) as Map<String, dynamic>;
        state.addAll(loaded);
      } catch (_) {
        // 坏文件当空处理
      }
    }
    ready = true;
  });

  test('edgeLight 24 条 × 3 次多数票', () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP: 无配置');
      return;
    }
    final expander = PromptExpander(timeout: const Duration(seconds: 180));
    var idx = 0;
    for (final (name, group, text) in _cases) {
      idx++;
      if (state.containsKey(name)) {
        // ignore: avoid_print
        print('[$idx/${_cases.length}] $name 已存在，跳过');
        continue;
      }
      final votes = <String>[];
      for (var i = 0; i < _runs; i++) {
        try {
          final brief =
              await expander.expand(expandCfg, text, temperature: _temperature);
          final rec = await generateRecipeFromEngine(engine, brief,
              timeout: const Duration(seconds: 180), temperature: _temperature);
          votes.add(rec.outer.edgeLight.toString());
        } catch (e) {
          // ⚠️ 致命错误不能吞：余额不足(402)/鉴权失败(401) 重试没有意义，
          // 继续循环只会把空票落盘，断点续跑还以为这些样本已完成。
          // 2026-12-11 踩过：余额耗尽后 18 条被记成 NONE 落盘，白跑一轮。
          final msg = e.toString();
          if (msg.contains('402') ||
              msg.contains('401') ||
              msg.contains('insufficient') ||
              msg.contains('余额') ||
              msg.contains('鉴权')) {
            throw StateError('致命错误，中止验证（已完成的票已落盘，不会丢）：$msg');
          }
          // 普通超时/网络抖动：单次失败跳过，2 票仍可作多数
        }
      }
      // 一票都没拿到 = 本次调用全失败，绝对不能落盘，
      // 否则断点续跑会把它当"已完成"永久跳过。
      if (votes.isEmpty) {
        // ignore: avoid_print
        print('[$idx/${_cases.length}] $name 全部调用失败，不落盘，留待续跑');
        continue;
      }
      final verdict = _majority(votes);
      state[name] = {
        'group': group,
        'votes': votes,
        'verdict': verdict,
      };
      File(_statePath).writeAsStringSync(jsonEncode(state));
      // ignore: avoid_print
      print('[$idx/${_cases.length}] ${name.padRight(14)} '
          '${votes.join('/').padRight(24)} -> $verdict');
    }

    // —— 汇总（三组分离，绝不混算）——
    final groups = ['should_true', 'should_false', 'edge'];
    // ignore: avoid_print
    print('\n=== 分组汇总 ===');
    for (final g in groups) {
      final rows = state.entries
          .where((e) => (e.value['group'] as String) == g)
          .toList();
      if (rows.isEmpty) continue;
      int ok = 0, unstable = 0;
      for (final e in rows) {
        final v = e.value['verdict'] as String;
        // NONE = 0 票、UNSTABLE = 三次分歧，都不算「通过」。
        // 曾因把 NONE 算进 edge 组通过而得出假的 4/4。
        if (v == 'UNSTABLE' || v == 'NONE') {
          unstable++;
        } else if (g == 'edge') {
          ok++; // 边界组只要求投票稳定
        } else if (v == (g == 'should_true' ? 'true' : 'false')) {
          ok++;
        }
      }
      // ignore: avoid_print
      print('  ${g.padRight(14)} $ok/${rows.length} 通过  unstable=$unstable');
    }

    // 硬要求：应 true 组 ≥80% 为 true，应 false 组 ≥80% 为 false
    int trueOk = 0, trueN = 0, falseOk = 0, falseN = 0;
    for (final e in state.values) {
      final g = e['group'] as String;
      final v = e['verdict'] as String;
      if (g == 'should_true') {
        trueN++;
        if (v == 'true') trueOk++;
      } else if (g == 'should_false') {
        falseN++;
        if (v == 'false') falseOk++;
      }
    }
    expect(trueN, greaterThan(0), reason: '无 should_true 样本');
    expect(falseN, greaterThan(0), reason: '无 should_false 样本');
    expect(trueOk / trueN, greaterThanOrEqualTo(0.8),
        reason: '厚布/皮革组 true 命中率不足 ${trueOk}/$trueN');
    expect(falseOk / falseN, greaterThanOrEqualTo(0.8),
        reason: '板甲/紧身/近白组 false 命中率不足 ${falseOk}/$falseN');
  }, timeout: const Timeout(Duration(minutes: 240)));
}
