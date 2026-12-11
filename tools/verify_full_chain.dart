// 端到端全链路体检：扩写 -> 配方 -> 渲染，找「断路异常」。
//
// 与 verify_slot_chain.dart（只测历史 3 处断点、单次样本）不同，这份是全面体检：
//   【静态层】15 槽在「扩写提示词 -> 配方 SLOT→FIELD MAP -> SkinRecipe 字段」三层
//             是否都有落点。历史上 3 处断链全发生在提示词层，这是最廉价的探测。
//   【动态层】真实 API 走完整三段，断言每段输出结构完整、字段合法、渲染非空。
//             重点检查断路（字段缺失/非法枚举/渲染失败），不重复判据准确率
//             （那由 verify_eye_style_majority / verify_edgelight_majority 负责）。
//
// 断言口径：断路 = 链路某层完全没接通。所以动态层用 forceSlot 隔离散文，
// 硬断言两个已知的非同名映射（headwear->hatStyle、limbStyle->arm/leg），
// 其余字段只要求「存在 + 合法枚举 + 能渲染」，避免单次 API 抖动造成假失败。
//
// 用法：flutter test tools/verify_full_chain.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';
const String _outDir = 'D:/MCWorkshop';

/// 15 槽的规范名（扩写提示词里的槽名）。
const List<String> _slots = [
  'motif',
  'rampSteps',
  'edgeLight',
  'eyeStyle',
  'headwear',
  'garmentStyle',
  'limbStyle',
  'cuffStyle',
  'hemCut',
  'colorLimit',
  'ladder',
  'materials',
  'seams',
  'face',
  'pattern',
];

/// 配方 SLOT→FIELD MAP 里每个槽应出现的字段关键字。
/// 只核对「槽 -> 字段」这行存在，不核对渲染器实现（由动态渲染覆盖）。
const Map<String, String> _mapNeedle = {
  'eyeStyle': 'head.eyeStyle',
  'headwear': 'outer.hatStyle',
  'garmentStyle': 'outer.garmentStyle',
  'limbStyle': 'outer.armStyle',
  'cuffStyle': 'outer.cuffStyle',
  'hemCut': 'outer.hemCut',
  'rampSteps': 'outer.rampSteps',
  'edgeLight': 'outer.edgeLight',
  'colorLimit': 'colorLimit',
  'pattern': '.pattern',
  'face': 'faceAccent',
  'seams': 'part colour fields',
  'ladder': 'palette',
  'materials': 'palette',
  'motif': 'palette flavour',
};

/// 把扩写结果里的某个槽改成指定值，用来隔离「槽 vs 散文」。
String forceSlot(String brief, String slot, String value) {
  final re = RegExp('^\\s*$slot\\s*=\\s*\\S+', multiLine: true);
  if (!re.hasMatch(brief)) {
    throw StateError('扩写结果里没有 $slot 槽，无法强制改写（这本身就是断路）');
  }
  return brief.replaceFirstMapped(
      re, (m) => '  $slot = $value - forced by full-chain check');
}

