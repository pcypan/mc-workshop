// 真实接口试跑：角色名 → 模型写 spec → 本机编译 → 逐像素绘制 → 自检 + PNG。
//
// 跑法（Key 从配置备份里取，不落盘不回显）：
//   $env:CFG="C:\Users\asus\AppData\Roaming\com.example\mc_localizer_flutter\config.before_amd_minicpm_20261114_1000.json"
//   $env:NAMES="关羽,钢铁侠"
//   flutter test --no-pub tools\direct_spec_try.dart
//
// 产物：build/spec_try/<名字>_<i>.png + <名字>.specs.json + _report.txt
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/direct_skin_engine.dart';
import 'package:mc_localizer_flutter/core/direct_skin_spec.dart';
import 'package:mc_localizer_flutter/core/chat_completion.dart';
import 'package:mc_localizer_flutter/core/direct_spec_writer.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart'
    show encodeRgbaToPng;

PromptExpandConfig _cfg() {
  final p = Platform.environment['CFG'] ?? '';
  if (p.isEmpty || !File(p).existsSync()) {
    throw StateError('没有 CFG（配置 json 路径）');
  }
  final d = jsonDecode(File(p).readAsStringSync()) as Map<String, dynamic>;
  final key = [
    d['imageApiKey'],
    d['openaiKey'],
  ].map((e) => (e ?? '') as String).firstWhere((s) => s.trim().isNotEmpty, orElse: () => '');
  final base = (d['openaiBase'] ?? 'https://api.siliconflow.cn/v1') as String;
  final model = [
    d['imageApiExpandModel'],
    d['openaiModel'],
    'deepseek-ai/DeepSeek-V4.1-Flash',
  ].map((e) => (e ?? '') as String).firstWhere(
    (s) => s.trim().isNotEmpty,
    orElse: () => 'deepseek-ai/DeepSeek-V4.1-Flash',
  );
  return PromptExpandConfig(apiKey: key.trim(), baseUrl: base, model: model);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实模型写 spec 并用本机引擎出图', () async {
    // flutter_test 的 binding 会把所有真实 HTTP 拦成「400 空响应」，
    // 这里要真联网，必须先摘掉这层接管。
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    final cfg = _cfg();
    final names = (Platform.environment['NAMES'] ?? '关羽')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final outDir = Directory('build/spec_try')..createSync(recursive: true);
    final report = StringBuffer()
      ..writeln('baseUrl=${cfg.baseUrl}')
      ..writeln('model=${cfg.model}')
      ..writeln('keyLen=${cfg.apiKey.length}');

    for (final name in names) {
      final w = DirectSpecWriter();
      final sw = Stopwatch()..start();
      String err = '';
      var specs = <DirectSpec>[];
      try {
        specs = await w.writeVariants(cfg, name);
      } catch (e) {
        err = e.toString();
        // 失败时把真实响应体打出来，否则只能看到一句"接口失败（400）："。
        try {
          final r = await postChatCompletionWithThinking(
            baseUrl: cfg.baseUrl,
            apiKey: cfg.apiKey,
            payload: {
              'model': cfg.model,
              'messages': [
                {'role': 'user', 'content': 'hi'},
              ],
              'max_tokens': 8,
            },
            thinkingParams: thinkingParamsFor(cfg.baseUrl, model: cfg.model),
            timeout: const Duration(seconds: 30),
          );
          err += ' [probe ${r.statusCode} '
              '${utf8.decode(r.bodyBytes, allowMalformed: true)}]';
        } catch (e2) {
          err += ' [probe 抛错 $e2]';
        }
      }
      sw.stop();
      report.writeln('\n=== $name  ${sw.elapsedMilliseconds}ms  '
          'spec 数=${specs.length}  ${err.isEmpty ? 'OK' : 'FAIL: $err'}');

      final payload = <Map<String, dynamic>>[];
      for (var i = 0; i < specs.length; i++) {
        final s = specs[i];
        payload.add(s.toJson());
        final line = StringBuffer('  #$i ');
        try {
          final skin = s.toIrSkin();
          final paint = DirectSkinEngine.render(skin);
          final bad = _check(paint);
          // 披风单独走一遍，失败就当没有披风（和 UI 同策略）。
          String capeNote = '无披风';
          if (s.cape != null) {
            try {
              final cp = DirectSkinEngine.render(s.toIrCape());
              final cbad = _check(cape: true, cp);
              capeNote = cbad == null
                  ? '披风 ${(cp.coverage * 100).toStringAsFixed(1)}%'
                  : '披风错($cbad)';
              File(
                '${outDir.path}/${name}_${i}_cape.png',
              ).writeAsBytesSync(
                await encodeRgbaToPng(cp.rgba, cp.width, cp.height),
              );
            } catch (e) {
              capeNote = '披风抛错($e)';
            }
          }
          line.write(
            '${s.name} '
            '覆盖 ${(paint.coverage * 100).toStringAsFixed(1)}% '
            '${bad == null ? '自检通过' : '自检失败: $bad'} · $capeNote',
          );
          if (bad == null || paint.coverage > 0.1) {
            File(
              '${outDir.path}/${name}_$i.png',
            ).writeAsBytesSync(
              await encodeRgbaToPng(paint.rgba, paint.width, paint.height),
            );
          }
        } catch (e) {
          line.write('编译/绘制失败: $e');
        }
        report.writeln(line);
      }
      File(
        '${outDir.path}/$name.specs.json',
      ).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(payload));
      w.close();
    }

    File('${outDir.path}/_report.txt').writeAsStringSync(report.toString());
    // ignore: avoid_print
    print(report);
  }, timeout: const Timeout(Duration(minutes: 5)));
}

String? _check(DirectPaint p, {bool cape = false}) {
  final want = cape ? (64, 32) : (64, 64);
  if (p.width != want.$1 || p.height != want.$2) {
    return '尺寸 ${p.width}x${p.height}';
  }
  final lo = cape ? 0.08 : 0.20;
  final hi = cape ? 0.60 : 0.85;
  if (p.coverage < lo) return '覆盖率过低 ${(p.coverage * 100).toStringAsFixed(1)}%';
  if (p.coverage > hi) return '覆盖率过高 ${(p.coverage * 100).toStringAsFixed(1)}%';
  // 头部正面 8x8 不允许全空。
  var opaque = 0;
  for (var y = 8; y < 16; y++) {
    for (var x = 8; x < 16; x++) {
      if (p.rgba[(y * 64 + x) * 4 + 3] > 0) opaque++;
    }
  }
  if (opaque == 0) return '头部正面全空';
  return null;
}
