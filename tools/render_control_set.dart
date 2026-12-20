// 固定对照集（tools/_subset_50.json 的 50 条配方）批量渲染。
//
// 用法：
//   flutter test tools/render_control_set.dart
//   flutter test tools/render_control_set.dart --dart-define=PROG_OUT=build/control/b
//
// 参数扫描用的环境变量（不传就是绘制器默认值，保证「不改就是原样」）：
//   SKIN_NOISE_COVERAGE   kSkinNoiseCoverage   默认 0.6
//   SKIN_MIN_COLOR_DIST   kSkinMinColorDist    默认 110
//   SKIN_MICRO_VARIANT    kSkinMicroVariant    默认 0.0
//   SKIN_GLOBAL_SHADE     kSkinGlobalShade     默认 0.96
//   SKIN_INNER_STEPS      _innerRampStepsOverride（不传不改）
//
// 输出：build/control/prog/<file>.png（+ _cape.png），另写 manifest.json 记录当次参数，
// 后续 tools/skin_probe_audit.py --batch 直接吃这个目录。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _outDefault = 'build/control/prog';

void _applyEnv(String key, void Function(double) setter) {
  final v = Platform.environment[key];
  if (v == null || v.trim().isEmpty) return;
  final d = double.tryParse(v.trim());
  if (d == null) {
    // ignore: avoid_print
    print('! $key=$v 不是数字，忽略');
    return;
  }
  setter(d);
  // ignore: avoid_print
  print('参数覆盖 $key=$d');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('渲染固定对照集', () async {
    // 与绘制器默认值一一对齐；没传环境变量就不调用 setter。
    _applyEnv('SKIN_NOISE_COVERAGE', setNoiseCoverage);
    _applyEnv('SKIN_MIN_COLOR_DIST', setMinColorDist);
    _applyEnv('SKIN_MICRO_VARIANT', setMicroVariant);
    _applyEnv('SKIN_GLOBAL_SHADE', setGlobalShade);
    _applyEnv('SKIN_GRAD', (v) => kSkinGradScale = v);
    _applyEnv('SKIN_SCULPT', (v) => kSkinSculptScale = v);
    _applyEnv('SKIN_STROKES', (v) => kSkinStrokeScale = v);
    _applyEnv('SKIN_SEAMS', (v) => kSkinSeamScale = v);
    _applyEnv('SKIN_NARROW_FLAT', (v) => kSkinNarrowFlat = v);
    final innerSteps = Platform.environment['SKIN_INNER_STEPS']?.trim();
    if (innerSteps != null && innerSteps.isNotEmpty) {
      final n = int.tryParse(innerSteps);
      if (n != null) {
        setInnerRampStepsOverride(n);
        // ignore: avoid_print
        print('参数覆盖 SKIN_INNER_STEPS=$n');
      }
    }
    final rampMul = Platform.environment['SKIN_RAMP_STEP_MUL']?.trim();
    if (rampMul != null && rampMul.isNotEmpty) {
      final n = int.tryParse(rampMul);
      if (n != null) {
        setRampStepMultiplier(n);
        // ignore: avoid_print
        print('参数覆盖 SKIN_RAMP_STEP_MUL=$n');
      }
    }

    final outPath = const String.fromEnvironment('PROG_OUT', defaultValue: _outDefault);
    final out = Directory(outPath);
    if (!out.existsSync()) out.createSync(recursive: true);

    final subset = jsonDecode(
      File(const String.fromEnvironment('RECIPE_FILE',
              defaultValue: 'tools/_subset_50.json'))
          .readAsStringSync(),
    ) as List;

    // 全局配方索引：tools/*.json 里任何带 file + recipe 的条目都能用。
    // （_subset_50.json 有 10 条配方在仓库里已不存在，下面按稳定顺序补足。）
    final index = <String, Map>{};
    final fallbackPool = <Map>[];
    for (final f in Directory('tools').listSync()) {
      if (f is! File || !f.path.endsWith('.json')) continue;
      if (f.path.endsWith('_subset_50.json')) continue;
      Object? data;
      try {
        data = jsonDecode(f.readAsStringSync());
      } catch (_) {
        continue;
      }
      if (data is! List) continue;
      for (final e in data) {
        if (e is! Map) continue;
        final name = e['file'];
        if (name is! String || e['recipe'] is! Map) continue;
        index.putIfAbsent(name, () => e);
        if (f.path.endsWith('character_recipes.json')) fallbackPool.add(e);
      }
    }
    fallbackPool.sort((a, b) => (a['file'] as String).compareTo(b['file'] as String));

    // 替补池要排除「本身就在对照集里」的文件，否则会提前占用、后续同名覆盖，最终少于 50 张。
    final subsetFiles = {
      for (final e in subset) if (e is Map) e['file'] as String
    };

    final manifest = <Map<String, dynamic>>[];
    final used = <String>{};
    var done = 0;
    var usedFallback = 0;

    for (final raw in subset) {
      final item = raw as Map;
      var file = item['file'] as String;
      var entry = index[file];
      var substituted = false;
      if (entry == null) {
        // 替补：从 character_recipes 里按文件名升序取第一条没被用过的
        final pick = fallbackPool.firstWhere(
          (e) => !used.contains(e['file']) && !subsetFiles.contains(e['file']),
          orElse: () => const {},
        );
        if (pick.isEmpty) {
          // ignore: avoid_print
          print('! 找不到配方 $file，且替补池已耗尽');
          manifest.add({'file': file, 'ok': false, 'error': 'missing + no fallback'});
          continue;
        }
        entry = pick;
        substituted = true;
        usedFallback++;
        // ignore: avoid_print
        print('~ $file 缺失，改用 ${pick['file']}');
        file = pick['file'] as String;
      }
      used.add(file);
      final recipeMap = entry['recipe'] as Map;
      // 实验用：给「配方里没有 hairStyle」的角色强行塞一个发型，
      // 用来把「头太亮」是发型缺失造成的、还是绘制器本身的问题分开。
      final probeHair = Platform.environment['PROBE_HAIR']?.trim();
      if (probeHair != null && probeHair.isNotEmpty) {
        final head = Map<String, dynamic>.from(recipeMap['head'] as Map? ?? {});
        head['hairStyle'] = probeHair;
        final hex = Platform.environment['PROBE_HAIR_HEX']?.trim();
        if (hex != null && hex.isNotEmpty) head['hairHex'] = hex;
        recipeMap['head'] = head;
      }
      try {
        final recipe = parseRecipeResponse(jsonEncode(recipeMap));
        File('${out.path}/$file').writeAsBytesSync(await paintPixelSkin(recipe));
        final cape = recipeMap['cape'] as Map?;
        final hasCape = cape != null && cape['enabled'] == true;
        if (hasCape) {
          File('${out.path}/${file.replaceAll('.png', '_cape.png')}')
              .writeAsBytesSync(await paintCape(recipe));
        }
        manifest.add({
          'file': file,
          'ok': true,
          'substituted': substituted,
          'cape': hasCape,
          'model': entry['model'],
          'category': entry['category'],
        });
        done++;
      } catch (e) {
        // 单条坏配方不拖垮整批
        // ignore: avoid_print
        print('! $file 渲染失败: $e');
        manifest.add({'file': file, 'ok': false, 'error': '$e'});
      }
    }

    final params = {
      'noiseCoverage': Platform.environment['SKIN_NOISE_COVERAGE'],
      'minColorDist': Platform.environment['SKIN_MIN_COLOR_DIST'],
      'microVariant': Platform.environment['SKIN_MICRO_VARIANT'],
      'globalShade': Platform.environment['SKIN_GLOBAL_SHADE'],
      'innerSteps': Platform.environment['SKIN_INNER_STEPS'],
      'rampStepMul': Platform.environment['SKIN_RAMP_STEP_MUL'],
      'env_set': {...Platform.environment.keys.where((k) => k.startsWith('SKIN_'))}.toList()..sort(),
    };
    File('${out.path}/manifest.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'out': out.path,
        'subset': 'tools/_subset_50.json',
        'rendered': done,
        'total': subset.length,
        'params': params,
        'items': manifest,
      }),
    );
    // ignore: avoid_print
    print('完成：$done / ${subset.length} → ${out.path}');
    expect(done, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
