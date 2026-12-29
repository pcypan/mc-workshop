part of 'skin_craft_page.dart';

extension _SkinCraftDirect on _SkinCraftPageState {
  /// AI 直绘：角色名 → 三张候选。
  ///
  /// 两条输入路径，出口是同一条：
  ///   · 目录里有这个名字 → 直接用已定稿 IR，换三套配色，**0 token**；
  ///   · 目录里没有 → 让文本模型写 3 份 spec（≈150 token/份），本机编译 + 绘制。
  /// 后者是「只输角色名」的完整形态：模型只写规格，画法一行都不由它决定。
  Future<void> _generateDirect() async {
    if (_busy || _directBusy) return;
    final text = _promptCtrl.text.trim();
    if (text.isEmpty) {
      widget.onWarn('先输一个角色名。');
      return;
    }
    final entry = directSkinFor(text);
    _refreshUi(() {
      _directBusy = true;
      _directCards = const [];
      _directIndex = -1;
    });
    final sw = Stopwatch()..start();
    var cards = <_DirectCard>[];
    String? error;
    try {
      if (entry != null) {
        widget.onLog('AI 直绘：${entry.display}（已定稿 IR，本机逐像素，0 token）');
        cards = await _directFromCatalog(entry);
      } else {
        widget.onLog('AI 直绘：目录里没有「$text」，让模型写规格（只写 26 个字段，不写画法）…');
        cards = await _directFromModel(text);
      }
    } catch (e) {
      error = '$e';
    }
    sw.stop();
    if (!mounted) return;
    _refreshUi(() {
      _directBusy = false;
      _directCards = cards;
    });
    if (error != null) {
      widget.onWarn('直绘失败：$error');
      return;
    }
    if (cards.isNotEmpty) _selectDirect(0);
    widget.onLog('直绘完成：${cards.length} 张候选，耗时 ${sw.elapsedMilliseconds}ms'
        '${cards.any((c) => c.capePng != null) ? '，含披风' : ''}');
  }

  /// 已定稿角色：同一份 IR 换三套配色。
  Future<List<_DirectCard>> _directFromCatalog(DirectSkinEntry entry) async {
    final cards = <_DirectCard>[];
    for (final pal in entry.palettes) {
      final paint = await renderDirect(entry, palette: pal);
      final bad = checkDirectPaint(paint);
      if (bad != null) throw StateError('${pal.label} 自检未过：$bad');
      final png = await encodeRgbaToPng(paint.rgba, paint.width, paint.height);
      Uint8List? cape;
      if (entry.capeIr != null) {
        final cp = await renderDirect(entry, palette: pal, cape: true);
        final cbad = checkDirectPaint(cp, cape: true);
        if (cbad != null) throw StateError('${pal.label} 披风自检未过：$cbad');
        cape = await encodeRgbaToPng(cp.rgba, cp.width, cp.height);
      }
      cards.add(_DirectCard(
        entry: entry,
        paletteLabel: pal.label,
        png: png,
        capePng: cape,
      ));
    }
    return cards;
  }

  /// 目录外角色：模型写 spec → 本机编译 → 本机绘制。
  Future<List<_DirectCard>> _directFromModel(String name) async {
    final engine = widget.cfg.engine;
    final writer = DirectSpecWriter();
    try {
      final specs = await writer.writeVariants(
        PromptExpandConfig(
          apiKey: engine.apiKey.trim(),
          baseUrl: engine.baseUrl.trim(),
          model: skinDesignModel(engine, widget.cfg.imageApiExpandModel),
        ),
        name,
      );
      final cards = <_DirectCard>[];
      for (final spec in specs) {
        final paint = DirectSkinEngine.render(spec.toIrSkin());
        final bad = checkDirectPaint(paint);
        if (bad != null) {
          // 单条不合规就丢掉，别让一张废图拖垮另外两张。
          widget.onWarn('「${spec.name}」这张自检未过，已跳过：$bad');
          continue;
        }
        final png =
            await encodeRgbaToPng(paint.rgba, paint.width, paint.height);
        Uint8List? cape;
        if (spec.cape != null) {
          final cp = DirectSkinEngine.render(spec.toIrCape());
          final cbad = checkDirectPaint(cp, cape: true);
          if (cbad == null) {
            cape = await encodeRgbaToPng(cp.rgba, cp.width, cp.height);
          } else {
            widget.onWarn('披风自检未过，这张不带披风：$cbad');
          }
        }
        cards.add(_DirectCard(
          entry: DirectSkinEntry(
            id: 'model-${cards.length}',
            display: spec.name,
            ir: '',
            keys: const [],
            palettes: const [],
          ),
          paletteLabel: _describeSpec(spec),
          png: png,
          capePng: cape,
        ));
      }
      if (cards.isEmpty) {
        throw StateError('模型给的 ${specs.length} 条规格没一条通过自检');
      }
      return cards;
    } finally {
      writer.close();
    }
  }

  /// 候选卡片下面那一行：说清这张长什么样（用户选的时候要能分辨）。
  String _describeSpec(DirectSpec s) {
    const headgear = {
      'none': '无头饰',
      'band': '额带',
      'crown': '冠',
      'helmet': '头盔',
    };
    const torso = {'plate': '甲片', 'robe': '长袍', 'bare': '素身'};
    final bits = <String>[
      headgear[s.headgear] ?? s.headgear,
      torso[s.torso] ?? s.torso,
      if (s.thirdEye != null) '三眼',
      if (s.head == 'monkey') '猴脸',
      if (s.cape != null) '披风',
    ];
    return bits.join(' · ');
  }

  /// 选一张直绘候选进预览。产物和渲染器路线共用 _skinPng，所以预览/3D 不用改。
  void _selectDirect(int i) {
    if (i < 0 || i >= _directCards.length) return;
    final card = _directCards[i];
    _refreshUi(() {
      _directIndex = i;
      _skinPng = card.png;
      _capePng = card.capePng;
      _skinCacheKey = 'skin_direct_${DateTime.now().microsecondsSinceEpoch}';
      _aiImage = null;
      _status = '直绘 · ${card.title}';
    });
    widget.onLog('已选用：${card.title}');
  }
}