void main() {
  // ============ 静态层：提示词落点 ============
  group('静态链路 - 15 槽三层落点', () {
    test('层1 扩写提示词定义全部 15 槽', () {
      final missing = <String>[];
      for (final s in _slots) {
        if (!RegExp('^\\s*$s\\s*=', multiLine: true)
            .hasMatch(kPromptExpandSystem)) {
          missing.add(s);
        }
      }
      // ignore: avoid_print
      print('层1 扩写槽: ${_slots.length - missing.length}/${_slots.length} '
          '缺失=$missing');
      expect(missing, isEmpty,
          reason: '扩写提示词缺槽，槽根本不会被产出：$missing');
    });

    test('层2 配方 SLOT→FIELD MAP 覆盖全部 15 槽', () {
      final missing = <String>[];
      final wrongField = <String>[];
      for (final s in _slots) {
        final slotLine = RegExp('^\\s*$s\\s+->', multiLine: true)
            .firstMatch(kRecipeGenSystem);
        if (slotLine == null) {
          missing.add(s);
        } else if (!kRecipeGenSystem
            .contains(_mapNeedle[s]!)) {
          wrongField.add('$s(${_mapNeedle[s]})');
        }
      }
      // ignore: avoid_print
      print('层2 配方映射: ${_slots.length - missing.length}/${_slots.length} '
          '缺槽=$missing 缺字段关键字=$wrongField');
      expect(missing, isEmpty,
          reason: '配方提示词 SLOT→FIELD MAP 缺槽：缺槽=$missing，缺字段=$wrongField');
    });

    test('层3 SkinRecipe.fromJson 能解析全部渲染字段', () {
      // 用一个最小 JSON 验证所有关键字段都能被解析（字段存在 = 渲染器可消费）。
      final rec = SkinRecipe.fromJson({
        'palette': {'skin': '#C8A98C', 'cloth': '#336699', 'dark': '#222'},
        'head': {
          'base': 'skin',
          'eyeStyle': 'detailed',
          'faceAccent': 'dark',
        },
        'outer': {
          'hatStyle': 'hood',
          'garmentStyle': 'open',
          'armStyle': 'sleeve',
          'legStyle': 'sleeve',
          'cuffStyle': 'band',
          'hemCut': 'ragged',
          'rampSteps': 6,
          'edgeLight': true,
        },
        'colorLimit': 18,
      });
      expect(rec.head.eyeStyle, 'detailed');
      expect(rec.head.faceAccent, 'dark');
      expect(rec.outer.hatStyle, 'hood');
      expect(rec.outer.armStyle, 'sleeve');
      expect(rec.outer.legStyle, 'sleeve');
      expect(rec.outer.cuffStyle, 'band');
      expect(rec.outer.hemCut, 'ragged');
      expect(rec.outer.rampSteps, 6);
      expect(rec.outer.edgeLight, isTrue);
      // ignore: avoid_print
      print('层3 字段解析:  eye=${rec.head.eyeStyle} '
          'hat=${rec.outer.hatStyle} arm=${rec.outer.armStyle} '
          'hem=${rec.outer.hemCut} ramp=${rec.outer.rampSteps}');
    });
  });

  // ============ 动态层：真实 API 走完整三段 ============
  late EngineConfig engine;
  late PromptExpandConfig expandCfg;

  setUpAll(() {
    final cfg =
        jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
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
      modelOverride: model.isEmpty ? null : model,
    );
  });

  Future<Uint8List> rgba(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final data =
        await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    frame.image.dispose();
    return data!.buffer.asUint8List();
  }

  /// 走完整链路并做断路断言。返回配方供进一步检查。
  Future<SkinRecipe> walk({
    required String id,
    required String text,
    Map<String, String>? force,
  }) async {
    final expander = PromptExpander(timeout: const Duration(seconds: 180));
    var brief = await expander.expand(expandCfg, text);
    File('$_outDir/_fc_${id}_brief.txt').writeAsStringSync(brief);

    // 段1断言：扩写产出的 15 槽齐全（断路 = 某槽没产出）。
    final slotMissing = <String>[];
    for (final s in _slots) {
      if (!RegExp('^\\s*$s\\s*=', multiLine: true).hasMatch(brief)) {
        slotMissing.add(s);
      }
    }
    // ignore: avoid_print
    print('[$id] 段1扩写槽: ${_slots.length - slotMissing.length}/${_slots.length} '
          '缺失=$slotMissing');
    expect(slotMissing, isEmpty,
        reason: '[$id] 扩写没产出槽，段1->段2 断路：$slotMissing');

    // 强制指定槽，隔离散文干扰（测非同名映射是否真通）。
    if (force != null) {
      force.forEach((slot, value) {
        brief = forceSlot(brief, slot, value);
      });
    }

    // 段2：配方生成（generateRecipeFromEngine 内部已走 normalizeRenderFields）。
    final rec = await generateRecipeFromEngine(engine, brief,
        timeout: const Duration(seconds: 180));
    File('$_outDir/_fc_$id.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(rec.toJson()));

    // 段2断言：关键字段存在且合法枚举（断路 = 字段缺失或非法）。
    final badEnum = <String>[];
    void checkEnum(String field, String value, Set<String> allowed) {
      if (!allowed.contains(value)) badEnum.add('$field=$value');
    }

    checkEnum('hatStyle', rec.outer.hatStyle,
        {'auto', 'helmet', 'hair', 'cap', 'hood'});
    checkEnum('garmentStyle', rec.outer.garmentStyle,
        {'auto', 'panel', 'full', 'outline', 'open', 'sleeve'});
    checkEnum('armStyle', rec.outer.armStyle,
        {'auto', 'panel', 'short', 'full', 'outline', 'open', 'sleeve'});
    checkEnum('legStyle', rec.outer.legStyle,
        {'auto', 'panel', 'short', 'full', 'outline', 'open', 'sleeve'});
    checkEnum('cuffStyle', rec.outer.cuffStyle,
        {'none', 'band', 'frill'});
    checkEnum('hemCut', rec.outer.hemCut, {'none', 'ragged', 'split', 'asym'});
    checkEnum('eyeStyle', rec.head.eyeStyle,
        {'detailed', 'oval', 'narrow', 'visor', 'none'});
    if (rec.outer.rampSteps < 1 || rec.outer.rampSteps > 6) {
      badEnum.add('rampSteps=${rec.outer.rampSteps}');
    }
    if (rec.palette.isEmpty) badEnum.add('palette空');
    // ignore: avoid_print
    print('[$id] 段2字段: eye=${rec.head.eyeStyle} '
          'hat=${rec.outer.hatStyle} arm=${rec.outer.armStyle} '
          'leg=${rec.outer.legStyle} hem=${rec.outer.hemCut} '
          '色数=${rec.palette.length} 非法=$badEnum');
    expect(badEnum, isEmpty,
        reason: '[$id] 配方字段缺失/非法枚举，段2断路：$badEnum');

    // 非同名映射硬断言（隔离散文后必须精确落地）。
    if (force != null) {
      final hat = force['headwear'];
      if (hat != null) {
        expect(rec.outer.hatStyle, hat,
            reason: '[$id] headwear=$hat 必须落到 hatStyle（非同名映射）');
      }
      final limb = force['limbStyle'];
      if (limb != null) {
        expect(rec.outer.armStyle, limb,
            reason: '[$id] limbStyle=$limb 必须落到 armStyle');
        expect(rec.outer.legStyle, limb,
            reason: '[$id] limbStyle=$limb 必须落到 legStyle');
      }
    }

    // 段3：渲染（真实生产链路，配方已 normalize）。
    final png = await paintPixelSkin(rec);
    expect(png.isNotEmpty, isTrue, reason: '[$id] 渲染空 PNG，段3断路');
    final pixels = await rgba(png);
    // 64×64 校验：解码后应为 64*64*4 字节。
    expect(pixels.length, 64 * 64 * 4,
        reason: '[$id] PNG 尺寸不是 64×64（${pixels.length} 字节）');
    // 非全透明校验：至少有一个不透明像素（断路 = 全透明空图）。
    var opaque = 0;
    for (var i = 3; i < pixels.length; i += 4) {
      if (pixels[i] > 8) opaque++;
    }
    // ignore: avoid_print
    print('[$id] 段3渲染: PNG=${pixels.length}B 不透明像素=$opaque');
    expect(opaque, greaterThan(100),
        reason: '[$id] 渲染几乎全透明，段3断路（opaque=$opaque）');
    File('$_outDir/_fc_$id.png').writeAsBytesSync(png);
    return rec;
  }

  group('动态链路 - 真实 API 完整三段', () {
    test('样本A 非同名映射 headwear/limbStyle', () async {
      await walk(
        id: 'hood_sleeve',
        text: '一个穿灰绿色斗篷的旅人，长发，背行囊',
        force: {'headwear': 'hood', 'limbStyle': 'sleeve'},
      );
    }, timeout: const Timeout(Duration(minutes: 8)));

    test('样本B face->faceAccent 与常规字段', () async {
      final rec = await walk(
        id: 'skeleton',
        text: '一具白骨化的亡灵战士，眼窝深陷，穿破损铁甲',
      );
      // ignore: avoid_print
      print('[skeleton] faceAccent=${rec.head.faceAccent} '
          'eyeStyle=${rec.head.eyeStyle}');
      expect(rec.head.faceAccent, isNot('none'),
          reason: '骷髅角色的 faceAccent 不应为 none（face 槽->字段链路）');
    }, timeout: const Timeout(Duration(minutes: 8)));

    test('样本C 常规露脸角色', () async {
      await walk(
        id: 'ranger',
        text: '穿棕色皮甲的森林游侠，短发，背弓箭，青绿色斗篷',
      );
    }, timeout: const Timeout(Duration(minutes: 8)));
  });
}
