part of 'skin_craft_page.dart';

extension _SkinCraftGeneration on _SkinCraftPageState {
  // ===== 皮肤编辑（加载现成皮肤换色）=====

  /// 打开皮肤编辑器：从皮肤库 / 文件夹载入 PNG，智能换色后回传贴图。
  /// 结果走 [_applySkinPng] 落到公共的「保存并启用」链路。
  Future<bool> _openSkinEditor() async {
    final result = await Navigator.of(context).push<SkinEditResult>(
      MaterialPageRoute<SkinEditResult>(
        fullscreenDialog: true,
        builder: (_) => SkinEditorPage(
          dataDir: widget.cfg.dataDir,
          initialPng: _skinPng,
          initialCapePng: _capePng,
          initialModel: _gender.expectedModel,
          onWarn: widget.onWarn,
        ),
      ),
    );
    if (result == null || !mounted) return false;
    if (result.action != null) {
      switch (result.action) {
        case 'craft':
          // 编辑器已关闭，露出下面的皮肤工坊页本身，不自动退回皮肤库。
          return true;
        case 'library':
          // 把「去皮肤库」意图带回调用方：从首页打开的也要能切到皮肤库，
          // 不能只是 pop 一层回到首页。
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop('library');
          }
          return true;
        case 'account':
          if (Navigator.of(context).canPop()) Navigator.of(context).pop();
          widget.onOpenAccount?.call();
          return true;
      }
    }
    final png = result.png;
    if (png == null) return false;
    if (_nameCtrl.text.trim().isEmpty) _nameCtrl.text = result.name;
    _refreshUi(() => _gender = result.model == SkinModel.slim
        ? CharacterGender.female
        : CharacterGender.male);
    await _applySkinPng(png,
        updateCape: true, capePng: result.capePng);
    if (mounted) {
      _refreshUi(() => _status = '皮肤编辑完成：已载入换色结果'
          '${result.capePng != null ? '（含披风）' : ''}');
    }
    return true;
  }

  // ===== 提示词直接生成皮肤 =====

  void _beginProgress(String stage) {
    _progressTimer?.cancel();
    _refreshUi(() {
      _genProgress = 0.02;
      _genStage = stage;
    });
    // 等待接口期间缓慢推进，封顶 70%，避免假装完成；真实阶段会覆盖它。
    _progressTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      _refreshUi(() {
        if (_genProgress < 0.7) {
          _genProgress = (_genProgress + 0.012).clamp(0.0, 0.7);
        }
      });
    });
  }

  void _advanceProgress(double value, String stage) {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (mounted) {
      _refreshUi(() {
        _genProgress = value;
        _genStage = stage;
      });
    }
  }

  void _clearProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (mounted) {
      _refreshUi(() {
        _genProgress = 0;
        _genStage = '';
      });
    }
  }

  /// 写一条成功的生成记录。
  ///
  /// [raw] 是 `normalizeRenderFields` **之前**的模型原始配方，[recipe] 是补全后的。
  /// 两者对比得出「模型没给值的字段」——这是埋点最想拿到的东西，因为它是复核
  /// 「十二个决策槽该不该设、该说多细」的唯一真实依据。
  ///
  /// [raw] 为空（走了 canonical 预设、或旧路径没回传）时不记猜错字段，
  /// 但仍记一条基础记录，保证分母准确。
  void _recordGen({
    required String input,
    required String recipePrompt,
    required SkinGenTrigger trigger,
    required String model,
    required bool expanded,
    required int? expandMs,
    required String? expandError,
    required int? recipeMs,
    required bool fromPreset,
    required SkinRecipe? raw,
    required SkinRecipe recipe,
    required bool ok,
    String idSuffix = '',
    SkinReviewReport? review,
    bool repaired = false,
  }) {
    try {
      _genLog.append(
        SkinGenRecord(
          id: DateTime.now().microsecondsSinceEpoch.toString() + idSuffix,
          time: DateTime.now(),
          trigger: trigger,
          input: input,
          recipePrompt: recipePrompt,
          expanded: expanded,
          model: model,
          expandMs: expandMs,
          expandChars: expanded ? recipePrompt.length : null,
          expandError: expandError,
          recipeMs: recipeMs,
          fromPreset: fromPreset,
          gaps: raw == null ? const [] : detectFieldGaps(raw, recipe),
          patternCleared: _countPatternCleared(raw, recipe),
          capeOverride: _capeOverrideHint(input, recipe),
          paletteCount: recipe.palette.length,
          ok: ok,
          reviewPass: review?.pass,
          reviewBlocking: review?.blocking.length,
          reviewKinds: review == null
              ? const <String>[]
              : <String>{for (final i in review.issues) i.kind}.toList(),
          repaired: repaired,
        ),
      );
    } catch (_) {
      // 埋点写盘失败静默：绝不影响用户拿皮肤。
    }
  }

  /// 写一条失败记录，让「模型老是失败」也能被统计到。
  void _recordGenFail({
    required String input,
    required String prompt,
    required SkinGenTrigger trigger,
    required String model,
    required String reason,
    required bool ok,
    String idSuffix = '',
  }) {
    try {
      _genLog.append(
        SkinGenRecord(
          id: DateTime.now().microsecondsSinceEpoch.toString() + idSuffix,
          time: DateTime.now(),
          trigger: trigger,
          input: input,
          recipePrompt: prompt,
          expanded: prompt != input,
          model: model,
          fromPreset: false,
          gaps: const [],
          patternCleared: 0,
          paletteCount: 0,
          ok: ok,
          failPhase: 'recipe',
          failReason: reason,
        ),
      );
    } catch (_) {}
  }

  /// 统计有几个部位的纹样被本地清空（模型脑补花纹被兜底）。
  ///
  /// 只在 [raw] 有值时有效：清空发生在 `ensurePatternFromDescription`，
  /// 拿原始与最终配方对比即可。
  int _countPatternCleared(SkinRecipe? raw, SkinRecipe after) {
    if (raw == null) return 0;
    var n = 0;
    if (raw.body.pattern != 'none' && after.body.pattern == 'none') n++;
    if (raw.arms.pattern != 'none' && after.arms.pattern == 'none') n++;
    if (raw.legs.pattern != 'none' && after.legs.pattern == 'none') n++;
    return n;
  }

  /// 披风是否被本地强制改写（描述里明说要/不要，和模型给的相反）。
  String? _capeOverrideHint(String input, SkinRecipe after) {
    final lower = input.toLowerCase();
    final saysNo = lower.contains('不要披风') ||
        lower.contains('无披风') ||
        lower.contains('no cape') ||
        lower.contains('without a cape');
    if (saysNo && !after.cape.enabled) return 'forcedOff';
    // 强制开启只在描述里明确要求、且模型原本该给 false 时才有意义；
    // 这里无法回溯模型原值，所以只标记「描述要求 + 最终开启」这一种确定情形。
    return null;
  }

  Future<void> _generateAi() async {
    // 皮肤生成与汉化共用同一套接口配置（cfg.engine）。
    //
    // 为什么彻底换成 engine：原先皮肤生成自己维护一份 imageApiKey /
    // imageApiBaseUrl / imageApiProvider，和翻译那套并存，于是极易出现
    // 「Key 是 A 家的、地址是 B 家的、模型名是 C 家的」三重错配 —— 实测
    // 日志里 401 反复出现就是这么来的。现在只认一个配置源，配一次两边都能用。
    final engine = widget.cfg.engine;
    if (engine.baseUrl.trim().isEmpty || engine.apiKey.trim().isEmpty) {
      widget.onWarn('未配置翻译接口：请先到「设置 → 翻译接口」填好 API 地址与 Key，'
          '皮肤生成与汉化共用这一套配置。');
      return;
    }
    final input = _promptCtrl.text.trim();
    final usingRef = _refImage != null;
    if (input.isEmpty && !usingRef) {
      widget.onWarn('请先输入角色名或提示词，或上传一张参考图，例如：迪迦奥特曼。');
      return;
    }

    final slim = _gender == CharacterGender.female;
    // 皮肤生成模型独立于汉化模型：默认走设置里选的强模型，老配置回退汉化模型。
    final designModel = skinDesignModel(engine, widget.cfg.imageApiExpandModel);
    if (strengthOfExpandModel(designModel) == ExpandStrength.weak) {
      widget.onWarn('当前皮肤生成模型是 ${expandStrengthHint(ExpandStrength.weak)}；'
          '建议到「设置 → 皮肤模型」换⭐强模型，配色才稳。');
    }
    _refreshUi(() {
      _busy = true;
      _status = '';
      _expandedPrompt = '';
      _aiImage = null;
      _skinPng = null;
      _capePng = null;
      _skinCacheKey = null;
    });

    // 配方实际消费的文本：先扩写再出配方，重试时也复用，避免二次扩写/收费。
    var sourceText = input;

    try {
      // === 唯一流程：文本模型出 JSON 配方 → 本地按 UV 精确画皮肤 ===
      // 不再有「配方失败 → 改用文生图」的降级：那条路出来的图是「概念图
      // 硬拆到 64×64」，质感与配方路差两个档次，且会静默掩盖真正的配置
      // 问题。现在失败就如实报错，让人一眼看出是哪一步、为什么。
      _beginProgress('内置技能 ${SkinGenSkill.name} ${SkinGenSkill.version} 正在设计像素皮肤…');
      _advanceProgress(0.1, '${SkinGenSkill.phases[1].label}：规划角色配色与零件…');

      // —— 埋点采集（旁路，任何异常都不得影响生成）——
      final watch = Stopwatch()..start();
      var expandMs = 0;
      var didExpand = false;
      String? expandError;

      // —— 分支 A：有参考图 ——
      //
      // 图是事实，所以这里只做一件事：把图翻译成配方模型能吃的文字 +
      // 分区色。看懂之后，扩写与文生图取色都必须跳过（理由见字段注释）。
      //
      // 失败语义：识别失败但有文字输入 → 退回文字路线，用户不会白等；
      // 识别失败且没有文字 → 如实报错，不要拿空描述去生成一堆随机皮肤。
      var refActive = false;
      // 命中内置标准配方的角色，用户可以选「用内置 / 按图重设计」。
      // 选内置时必须真的走预设：否则"用内置"按下去还是按图重画，等于骗人。
      final presetHit = canonicalRecipeFor(input) != null;
      final usePreset = usingRef && presetHit && _refUsePreset;
      if (usingRef && !usePreset) {
        _advanceProgress(0.1, '视觉模型正在看懂参考图…');
        var analysis = _refAnalysis ?? await _analyzeReference();
        if (analysis != null) {
          // 半身像/头像：缺失部位若能对上已知角色，就把该角色的先验色一并交给
          // 配方模型，别让它自由发挥出一套不属于这个角色的靴子腰带。
          final prior = presetHit ? _presetZoneColors(input) : null;
          final clause = analysis.toRecipePromptClause(
            priorColors: prior,
            priorName: prior == null ? null : input,
            fullPrior: _refFullPrior && prior != null,
          );
          if (clause.isNotEmpty) {
            sourceText = clause;
            refActive = true;
            if (mounted) _refreshUi(() => _expandedPrompt = '');
            widget.onLog('参考图已解析：${analysis.subject.isEmpty ? '未命名' : analysis.subject} · '
                '识别到 ${analysis.colors.length} 个部位配色');
            if (analysis.isPartialFrame) {
              widget.onWarn(prior == null
                  ? '这张图只看到头部/上半身：下半身（裤子、靴子）会按上半身配色补全，可能和原角色不符。'
                  : '这张图只看到头部/上半身：缺失部位已按「$input」的标准配色补全。');
            }
            final guessedGender = analysis.genderHint;
            if (guessedGender != 'unknown' &&
                guessedGender != (_gender == CharacterGender.female ? 'female' : 'male')) {
              // 实测女性角色也会被判 male，所以只提示不改设置：性别决定的是
              // Steve/Alex 模型（臂宽），改错比不改更明显。
              widget.onWarn('视觉模型判断这张图更像「${guessedGender == 'female' ? '女性（Alex 细臂）' : '男性（Steve 宽臂）'}」，'
                  '与当前选择不同；如需要请手动切换角色性别。');
            }
          }
        }
        if (!refActive) {
          if (input.isEmpty) {
            _clearProgress();
            widget.onWarn('参考图没有解析出可用信息，且没有文字描述可回退。请换一张图，或补一句角色名。');
            if (mounted) _refreshUi(() => _status = '参考图解析失败');
            return;
          }
          widget.onWarn('参考图解析失败，改用文字描述继续生成。');
          sourceText = input;
        }
      } else if (usePreset) {
        // 走内置配方：不调视觉模型（省一次调用），配方也省掉。
        sourceText = input;
        widget.onLog('按你的选择使用内置标准配方：$input');
      }
      final lockTone = refActive;

      // 主流程必须用扩写后的英文外观描述：原始短输入（如「红发女骑士」）
      // 信息量太少，模型会套用默认英雄配色，画出来跟提示词对不上。
      // 已有本地标准配方的角色（如「超人」）跳过扩写，保持标准造型且省一次调用。
      // 参考图路线一律跳过：图里已经写清了长什么样，再扩写只会引入与图冲突的臆测。
      if (!refActive &&
          _autoExpand &&
          canonicalRecipeFor(input) == null &&
          shouldExpandPrompt(sourceText)) {
        _advanceProgress(0.16, '${SkinGenSkill.phases[0].label}…');
        try {
          // 用独立的「皮肤生成模型」（强模型）扩写；老配置没填过才回退
          // 汉化模型。汉化省钱用的 7B 会让同一角色配色乱跳，不能拿来扩写。
          final expanded = await PromptExpander().expand(
            PromptExpandConfig(
              apiKey: engine.apiKey.trim(),
              baseUrl: engine.baseUrl.trim(),
              model: designModel,
            ),
            sourceText,
            slim: slim,
          );
          sourceText = expanded;
          didExpand = true;
          if (mounted) _refreshUi(() => _expandedPrompt = expanded);
          widget.onLog('角色描述已扩写：$expanded');
        } catch (e) {
          // 扩写失败不阻断主流程：原输入往往足以让配方模型工作。
          widget.onWarn('扩写失败，改用原提示词直接生成配方：$e');
          expandError = '$e';
          sourceText = input;
        }
        expandMs = watch.elapsedMilliseconds;
      }
      _lastPrompt = sourceText;

      // —— 可选第二槽：图像模型先出立绘、采主色，再把配色作为硬约束拼进文本 ——
      //
      // 为什么不让它直接出 64×64 贴图：文生图出来的是透视立绘，不是 UV 布局，
      // 直接当皮肤会全身错位。它能稳妥贡献的是「这个角色到底是什么颜色」。
      // 没配、报错、取色为空 —— 一律跳过，配方照常生成，不改主流程成败。
      final imgCfg = ImageApiConfig(
        // 供应商与地址都跟随翻译接口（同一个真源）：一分家就必然 401，
        // 而这条链路是旁路，失败会被跳过，用户只会觉得「取色怎么没生效」。
        provider: widget.cfg.effectiveImageProvider,
        baseUrl: widget.cfg.effectiveImageBaseUrl,
        t2iModel: widget.cfg.imageApiT2iModel,
        i2iModel: widget.cfg.imageApiI2iModel,
        apiKey: widget.cfg.effectiveImageApiKey,
      );
      if (!refActive &&
          imgCfg.configured &&
          imgCfg.t2iModel.trim().isNotEmpty) {
        _advanceProgress(0.18, '图像模型正在绘制角色立绘并采样配色…');
        try {
          final palette = await samplePaletteFromImageModel(imgCfg, sourceText);
          if (palette != null && !palette.isEmpty) {
            sourceText = '$sourceText\n\n${palette.toPromptClause()}';
            _lastPrompt = sourceText;
            widget.onLog('图像模型已锁定配色：${palette.swatches.join(' ')}');
          } else {
            widget.onWarn('图像模型没采到可用的配色，已跳过这一步（配方照常生成）。');
          }
        } catch (e) {
          // samplePaletteFromImageModel 自己已经吞掉常见异常，这里兜最后一道。
          widget.onWarn('图像模型通道失败，已跳过：$e');
        }
      }
      final batch = await generateSkinBatch(
        engine,
        sourceText,
        count: _refBatchCount,
        modelOverride: skinDesignModel(engine, widget.cfg.imageApiExpandModel),
        slim: slim,
        // 有参考图时不许命中本地 canonical：否则图会被静默忽略。
        allowPreset: !refActive,
        onProgress: (done, total) {
          if (mounted) {
            _advanceProgress(
              0.2 + 0.35 * done / total,
              '配方已返回 $done/$total 张，正在绘制…',
            );
          }
        },
      );
      if (!mounted) return;
      _lastWasReference = refActive;

      // —— 规格审查 + 一次定向回炉 ——
      //
      // 只审第一张成功的配方：批量是「一次抽多张」，逐张回炉会把成本放大 N 倍。
      // 回炉预算全局只有一次，规格审查用掉了，成图观感审查就不再回炉 ——
      // 两次 LLM 调用叠在一起，遇到限流会把一次生成拖成三分钟。
      var outcomes = batch;
      var repairedOnce = false;
      if (widget.cfg.skinRepairRound) {
        SkinBatchOutcome? firstOk;
        for (final o in outcomes) {
          if (o.ok) {
            firstOk = o;
            break;
          }
        }
        if (firstOk != null && !firstOk.fromPreset) {
          final v0 = reviewRecipe(firstOk.recipe!);
          if (!v0.pass) {
            widget.onLog('规格审查：${v0.summary}，正在定向回炉一次…');
            try {
              final fix = await generateSkinBatch(
                engine,
                sourceText,
                count: 1,
                modelOverride: designModel,
                slim: slim,
                allowPreset: false,
                repairHints: v0.toRepairPrompt(),
              );
              final fixed = fix.isEmpty ? null : fix.first;
              if (fixed != null && fixed.ok) {
                final v1 = reviewRecipe(fixed.recipe!);
                if (v1.blocking.length < v0.blocking.length) {
                  outcomes = [
                    SkinBatchOutcome(
                      index: 0,
                      recipe: fixed.recipe,
                      raw: fixed.raw,
                      elapsedMs: fixed.elapsedMs,
                      fromPreset: false,
                      repaired: true,
                    ),
                    ...outcomes,
                  ];
                  repairedOnce = true;
                  widget.onLog('回炉有效：阻塞项 ${v0.blocking.length} → '
                      '${v1.blocking.length}，已把回炉版排到第一张。');
                } else {
                  widget.onWarn('回炉没有改善（仍有 ${v1.blocking.length} 项），'
                      '保留原始候选。');
                }
              }
            } catch (e) {
              widget.onWarn('回炉失败，保留原始候选：$e');
            }
          }
        }
      }

      // 批量里每张的 raw / 耗时 / 成败独立埋点，见 _finishBatch。
      final historyBefore = _history.length;
      final okCount = await _finishBatch(
        outcomes,
        slim,
        label: '生成',
        input: input,
        prompt: sourceText,
        model: designModel,
        expanded: didExpand,
        expandMs: didExpand ? expandMs : null,
        expandError: expandError,
        lockTone: lockTone,
      );

      // —— 成图观感审查（可选，一次生成只跑一次）——
      //
      // 放在绘制之后：只有像素才能回答「背面是不是一块平色」。
      // 只看选中的第一张；失败/未配置一律跳过，绝不阻断交付。
      if (okCount > 0 &&
          !repairedOnce &&
          widget.cfg.skinLookReview &&
          !outcomes.any((o) => o.fromPreset)) {
        final look = await _reviewLook(
          _history[historyBefore].png,
          slim: slim,
        );
        if (look.skipped) {
          // 不能静默：开关开着却没跑，必须让用户知道「为什么没跑」。
          if (look.configIssue) {
            widget.onWarn('观感审查没跑成：${look.skipReason}');
          } else {
            widget.onLog('观感审查已跳过：${look.skipReason}');
          }
        } else if (!look.report!.pass) {
          final report = look.report!;
          widget.onWarn('观感审查：${report.summary} —— '
              '${report.blocking.map((i) => i.message).take(2).join('；')}');
          if (widget.cfg.skinRepairRound) {
            await _repairFromLook(report, sourceText, slim: slim,
                model: designModel, input: input, refActive: refActive,
                didExpand: didExpand, expandMs: expandMs,
                expandError: expandError, lockTone: lockTone);
          }
        } else {
          widget.onLog('观感审查：${look.report!.summary}');
        }
      }
      // 全失败且刚才扩写过：扩写文本可能丢了否定词或过于冗长，用原输入再试一批。
      // 部分成功不重试——已有候选可挑，重试只会重复扣费。
      if (okCount == 0 &&
          sourceText != input &&
          input.trim().isNotEmpty) {
        widget.onWarn(refActive
            ? '按参考图出的配方全部失败，用文字描述重试一批…'
            : '扩写后的配方全部失败，用原输入重试一批…');
        _advanceProgress(0.12, '配方失败，原输入重试…');
        final retryBatch = await generateSkinBatch(
          engine,
          input,
          count: _refBatchCount,
          modelOverride: designModel,
          slim: slim,
          // 参考图模式下即使退回文字，也不能让 canonical 顶掉用户的图。
          allowPreset: !refActive,
        );
        if (!mounted) return;
        _lastPrompt = input;
        await _finishBatch(
          retryBatch,
          slim,
          label: '生成',
          input: input,
          prompt: input,
          model: designModel,
          expanded: false,
          expandMs: null,
          expandError: expandError,
          trigger: SkinGenTrigger.retry,
          lockTone: lockTone,
        );
      }
    } catch (e) {
      _clearProgress();
      widget.onWarn('皮肤生成失败：$e');
      _refreshUi(() => _status = '生成失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  /// 当前生效的接口描述（给 UI 用）：皮肤生成不再有自己的供应商，
  /// 一律跟随翻译接口，这里只显示翻译配置实际生效的那家。
  String get provider {
    final b = widget.cfg.engine.baseUrl.trim();
    if (b.isEmpty) return '跟随翻译配置';
    final id = presetIdFromUrlAndModel(b, widget.cfg.engine.model);
    return presetById(id)?.label.split('（').first ?? '自定义接口';
  }

  // ===== 共用：应用贴图 / 保存 =====

  /// 配方 → 皮肤/披风 PNG → 写入历史并展示。生成、重试、微调共用这条出口。
  /// [select] 为 false 时只渲染并入历史，不切当前预览、不推进度条——批量生成
  /// 时由调用方在全部完成后统一选第一张并收尾，避免 N 次 setState 互相覆盖。
  /// [lockTone] 为 true 时关掉「压暗 + 高光增强」的哈希分档：配色来自参考图，
  /// 属于事实，不该再被随机档位洗一遍（见 pixel_skin_painter 的 lockTone）。
  /// 同一个开关还会连带打开 [paintPixelSkin] 的 lockOuter：外层覆盖率、露肤、
  /// 免帽子三处按角色名哈希的配额一起让位，否则「模型照图报了红色外套、渲染
  /// 出来却是灰的」——实测这一档吃掉 42% 配方的外层色。
  Future<_CraftResult> _finishRecipe(
    SkinRecipe recipe,
    bool slim, {
    required String label,
    bool select = true,
    bool lockTone = false,
    bool repaired = false,
  }) async {
    if (select) {
      _advanceProgress(0.55, '配方已生成，${SkinGenSkill.phases[2].label}…');
    }
    widget.onLog('皮肤配方：${recipe.name}（${recipe.palette.length} 色调色板）');
    final png = await paintPixelSkin(
      recipe,
      lockTone: lockTone,
      lockOuter: lockTone,
    );
    // 规格 + 像素两层审查都在本地完成（毫秒级），不联网。
    // 失败一律降级成「不审」，绝不能因为审查本身把图弄没。
    var review = reviewRecipe(recipe);
    try {
      review = review.merge(await reviewSkinPng(png, slim: slim, recipe: recipe));
    } catch (_) {}
    if (!review.pass) {
      widget.onWarn('成图审查：${review.summary} —— '
          '${review.blocking.map((i) => i.message).take(2).join('；')}');
    } else if (review.warnings.isNotEmpty) {
      widget.onLog('成图审查：${review.summary}');
    }
    Uint8List? capePng;
    if (recipe.cape.enabled) {
      if (select) {
        _advanceProgress(0.75, '角色带披风，正在绘制 64×32 披风贴图…');
      }
      capePng = await paintCape(recipe);
      widget.onLog('已为该角色生成披风（${recipe.cape.style}），进游戏自动穿戴。');
    }
    final result = _CraftResult(
      recipe: recipe,
      png: png,
      capePng: capePng,
      prompt: _lastPrompt,
      gender: _gender,
      label: label,
      lockTone: lockTone,
      review: review,
      repaired: repaired,
    );
    if (!mounted) return result;
    _refreshUi(() {
      _history.add(result);
      if (select) {
        _historyIndex = _history.length - 1;
        _skinPng = png;
        _capePng = capePng;
        _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
        _aiImage = null; // 切回配方路线，避免误走图片预览文案
        _status = '${result.label}完成 · ${_gender.label}性 ${slim ? 'Alex' : 'Steve'} 模型';
      }
    });
    if (select) {
      _advanceProgress(1, '生成完成 · ${_gender.label}性 ${slim ? 'Alex' : 'Steve'} 模型');
    }
    widget.onLog('${recipe.name} 按 UV 精确绘制完成，硬边色块可直接进游戏。');
    return result;
  }

  /// 批量生成：把 N 个配方逐张渲染进历史，全部完成后统一选第一张展示。
  ///
  /// 埋点按张分别记（每张的 raw / 耗时 / 成败独立），这样「一次出多张」不会
  /// 让字段缺口统计的分母失真。canonical 角色由核心层自动降为 1 张。
  Future<int> _finishBatch(
    List<SkinBatchOutcome> outcomes,
    bool slim, {
    required String label,
    required String input,
    required String prompt,
    required String model,
    required bool expanded,
    required int? expandMs,
    required String? expandError,
    SkinGenTrigger trigger = SkinGenTrigger.create,
    bool lockTone = false,
  }) async {
    final firstIndex = _history.length;
    var okCount = 0;
    // 同批去撞脸：核心层在返回前已经把撞脸的候选在本地推开过，这里只播报。
    final nudgedIdx = [
      for (final o in outcomes)
        if (o.nudged) o.index + 1,
    ];
    if (nudgedIdx.isNotEmpty) {
      widget.onLog(
        '同批去撞脸：第 ${nudgedIdx.join('、')} 张与其它候选太像，'
        '已在本地换剪影 + 转色相拉开（不额外调用模型）。',
      );
    }
    for (final o in outcomes) {
      final suffix = '_b${o.index}';
      if (!o.ok) {
        if (o.fromPreset) continue; // canonical 降级掉的那张，不算失败
        final msg = '第 ${o.index + 1} 张配方失败：${o.error}';
        widget.onWarn(msg);
        _recordGenFail(
          input: input,
          prompt: prompt,
          trigger: trigger,
          model: model,
          reason: '${o.error}',
          ok: false,
          idSuffix: suffix,
        );
        continue;
      }
      final recipe = o.recipe!;
      final res = await _finishRecipe(recipe, slim,
          label: label, select: false, lockTone: lockTone, repaired: o.repaired);
      _recordGen(
        input: input,
        recipePrompt: prompt,
        trigger: trigger,
        model: model,
        expanded: expanded,
        expandMs: expandMs,
        expandError: expandError,
        recipeMs: o.elapsedMs,
        fromPreset: o.fromPreset,
        raw: o.raw,
        recipe: recipe,
        ok: true,
        idSuffix: suffix,
        review: res.review,
        repaired: res.repaired,
      );
      okCount++;
      if (mounted) {
        _advanceProgress(
          0.55 + 0.35 * okCount / outcomes.length,
          '已绘制 $okCount/${outcomes.length} 张…',
        );
      }
    }
    if (!mounted) return okCount;
    if (okCount == 0) {
      _clearProgress();
      _refreshUi(() => _status = '本批全部失败，已保留上一次结果');
      return 0;
    }
    // 选本批美学分最高的一张先露脸：批量里第 1 张往往是模型最保守的那张，
    // 而用户只看第一张，于是「三张都不好看」的印象常来自一个可以本地纠正的
    // 排序问题。缩略图里它高亮，用户点其它张即切换。
    final batchResults = _history.sublist(firstIndex);
    var pickIdx = 0;
    if (batchResults.length > 1) {
      final scores = <double>[];
      var bestScore = -1.0;
      for (var i = 0; i < batchResults.length; i++) {
        final decoded = await decodePngToRgba(batchResults[i].png);
        final score = scoreSkinAesthetics(decoded.rgba).total;
        scores.add(score);
        if (score > bestScore) {
          bestScore = score;
          pickIdx = i;
        }
      }
      widget.onLog(
        '本地美学分 ${scores.map((s) => s.toStringAsFixed(2)).join(' / ')}'
        '（色相/明度/边缘/对称），先展示第 ${pickIdx + 1} 张。',
      );
    }
    final first = batchResults[pickIdx];
    final firstShown = firstIndex + pickIdx;
    _refreshUi(() {
      _historyIndex = firstShown;
      _skinPng = first.png;
      _capePng = first.capePng;
      _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
      _aiImage = null;
      final preset = outcomes.any((o) => o.fromPreset);
      _status = preset
          ? '生成完成 · 标准配色角色只有 1 张固定造型'
          : '生成 $okCount 张候选 · 点下方缩略图任挑一张';
    });
    _advanceProgress(1, '生成完成 · $okCount 张候选可挑');
    widget.onLog('本批 $okCount 张已按 UV 绘制完成，硬边色块可直接进游戏。');
    return okCount;
  }

  /// 把成图渲染成四视图，交给视觉模型做三个二元判定。
  ///
  /// 返回 [SkinLookOutcome]：审成了带 [SkinReviewReport]，没审成带**原因**。
  /// 早期版本这里返回 null 当作「跳过」，结果配置不对时开关开着却一声不响，
  /// 用户无法得知审查根本没跑 —— 所以现在原因必须回传，由调用方展示。
  Future<SkinLookOutcome> _reviewLook(
    Uint8List png, {
    required bool slim,
  }) async {
    final base = widget.cfg.effectiveImageBaseUrl;
    final key = widget.cfg.effectiveImageApiKey;
    final model = widget.cfg.effectiveSkinVisionModel;
    if (model.isEmpty) {
      return SkinLookOutcome.skipped(
        widget.cfg.skinVisionModelGapHint,
        configIssue: true,
      );
    }
    if (base.isEmpty || key.isEmpty) {
      return const SkinLookOutcome.skipped(
        '翻译接口还没填地址或 Key',
        configIssue: true,
      );
    }
    try {
      final decoded = await decodePngToRgba(png);
      final sheet = renderTurnaroundRgba(decoded.rgba);
      return await reviewSkinLook(
        VisionChatConfig(baseUrl: base, apiKey: key, model: model),
        sheet,
        slim: slim,
        skinRgba: decoded.rgba,
      );
    } catch (e) {
      return SkinLookOutcome.skipped('四视图渲染失败：$e');
    }
  }

  /// 按观感缺陷回炉一张，并把结果排到历史最前（用户直接看到改进版）。
  ///
  /// 回炉后不再跑第二次观感审查：那会把一次生成变成两次视觉调用，
  /// 而视觉模型对同一张图的判定本身就不稳定 —— 复查得到的差异未必是改进。
  Future<void> _repairFromLook(
    SkinReviewReport look,
    String sourceText, {
    required bool slim,
    required String model,
    required String input,
    required bool refActive,
    required bool didExpand,
    required int expandMs,
    required String? expandError,
    required bool lockTone,
  }) async {
    _advanceProgress(0.6, '按观感审查的意见重画一张…');
    try {
      final batch = await generateSkinBatch(
        widget.cfg.engine,
        sourceText,
        count: 1,
        modelOverride: model,
        slim: slim,
        // 回炉必须真改，不能再命中 canonical 预设。
        allowPreset: false,
        repairHints: look.toRepairPrompt(),
      );
      if (!mounted) return;
      final marked = [
        for (final o in batch)
          SkinBatchOutcome(
            index: o.index,
            recipe: o.recipe,
            raw: o.raw,
            error: o.error,
            elapsedMs: o.elapsedMs,
            fromPreset: o.fromPreset,
            repaired: true,
          ),
      ];
      await _finishBatch(
        marked,
        slim,
        label: '回炉',
        input: input,
        prompt: sourceText,
        model: model,
        expanded: didExpand,
        expandMs: didExpand ? expandMs : null,
        expandError: expandError,
        trigger: SkinGenTrigger.retry,
        lockTone: lockTone,
      );
    } catch (e) {
      widget.onWarn('观感回炉失败，保留现有候选：$e');
    }
  }

  /// 换一批：复用已扩写的提示词重新出配方，不再重复扩写扣费。
  Future<void> _regenerate() async {
    final engine = widget.cfg.engine;
    if (engine.baseUrl.trim().isEmpty || engine.apiKey.trim().isEmpty) {
      widget.onWarn('未配置翻译接口：请先到「设置 → 翻译服务」填好 API 地址与 Key。');
      return;
    }
    final prompt = _lastPrompt.isNotEmpty
        ? _lastPrompt
        : _promptCtrl.text.trim();
    if (prompt.isEmpty) {
      widget.onWarn('请先输入角色名或提示词。');
      return;
    }
    _refreshUi(() {
      _busy = true;
      _expandedPrompt = '';
    });
    _beginProgress('内置技能 ${SkinGenSkill.name} ${SkinGenSkill.version} 重新设计…');
    try {
      final slim = _gender == CharacterGender.female;
      // 换一批同样按「一次 N 张」批量出图，文本复用上次扩写结果不再扣费。
      final designModel = skinDesignModel(engine, widget.cfg.imageApiExpandModel);
      // 沿用上一次的路线：图出的配方换一批时也要继续忽略 canonical + 关配额，
      // 否则「换一批」会悄悄退回预设配色，用户会以为是随机的。
      final refMode = _lastWasReference;
      final batch = await generateSkinBatch(
        engine,
        prompt,
        count: (refMode && _refCapBatch && _batchCount > 2) ? 2 : _batchCount,
        modelOverride: designModel,
        slim: slim,
        allowPreset: !refMode,
        onProgress: (done, total) {
          if (mounted) {
            _advanceProgress(0.2 + 0.5 * done / total, '换一批：已返回 $done/$total 张…');
          }
        },
      );
      if (!mounted) return;
      // 每张都埋点：换一批也是猜错率的有效样本，不能只统计首次生成。
      await _finishBatch(
        batch,
        slim,
        label: '重试',
        input: _promptCtrl.text.trim(),
        prompt: prompt,
        model: designModel,
        expanded: false,
        expandMs: null,
        expandError: null,
        trigger: SkinGenTrigger.regenerate,
        lockTone: refMode,
      );
    } catch (e) {
      _clearProgress();
      widget.onWarn('重试失败：$e（上次结果已保留）');
    } finally {
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  /// 切换到历史中的某一次结果：按配方重绘保证 PNG 与配方一致。
  Future<void> _applyResult(int index) async {
    if (index < 0 || index >= _history.length || _busy) return;
    final r = _history[index];
    _refreshUi(() {
      _historyIndex = index;
      _busy = true;
    });
    try {
      final png = r.png; // 历史里已存原图，避免每次切换重绘开销
      if (!mounted) return;
      _refreshUi(() {
        _skinPng = png;
        _capePng = r.capePng;
        _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
        _aiImage = null;
        _status = '已回溯第 ${index + 1} 次结果（${r.label}）';
      });
    } finally {
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  /// 打开当前结果的 3D 交互预览（与皮肤库里的 3D 按钮同一条链路）。
  ///
  /// 为什么生成器必须有这个入口：平面正背面图看不出「外层壳与内层之间的
  /// 0.5 格空隙」，也看不到帽檐顶面。帽子的厚度、外套的悬空感只有在 3D 里
  /// 才成立，光看平面图会误判「这块颜色不对」，实际是视角问题。
  Future<void> _open3d() async {
    final png = _skinPng;
    if (png == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => SkinPreviewPage(
          request: SkinPreviewRequest(
            name: _nameCtrl.text.trim().isEmpty ? '未命名皮肤' : _nameCtrl.text.trim(),
            skinPng: png,
            capePng: _capePng,
            slim: _gender == CharacterGender.female,
          ),
        ),
      ),
    );
  }

  /// 同族配色变体：拿当前选中的配方换一套色板重画 3 张，不调模型、不花钱。
  ///
  /// 只换色不换造型 —— 队伍 / 阵营 / 同一批怪物要的正是「一眼看出是一家」，
  /// 不是三个新角色。造型相关的哈希（外层覆盖率、发型、免帽子）按
  /// `skinNameSeed` 去掉变体后缀，保证同族的衣服件数完全一致。
  Future<void> _spawnFamily() async {
    if (_busy || _historyIndex < 0 || _historyIndex >= _history.length) return;
    final current = _history[_historyIndex];
    _refreshUi(() => _busy = true);
    _advanceProgress(0.3, '按同一套造型换色…');
    try {
      final variants = familyVariants(current.recipe, count: 3);
      final firstIndex = _history.length;
      for (final v in variants) {
        await _finishRecipe(
          v,
          current.gender == CharacterGender.female,
          label: '同族',
          select: false,
          lockTone: current.lockTone,
        );
      }
      if (!mounted) return;
      final first = _history[firstIndex];
      _refreshUi(() {
        _historyIndex = firstIndex;
        _skinPng = first.png;
        _capePng = first.capePng;
        _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
        _aiImage = null;
        _status = '同族变体 ×${variants.length} 已入历史，点缩略图切换';
      });
      widget.onLog('已生成 ${variants.length} 个同族变体：'
          '${variants.map((e) => e.name).join('、')}');
    } catch (e) {
      widget.onWarn('同族变体失败：$e');
    } finally {
      _clearProgress();
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  /// 反推配方：把当前这张 64×64 皮肤还原成可编辑的配方。
  ///
  /// 用途是「接手别人的皮肤」：以前只能进编辑器改像素，现在反推完就能调色板、
  /// 出同族、跟新角色对齐风格。还原度会明确报给用户——低于阈值时只当配色参考。
  Future<void> _importCurrentSkin() async {
    final png = _skinPng;
    if (_busy || png == null) return;
    _refreshUi(() => _busy = true);
    _advanceProgress(0.3, '正在按分区采样这张皮肤…');
    try {
      final decoded = await decodePngToRgba(png);
      final r = await importSkinRecipe(decoded.rgba, name: '导入皮肤');
      if (r == null) {
        widget.onWarn('这张图不是 64×64 皮肤（可能是 64×32 旧版），无法反推配方。');
        return;
      }
      await _finishRecipe(
        r.recipe,
        _gender == CharacterGender.female,
        label: '反推',
        lockTone: true,
      );
      final pct = (r.similarity * 100).round();
      widget.onLog('反推完成：还原度 $pct%，采到 ${r.sampledColors} 个色；'
          '${r.notes.join('；')}');
      if (!r.good) {
        widget.onWarn('还原度只有 $pct%：这张的图案/徽记没被还原，'
            '建议只当配色参考，细节请进编辑器手改。');
      }
    } catch (e) {
      widget.onWarn('反推配方失败：$e');
    } finally {
      _clearProgress();
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  /// 配方微调：修改调色板色键后本地重绘，不调用模型、不产生费用。
  Future<void> _tunePalette(Map<String, String> overrides) async {
    if (_historyIndex < 0 || _historyIndex >= _history.length) return;
    _refreshUi(() => _busy = true);
    try {
      final current = _history[_historyIndex];
      final json = current.recipe.toJson();
      final palette = Map<String, String>.from(json['palette'] as Map);
      palette.addAll(overrides);
      json['palette'] = palette;
      final tuned = SkinRecipe.fromJson(json);
      final slim = current.gender == CharacterGender.female;
      // 微调只是换色，配方来源没变：参考图出的那张要继续关掉明暗配额，
      // 否则"改个色"会顺带把整张图的明暗重新洗一遍，色改对了整体却变了。
      await _finishRecipe(tuned, slim, label: '微调', lockTone: current.lockTone);
    } catch (e) {
      widget.onWarn('微调失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  Future<void> _applySkinPng(Uint8List png,
      {bool updateCape = false, Uint8List? capePng}) async {
    if (!mounted) return;
    _refreshUi(() {
      _skinPng = png;
      _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
      // 编辑器/手绘回传时 updateCape=true，按回传值同步（null 即清空披风）。
      // 其它调用不传，保持当前披风不变。
      if (updateCape) _capePng = capePng;
    });
  }

  Future<void> _save() async {
    final png = _skinPng;
    if (png == null || _busy) return;
    _refreshUi(() => _busy = true);
    try {
      final lib = SkinLibrary.shared(widget.cfg.dataDir);
      await lib.load();
      final name = _nameCtrl.text.trim().isEmpty
          ? '自制皮肤'
          : _nameCtrl.text.trim();
      final entry = await lib.importBytes(
        png,
        name: name,
        model: _gender.expectedModel,
        source: 'craft',
        capeBytes: _capePng,
      );
      await lib.setCurrent(entry.id);
      widget.onLog(
        '已制作并启用皮肤：$name（${_gender.label}性 / '
        '${_gender.expectedModel.label}${_capePng != null ? ' / 含披风' : ''}，'
        '下次启动生效）',
      );
      widget.onSaved();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      widget.onWarn('保存皮肤失败：$e');
      _refreshUi(() => _status = '保存失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _busy = false);
    }
  }
}
