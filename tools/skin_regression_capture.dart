// 真实模型跑皮肤生成回归样本，逐条落盘、可断点续跑。
// 用法：flutter test tools/skin_regression_capture.dart
// Key 从用户运行时配置读取，只在内存中使用；脚本不打印 Key、不写回项目。
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:test/test.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';
const String _outPath = 'tools/skin_regression_baseline.json';

void main() {
  test('跑真实模型生成 20 条回归基线（断点续跑）',
      timeout: const Timeout(Duration(minutes: 30)), () async {
    final cfgJson =
        jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
    final key = (cfgJson['openaiKey'] as String?)?.trim() ?? '';
    assert(key.isNotEmpty, '配置里没有 API Key');
    final base = (cfgJson['openaiBase'] as String?)?.trim() ?? '';
    final model = (cfgJson['openaiModel'] as String?)?.trim() ?? '';

    final cfg = ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: base,
      t2iModel: '',
      i2iModel: '',
      apiKey: key,
    );

    final cases = jsonDecode(
      File('tools/skin_regression_cases.json').readAsStringSync(),
    ) as List;

    final out = File(_outPath);
    final rows = <Map<String, dynamic>>[];
    if (out.existsSync()) {
      final saved = jsonDecode(out.readAsStringSync()) as List;
      for (final r in saved) {
        if (r is Map<String, dynamic>) rows.add(r);
      }
    }
    final doneIds = rows.map((r) => r['id'] as String).toSet();

    for (final c in cases) {
      final item = c as Map<String, dynamic>;
      final id = item['id'] as String;
      if (doneIds.contains(id)) {
        // ignore: avoid_print
        print('[$id] SKIP');
        continue;
      }
      final input = item['input'] as String;
      try {
        final recipe = await generateRecipe(
          cfg,
          input,
          model: model,
          timeout: const Duration(seconds: 150),
        );
        rows.add({
          'id': id,
          'input': input,
          'expectCape': item['expectCape'],
          'expectPattern': item['expectPattern'],
          'recipe': recipe.toJson(),
        });
        // ignore: avoid_print
        print('[$id] OK  palette=${recipe.palette.length}');
      } catch (e) {
        rows.add({
          'id': id,
          'input': input,
          'expectCape': item['expectCape'],
          'expectPattern': item['expectPattern'],
          'error': e.toString(),
        });
        // ignore: avoid_print
        print('[$id] FAIL $e');
      }
      // 每条立即落盘，中断也不丢进度。
      out.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(rows));
    }

    // ignore: avoid_print
    print('基线 $_outPath：${rows.length} 条，成功 ${rows.where((r) => r.containsKey('recipe')).length} 条');
    expect(rows.length, 20);
  });
}
