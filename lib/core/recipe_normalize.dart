part of 'recipe_generator.dart';

/// 把模型写出的非法枚举值收敛回渲染器认识的范围。
///
/// 实测的两种幻觉：
///   1. 把 schema 里的枚举**说明**当成值抄下来：`eyeStyle="detailed|none"`、
///      `crest="accent|none"`、`mouthStyle="smile|none"`。带竖线的值渲染器
///      一律不认识，等于这些字段全失效——比留空还糟，因为日志看不出错。
///   2. 发明新枚举：`pattern="dragon"`。渲染器只认 8 种固定花纹，其它值
///      静默变成「无花纹」。
///
/// 这里按字段白名单做确定性归一化：合法值原样保留，非法值回退到安全默认。
/// 只动枚举字段，不碰配色——配色有自己的兜底逻辑。
SkinRecipe normalizeEnumFields(SkinRecipe r) {
  final json = r.toJson();

  String pick(String raw, List<String> allowed, String fallback) {
    // 去掉模型偶尔带的引号/空白；带 | 的说明串先切成候选，取第一个合法的。
    for (final part in raw.split('|')) {
      final v = part.trim().replaceAll('"', '').replaceAll("'", '');
      if (allowed.contains(v)) return v;
    }
    return fallback;
  }

  final head = json['head'] as Map<String, dynamic>;
  head['eyeStyle'] = dilateEyeBudget(
      pick(head['eyeStyle'] as String? ?? '',
          const [
            'detailed',
            'lidded',
            'upturn',
            'narrow',
            'dot',
            'oval',
            'visor',
            'none'
          ],
          'lidded'),
      r.name);
  head['crestStyle'] = pick(head['crestStyle'] as String? ?? '',
      const ['center', 'horns', 'stripe', 'none'], 'none');
  // 眉毛形状过去完全没有归一化：模型给什么就渲染什么，而它几乎从不写这个
  // 字段，于是 100% 落到默认值 straight。这里加白名单 + 配额稀释。
  head['browStyle'] = dilateBrowBudget(
      pick(head['browStyle'] as String? ?? '',
          const [
            'straight',
            'wide',
            'thick',
            'thin',
            'angry',
            'sad',
            'arched'
          ],
          'straight'),
      r.name);
  head['mouthStyle'] = dilateMouthBudget(
      pick(head['mouthStyle'] as String? ?? '',
          const [
            'line',
            'smile',
            'wide',
            'open',
            'grim',
            'smirk',
            'grin',
            'fang',
            'pout',
            'lips'
          ],
          'line'),
      r.name);
  // hairStyle 此前连白名单都没有：模型写错一个词，渲染器就落到 default，
  // 整个头发不画（等于光头）。这里补上白名单，再做配额稀释。
  head['hairStyle'] = dilateHairBudget(
      pick(head['hairStyle'] as String? ?? '', const [
        'none', 'hair', 'short', 'crop', 'side', 'bob', 'long', 'bang',
        'mohawk', 'bun', 'twintail', 'slick', 'swept', 'spiky', 'bowl',
        'part', 'partR', 'curtain', 'wispy', 'messy', 'longpart', 'longpartR',
        'ponytail',
      ], 'short'),
      r.name);
  if (head['hairStyle'] != 'none') {
    // 发长/发量：模型几乎总是照抄示例里的 0，所以「0 或缺失」一律当成
    // 没给信息，用按名字散开的档位补上；真给了非 0 值就尊重模型。
    final shape = dilateHairShape(head['hairStyle'] as String, r.name);
    double? dial(Object? raw) {
      final v = raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
      return v;
    }

    final lenRaw = dial(head['hairLength']);
    final volRaw = dial(head['hairVolume']);
    head['hairLength'] =
        (lenRaw == null || lenRaw == 0 ? shape.length : lenRaw)
            .clamp(0.0, 1.0)
            .toDouble();
    head['hairVolume'] =
        (volRaw == null || volRaw == 0 ? shape.volume : volRaw)
            .clamp(-1.0, 1.0)
            .toDouble();
  } else {
    head.remove('hairLength');
    head.remove('hairVolume');
  }
  // 嘴宽 / 眼距：同一套逻辑——「0 或缺失」当成没给信息，按名字散档；
  // 模型真给了非 0 值就尊重。
  {
    final shape = dilateFaceShape(r.name);
    double? dial(Object? raw) =>
        raw is num ? raw.toDouble() : double.tryParse('${raw ?? ''}');
    final wRaw = dial(head['mouthWidth']);
    final gRaw = dial(head['eyeGap']);
    head['mouthWidth'] =
        (wRaw == null || wRaw == 0 ? shape.mouthWidth : wRaw)
            .clamp(-1.0, 1.0)
            .toDouble();
    head['eyeGap'] = (gRaw == null || gRaw == 0 ? shape.eyeGap : gRaw)
        .clamp(-1.0, 1.0)
        .toDouble();
  }
  // 发色：先抬底（纯黑→有明度的深色），再把深色区的一部分上移到中明度。
  // 理由与阈值见 liftHairTone / dilateHairToneBudget。
  if (head['hairStyle'] != 'none') {
    head['hairHex'] = dilateHairMidBudget(
        dilateHairToneBudget(
            liftHairTone(head['hairHex'] as String? ?? '', r.name), r.name),
        r.name);
  }
  // v12 面部特征：A 组填空白行、B 组眼型结构化。
  // 全部回退到「不生效」值（plain / auto / none），所以旧配方解析进来外观不变。
  head['jawStyle'] = dilateJawBudget(
      pick(head['jawStyle'] as String? ?? '',
          const ['plain', 'round', 'jawline', 'chin'], 'plain'),
      r.name);
  // noseStyle 之前连白名单都没有：模型写 dot/line/bridge 之外的任何值都会
  // 直接落到渲染器的 else 分支（当成 line），而 bridge 在 29 条里一次没出现。
  head['noseStyle'] = dilateNoseBudget(
      pick(head['noseStyle'] as String? ?? '',
          const ['dot', 'line', 'bridge'], 'dot'),
      r.name);
  // eyeShape / pupilStyle：默认值 auto 就是「不指定」，所以口径和 browStyle
  // 一样——只改判默认值，显式写的具体形状原样保留。
  //
  // 注意**不能用「原始字符串是否为空」判断**：这里拿到的 json 是 `r.toJson()`
  // 的产物，缺失字段已经被补成默认值了，判空永远为假。第一版就是这么写错的，
  // 结果 29 条配方里 eyeShape 一次都没被稀释过。
  head['eyeShape'] = dilateEyeShapeBudget(
      pick(head['eyeShape'] as String? ?? '',
          const ['auto', 'almond', 'round', 'sharp', 'wide', 'half'], 'auto'),
      r.name,
      head['eyeStyle'] as String? ?? '');
  head['pupilStyle'] = dilatePupilBudget(
      pick(head['pupilStyle'] as String? ?? '',
          const ['auto', 'vertical', 'round', 'none', 'slit'], 'auto'),
      r.name,
      head['eyeStyle'] as String? ?? '');

  const patterns = ['none', 'stripeH', 'stripeV', 'checker', 'plaid', 'dots', 'diamond', 'hem'];
  for (final part in ['body', 'arms', 'legs']) {
    final m = json[part] as Map<String, dynamic>;
    m['pattern'] = pick(m['pattern'] as String? ?? '', patterns, 'none');
  }

  final outer = json['outer'] as Map<String, dynamic>;
  outer['garmentStyle'] = pick(outer['garmentStyle'] as String? ?? '',
      const ['auto', 'panel', 'full', 'outline', 'open', 'sleeve'], 'auto');
  outer['hemCut'] = pick(outer['hemCut'] as String? ?? '',
      const ['none', 'ragged', 'split', 'asym'], 'none');
  outer['hatStyle'] = dilateHatBudget(
      pick(outer['hatStyle'] as String? ?? '',
          const ['auto', 'helmet', 'hair', 'cap', 'hood'], 'auto'),
      r.name);
  outer['glassesStyle'] = pick(outer['glassesStyle'] as String? ?? '',
      const ['round', 'square', 'visor'], 'round');
  outer['rampSteps'] = (outer['rampSteps'] is num)
      ? (outer['rampSteps'] as num).round().clamp(1, 6)
      : 5;
  // 局部部件 / 四肢造型（v11）。部件色写错就当没这个部件（none），
  // 造型写错回退 auto——都比猜一个错误枚举值安全。
  outer['cuffStyle'] =
      pick(outer['cuffStyle'] as String? ?? '', const ['band', 'frill', 'none'], 'band');
  outer['armStyle'] = pick(outer['armStyle'] as String? ?? '',
      const ['auto', 'panel', 'short', 'full', 'outline', 'open', 'sleeve'],
      'auto');
  outer['legStyle'] = pick(outer['legStyle'] as String? ?? '',
      const ['auto', 'panel', 'short', 'full', 'outline', 'open', 'sleeve'],
      'auto');
  // 部件色只要不是合法调色板键或 #hex 就清空，避免幻觉色名进渲染器。
  // 模型常把 schema 的说明串（"detailed|none"）或枚举词当成色名抄进来。
  const enumWords = <String>{
    'none', 'auto', 'true', 'false', 'detailed', 'oval', 'narrow', 'visor',
    'full', 'outline', 'open', 'sleeve', 'ragged', 'split', 'asym', 'band',
    'frill', 'plaid', 'checker', 'dots', 'diamond', 'stripeH', 'stripeV',
    'hem', 'center', 'horns', 'stripe', 'line', 'smile', 'grim', 'grin',
    'fang', 'hair', 'cap', 'hood', 'helmet', 'round', 'square', 'plain',
    'border', 'emblem', 'ramp',
    // v12 新增枚举：不列进来，validColorName 会把 'vertical'/'almond' 这类词
    // 当成合法色名放行，污染 outer 的部件色（那一步只做正则 + 黑名单）。
    'jawline', 'chin', 'almond', 'wide', 'half', 'sharp', 'vertical',
    'pupil', 'slit',
  };
  final partColor = RegExp(r'^#?[0-9A-Fa-f]{3,8}$|^[A-Za-z][A-Za-z0-9_]*$');
  bool validColorName(Object? v) {
    if (v is! String) return false;
    final s = v.trim();
    if (s.isEmpty || enumWords.contains(s)) return false;
    return partColor.hasMatch(s);
  }

  for (final key in [
    'shoulder',
    'sash',
    'belt',
    'buckle',
    'collar',
    'chestEmblem'
  ]) {
    final v = outer[key];
    outer[key] = validColorName(v) ? v : 'none';
  }

  final cape = json['cape'] as Map<String, dynamic>;
  cape['style'] = pick(cape['style'] as String? ?? '',
      const ['plain', 'border', 'emblem'], 'plain');

  return SkinRecipe.fromJson(json);
}
