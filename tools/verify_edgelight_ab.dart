// edgeLight 措辞 A/B 实测。
//
// ## 要验证什么
//
// 旧措辞把 edgeLight 写成「默认 true，只有近白主体才 false」——它不是一个
// 决策，而是「几乎恒 true」。真实数据（570 张 NameMC）显示外圈更暗占 68.8%、
// 外圈反光只有 17.3%，方向明显相反。
//
// 但**不能直接把默认翻成 false**：
//   · 项目已实测否决「渲染侧自动判定」（24 份配方 改善2/变差9/持平13，
//     18 份层次下降）——反光的本意是制造层次，关掉它层次会普遍变低。
//   · 「多数人不画反光」不等于「反光让画变差」。
//
// 所以 A/B 要回答的是两个独立问题：
//   Q1 新措辞下模型填 true/false 的比例怎么变？（措辞是否真的改变了决策）
//   Q2 渲染出来的层次指标怎么变？（改多了是变好还是变坏）
//
// ## 设计
//
// 同一批 6 条样本，跑两次完整两段链路（扩写 → 出配方 → 渲染），
// 只有 systemPrompt 不同：
//   A = kPromptExpandSystem（现行）
//   B = kPromptExpandSystem 里只替换 edgeLight 那一行（其余逐字相同）
//
// **必须只替换那一行**，否则测出来的差异无法归因。这里用字符串定位替换，
// 并在跑之前断言「替换确实发生了 1 次」，防止措辞改版后正则失效导致 A/B 变成 AA。
//
// 指标：edgeLight 取值分布 / 内层层次 / 外层层次 / 近白占比。
//
// 用法：flutter test tools/verify_edgelight_ab.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:test/test.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

/// 采样温度，扩写与配方两段都锁死成这个值。
///
/// **为什么必须是 0（2026-12-11）**：生产环境温度是 0.7/0.3，同一份样本
/// 两次生成会有 7–8 个字段同时不同（`rampSteps`/`jacket`/`cuffStyle`/`belt`…）。
/// 于是「A 组 5/6 为 true、B 组 3/6」这种差异**根本归因不到措辞上**——
/// 它也可能是随机波动。锁成 0 后同一份输入必然得到同一份输出，
/// A/B 的差异就只可能来自被替换的那一行措辞。
///
/// 代价：温度 0 下的选择不代表生产环境的选择分布，它只回答
/// 「模型读到新旧措辞时，倾向变了没有」，这正是本工具要回答的问题。
const double _temperature = 0;

/// 六条样本：刻意覆盖「近白 / 深色 / 布料 / 金属 / 贴身 / 厚重」六种情况，
/// 因为新措辞的判据就是「外层衣料的厚度感」，样本必须把这个维度铺开。
const List<({String id, String text})> _samples = [
  (id: 'hoodie', text: '穿红色连帽衫的少年，黑发'),
  (id: 'plate', text: '银白色长发的冰霜女骑士，穿冰蓝色板甲，肩甲有霜纹浮雕'),
  (id: 'white_robe', text: '穿纯白长袍的祭司，金色腰带，白头巾'),
  (id: 'dark_leather', text: '穿深棕色皮夹克的赏金猎人，黑色牛仔裤，戴墨镜'),
  (id: 'slim_suit', text: '穿紧身黑色战术服的特工，短发，腰间挂手雷'),
  (id: 'fur', text: '穿厚重毛皮斗篷的北方猎人，棕色皮靴，红色围巾'),
];

/// 新的 edgeLight 措辞。
///
/// 设计要点：
///   1. 把它写成**决策**，不是默认值。判据是「外层衣料有没有厚度感」。
///   2. 给出倾向但不给绝对默认：布料/皮革/毛皮 → true；贴身平涂/金属板/近白 → false。
///   3. 明说它的代价（true 会抬亮外圈），让模型知道这不是「加了更好」。
///   4. 保留原有近白警告（luminance 0.80+），那是真实踩过的坑。
const String _newEdgeLightLine =
    '  edgeLight = true|false - a 1px rim light inside the outer garment edge, '
    'reading as folded fabric catching light. This is a DECISION, not a default: '
    'set true when the outer layer is thick cloth, leather or fur whose edge '
    'would visibly fold and catch light; set false when the outer layer is flat '
    'painted fabric with no thickness (tight suit, tank top), metal plate '
    '(already has specular bands), or a near-white body (luminance 0.80+) where '
    'the rim would read as a harsh white frame. Most real player skins shade the '
    'outer edge DARKER (a trim outline) rather than brighter, so do not turn '
    'this on out of habit - only when the garment really has folded thickness.\n';

