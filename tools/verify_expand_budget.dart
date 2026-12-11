// 压缩槽说理 + 上限提到 4000 之后，实测真实扩写输出：
//   1. 十五槽是否完整（一条都不能少）
//   2. Part 1 与 Part 2 各自的字符数，确认 Part 1 余量真的回来了
//   3. 去重后总长是否撞上 4000 上限（撞上说明压缩还不够）
//
// 【口径说明】expander.expand() 内部已做完 dedupe + clamp，返回值恒 ≤ 4000，
// 直接拿它断言「没超上限」永远成立、等于没测。所以这里同时调一次裸接口，
// 量「进入 clamp 之前」的真实长度，两者对比才能看出压缩到底省了多少。
//
// 只跑 3 条样本，控制积分消耗。
//
// 用法：flutter test tools/verify_expand_budget.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/chat_completion.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:test/test.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

/// 三条样本：一条简短、一条细节丰富、一条知名角色（最容易触发重复块）。
const List<({String id, String text})> _samples = [
  (id: 'short', text: '穿红色连帽衫的少年，黑发'),
  (
    id: 'rich',
    text: '银白色长发的冰霜女骑士，穿冰蓝色板甲，肩甲有霜纹浮雕，额头有冰晶宝石，'
        '胸口发光符文，白色长披风，腰间束带，手持冰棱长剑'
  ),
  (id: 'famous', text: '迪迦奥特曼'),
];

const List<String> _slots = [
  'motif', 'rampSteps', 'edgeLight', 'eyeStyle', 'headwear', 'garmentStyle',
  'limbStyle', 'cuffStyle', 'hemCut', 'colorLimit', 'ladder', 'materials',
  'seams', 'face', 'pattern',
];

/// 定位 Part 2 起点并切分。
({String part1, String part2}) _split(String text) {
  final lines = text.split('\n');
  final slotRe = RegExp(
      r'^\s*(motif|rampSteps|edgeLight|eyeStyle|garmentStyle|hemCut|'
      r'colorLimit|ladder|materials|seams|face|pattern)\s*=');
  var splitAt = -1;
  for (var i = 0; i < lines.length; i++) {
    if (slotRe.hasMatch(lines[i])) {
      splitAt = i;
      break;
    }
  }
  if (splitAt < 0) return (part1: text, part2: '');
  return (
    part1: lines.sublist(0, splitAt).join('\n'),
    part2: lines.sublist(splitAt).join('\n'),
  );
}

