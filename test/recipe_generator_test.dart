/// 配方生成器：用 mock chat 接口验证请求体、JSON 解析、异常处理。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/engines.dart' show EngineConfig;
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

  test('v13 schema 覆盖全部 9 个新增头字段', () {
    // 这 9 个字段是 2026-12-13 一路加进来的：painter 早就有分支，但从没钉过
    // 「提示词里真的教了模型写它们」。少一个，模型就退回默认值，画面上等于
    // 那一维特征不存在——而这正是「所有皮肤大同小异」的机械原因。
    const v13Fields = <String>[
      '"hairStyle"', '"hairHex"', '"browStyle"', '"noseStyle"',
      '"scarStyle"', '"maskStyle"', '"maskHex"',
      '"mouthStyle"',
    ];
    for (final p in [kRecipeGenSystem, kRecipeGenSystemLite]) {
      for (final f in v13Fields) {
        expect(p, contains(f), reason: 'schema 缺字段 $f');
      }
      // blushStyle 不出现在 schema 样例里：它的默认值就是 cheek（见
      // RecipeHead 构造器），模型恒填 cheek 等于白占一个槽——实测 3 条
      // 真实 API 输出全部是 cheek。只在说明段保留「band 时才写」。
      expect(p, contains('blushStyle'));
    }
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
    // 2026-12-10：patternColor 已从 schema 移除（改由对比度规则自动选），
    // 所以断言反过来——两版提示词都不该再要求模型输出它。
    for (final p in [kRecipeGenSystem, kRecipeGenSystemLite]) {
      expect(p, isNot(contains('"patternColor":"accent2|none"')),
          reason: 'schema 不该再让模型填 patternColor');
    }
  });

  test('v8 提示词要求部位底色分层并填满配饰接缝', () {
    // 完整版：肤色只给头，衣服色底盘已改为渲染侧固定，不再让模型输出。
    expect(kRecipeGenSystem, contains('head.base is SKIN'));
    expect(kRecipeGenSystem,
        contains('body.base / arms.base / legs.base are all fixed'));
    expect(kRecipeGenSystem, contains('bare-chested'));
    expect(kRecipeGenSystem, contains('SEAMS — draw the ones'));
    expect(kRecipeGenSystem, contains('SILHOUETTE FIRST'));
    expect(kRecipeGenSystem, contains('GRAYSCALE'));
    // 弱模型精简版也要拿到这条，否则照样出光秃秃的皮肤。
    expect(kRecipeGenSystemLite,
        contains('body.base / arms.base / legs.base are all'));
    expect(kRecipeGenSystemLite, contains('Seams: draw the ones'));
    expect(kRecipeGenSystemLite, contains('silhouette reads at a distance'));
  });

  test('v10 提示词补齐 6 个被漏掉的渲染画质字段', () {
    // 根因：渲染器支持这些字段，但提示词一次没提 → 模型只能靠猜。
    // 实测 196 条内置配方里 garmentStyle/hemCut/rampSteps 有 170 条在用、
    // colorLimit 196 条全在用，全是模型撞对的；edgeLight/recess 则从未被
    // 主动设置过。eyeStyle=detailed 只有 21 条用到，79% 的皮肤错失最高画质眼睛。
    for (final p in [kRecipeGenSystem, kRecipeGenSystemLite]) {
      expect(p, contains('"garmentStyle"'), reason: '外层造型必须进 schema');
      expect(p, contains('"hemCut"'), reason: '下摆处理必须进 schema');
      expect(p, contains('"rampSteps"'), reason: '明暗阶数必须进 schema');
      expect(p, contains('"colorLimit"'), reason: '限色是画质第一决定因素');
      expect(p, contains('"detailed"'), reason: 'detailed 眼睛必须可选');
      expect(p, contains('garmentStyle'), reason: '要点明这是造型枚举');
    }
    // 完整版要解释每个取值的含义，而不只是列出来。
    expect(kRecipeGenSystem, contains('RENDER QUALITY FIELDS'));
    expect(kRecipeGenSystem, contains('four-row structured eye'));
    expect(kRecipeGenSystem, contains('2-row collar'));
    expect(kRecipeGenSystem, contains('back vent slit'));
    expect(kRecipeGenSystem, contains('near-white body'));
    expect(kRecipeGenSystem, contains('frosted plastic'));
    // 自检清单要把这些字段纳入，否则模型仍会漏。
    //
    // 第 9 条在 2026-12-13 改了两次：
    //   第一版把 detailed 写成「多数派」（54%），结果 79% 的脸都长成同一双
    //   四行眼。第二版给了 8 档配额，但留了一句「拿不定就写 lidded」的逃生口，
    //   于是 30 条里 29 条都写成 lidded —— 配额一次都没生效。
    //   现在改成「按角色类型分流 + 每档给职业清单 + 明确它是一批人的预算」，
    //   并把逃生口删掉。断言钉住这两件事，防止有人再塞回默认值。
    expect(kRecipeGenSystem, contains('lidded 40%'));
    expect(kRecipeGenSystem, contains('never give a whole cast the same eye'));
    // 逃生口必须不存在：有它就会吞掉整个配额。
    expect(kRecipeGenSystem, isNot(contains('cannot decide, write')));
    // none（无脸）必须与 visor（遮盖）明确分开，否则无脸头会被判 visor。
    expect(kRecipeGenSystem, contains('NO FACE AT ALL'));
    expect(kRecipeGenSystem, contains('(10) garmentStyle'));
    expect(kRecipeGenSystem, contains('(11) edgeLight'));
    // 精简版必须给默认值指导，弱模型照抄 schema 示例即可。
    expect(kRecipeGenSystemLite, contains('RENDER QUALITY'));
    expect(kRecipeGenSystemLite, contains('16 for a single-colour character'));
    // colorLimit 区间只有一处定义：12–24，与扩写槽对齐。
    expect(kRecipeGenSystemLite, contains('inside 12-24'));
  });

  test('v9 提示词给出调色板蓝图、接缝清单与输出前自检', () {
    expect(kRecipeGenSystem, contains('V9 PALETTE BLUEPRINT'));
    expect(kRecipeGenSystem, contains('10+ keys'));
    expect(kRecipeGenSystem, contains('skinShade'));
    expect(kRecipeGenSystem, contains('FACE WIRING'));
    expect(kRecipeGenSystem, contains('jaw = skinShade'));
    expect(kRecipeGenSystem, contains('SEAMS — draw the ones'));
    expect(kRecipeGenSystem, contains('SELF-CHECK before emitting JSON'));
    expect(kRecipeGenSystemLite, contains('Write 10+ palette keys'));
    expect(kRecipeGenSystemLite, contains('Seams: draw the ones'));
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

  group('presetZoneColors（内置配方反查分区色，当半身像先验）', () {
    test('超人：给得出靴/腰带/内层色，且都是合法 hex', () {
      final zones = presetZoneColors('超人');
      expect(zones, isNotNull);
      expect(zones!.containsKey('boots'), isTrue);
      expect(zones.containsKey('belt'), isTrue);
      expect(zones.containsKey('inner_garment'), isTrue);
      for (final v in zones.values) {
        expect(RegExp(r'^#[0-9A-F]{6}$').hasMatch(v), isTrue, reason: '$v 不是 #RRGGBB');
      }
    });

    test('未知角色返回 null，不瞎造一套色', () {
      expect(presetZoneColors('一只企鹅'), isNull);
    });

    test('带额外描述就不算 canonical，也不给先验', () {
      expect(presetZoneColors('赛博朋克超人'), isNull);
    });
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

  test('误放进 outer 的 colorLimit 被提到顶层，限色不失效', () {
    // 真实 API 实测：模型把 "colorLimit": 22 写进了 outer 对象，
    // 顶层没有。解析器只读顶层 → 限色失效 → 色数从 30 膨胀到 300+。
    const raw = '''{
      "name": "机械师", "palette": {"base": "#2A4A32"},
      "head": {"base": "base"}, "body": {"base": "base"},
      "arms": {"base": "base"}, "legs": {"base": "base"},
      "outer": {"colorLimit": 22, "garmentStyle": "open"},
      "cape": {"enabled": false}, "shading": "ramp"
    }''';
    final r = parseRecipeResponse(raw);
    expect(r.colorLimit, 22);
    expect(r.outer.garmentStyle, 'open');
  });

  test('非法枚举值归一化：带竖线的说明串和发明的花纹都不生效', () async {
    // 真实 API 实测：模型把 schema 的枚举说明当值抄下来
    // eyeStyle="detailed|none"、crest="accent|none"、pattern="dragon"。
    // 这些值渲染器一律不认识，静默失效比报错更难排查。
    final bad = <String, dynamic>{
      'name': '测试',
      'palette': {'base': '#C8CCD4'},
      'head': {
        'base': 'skin',
        'eyeStyle': 'detailed|none',
        'crestStyle': 'center|none',
        'mouthStyle': 'smile|none',
      },
      'body': {'base': 'base', 'pattern': 'dragon'},
      'arms': {'base': 'base', 'pattern': 'none'},
      'legs': {'base': 'base', 'pattern': 'none'},
      'outer': {'garmentStyle': 'full|outline', 'hemCut': 'ragged|none', 'rampSteps': 9},
      'cape': {'style': 'plain|emblem'},
      'shading': 'ramp',
    };
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {'content': jsonEncode(bad)}
          }
        ]
      });
    });
    final r = await generateRecipe(cfgFor('siliconflow'), '测试',
        model: 'm', client: client);
    expect(r.head.eyeStyle, 'detailed', reason: '取竖线前第一个合法值');
    expect(r.head.crestStyle, 'center');
    expect(r.head.mouthStyle, 'smile');
    expect(r.body.pattern, 'none', reason: 'dragon 不是渲染器认识的花纹');
    expect(r.outer.garmentStyle, 'full');
    expect(r.outer.hemCut, 'ragged');
    expect(r.outer.rampSteps, 6, reason: '9 越界，夹到上限 6');
    expect(r.cape.style, 'plain');
  });

  test('决策槽端到端：扩写的渲染决策整段传入配方请求', () async {
    // 扩写产出两段，第二段是「key = value - reason」决策列表。
    // 它必须原样带到配方请求里，否则前面的扩写等于白做。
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
    const brief = 'Sun Wukong, golden monkey king, tiger-skin skirt.\n'
        'motif = monkey - round head + fur outline + circlet\n'
        'rampSteps = 6 - fur needs fine gradation\n'
        'edgeLight = true - dark fur body\n'
        'eyeStyle = detailed - visible expressive face\n'
        'garmentStyle = open - open tiger-skin skirt\n'
        'hemCut = ragged - fur trim\n'
        'colorLimit = 20 - fur + gold + red\n'
        'seams = chest=accent, shoulder=accent, belt=accent2, boot=dark\n'
        'pattern = none - no print described';
    await generateRecipe(cfgFor('siliconflow'), brief, model: 'm',
        client: client);
    final body = jsonDecode(captured!.body) as Map<String, dynamic>;
    final userContent =
        ((body['messages'] as List).last as Map)['content'] as String;
    expect(userContent, contains('eyeStyle = detailed'));
    expect(userContent, contains('garmentStyle = open'));
    expect(userContent, contains('hemCut = ragged'));
    expect(userContent, contains('colorLimit = 20'));
  });

  test('决策槽端到端：模型按决策槽填出的字段被正确解析', () async {
    // 决策槽只有落进 JSON 才算生效。这条锁定「槽位名 → 字段名」的映射：
    // eyeStyle→head，garmentStyle/hemCut/rampSteps/edgeLight→outer，
    // colorLimit→顶层。
    final decided = <String, dynamic>{
      'name': 'Sun Wukong',
      'palette': {
        'base': '#B8763C',
        'dark': '#6E4220',
        'light': '#D8A870',
        'accent': '#D4A82C',
        'accent2': '#8E6E1C',
        'eye': '#3C2410',
        'glow': '#F0D060',
        'trim': '#2A1808',
        'skin': '#E8C098',
        'fur': '#8A5A32',
      },
      'head': {
        'base': 'skin',
        'crest': 'accent',
        'crestStyle': 'stripe',
        'eyeStyle': 'detailed',
        'jaw': 'dark',
        'brow': 'fur',
        'mouth': 'trim',
        'mouthStyle': 'grin',
      },
      'body': {'base': 'base', 'chest': 'accent', 'side': 'dark'},
      'arms': {'base': 'dark', 'shoulder': 'accent'},
      'legs': {'base': 'dark', 'boot': 'trim', 'belt': 'accent2'},
      'outer': {
        'hat': 'fur',
        'hatStyle': 'hair',
        'garmentStyle': 'open',
        'hemCut': 'ragged',
        'rampSteps': 6,
        'edgeLight': true,
      },
      'cape': {'enabled': false},
      'shading': 'ramp',
      'noise': 0.08,
      'colorLimit': 20,
    };
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {'content': jsonEncode(decided)}
          }
        ]
      });
    });
    final r = await generateRecipe(cfgFor('siliconflow'), '孙悟空',
        model: 'm', client: client);
    expect(r.head.eyeStyle, 'detailed');
    expect(r.outer.garmentStyle, 'open');
    expect(r.outer.hemCut, 'ragged');
    expect(r.outer.rampSteps, 6);
    expect(r.outer.edgeLight, isTrue);
    expect(r.colorLimit, 20);
  });

  group('皮肤生成模型独立取值', () {
    test('填了皮肤生成模型就用它，不用汉化模型', () {
      final e = EngineConfig()..model = 'Qwen/Qwen2.5-7B-Instruct';
      expect(
        skinDesignModel(e, 'deepseek-ai/DeepSeek-V4.1-Flash'),
        'deepseek-ai/DeepSeek-V4.1-Flash',
      );
    });

    test('老配置没填皮肤模型时回退汉化模型，保持升级前行为', () {
      final e = EngineConfig()..model = 'glm-4-flash';
      expect(skinDesignModel(e, ''), 'glm-4-flash');
      expect(skinDesignModel(e, '   '), 'glm-4-flash');
    });

    test('modelOverride 传空字符串时仍回退，不误覆盖', () {
      final e = EngineConfig()..model = 'gpt-4o-mini';
      expect(skinDesignModel(e, ''), 'gpt-4o-mini');
    });
  });

  group('花纹色自动选取（不再由模型输出）', () {
    Map<String, String> pal(Map<String, String> extra) => {
          'base': '#3A3230',
          'cloth': '#3A3230',
          'dark': '#242020',
          'light': '#E8E0D8',
          'accent': '#F2B233',
          'accent2': '#2B5FA8',
          'eye': '#12100C',
          'glow': '#8A929E',
          'trim': '#0A0A0E',
          'skin': '#E8C8B0',
          'hair': '#625C58',
          ...extra,
        };

    test('深棕底会选到色相明显不同的强调色，而不是同色系明度档', () {
      final picked = pickPatternColorName(pal({}), baseName: 'cloth');
      // dark 与底色同色相只差明度，按规则应被「同色相打折」，不该胜出
      expect(picked, isNot('dark'));
      expect(picked, isNot('skin'), reason: '肤色不该当花纹色');
      expect(picked, isNot('eye'), reason: '眼色不该当花纹色');
    });

    test('底色极暗时选浅色，极亮时选深色（保证肉眼可见）', () {
      final darkBase = pickPatternColorName(
          {...pal({}), 'cloth': '#0A0A10'}, baseName: 'cloth');
      final lightBase = pickPatternColorName(
          {...pal({}), 'cloth': '#F0EEE8'}, baseName: 'cloth');
      expect(darkBase, isNot(lightBase),
          reason: '一深一浅的底色应选出不同的方向');
    });

    test('所有候选都区分不出时保留原值，不为了「自动」而降级', () {
      final flat = {
        'base': '#808080',
        'cloth': '#808080',
        'dark': '#7E7E7E',
        'light': '#828282',
        'accent': '#7F7F7F',
        'accent2': '#818181',
        'glow': '#808080',
        'trim': '#7D7D7D',
        'skin': '#808080',
        'hair': '#808080',
        'eye': '#808080',
      };
      expect(pickPatternColorName(flat, baseName: 'cloth', current: 'accent2'),
          'accent2');
    });

    test('autoPickPatternColors 只改已启用纹样的部位', () {
      final recipe = parseRecipeResponse(jsonEncode({
        'name': 't',
        'palette': pal({}),
        'body': {'base': 'cloth', 'pattern': 'stripeH', 'patternColor': 'accent2'},
        'arms': {'base': 'cloth', 'pattern': 'none', 'patternColor': 'accent2'},
        'legs': {'base': 'cloth', 'pattern': 'none', 'patternColor': 'accent2'},
      }));
      final out = autoPickPatternColors(recipe);
      expect(out.body.pattern, 'stripeH');
      // 未启用纹样的部位：原值不动
      expect(out.arms.patternColor, 'accent2');
      expect(out.legs.patternColor, 'accent2');
      // 启用了纹样的部位：必须换成调色板里真实存在的色名
      expect(out.palette.containsKey(out.body.patternColor), isTrue);
    });

    test('normalizeRenderFields 注入 ramp / trimOutline / legs.base', () {
      // 提示词里已删掉这三个恒定字段，模型不会再写；生成路径必须补回来。
      final r = parseRecipeResponse(jsonEncode({
        'name': '注入',
        'palette': pal({}),
        'body': {'base': 'cloth'},
        'legs': {'base': 'cloth'},
      }));
      final out = normalizeRenderFields(r);
      expect(out.shading, 'ramp');
      expect(out.outer.trimOutline, isTrue);
      expect(out.legs.base, 'cloth');
    });

    test('legs.base 缺失时回落到 body.base，不硬编码 cloth', () {
      // cloth 是模型自起的材质色名，别的调色板不一定有；回落到 body.base
      // 才是「同为衣服色」的正确表达。
      final r = parseRecipeResponse(jsonEncode({
        'name': '回落',
        'palette': pal({'rust': '#8A4B2A'}),
        'body': {'base': 'rust'},
        'legs': {},
      }));
      expect(normalizeRenderFields(r).legs.base, 'rust');
    });

    test('显式写的 legs.base 不被覆盖', () {
      final r = parseRecipeResponse(jsonEncode({
        'name': '保留',
        'palette': pal({}),
        'body': {'base': 'cloth'},
        'legs': {'base': 'dark'},
      }));
      expect(normalizeRenderFields(r).legs.base, 'dark');
    });

    test('三个衣服色底盘缺失时统一注入，且三部位一致', () {
      // body/arms/legs.base 已从提示词移除，模型不再写；必须由渲染侧补齐，
      // 否则会落到 Dart 默认值 'base'（那不是调色板里的色名，会画成灰）。
      final r = parseRecipeResponse(jsonEncode({
        'name': '全缺',
        'palette': pal({}),
        'body': {},
        'arms': {},
        'legs': {},
      }));
      final out = normalizeRenderFields(r);
      expect(out.body.base, 'cloth');
      expect(out.arms.base, 'cloth');
      expect(out.legs.base, 'cloth');
    });

    test('三部位底盘以首个有效值为准，保证不出现两块不同的衣服色', () {
      final r = parseRecipeResponse(jsonEncode({
        'name': '推导',
        'palette': pal({'rust': '#8A4B2A'}),
        'body': {'base': 'rust'},
        'arms': {},
        'legs': {},
      }));
      final out = normalizeRenderFields(r);
      expect(out.body.base, 'rust');
      expect(out.arms.base, 'rust');
      expect(out.legs.base, 'rust');
    });

    test('bare-chested 的 body.base=skin 是真实决策，必须保留', () {
      // Emberfist Fighter 就是这种配方：上身裸露，胸口另给具体 hex。
      // 这是 208 个配方里 body.base 唯一的例外，不能被注入逻辑抹平。
      final r = parseRecipeResponse(jsonEncode({
        'name': '裸露上身',
        'palette': pal({}),
        'body': {'base': 'skin', 'chest': '#D8502A'},
        'arms': {},
        'legs': {},
      }));
      final out = normalizeRenderFields(r);
      expect(out.body.base, 'skin');
      // skin 是上身的特例，不能传染给四肢——四肢仍是衣服色。
      expect(out.arms.base, 'cloth');
      expect(out.legs.base, 'cloth');
    });

    test('normalizeRenderFields 对已启用纹样的部位挑出可见花纹色', () {
      final recipe = parseRecipeResponse(jsonEncode({
        'name': 'thief',
        'palette': pal({}),
        'body': {'base': 'cloth', 'pattern': 'stripeH', 'patternColor': 'accent'},
        'arms': {'base': 'cloth', 'pattern': 'none'},
        'legs': {'base': 'cloth', 'pattern': 'none'},
      }));
      final out = normalizeRenderFields(recipe);
      expect(out.body.pattern, 'stripeH');
      expect(out.palette.containsKey(out.body.patternColor), isTrue);
      // 未启用纹样的部位不该被动到
      expect(out.arms.pattern, 'none');
      expect(out.legs.pattern, 'none');
    });
  });

  group('恒定字段不再由模型输出', () {
    test('配方提示词要求模型不要写 shading / trimOutline / patternColor', () {
      expect(kRecipeGenSystem.contains('do NOT emit a "shading" field'), isTrue);
      expect(kRecipeGenSystem.contains('do NOT emit "patternColor"'), isTrue);
      expect(kRecipeGenSystem.contains('do not emit them'), isTrue);
    });

    test('精简提示词同样声明这三个字段不归模型管', () {
      expect(kRecipeGenSystemLite.contains('Do NOT emit "shading"'), isTrue);
      expect(kRecipeGenSystemLite.contains('patternColor'), isTrue);
    });

    test('解析层不偷偷改语义：缺 shading 仍是 flat', () {
      // 默认值必须保持 flat。`const SkinRecipe()` 与大量最小配方以它为基准，
      // 把默认值改成 ramp 会在渲染层引发大面积静默变化（21 条渲染测试会挂）。
      // ramp 由生成路径的 normalizeRenderFields() 注入，不归解析层管。
      final r = parseRecipeResponse(jsonEncode({'name': 'x'}));
      expect(r.shading, 'flat');
    });

    test('解析层同样不改 legs.base 语义：缺失仍是 base', () {
      final r = parseRecipeResponse(jsonEncode({'name': 'x'}));
      expect(r.legs.base, 'base');
    });

    test('眉毛配额：100 个不同名字下 wide 是最大档，straight 不再垄断', () {
      // 真人有眉的 117 张里，最宽一行 6px 占 52%、4px 只占 12%。
      // 旧版 browStyle 100% 是 straight（模型从不写这个字段），等于把
      // 52% 的宽眉全画成了 12% 的窄眉。这条测试钉住稀释后的档位分布。
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilateBrowBudget('straight', 'probe-$i');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['wide']! > counts['straight']!, isTrue,
          reason: '宽眉应当是最大档，实测 $counts');
      expect(counts['straight']! < 40, isTrue, reason: '实测 $counts');
      expect(counts.containsKey('thin'), isTrue);
      expect(counts.containsKey('arched'), isTrue);
    });

    test('眉毛配额只改判 straight，模型明确写的形状原样保留', () {
      for (final s in ['wide', 'thick', 'thin', 'angry', 'sad', 'arched']) {
        expect(dilateBrowBudget(s, 'any-name-123'), s);
      }
    });

    test('嘴型配额：100 个不同名字下 line 不再垄断，smile/wide 各占一成以上', () {
      // 实测 29 条配方里 mouthStyle 100% 是 line：模型不写这个字段，白名单
      // 又把 wide/open/smirk 吞回 line。真人的嘴靠形态分开，不该全是一条。
      // 注意不要钉「smile 一定是最大档」——100 个样本下 smile 和 wide 会
      // 互相咬住（实测 16 : 15），那是抽样噪声，不是回归。
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilateMouthBudget('line', 'probe-$i');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['line']! < 40, isTrue, reason: '实测 $counts');
      expect(counts['smile']! >= 12, isTrue, reason: '实测 $counts');
      expect(counts['wide']! >= 10, isTrue, reason: '实测 $counts');
      expect(counts.length >= 7, isTrue, reason: '实测 $counts');
    });

    test('嘴型配额只改判 line', () {
      for (final s in ['smile', 'wide', 'open', 'grim', 'smirk', 'grin',
          'fang', 'pout', 'lips']) {
        expect(dilateMouthBudget(s, 'any-name-123'), s);
      }
    });

    test('下颌配额：100 个名字下四档全部出现，plain 不过半', () {
      // 实测 29 条配方里 jawline 和 chin 一次都没出现（plain 26 / round 3），
      // 两档实现好了却永远不被选中。这条钉住「四档必须都在」。
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilateJawBudget('plain', 'probe-$i');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['plain']! < 50, isTrue, reason: '实测 $counts');
      expect(counts.length, 4, reason: '实测 $counts');
      expect(counts['chin']! >= 10, isTrue, reason: '实测 $counts');
      expect(counts['jawline']! >= 15, isTrue, reason: '实测 $counts');
    });

    test('帽子配额：cap 放 22% 出来，其余帽型一律不动', () {
      // 帽子画在外层贴图上，正面会盖住内层头发的上两行，是「头都一个样」
      // 的另一半原因。只敢动 cap —— helmet/hood 是描述真正驱动的。
      var hair = 0;
      for (var i = 0; i < 100; i++) {
        final s = dilateHatBudget('cap', 'probe-$i');
        if (s == 'hair') hair++;
      }
      expect(hair >= 12 && hair <= 32, isTrue, reason: '实测 hair=$hair');
      for (final keep in ['helmet', 'hood', 'hair', 'auto']) {
        expect(dilateHatBudget(keep, 'probe-0'), keep);
      }
    });

    test('发型配额：short/bob 被拉开，露额档 swept 必须出现', () {
      // 实测 100 条里 short 46 + bob 22 = 68%，头部上半永远一个样。
      // 真人 115 张里「完全不遮额头」(frontRows=0) 占 34%，是最大一档，
      // 而旧 12 档最小也遮 1 行 —— swept 就是补这个洞的。
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilateHairBudget('short', 'probe-$i');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['short']! < 20, isTrue, reason: '实测 $counts');
      expect(counts['swept']! >= 8, isTrue, reason: '实测 $counts');
      expect(counts['bang']! >= 5, isTrue, reason: '实测 $counts');
      expect(counts.length >= 8, isTrue, reason: '实测 $counts');
      // 非齐刘海（斜分/中分/碎/蓬乱）必须是主流：真人绝大多数刘海不是一条水平线。
      final diag = (counts['part'] ?? 0) +
          (counts['partR'] ?? 0) +
          (counts['curtain'] ?? 0) +
          (counts['wispy'] ?? 0) +
          (counts['messy'] ?? 0);
      expect(diag >= 45, isTrue, reason: '非齐刘海合计 $diag / $counts');
      expect((counts['curtain'] ?? 0) >= 5, isTrue, reason: '实测 $counts');
      // 被描述真正驱动的档位一律放行，不能被稀释碰到。
      for (final keep in ['none', 'mohawk', 'bun', 'bang', 'long', 'swept']) {
        expect(dilateHairBudget(keep, 'probe-0'), keep);
      }
    });

    test('发色抬底 + 上移配额：纯黑只抬 60%，中段 45% 上移到 0.23-0.33', () {
      double lum(String hex) {
        final v = int.parse(hex.substring(1), radix: 16);
        return (0.299 * ((v >> 16) & 0xFF) +
                0.587 * ((v >> 8) & 0xFF) +
                0.114 * (v & 0xFF)) /
            255.0;
      }

      // 实测 250 条里纯黑（<0.10）占 26%，真人 16.4%，叠上 swept/long 的
      // 大面积发型后头顶糊成一块。抬底但只抬 60%，留一部分真黑回去。
      var lifted = 0;
      for (var i = 0; i < 50; i++) {
        final out = liftHairTone('#0B0B10', 'probe-black-$i');
        if (out == '#0B0B10') continue;
        lifted++;
        expect(lum(out) >= 0.125 && lum(out) <= 0.20, isTrue,
            reason: '$out (${lum(out).toStringAsFixed(3)})');
      }
      expect(lifted >= 20 && lifted <= 40, isTrue, reason: '实测 $lifted/50');

      // 0.085-0.105 已经读得出是黑发，原样保留。
      for (final keep in ['#202020', '#232323']) {
        expect(liftHairTone(keep, 'probe-7'), keep);
      }
      // 已经够亮的一律原样返回，不碰角色既定的发色。
      for (final keep in ['#3B2A1E', '#8C7A66', '#C8B08A', '#FFFFFF']) {
        expect(liftHairTone(keep, 'probe-7'), keep);
      }
      // 同名同结果（确定性，才可复现）。
      expect(liftHairTone('#0B0B10', 'a'), liftHairTone('#0B0B10', 'a'));
      // 非法输入不能被改坏。
      expect(liftHairTone('', 'a'), '');
      expect(liftHairTone('none', 'a'), 'none');

      // 上移配额：只动 0.105-0.22 这一段，约 45% 抬到 0.23-0.33。
      var moved = 0;
      for (var i = 0; i < 60; i++) {
        final src = '#3B2A1E'; // 明度约 0.18，落在 0.105-0.22 区间内
        final out = dilateHairToneBudget(src, 'probe-mid-$i');
        if (out == src) continue;
        moved++;
        expect(lum(out) >= 0.225 && lum(out) <= 0.34, isTrue,
            reason: '$out (${lum(out).toStringAsFixed(3)})');
      }
      expect(moved >= 15 && moved <= 40, isTrue, reason: '实测 $moved/60');
      // 区间外一律不碰。
      expect(dilateHairToneBudget('#0B0B10', 'probe-3'), '#0B0B10');
      expect(dilateHairToneBudget('#C8A052', 'probe-3'), '#C8A052');
    });

    test('中段减压：0.22-0.38 抽 26% 推到浅/亮，不往深推', () {
      double lum(String hex) {
        final v = int.parse(hex.substring(1), radix: 16);
        return (0.299 * ((v >> 16) & 0xFF) +
                0.587 * ((v >> 8) & 0xFF) +
                0.114 * (v & 0xFF)) /
            255.0;
      }

      // 加范例后中段挤到 46%（真人 25%），浅只有 7%（真人 18%）。
      // '#5C4A3A' 明度约 0.30，落在目标区间内。
      var moved = 0;
      var toLight = 0;
      var toBright = 0;
      var toDark = 0;
      for (var i = 0; i < 100; i++) {
        const src = '#5C4A3A';
        final out = dilateHairMidBudget(src, 'probe-head-$i');
        if (out == src) continue;
        moved++;
        final v = lum(out);
        if (v >= 0.38 && v < 0.55) {
          toLight++;
        } else if (v >= 0.55) {
          toBright++;
        } else {
          toDark++;
        }
        expect(v >= 0.38, isTrue, reason: '不该往深推：$out (${v.toStringAsFixed(3)})');
      }
      expect(moved >= 20 && moved <= 35, isTrue, reason: '实测 $moved/100');
      expect(toLight > toBright, isTrue,
          reason: '浅应多于亮（3:1）：浅 $toLight / 亮 $toBright');
      expect(toDark, 0, reason: '有 $toDark 条被推进深档');
      expect(toBright >= 5, isTrue, reason: '亮只有 $toBright 条');

      // 区间外一律不碰。
      for (final keep in ['#0B0B10', '#2E221A', '#C8A052', '#FFFFFF']) {
        expect(dilateHairMidBudget(keep, 'probe-3'), keep);
      }
      // 同名同结果（确定性）。
      expect(dilateHairMidBudget('#5C4A3A', 'a'),
          dilateHairMidBudget('#5C4A3A', 'a'));
      // 非法输入不能被改坏。
      expect(dilateHairMidBudget('', 'a'), '');
      expect(dilateHairMidBudget('none', 'a'), 'none');
    });

    test('眼轮廓配额：只在 detailed 生效，显式写的形状原样保留', () {
      // 其它眼型没有四行结构可改，_applyEyeShape 第一行就 return，
      // 写了也是空转——必须在抽取层就压回 auto，别让配方和外观对不上。
      expect(dilateEyeShapeBudget('auto', 'probe-0', 'lidded'), 'auto');
      expect(dilateEyeShapeBudget('auto', 'probe-0', 'visor'), 'auto');
      expect(dilateEyeShapeBudget('sharp', 'probe-0', 'detailed'), 'sharp');
      // lidded 也有行结构，2026-12 起同样放开（它占 52%，是最大群体）。
      expect(dilateEyeShapeBudget('sharp', 'probe-0', 'lidded'), 'sharp');
      expect(dilateEyeShapeBudget('almond', 'probe-0', 'narrow'), 'auto');
    });

    test('眼轮廓配额：100 个 detailed 名字下五档都出现，auto 不过六成', () {
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilateEyeShapeBudget('auto', 'probe-$i', 'detailed');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['auto']! < 60, isTrue, reason: '实测 $counts');
      expect(counts.length >= 4, isTrue, reason: '实测 $counts');
      expect(counts.containsKey('sharp'), isTrue, reason: '实测 $counts');
      expect(counts.containsKey('wide'), isTrue, reason: '实测 $counts');
    });

    test('瞳孔配额：vertical / none 这类强信号占比必须压低', () {
      // 给普通人一张竖瞳脸比给一张平脸更违和，所以这两档权重刻意小。
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilatePupilBudget('auto', 'probe-$i', 'detailed');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['auto']! < 70, isTrue, reason: '实测 $counts');
      expect(counts['vertical']! < 20, isTrue, reason: '实测 $counts');
      expect(counts['none']! < 20, isTrue, reason: '实测 $counts');
      expect(dilatePupilBudget('auto', 'probe-0', 'lidded'), 'auto');
    });

    test('鼻型配额：100 个名字下 bridge 必须出现且不少于两成', () {
      // 真人 201 张里 59% 有鼻影，其中两行深鼻影占 74%——bridge 最接近
      // 真人主流，但在 29 条配方里出现 0 次。
      final counts = <String, int>{};
      for (var i = 0; i < 100; i++) {
        final s = dilateNoseBudget('dot', 'probe-$i');
        counts[s] = (counts[s] ?? 0) + 1;
      }
      expect(counts['bridge']! >= 20, isTrue, reason: '实测 $counts');
      expect(counts['line']! >= 20, isTrue, reason: '实测 $counts');
      expect(counts['dot']! < 50, isTrue, reason: '实测 $counts');
    });

  });
  group('截断与思考模型防护', () {
    Map<String, dynamic> respBody(
      String content, {
      String finish = 'stop',
      String? reasoning,
    }) {
      return {
        'choices': [
          {
            'finish_reason': finish,
            'message': {
              'content': content,
              'reasoning_content': ?reasoning,
            },
          }
        ],
      };
    }

    test('智谱地址请求体带 thinking.type=disabled', () async {
      final bodies = <Map<String, dynamic>>[];
      final client = _MockClient((req) async {
        bodies.add(
          jsonDecode((req as http.Request).body) as Map<String, dynamic>,
        );
        return jsonResponse(respBody(jsonEncode(recipeJson)));
      });
      await generateRecipe(
        cfgFor('zhipu'),
        '测试',
        model: 'glm-4.7-flash',
        client: client,
      );
      expect(bodies.single['thinking'], {'type': 'disabled'});
      expect(bodies.single['max_tokens'], 2400);
    });

    test('智谱 glm-5.3 系列改发 reasoning_effort=low', () async {
      final bodies = <Map<String, dynamic>>[];
      final client = _MockClient((req) async {
        bodies.add(
          jsonDecode((req as http.Request).body) as Map<String, dynamic>,
        );
        return jsonResponse(respBody(jsonEncode(recipeJson)));
      });
      await generateRecipe(
        cfgFor('zhipu'),
        '测试',
        model: 'glm-5.3-flash',
        client: client,
      );
      expect(bodies.single.containsKey('thinking'), isFalse);
      expect(bodies.single['reasoning_effort'], 'low');
    });

    test('finish_reason=length 时翻倍 max_tokens 重试一次并成功', () async {
      final tokens = <int>[];
      final client = _MockClient((req) async {
        final body =
            jsonDecode((req as http.Request).body) as Map<String, dynamic>;
        tokens.add(body['max_tokens'] as int);
        if (tokens.length == 1) {
          return jsonResponse(respBody('{"name": "cut', finish: 'length'));
        }
        return jsonResponse(respBody(jsonEncode(recipeJson)));
      });
      final r = await generateRecipe(
        cfgFor('siliconflow'),
        '测试',
        model: 'm',
        client: client,
      );
      expect(tokens, [2400, 4800]);
      expect(r.name, '迪迦奥特曼 复合型');
    });

    test('持续截断时抛出明确的截断异常', () async {
      final client = _MockClient(
        (req) async => jsonResponse(respBody('{"name": "cut', finish: 'length')),
      );
      await expectLater(
        generateRecipe(cfgFor('siliconflow'), '测试', model: 'm', client: client),
        throwsA(predicate(
          (e) => e is RecipeGenException && e.message.contains('截断'),
        )),
      );
    });

    test('content 为空但有 reasoning_content 时重试并成功', () async {
      var calls = 0;
      final client = _MockClient((req) async {
        calls++;
        if (calls == 1) {
          return jsonResponse(respBody(
            '',
            finish: 'length',
            reasoning: 'thinking...',
          ));
        }
        return jsonResponse(respBody(jsonEncode(recipeJson)));
      });
      final r = await generateRecipe(
        cfgFor('siliconflow'),
        '测试',
        model: 'm',
        client: client,
      );
      expect(calls, 2);
      expect(r.name, '迪迦奥特曼 复合型');
    });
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