/// 只替换 edgeLight 那一行，其余逐字保持。
///
/// 用「从 `  edgeLight = ` 开始到下一个 `  eyeStyle = ` 之前」定位，
/// 因为措辞可能改版，硬编码整段字符串以后会静默失配。
String _withNewEdgeLight(String base) {
  final start = base.indexOf('  edgeLight = ');
  final end = base.indexOf('  eyeStyle = ');
  if (start < 0 || end < 0 || end <= start) {
    throw StateError('定位 edgeLight 行失败：start=$start end=$end');
  }
  final out = base.substring(0, start) + _newEdgeLightLine + base.substring(end);
  // 断言替换真的发生了，避免 A/B 退化成 AA
  if (out == base) {
    throw StateError('替换未生效，A/B 会退化成 AA');
  }
  return out;
}

void main() {
  // **每条样本一个独立 test**。
  //
  // 早先尝试把 6 条样本 × 2 组塞进单个 test，结果跑了 22 分钟还没结束，
  // 而且完全看不到进度（外面套了 `tail -30` 把中间输出全吞了）。
  // `Timeout` 只标记测试失败、**不会中断正在 await 的网络请求**，
  // 所以一旦某个 API 调用卡住，整个 test 会一直挂着。
  //
  // 拆成独立 test 后：
  //   · 每条各自 4 分钟超时，卡住的那条单独失败，不拖累其余；
  //   · 可以用 --plain-name 单跑某一条；
  //   · 每条跑完立刻 print，进度可见。
  for (final s in _samples) {
    test('edgeLight A/B - ${s.id}', () async {
      await _runPair(s);
    }, timeout: const Timeout(Duration(minutes: 10)));
  }

  test('汇总', () async {
    final rows = _rows;
    // ignore: avoid_print
    print('\n${'样本'.padRight(10)} ${'组'.padLeft(3)} ${'槽文本'.padLeft(8)} '
        '${'实际'.padLeft(6)} ${'内层%'.padLeft(8)} ${'外层%'.padLeft(8)} '
        '${'近白%'.padLeft(8)} 色数');
    for (final r in rows) {
      final f = r.split('\t');
      // ignore: avoid_print
      print(f.map((c) => c.padRight(8)).join(' '));
    }

    var aTrue = 0, aFalse = 0, bTrue = 0, bFalse = 0;
    var aInner = 0.0, bInner = 0.0, aOuter = 0.0, bOuter = 0.0;
    var na = 0, nb = 0;
    for (final r in rows) {
      final f = r.split('\t');
      if (f.length < 7) continue;
      final isTrue = f[3] == 'true';
      final inner = double.tryParse(f[4]) ?? 0;
      final outer = double.tryParse(f[5]) ?? 0;
      if (f[1] == 'A') {
        if (isTrue) {
          aTrue++;
        } else {
          aFalse++;
        }
        aInner += inner;
        aOuter += outer;
        na++;
      } else {
        if (isTrue) {
          bTrue++;
        } else {
          bFalse++;
        }
        bInner += inner;
        bOuter += outer;
        nb++;
      }
    }
    // ignore: avoid_print
    print('\nedgeLight 实际取值：');
    // ignore: avoid_print
    print('  A（旧措辞） true $aTrue / false $aFalse');
    // ignore: avoid_print
    print('  B（新措辞） true $bTrue / false $bFalse');
    if (na > 0 && nb > 0) {
      final dIn = bInner / nb - aInner / na;
      final dOut = bOuter / nb - aOuter / na;
      // ignore: avoid_print
      print('\n平均层次：');
      // ignore: avoid_print
      print('  内层 A ${(aInner / na).toStringAsFixed(2)}%  →  '
          'B ${(bInner / nb).toStringAsFixed(2)}%  '
          '(${dIn >= 0 ? '+' : ''}${dIn.toStringAsFixed(2)}pp)');
      // ignore: avoid_print
      print('  外层 A ${(aOuter / na).toStringAsFixed(2)}%  →  '
          'B ${(bOuter / nb).toStringAsFixed(2)}%  '
          '(${dOut >= 0 ? '+' : ''}${dOut.toStringAsFixed(2)}pp)');
    }
  });
}

/// 跨 test 收集结果。单线程顺序执行，不需要锁。
final List<String> _rows = [];

