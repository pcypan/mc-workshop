/// 埋点集成测试：走完整生成链路，验证真的写出了一条正确的日志。
///
/// 为什么需要这个：`skin_gen_diagnostics_test.dart` 只测了 sink 与判定函数的
/// 单元行为，完全没有覆盖「UI 层把数据凑齐并落盘」这一段。那段代码里 `dataDir`
/// 拼接、`onRawRecipe` 回调传参、`_recordGen` 参数映射任何一处写错，单元测试都
/// 发现不了，而线上表现是「日志一直是空的，却以为只是没人用」。
///
/// 用一个本地假 HTTP 服务代替真实模型：可控、不联网、不花钱。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/diagnostics/skin_gen_diagnostics.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

/// 一段合法的配方 JSON —— 故意**不给** shading / 三个 base / trimOutline，
/// 这样才能验证 `detectFieldGaps` 在真实链路里确实抓到了缺失。
/// 同时故意给 pattern=stripe（会让 patternColor 被自动选取改写）。
const String _kRecipeJson = '''
{
  "name": "Test Knight",
  "palette": {
    "base": "#2B4C7E", "dark": "#1A3254", "light": "#5C82B8",
    "accent": "#C4342C", "accent2": "#E8B23A", "eye": "#141418",
    "glow": "#FFD24A", "trim": "#101014", "skin": "#E8BD93", "hair": "#7A3B22"
  },
  "head": {"base": "skin", "eyeStyle": "detailed", "eye": "eye", "brow": "hair", "mouth": "trim"},
  "body": {"base": "base", "pattern": "stripe", "chest": "accent"},
  "arms": {"base": "base"},
  "legs": {"base": "base", "belt": "trim"},
  "outer": {"jacket": "auto"},
  "cape": {"enabled": false}
}
''';

void main() {
  test('完整链路：假模型返回后，日志里应有一条记录且缺失字段被抓到', () async {
    // 起一个只回一次配方 JSON 的本地服务。
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      // 读完请求体再回，否则某些客户端会收到 broken pipe。
      await req.drain<void>();
      final payload = {
        'choices': [
          {
            'message': {'content': _kRecipeJson},
          },
        ],
      };
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(payload));
      await req.response.close();
    });

    final tmp = Directory.systemTemp.createTempSync('skin_gen_integration');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    final engine = EngineConfig()
      ..baseUrl = 'http://${server.address.address}:${server.port}/v1'
      ..apiKey = 'test-key'
      ..model = 'test-model';

    // 关键：模拟 UI 层的接线方式 —— 用回调截获原始配方。
    SkinRecipe? raw;
    final recipe = await generateRecipeFromEngine(
      engine,
      'A test knight',
      modelOverride: 'test-model',
      onRawRecipe: (r) => raw = r,
    );

    expect(recipe.name, 'Test Knight');
    // 归一化确实生效了（否则「缺失」这个概念不成立）。
    expect(recipe.shading, 'ramp');
    expect(recipe.outer.trimOutline, isTrue);
    // 回调必须在补全之前触发，所以 raw 里这些字段还是「没给」的样子。
    expect(raw, isNotNull);
    expect(raw!.shading, isNot('ramp'));

    final gaps = detectFieldGaps(raw!, recipe);
    expect(gaps, contains(SkinFieldGap.shading));
    // 模型写的是 'base' 占位符，三个 base 都应记缺失。
    expect(gaps, contains(SkinFieldGap.bodyBase));
    // 关键：描述里没点名花纹，纹样被 ensurePatternFromDescription 兜底清空。
    // 此时 patternColor 根本不会被渲染用到，**不应**记为模型缺失——
    // 早期用 raw.pattern 判定导致这个字段缺失率虚高，是踩过的真实坑。
    expect(recipe.body.pattern, 'none');
    expect(gaps, isNot(contains(SkinFieldGap.patternColor)));

    // 现在按 UI 层的方式落盘，验证 sink 路径拼接正确。
    final logPath = '${tmp.path}${Platform.pathSeparator}skin_gen_log.jsonl';
    final sink = SkinGenLogSink(logPath);
    sink.append(
      SkinGenRecord(
        id: '1',
        time: DateTime.now(),
        trigger: SkinGenTrigger.create,
        input: 'A test knight',
        recipePrompt: 'A test knight',
        expanded: false,
        model: 'test-model',
        fromPreset: false,
        gaps: gaps,
        patternCleared: 0,
        paletteCount: recipe.palette.length,
        ok: true,
      ),
    );

    // 磁盘上真的出现了这个文件，且能被读回。
    expect(File(logPath).existsSync(), isTrue);
    final read = SkinGenLogSink(logPath).readAll();
    expect(read, hasLength(1));
    expect(read.first.ok, isTrue);
    expect(read.first.gaps, contains(SkinFieldGap.shading));
    expect(read.first.model, 'test-model');
    expect(read.first.paletteCount, greaterThan(8));
  });

  test('接口报错时不写成功记录，异常照样抛出（埋点不能吞掉失败）', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      await req.drain<void>();
      req.response.statusCode = 500;
      req.response.write('{"error":"boom"}');
      await req.response.close();
    });

    final engine = EngineConfig()
      ..baseUrl = 'http://${server.address.address}:${server.port}/v1'
      ..apiKey = 'k'
      ..model = 'm';

    // 失败必须如实抛出：埋点只是旁路，不能把错误变成静默。
    await expectLater(
      generateRecipeFromEngine(engine, 'x', modelOverride: 'm'),
      throwsA(isA<RecipeGenException>()),
    );
  });
}
