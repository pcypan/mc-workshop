/// 配方生成器：用 mock chat 接口验证请求体、JSON 解析、异常处理。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart'
    show kPromptExpandSystem;
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart' show parseRecipeResponse;
import 'package:test/test.dart';

void main() {
  ImageApiConfig cfgFor(String provider) => ImageApiConfig(
        provider: provider,
        baseUrl: kImageApiPresets
            .firstWhere((p) => p.id == provider)
            .baseUrl,
        t2iModel: '',
        i2iModel: '',
        apiKey: 'test-key',
      );

  http.Response jsonResponse(Map<String, dynamic> body, [int status = 200]) {
    // 用 bytes 构造避免中文被 latin1 编码炸掉。
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );
  }

  const recipeJson = {
    'name': '迪迦奥特曼 复合型',
    'palette': {'base': '#C8CCD4', 'accent': '#C4182C'},
    'head': {'crest': 'accent', 'eyeStyle': 'oval'},
    'body': {'emblem': 'glow'},
  };

  test('生成配方：请求体带推荐模型 + 系统提示词，返回解析后的配方', () async {
    http.Request? captured;
    final client = _MockClient((req) async {
      captured = req as http.Request;
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': jsonEncode(recipeJson),
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '银红机甲战士',
      model: 'Qwen/Qwen2.5-72B-Instruct',
      client: client,
    );
    expect(recipe.name, '迪迦奥特曼 复合型');
    expect(recipe.palette['base'], '#C8CCD4');
    expect(recipe.head.crest, 'accent'); // 显式给出，保留
    expect(recipe.body.emblem, 'glow'); // 显式给出，保留

    final body = jsonDecode(captured!.body) as Map<String, dynamic>;
    expect(body['model'], 'Qwen/Qwen2.5-72B-Instruct');
    expect((body['messages'] as List).first['role'], 'system');
    expect(captured!.url.path, endsWith('/chat/completions'));
    expect(captured!.headers['Authorization'], 'Bearer test-key');
  });

  test('通义供应商切到兼容 chat 端点', () async {
    Uri? capturedUrl;
    final client = _MockClient((req) async {
      capturedUrl = req.url;
      return jsonResponse({
        'choices': [
          {'message': {'content': jsonEncode(recipeJson)}}
        ]
      });
    });
    await generateRecipe(
      cfgFor('dashscope'),
      '孙悟空',
      model: 'qwen-max',
      client: client,
    );
    expect(
      capturedUrl.toString(),
      startsWith('https://dashscope.aliyuncs.com/compatible-mode/v1/'),
    );
  });

  test('模型输出带 markdown 围栏也能解析', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': '```json\n${jsonEncode(recipeJson)}\n```',
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('zhipu'),
      '红发骑士',
      model: 'glm-4-plus',
      client: client,
    );
    expect(recipe.name, '迪迦奥特曼 复合型');
  });

  test('接口报错抛 RecipeGenException 带状态码', () async {
    final client = _MockClient((req) async {
      return jsonResponse({'error': {'message': 'quota exceeded'}}, 429);
    });
    expect(
      () => generateRecipe(
        cfgFor('openai'),
        'X',
        model: 'gpt-4o',
        client: client,
      ),
      throwsA(
        isA<RecipeGenException>().having(
          (e) => e.message,
          'message',
          contains('429'),
        ),
      ),
    );
  });

  test('返回非法 JSON 抛 RecipeGenException', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {'message': {'content': 'not a json object'}}
        ]
      });
    });
    expect(
      () => generateRecipe(
        cfgFor('siliconflow'),
        'X',
        model: 'm',
        client: client,
      ),
      throwsA(isA<RecipeGenException>()),
    );
  });

  test('未配置 Key 抛可读异常', () async {
    final cfg = ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: '',
      t2iModel: '',
      i2iModel: '',
      apiKey: '',
    );
    expect(
      () => generateRecipe(cfg, 'X', model: 'm', client: _MockClient((_) async {
        return jsonResponse({});
      })),
      throwsA(isA<RecipeGenException>()),
    );
  });

  test('超人走本地标准配方：蓝衣红裤黄腰带+披风，不请求模型', () async {
    var called = false;
    final client = _MockClient((req) async {
      called = true;
      return jsonResponse({'choices': []});
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '超人',
      model: 'ignored',
      client: client,
    );
    expect(called, isFalse);
    expect(recipe.name, '超人 Superman');
    expect(recipe.palette['base'], '#2B5FC8');
    expect(recipe.body.base, 'base');
    expect(recipe.legs.trunks, 'accent');
    expect(recipe.legs.belt, 'accent2');
    expect(recipe.cape.enabled, isTrue);
    expect(recipe.outer.hat, 'trim');
    expect(recipe.outer.hatStyle, 'hair');
  });

  test('模型输出全身同色时自动补出内层对比色', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'name': 'Red Hero',
                'palette': {
                  'base': '#FF0000',
                  'dark': '#FF0000',
                  'light': '#FF0000',
                  'accent': '#FF0000',
                  'accent2': '#FF0000',
                },
                'head': {'base': 'base'},
                'body': {
                  'base': 'base',
                  'chest': 'none',
                  'side': 'none',
                  'inner': 'none',
                  'lower': 'none',
                },
                'arms': {
                  'base': 'base',
                  'shoulder': 'none',
                  'side': 'none',
                  'wrist': 'none',
                  'lower': 'none',
                },
                'legs': {
                  'base': 'base',
                  'center': 'none',
                  'side': 'none',
                  'boot': 'none',
                },
              })
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '红色英雄',
      model: 'm',
      client: client,
    );
    expect(recipe.palette['dark'], isNot('#FF0000'));
    expect(recipe.palette['accent'], isNot('#FF0000'));
    expect(recipe.body.side, 'dark');
    expect(recipe.body.lower, 'dark');
    expect(recipe.arms.lower, 'dark');
    expect(recipe.legs.center, 'accent');
    expect(recipe.legs.boot, 'dark');
    // 纯色造型不再被硬塞品牌红/黄，而是同色系提亮/压暗。
    final accentHex = recipe.palette['accent']!;
    expect(accentHex, isNot('#C4182C'));
    expect(accentHex, isNot('#3C6EC6'));
    final v = int.parse(accentHex.substring(1), radix: 16);
    expect((v >> 16) & 0xFF, greaterThan((v >> 8) & 0xFF));
    expect((v >> 16) & 0xFF, greaterThan(v & 0xFF));
  });

  test('披风规则按用户描述启用，不再限定知名角色', () {
    expect(
      kRecipeGenSystem,
      contains('explicitly names a cape, cloak, mantle or back garment'),
    );
    expect(kRecipeGenSystem, contains('ORIGINAL characters'));
    expect(kRecipeGenSystem, isNot(contains('only for characters canonically')));
    expect(kRecipeGenSystem, contains('BACK of the outfit MUST be designed'));
  });

  test('v7 提示词覆盖面部细节、纹样与可扩展调色板', () {
    for (final p in [kRecipeGenSystem, kRecipeGenSystemLite]) {
      expect(p, contains('"pattern"'), reason: '两版提示词都要教纹样');
      expect(p, contains('"patternColor"'));
      expect(p, contains('"mouthStyle"'));
      expect(p, contains('"brow"'));
      expect(p, contains('plaid'));
    }
    // 强模型才给的额外说明：材质色名扩写、伤疤、胡须。
    expect(kRecipeGenSystem, contains('PALETTE MAY GROW'));
    expect(kRecipeGenSystem, contains('"scar"'));
    expect(kRecipeGenSystem, contains('"beard"'));
    // 纹样必须声明为「读色名 or none」，否则模型会写字面颜色描述。
    expect(kRecipeGenSystem, contains('diamond'));
    expect(kRecipeGenSystem, contains('hem'));
  });

  test('纹样默认关闭：提示词不再鼓励给普通角色硬塞格纹', () {
    // 完整版与精简版都要明说默认 none，并只在用户描述花纹时启用。
    expect(
      kRecipeGenSystem,
      contains('PATTERN IS OPTIONAL AND DEFAULTS TO "none"'),
    );
    expect(kRecipeGenSystem, contains('Do NOT use patterns to make characters distinct'));
    expect(kRecipeGenSystem, isNot(contains('stay distinct')));
    expect(kRecipeGenSystemLite, contains('Default pattern to "none"'));
    expect(kRecipeGenSystemLite, contains('explicitly named'));
    // schema 示例不能把 patternColor 写成必填色名，否则模型倾向于填纹样。
    for (final p in [kRecipeGenSystem, kRecipeGenSystemLite]) {
      expect(p, contains('"patternColor":"accent2|none"'));
      expect(p, isNot(contains('"patternColor":"accent2","patternScale"')));
    }
  });

  test('v8 提示词要求部位底色分层并填满配饰接缝', () {
    // 完整版：肤色只给头，衣服色给躯干四肢；接缝全 none 会像没穿衣服。
    expect(kRecipeGenSystem, contains('head.base is SKIN'));
    expect(kRecipeGenSystem, contains('body.base / arms.base / legs.base'));
    expect(kRecipeGenSystem, contains('FILL THE SEAMS'));
    expect(kRecipeGenSystem, contains('SILHOUETTE FIRST'));
    expect(kRecipeGenSystem, contains('GRAYSCALE'));
    // 弱模型精简版也要拿到这两条，否则照样出光秃秃的皮肤。
    expect(kRecipeGenSystemLite, contains('body/arms/legs.base = CLOTHING color'));
    expect(kRecipeGenSystemLite, contains('Fill the seams'));
    expect(kRecipeGenSystemLite, contains('silhouette reads at a distance'));
  });

  test('v9 提示词给出调色板蓝图、接缝清单与输出前自检', () {
    expect(kRecipeGenSystem, contains('V9 PALETTE BLUEPRINT'));
    expect(kRecipeGenSystem, contains('10+ keys'));
    expect(kRecipeGenSystem, contains('skinShade'));
    expect(kRecipeGenSystem, contains('FACE WIRING'));
    expect(kRecipeGenSystem, contains('jaw = skinShade'));
    expect(kRecipeGenSystem, contains('CHECKLIST, fill at least 6 of these 8'));
    expect(kRecipeGenSystem, contains('SELF-CHECK before emitting JSON'));
    expect(kRecipeGenSystemLite, contains('Write 10+ palette keys'));
    expect(kRecipeGenSystemLite, contains('at least 6 of 8'));
    expect(kRecipeGenSystemLite, contains('SELF-CHECK silently before output'));
  });

  test('canonical 奥特曼走本地标准配方，红银双色带头盔计时器', () {
    for (final input in [
      '迪迦奥特曼',
      'Ultraman Tiga',
      '赛罗奥特曼',
      '泰罗奥特曼',
      '奥特曼',
      'ultraman',
    ]) {
      final r = canonicalRecipeFor(input);
      expect(r, isNotNull, reason: '$input 应命中本地模板');
      // 头是银色面罩，躯干四肢是衣服色，不塌陷成同一色。
      expect(r!.head.base, 'skin');
      expect(r.body.base, 'base');
      expect(r.arms.base, 'base');
      expect(r.legs.base, 'base');
      // 标志性部件：胸口计时器 + 额头宝石 + 头部冠饰，且无纹样。
      expect(r.body.emblem, 'glow');
      expect(r.head.foreheadGem, 'glow');
      expect(r.head.crest, isNot('none'));
      expect(r.body.pattern, 'none');
      expect(r.arms.pattern, 'none');
      expect(r.legs.pattern, 'none');
      // v9 接缝：至少 6 项非 none。
      final seams = [
        r.body.chest, r.body.side, r.body.inner, r.body.emblem,
        r.arms.shoulder, r.arms.wrist, r.legs.belt, r.legs.boot,
      ];
      expect(seams.where((s) => s != 'none').length, greaterThanOrEqualTo(6));
      // 调色板至少 10 键。
      expect(r.palette.length, greaterThanOrEqualTo(10));
    }
    // 不同角色冠饰不同：迪迦紫鳍、赛罗金头镖、泰罗金角、初代银鳍。
    expect(canonicalRecipeFor('迪迦')!.head.crestStyle, 'center');
    expect(canonicalRecipeFor('赛罗')!.head.crestStyle, 'horns');
    expect(canonicalRecipeFor('泰罗')!.head.crestStyle, 'center');
    expect(canonicalRecipeFor('奥特曼')!.head.crestStyle, 'stripe');
    // 带额外描述不套模板，仍交给模型发挥。
    expect(canonicalRecipeFor('赛博朋克迪迦奥特曼'), isNull);
    expect(canonicalRecipeFor('普通高中生'), isNull);
  });

  test('系统提示词不写死角色色号，配色以用户描述为准', () {
    expect(
      kRecipeGenSystem,
      contains('ONLY if the user named a famous character'),
    );
    for (final hex in [
      '#C8CCD4',
      '#C4182C',
      '#6A3D9A',
      '#2B5FC8',
      '#FFD700',
      '#3EC6FF',
    ]) {
      expect(
        kRecipeGenSystem,
        isNot(contains(hex)),
        reason: '$hex 不应写死在系统提示词里',
      );
    }
  });

  test('扩写后的长英文描述原样进入配方请求', () async {
    final expanded = 'A lone all-white ghost knight in matte white plate armor, '
        'pale grey trousers, white boots, one silver shoulder sigil, '
        'back of the armor plain white.';
    http.Request? captured;
    final client = _MockClient((req) async {
      captured = req as http.Request;
      return jsonResponse({
        'choices': [
          {'message': {'content': jsonEncode(recipeJson)}}
        ]
      });
    });
    await generateRecipe(
      cfgFor('siliconflow'),
      expanded,
      model: 'm',
      client: client,
    );
    final body = jsonDecode(captured!.body) as Map<String, dynamic>;
    final userContent = (body['messages'] as List)[1]['content'] as String;
    expect(userContent, contains(expanded));
  });

  test('模型省略零件字段时不自动戴红头冠/蓝胸灯', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'name': 'Minimal',
                'palette': {'base': '#123456'},
              })
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '白色幽灵',
      model: 'm',
      client: client,
    );
    expect(recipe.head.crest, 'none');
    expect(recipe.head.foreheadGem, 'none');
    expect(recipe.body.emblem, 'none');
    expect(recipe.body.chest, 'none');
    expect(recipe.palette['accent'], isNot('#C4182C'));
    expect(recipe.palette['accent2'], isNot('#E8B830'));
  });

  group('披风描述兜底（模型漏写 cape 时不丢披风）', () {
    test('描述含 crimson cape 但模型未输出 cape 时自动启用并取红色', () {
      final base = parseRecipeResponse('''{
        "palette": {"accent": "#969CA6"},
        "body": {"base": "base"}
      }''');
      expect(base.cape.enabled, isFalse);
      final withCape = ensureCapeFromDescription(
        base,
        'Erlang Shen, golden armor, flowing crimson cape from the shoulders.',
      );
      expect(withCape.cape.enabled, isTrue);
      expect(withCape.color(withCape.cape.base)?.toARGB32(), 0xFFC4182C);
      expect(withCape.cape.style, isNot('plain'));
    });

    test('描述无披风关键词时不误启用', () {
      final r = parseRecipeResponse('{"palette": {"accent": "#C4182C"}}');
      final out = ensureCapeFromDescription(r, 'a knight in blue armor with a helmet');
      expect(out.cape.enabled, isFalse);
    });

    test('明确说 no cape / 没有披风时尊重描述', () {
      final r = parseRecipeResponse('{"palette": {"accent": "#C4182C"}}');
      expect(
        ensureCapeFromDescription(r, 'a wizard without a cape').cape.enabled,
        isFalse,
      );
      expect(
        ensureCapeFromDescription(r, '角色没有披风').cape.enabled,
        isFalse,
      );
    });

    test('模型已启用但描述明说不要披风时强制关闭（否定优先于肯定词）', () {
      final r = parseRecipeResponse('''{
        "palette": {"accent": "#C4182C"},
        "cape": {"enabled": true, "base": "accent", "style": "emblem"}
      }''');
      // 中文「不要披风」字面含「披风」，否定必须先判，否则会被当成肯定词。
      final cn = ensureCapeFromDescription(r, '火焰战士，暗红色铠甲，不要披风');
      expect(cn.cape.enabled, isFalse);
      final en = ensureCapeFromDescription(r, 'flame warrior, NO cape, no cloak');
      expect(en.cape.enabled, isFalse);
      expect(r.cape.enabled, isTrue); // 不改原对象
    });

    test('紫袍 / 长袍 / robe 等袍类描述也强制补披风', () {
      final r = parseRecipeResponse('{"palette": {"accent": "#6A3D9A"}}');
      expect(
        ensureCapeFromDescription(r, '紫袍老巫师，尖顶帽，星空图案袍角').cape.enabled,
        isTrue,
      );
      expect(
        ensureCapeFromDescription(r, '星辉祭司，深紫色长袍，银紫色长发').cape.enabled,
        isTrue,
      );
      expect(
        ensureCapeFromDescription(r, 'an old wizard in a purple robe').cape.enabled,
        isTrue,
      );
    });

    test('未点名花纹时清空模型自行脑补的图案', () {
      final r = parseRecipeResponse('''{
        "palette": {"base": "#8FA88B"},
        "body": {"base": "base", "pattern": "dots", "patternColor": "dark"}
      }''');
      final out = ensurePatternFromDescription(
        r,
        '僵尸，灰绿色皮肤，破烂的深色衣服，衣襟有污渍',
      );
      expect(out.body.pattern, 'none');
      expect(out.body.patternColor, 'none');
      // 点名了花纹或近似词时保留，不误伤「龙鳞甲」「熔岩纹路」。
      final named = parseRecipeResponse('''{
        "palette": {"base": "#8B2E2E"},
        "body": {"base": "base", "pattern": "diamond", "patternColor": "dark"}
      }''');
      expect(
        ensurePatternFromDescription(named, '龙骑士，暗红龙鳞甲').body.pattern,
        'diamond',
      );
      expect(
        ensurePatternFromDescription(named, '火焰战士，熔岩纹路').body.pattern,
        'diamond',
      );
    });

    test('模型已启用披风时原样保留，不覆盖配色', () {
      final r = parseRecipeResponse('''{
        "palette": {"accent": "#2B5FC8"},
        "cape": {"enabled": true, "base": "accent", "style": "emblem"}
      }''');
      final out = ensureCapeFromDescription(r, 'hero with blue cape');
      expect(out.cape.enabled, isTrue);
      expect(out.cape.base, 'accent');
      expect(out.cape.style, 'emblem');
      expect(out.palette['accent'], '#2B5FC8');
    });

    test('generateRecipe 端到端：模型漏写 cape 但描述有 cloak 也补上披风', () async {
      final client = _MockClient((req) async {
        return jsonResponse({
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'name': 'Ghost Knight',
                  'palette': {'base': '#E4E7EC', 'accent': '#969CA6'},
                })
              }
            }
          ]
        });
      });
      final recipe = await generateRecipe(
        cfgFor('siliconflow'),
        'a lone ghost knight in a flowing white cloak',
        model: 'm',
        client: client,
      );
      expect(recipe.cape.enabled, isTrue);
      expect(recipe.color(recipe.cape.base)?.toARGB32(), 0xFFE4E7EC);
    });
  });

  test('弱模型走精简配方提示词，强模型用完整提示词', () async {
    Future<String> systemFor(String model) async {
      http.Request? captured;
      final client = _MockClient((req) async {
        captured = req as http.Request;
        return jsonResponse({
          'choices': [
            {
              'message': {'content': jsonEncode(recipeJson)}
            }
          ]
        });
      });
      await generateRecipe(
        cfgFor('siliconflow'),
        'a blue knight',
        model: model,
        client: client,
      );
      final body = jsonDecode(captured!.body) as Map<String, dynamic>;
      return (body['messages'] as List).first['content'] as String;
    }

    // gpt-4o-mini 在弱模型黑名单里 → 精简提示词。
    expect(await systemFor('gpt-4o-mini'), kRecipeGenSystemLite);
    // 旗舰模型 → 完整提示词。
    expect(await systemFor('zai-org/GLM-5.3'), kRecipeGenSystem);
    // 精简版确实更短，且保留 schema 与披风规则。
    expect(kRecipeGenSystemLite.length, lessThan(kRecipeGenSystem.length));
    expect(kRecipeGenSystemLite, contains('"cape"'));
    expect(kRecipeGenSystemLite, contains('cape.enabled = true ONLY'));
    expect(kRecipeGenSystemLite, contains('forces false'));
    expect(kRecipeGenSystemLite, isNot(contains('Superman')));
  });

  test('提示词要求原样保留用户点名的具体配件', () {
    expect(
      kRecipeGenSystem,
      contains('mechanical'),
      reason: '配方提示词应要求机械臂等具体特征原样保留',
    );
    expect(
      kPromptExpandSystem,
      contains('word-for-word'),
      reason: '扩写提示词应要求点名配件逐字保留',
    );
  });
}

class _MockClient extends http.BaseClient {
  _MockClient(this._handler);
  final Future<http.Response> Function(http.BaseRequest req) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final resp = await _handler(request);
    return http.StreamedResponse(
      Stream<Uint8List>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: request,
    );
  }
}
