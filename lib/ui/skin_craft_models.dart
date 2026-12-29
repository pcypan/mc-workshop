part of 'skin_craft_page.dart';

extension _SkinCraftModels on _SkinCraftPageState {
  Future<void> _refreshModels() async {
    final engine = widget.cfg.engine;
    if (engine.baseUrl.trim().isEmpty || engine.apiKey.trim().isEmpty) {
      widget.onWarn('请先在「设置 → 翻译服务」填好 API 地址与 Key。');
      return;
    }
    _refreshUi(() {
      _refreshingModels = true;
      _modelRefreshState = _ModelRefreshState.loading;
    });
    try {
      final models = await fetchModelList(
        baseUrl: engine.baseUrl,
        apiKey: engine.apiKey,
      );
      if (!mounted) return;
      _refreshUi(() {
        _remoteModels = models;
        _modelRefreshState = _ModelRefreshState.ok;
      });
      widget.onLog('已读取模型列表：${models.length} 个（按新→旧排序）');
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _modelRefreshState = _ModelRefreshState.error);
      widget.onWarn('拉取模型列表失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _refreshingModels = false);
    }
  }

  /// 点远程模型 → 写回翻译配置并保存（皮肤生成立刻用它）。
  Future<void> _applyRemoteModel(String model) async {
    widget.cfg.engine.model = model;
    widget.cfg.saveConfig();
    _refreshUi(() {});
    widget.onLog('模型已切换为 $model');
  }

  /// 视觉模型名落盘。留空是合法操作：等于「按接口地址自动挑」。
  void _saveVisionModel() {
    widget.cfg.skinVisionModel = _visionModelCtrl.text.trim();
    widget.cfg.saveConfig();
    _refreshUi(() {});
    final effective = widget.cfg.effectiveSkinVisionModel;
    if (effective.isEmpty) {
      widget.onWarn('视觉模型留空且这家接口推不出默认值：${widget.cfg.skinVisionModelGapHint}。');
    } else {
      widget.onLog(widget.cfg.skinVisionModel.isEmpty
          ? '视觉模型留空，按接口地址自动使用：$effective'
          : '视觉模型已设为 $effective');
    }
  }

  /// 从模型列表里点选视觉模型 → 立即生效；已有参考图时顺手重认一遍。
  Future<void> _applyVisionModel(String model) async {
    if (_busy || _analyzingRef) return;
    widget.cfg.skinVisionModel = model;
    widget.cfg.saveConfig();
    _visionModelCtrl.text = model;
    _refreshUi(() {
      _refAnalysis = null; // 换模型后旧结论不再可信
    });
    widget.onLog('视觉模型已切换为 $model');
    if (_refImage != null) await _analyzeReference();
  }

  /// 名字看起来像多模态模型（给「挑一个」列表用）。
  ///
  /// 判断逻辑放在 AppConfig 里，和视觉模型的第三档兜底（翻译模型本身就是
  /// 多模态时直接用）共用同一份规则，免得两处各写一套、越走越偏。
  bool _looksLikeVisionModel(String id) =>
      AppConfig.looksMultimodalModel(id);

  // ===== 参考图：选图 → 视觉模型看懂 =====

  /// 视觉接口配置：地址与 Key 跟随翻译接口，只有模型名单独一格。
  VisionChatConfig get _visionConfig => VisionChatConfig(
        baseUrl: widget.cfg.engine.baseUrl.trim(),
        apiKey: widget.cfg.engine.apiKey.trim(),
        model: widget.cfg.effectiveSkinVisionModel.trim(),
      );

  /// 选一张参考图：立刻跑一次识别，让用户在点生成前就知道「它认成了什么」。
  ///
  /// 为什么先认一遍再生成：识别是最容易出错的一步（模型看错、图太糊、
  /// 只给了半身），先给结论，用户能当场换图，而不是等 30 秒拿到一张
  /// 配色离谱的皮肤再猜哪里错了。识别结果会缓存，生成时不再重复扣费。
  Future<void> _pickReferenceImage() async {
    if (_busy || _analyzingRef) return;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      withData: true,
      dialogTitle: '选一张角色参考图',
    );
    final file = picked?.files.isNotEmpty == true ? picked!.files.first : null;
    if (file == null) return;
    var bytes = file.bytes;
    if (bytes == null && file.path != null) {
      try {
        bytes = await File(file.path!).readAsBytes();
      } catch (e) {
        widget.onWarn('读取图片失败：$e');
        return;
      }
    }
    if (bytes == null || bytes.isEmpty) {
      widget.onWarn('这张图读出来是空的，换一张试试。');
      return;
    }
    _refreshUi(() {
      _refImage = bytes;
      _refName = file.name;
      _refAnalysis = null;
    });
    await _analyzeReference();
  }

  /// 对当前参考图跑一次视觉识别；已有结果直接复用（不重复扣费）。
  Future<SkinReferenceAnalysis?> _analyzeReference({bool force = false}) async {
    final image = _refImage;
    if (image == null) return null;
    if (!force && _refAnalysis != null) return _refAnalysis;

    final cfg = _visionConfig;
    if (cfg.baseUrl.isEmpty || cfg.apiKey.isEmpty) {
      widget.onWarn('参考图需要多模态接口：请先到「设置 → 翻译服务」填好 API 地址与 Key。');
      return null;
    }
    if (cfg.model.isEmpty) {
      widget.onWarn('没有可用的多模态模型：${widget.cfg.skinVisionModelGapHint}。');
      return null;
    }

    _refreshUi(() => _analyzingRef = true);
    widget.onLog('正在用 ${cfg.model} 识别参考图…');
    try {
      final analysis = await analyzeSkinReference(
        cfg,
        imageBytes: image,
        hintText: _promptCtrl.text.trim(),
      );
      if (!mounted) return null;
      _refreshUi(() => _refAnalysis = analysis);
      final zones = analysis.colors.keys
          .map((k) => SkinReferenceAnalysis.zoneLabels[k] ?? k)
          .join('、');
      widget.onLog('识别完成：${analysis.subject.isEmpty ? _refName : analysis.subject}'
          '${zones.isEmpty ? '（只拿到描述，没有分区色）' : ' · $zones'}');
      if (!analysis.hasColors) {
        widget.onWarn('只拿到了外观描述、没拿到分区配色；生成时会靠模型按描述配色，准确度会低一些。');
      }
      return analysis;
    } on VisionChatException catch (e) {
      widget.onWarn('参考图识别失败：${e.message}');
      return null;
    } catch (e) {
      widget.onWarn('参考图识别失败：$e');
      return null;
    } finally {
      if (mounted) _refreshUi(() => _analyzingRef = false);
    }
  }

  void _clearReference() {
    if (_busy || _analyzingRef) return;
    _refreshUi(() {
      _refImage = null;
      _refName = '';
      _refAnalysis = null;
      _refUsePreset = false;
      // 移除参考图后不能继续沿用上一轮的参考图配方文本：否则「换一批」
      // 会把看图得出的描述当普通提示词发出去，还会继续跳过内置预设。
      _lastWasReference = false;
      _lastPrompt = '';
    });
    widget.onLog('已移除参考图，下次生成按文字描述走。');
  }

  /// 内置标准配方里各部位的实际颜色，作为「图上没看到的部位」的先验。
  ///
  /// 实现在 core（`presetZoneColors`），这里只做转发：颜色反查要跟配方同源，
  /// 放在页面里迟早会和 core 分叉。
  Map<String, String>? _presetZoneColors(String name) => presetZoneColors(name);
}
