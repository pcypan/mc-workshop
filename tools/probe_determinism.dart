// 探针：验证「temperature=0 能否让模型输出完全可复现」。
//
// **为什么需要这个探针（2026-12-11）**：
// 给扩写/配方加了 temperature 注入参数后，用 `verify_edgelight_ab.dart` 跑同一个
// plate 样本两次，`rampSteps` 仍然是 4/5 乱跳。这时有两种可能，必须先分清：
//   ① 参数没真正发到服务端（代码问题）；
//   ② 服务端不保证 temperature=0 的确定性（硅基流动托管推理的常见情况）。
// 若是 ②，则「锁温度」这条路整体无效，A/B 只能靠样本量，不能靠可复现性。
//
// 做法：把**完全相同的请求体**原样发 4 次，逐字节比对响应中的 content。
// 不用业务代码，避免业务链路里的任何分支掩盖问题。
//
// 用法：dart run tools/probe_determinism.dart

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

const int _rounds = 4;

/// 一段短提示，只要模型输出点结构化文本即可，不必完整扩写。
const String _system = 'Reply with exactly one JSON object: '
    '{"rampSteps": <integer 3-7>, "fabric": "<one word>"}. '
    'No prose, no code fence.';

const String _user = 'A plate-armored knight in pale blue.';

Future<void> main() async {
  final cfg = jsonDecode(File(_configPath).readAsStringSync())
      as Map<String, dynamic>;

  String pick(List<String> keys) {
    for (final k in keys) {
      final v = cfg[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return '';
  }

  final key = pick(['skinApiKey', 'openaiKey']);
  final base = pick(['skinApiBase', 'openaiBase']);
  final model = pick([
    'skinApiExpandModel',
    'openaiModel',
  ]);
  if (key.isEmpty || base.isEmpty) {
    stderr.writeln('配置里没有 API Key / 地址，无法探测。');
    exit(2);
  }
  final url = Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/chat/completions');

  stdout.writeln('模型 = ${model.isEmpty ? '(空，需在探针里指定)' : model}');
  stdout.writeln('地址 = $url');
  stdout.writeln('轮次 = $_rounds，temperature = 0\n');

  final seen = <String, int>{};
  for (var i = 1; i <= _rounds; i++) {
    final body = jsonEncode({
      'model': model,
      'messages': [
        {'role': 'system', 'content': _system},
        {'role': 'user', 'content': _user},
      ],
      'temperature': 0,
      'seed': 12345,
      'max_tokens': 120,
    });
    // 把实际发出的请求体打印出来：这是「参数确实带上了」的唯一直接证据。
    if (i == 1) {
      stdout.writeln('发出的请求体（前 400 字符）:');
      stdout.writeln(body.substring(0, body.length < 400 ? body.length : 400));
      stdout.writeln('');
    }
    final sw = Stopwatch()..start();
    final resp = await http
        .post(
          url,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $key',
          },
          body: body,
        )
        .timeout(const Duration(seconds: 120));
    sw.stop();
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      stdout.writeln('#$i HTTP ${resp.statusCode} ${resp.body}');
      continue;
    }
    final m = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final choices = m['choices'];
    final content = choices is List && choices.isNotEmpty
        ? '${(choices.first as Map)['message']?['content']}'
        : '<no content>';
    final trimmed = content.trim();
    seen[trimmed] = (seen[trimmed] ?? 0) + 1;
    stdout.writeln('#$i [${sw.elapsedMilliseconds}ms] $trimmed');
  }

  stdout.writeln('\n=== 结论 ===');
  stdout.writeln('不同输出种数 = ${seen.length} / $_rounds 次');
  for (final e in seen.entries) {
    stdout.writeln('  ×${e.value}  ${e.key}');
  }
  stdout.writeln(seen.length == 1
      ? 'temperature=0 在本服务商上**可复现**，锁定温度这条路成立。'
      : 'temperature=0 在本服务商上**不可复现** —— 服务端未保证确定性。'
          'A/B 不能依赖锁定温度，只能靠样本量 + 多数票。');
}