void main() {
  test('压缩后实测扩写输出长度与槽完整性', () async {
    final cfgJson =
        jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
    final key = ((cfgJson['skinApiKey'] ?? cfgJson['openaiKey']) as String?)
            ?.trim() ??
        '';
    final base = ((cfgJson['skinApiBase'] ?? cfgJson['openaiBase']) as String?)
            ?.trim() ??
        '';
    final model =
        ((cfgJson['skinApiExpandModel'] ?? cfgJson['openaiModel']) as String?)
                ?.trim() ??
            '';
    expect(key.isNotEmpty, isTrue, reason: '配置里没有 API Key');
    expect(base.isNotEmpty, isTrue, reason: '配置里没有 baseUrl');

    final imgCfg = ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: base,
      t2iModel: '',
      i2iModel: '',
      apiKey: key,
    );
    final cfg = PromptExpandConfig.fromImageApi(
      imgCfg,
      modelOverride: model.isEmpty ? null : model,
    );
    // ignore: avoid_print
    print('\nsystem prompt 长度: ${kPromptExpandSystem.length} 字符');
    // ignore: avoid_print
    print('base=$base  model=${cfg.model}');

    final expander = PromptExpander();
    var totalPart1 = 0;

    for (final s in _samples) {
      // 裸接口：量 clamp 之前的真实长度。
      final bare = await _bareExpand(cfg, s.text);
      final afterDedupe = dedupeDecisionSlots(bare);
      final dedupeSaved = bare.length - afterDedupe.length;

      // 正式链路：dedupe + clamp。
      final finalText = await expander.expand(cfg, s.text);

      final sp = _split(finalText);
      final missing = <String>[];
      for (final k in _slots) {
        if (!RegExp(r'^\s*' + k + r'\s*=', multiLine: true)
            .hasMatch(sp.part2)) {
          missing.add(k);
        }
      }
      totalPart1 += sp.part1.length;

      // 逐槽测量 Part 2 内每个槽占多少字符——压缩效果要看这个。
      final slotLens = <String, int>{};
      final slotLines = sp.part2.split('\n');
      final curRe = RegExp(r'^\s*([A-Za-z]+)\s*=');
      String? cur;
      final buf = <String, List<String>>{};
      for (final ln in slotLines) {
        final m = curRe.firstMatch(ln);
        if (m != null && _slots.contains(m.group(1))) {
          cur = m.group(1)!;
          buf.putIfAbsent(cur, () => []).add(ln);
        } else if (cur != null) {
          buf[cur]!.add(ln);
        }
      }
      buf.forEach((k, v) => slotLens[k] = v.join('\n').length);

      // ignore: avoid_print
      print('\n=== ${s.id} ===');
      // ignore: avoid_print
      print('  裸输出(未去重/未截断) ${bare.length} 字符 '
          '→ 去重省 $dedupeSaved → 最终 ${finalText.length}');
      // ignore: avoid_print
      print('  Part 1 ${sp.part1.length} 字符   Part 2 ${sp.part2.length} 字符');
      // ignore: avoid_print
      print('  缺槽: ${missing.isEmpty ? "无，十五槽完整" : missing.join(", ")}');
      // ignore: avoid_print
      print('  各槽字符: ${slotLens.entries.map((e) => "${e.key}=${e.value}").join(", ")}');

      expect(missing, isEmpty, reason: '${s.id} 缺槽 ${missing.join(",")}');
      expect(finalText.length, lessThanOrEqualTo(4000),
          reason: '${s.id} 最终超了 4000');
      expect(sp.part1.length, greaterThan(200),
          reason: '${s.id} Part 1 被压得太薄（${sp.part1.length} 字符）');
      // 撞上限 = 压缩还不够（Part 1 正在被切）
      expect(afterDedupe.length, lessThanOrEqualTo(4000),
          reason: '${s.id} 去重后仍 ${afterDedupe.length} 字符，超 4000，'
              'Part 1 会被切掉 ${afterDedupe.length - 4000} 字符，压缩不够');
    }

    // ignore: avoid_print
    print('\nPart 1 合计 $totalPart1 字符，均值 ${totalPart1 ~/ _samples.length}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// 直接打 /chat/completions，不做 dedupe、不做 clamp，返回模型原文。
Future<String> _bareExpand(PromptExpandConfig cfg, String input) async {
  final body = jsonEncode({
    'model': cfg.model,
    'messages': [
      {'role': 'system', 'content': kPromptExpandSystem},
      {
        'role': 'user',
        'content': 'Character: ${input.trim()}\nBody type: male, classic (Steve) model.',
      },
    ],
    'temperature': 0.7,
    'max_tokens': 1400,
  });
  final resp = await postChatCompletion(
    baseUrl: cfg.baseUrl,
    apiKey: cfg.apiKey,
    body: body,
    timeout: const Duration(seconds: 90),
  );
  if (resp.statusCode < 200 || resp.statusCode >= 300) {
    throw StateError('接口失败 ${resp.statusCode}: ${chatCompletionError(resp)}');
  }
  final map = jsonDecode(resp.body) as Map<String, dynamic>;
  final choices = map['choices'] as List;
  final content = (choices.first as Map)['message']['content'] as String;
  var t = content.trim();
  if (t.startsWith('```') && t.endsWith('```')) {
    t = t.substring(3, t.length - 3).trim();
  }
  return t;
}