Future<void> _runPair(({String id, String text}) s) async {
  final cfgJson =
      jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
  String pick(List<String> keys) {
    for (final k in keys) {
      final v = cfgJson[k];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return '';
  }

  final key = pick(['skinApiKey', 'openaiKey']);
  final base = pick(['skinApiBase', 'openaiBase']);
  final model = pick(['skinApiExpandModel', 'openaiModel']);
  if (key.isEmpty) {
    // ignore: avoid_print
    print('跳过：配置里没有 API Key');
    return;
  }
  final engine = EngineConfig()
    ..apiKey = key
    ..baseUrl = base
    ..model = model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
  final expandCfg = PromptExpandConfig.fromImageApi(
    ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: base,
      t2iModel: '',
      i2iModel: '',
      apiKey: key,
    ),
    modelOverride: model.isEmpty ? null : model,
  );

  final oldSystem = kPromptExpandSystem;
  final newSystem = _withNewEdgeLight(kPromptExpandSystem);
  // 超时必须给足。实测依据：一次 3357 字符的长输出耗时 45.4 秒，
  // 而扩写（Part1+15 槽）与配方（完整 JSON）都比它长。原先设 45/60 秒时
  // 10 次调用里失败了 6 次，**旧措辞组也超时**，说明与措辞无关，纯粹是超时太短。
  // 现在给 180 秒（实测值的 3 倍余量）。
  final expander = PromptExpander(timeout: const Duration(seconds: 180));

  for (final variant in [('A', oldSystem), ('B', newSystem)]) {
    try {
      final expanded = await expander.expand(expandCfg, s.text,
          systemPrompt: variant.$2, temperature: _temperature);
      final edgeLine =
          RegExp(r'^\s*edgeLight\s*=\s*(\S+)', multiLine: true)
                  .firstMatch(expanded)
                  ?.group(1) ??
              '(缺)';
      final rec = await generateRecipeFromEngine(engine, expanded,
          timeout: const Duration(seconds: 180), temperature: _temperature);
      final edgeVal = rec.outer.edgeLight;
      final png = await paintPixelSkin(rec);
      final m = await _metrics(png);
      // 把配方落盘：出现异常值（例如某组外层层次只有 1.85%）时，
      // 必须能回头核对「是不是配方本身把外层画空了」，而不是靠猜。
      File('D:/MCWorkshop/_ab_${s.id}_${variant.$1}.json')
          .writeAsStringSync(jsonEncode(rec.toJson()));
      _rows.add('${s.id}\t${variant.$1}\t$edgeLine\t$edgeVal\t'
          '${(m.inner * 100).toStringAsFixed(2)}\t'
          '${(m.outer * 100).toStringAsFixed(2)}\t'
          '${(m.nearWhite * 100).toStringAsFixed(2)}\t${m.colors}');
      // ignore: avoid_print
      print('${s.id}/${variant.$1}: 槽=$edgeLine 实际=$edgeVal '
          '内层=${(m.inner * 100).toStringAsFixed(2)}% '
          '外层=${(m.outer * 100).toStringAsFixed(2)}% '
          'garment=${rec.outer.garmentStyle} ramp=${rec.outer.rampSteps} '
          'jacket=${rec.outer.jacket}');
    } catch (e) {
      _rows.add('${s.id}\t${variant.$1}\tERR\t${'$e'.split('\n').first}');
      // ignore: avoid_print
      print('${s.id}/${variant.$1}: 失败 ${'$e'.split('\n').first}');
    }
  }
}

const Map<String, List<int>> _innerFaces = {
  'body.front': [20, 20, 28, 32],
  'body.back': [32, 20, 40, 32],
  'armR.front': [44, 20, 48, 32],
  'armL.front': [36, 52, 40, 64],
  'legR.front': [4, 20, 8, 32],
  'legL.front': [20, 52, 24, 64],
};

const Map<String, List<int>> _outerFaces = {
  'body.front': [20, 36, 28, 48],
  'body.back': [32, 36, 40, 48],
  'armR.front': [44, 36, 48, 48],
  'armL.front': [52, 52, 56, 64],
  'legR.front': [4, 36, 8, 48],
  'legL.front': [4, 52, 8, 64],
};

Future<({double inner, double outer, double nearWhite, int colors})> _metrics(
    Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final d = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = d!.buffer.asUint8List();
  frame.image.dispose();

  bool op(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 8;
  double lum(int x, int y) {
    final o = (y * 64 + x) * 4;
    return 0.299 * px[o] + 0.587 * px[o + 1] + 0.114 * px[o + 2];
  }

  double band(Map<String, List<int>> faces) {
    var s = 0, p = 0;
    for (final r in faces.values) {
      for (var y = r[1]; y < r[3]; y++) {
        for (var x = r[0]; x < r[2] - 1; x++) {
          if (!op(x, y) || !op(x + 1, y)) continue;
          p++;
          if ((lum(x, y) - lum(x + 1, y)).abs() > 24) s++;
        }
      }
    }
    return p == 0 ? 0 : s / p;
  }

  var nw = 0, tot = 0;
  final seen = <int>{};
  for (var i = 0; i < px.length; i += 4) {
    if (px[i + 3] < 8) continue;
    tot++;
    seen.add((px[i] << 16) | (px[i + 1] << 8) | px[i + 2]);
    if (px[i] >= 240 && px[i + 1] >= 240 && px[i + 2] >= 240) nw++;
  }
  return (
    inner: band(_innerFaces),
    outer: band(_outerFaces),
    nearWhite: tot == 0 ? 0.0 : nw / tot,
    colors: seen.length,
  );
}
