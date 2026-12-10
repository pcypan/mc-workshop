/// 皮肤生成器：用提示词设计 64×64 皮肤，或把本地图片做成皮肤，或手动逐格画。
///
/// 三条来源（2026-12-10 修正：旧注释写「AI 生成 → 出图 → 自动转贴图」，
/// 那是已移除的文生图主流程，与实际代码相反）：
/// - AI 设计（推荐）：输入描述 + 选角色性别 → 文本模型出 JSON 配方
///   → **本机按 UV 逐像素绘制**。全程不生成图片，失败直接报错不降级。
/// - 图片制作（全程离线）：选本地图片 → 四种处理方式 → 64×64 贴图。
/// - 手动绘制：逐格编辑，改 AI 设计稿里个别笔触。
///
/// 三条路的保存逻辑共用（写皮肤库 + 同步到实例），但绘制路径不同：
/// AI 设计走 `paintPixelSkin`，图片制作走 `craftSkinFromImage`。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_config.dart';
import '../core/api_presets.dart';
import '../core/diagnostics/skin_gen_diagnostics.dart';
import '../core/prompt_expander.dart';
import '../core/recipe_generator.dart';
import '../core/skin_recipe.dart';
import '../core/skin_prompt.dart';
import '../launcher/pixel_skin_painter.dart';
import 'manual_skin_painter_page.dart';
import '../launcher/skin_craft_service.dart';
import '../launcher/skin_preview_page.dart';
import '../launcher/skin_gen_skill.dart';
import '../launcher/skin_service.dart';
import 'skin_preview.dart';
import 'skin_tutorial.dart';
import 'theme.dart';

enum _Source { image, ai, manual }

/// 模型列表拉取状态。
enum _ModelRefreshState { idle, loading, ok, error }

/// 一次生成结果。历史、重试、微调共用同一份数据，切换时按配方重绘即可。
class _CraftResult {
  _CraftResult({
    required this.recipe,
    required this.png,
    required this.capePng,
    required this.prompt,
    required this.gender,
    this.label = '生成',
  });

  final SkinRecipe recipe;
  final Uint8List png;
  final Uint8List? capePng;
  final String prompt; // 实际送给配方模型的文本（扩写后或原输入）
  final CharacterGender gender;
  final String label; // '生成' / '重试' / '微调'

  DateTime get at => _at;
  final DateTime _at = DateTime.now();
}

class SkinCraftPage extends StatefulWidget {
  const SkinCraftPage({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onSaved,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 保存成功后通知皮肤管理页刷新。
  final VoidCallback onSaved;

  @override
  State<SkinCraftPage> createState() => _SkinCraftPageState();
}

class _SkinCraftPageState extends State<SkinCraftPage> {
  /// 生成链路埋点。懒建：只有真正生成过才会创建文件。
  ///
  /// 目的不是「做个日志」，而是让后续优化有真实基准——此前所有画质判断都建立在
  /// 开发期造的 208 个测试配方上，真实用户数据是空的。埋点记录模型在哪些字段上
  /// 没给值（靠 `normalizeRenderFields` 兜底），这是复核「决策槽该设哪些」的唯一依据。
  SkinGenLogSink? _logSink;
  SkinGenLogSink get _genLog => _logSink ??= SkinGenLogSink(
        '${widget.cfg.dataDir}${Platform.pathSeparator}skin_gen_log.jsonl',
      );

  _Source _source = _Source.image;
  Uint8List? _sourceImage; // 图片制作模式选的本地图片
  Uint8List? _aiImage; // AI 生成的原图
  Uint8List? _skinPng; // 最终 64×64 皮肤贴图
  Uint8List? _capePng; // 可选 64×32 披风贴图
  String? _skinCacheKey; // 每次生成换新 key，确保 SkinFigure 刷新缓存
  SkinCraftMode _mode = SkinCraftMode.cover;
  CharacterGender _gender = CharacterGender.male;
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _promptCtrl = TextEditingController();
  bool _busy = false;
  String _status = '';

  // 生成历史：每次成功生成/重试/微调都留一份，可回溯、可切换、可再次微调。
  final List<_CraftResult> _history = <_CraftResult>[];
  int _historyIndex = -1;
  String _lastPrompt = ''; // 最近一次实际送模型的文本，重试时复用（不再扩写扣费）

  // AI 自动扩写：短输入/中文角色名先让文本模型补成完整英文角色形象。
  bool _autoExpand = true;
  String _expandedPrompt = ''; // 最近一次扩写结果（展示 + 让用户微调）

  // 生成进度：接口是同步请求，没有服务端进度回调，用阶段 + 缓动给可见反馈。
  Timer? _progressTimer;
  double _genProgress = 0;
  String _genStage = '';

  // 皮肤生成不再维护自己的接口配置：
  //
  // 之前这里有一整套 _provider / _baseCtrl / _t2iCtrl / _keyCtrl / _expandModel，
  // 与翻译那套并存。后果是极易出现「Key 是 A 家的、地址是 B 家的、模型名是
  // C 家的」三重错配，且出了问题用户根本不知道改哪一处 —— 实测日志里 401
  // 反复出现就是这么来的。现在一律跟随 cfg.engine（设置 → 翻译接口）。

  // ===== 模型列表刷新 =====

  /// 从接口拉到 /models 后的候选列表（空表示还没拉过）。
  ///
  /// 用 [RemoteModel] 而非纯字符串：需要顺带显示价格，且列表已按新→旧排序
  /// ——只拿名字的话界面只能按字母序排，用户看到的第一屏全是旧型号。
  List<RemoteModel> _remoteModels = const [];
  _ModelRefreshState _modelRefreshState = _ModelRefreshState.idle;
  bool _refreshingModels = false;

  String get _modelRefreshHint => switch (_modelRefreshState) {
        _ModelRefreshState.idle =>
          '没拉过列表时可以先用翻译里配的模型直接生成；拉一次能看到该账号实际可用的全部型号。',
        _ModelRefreshState.loading => '正在向接口请求模型列表…',
        _ModelRefreshState.ok =>
          '已从接口读取 ${_remoteModels.length} 个型号，最新的排在最前。点一下即切换。',
        _ModelRefreshState.error =>
          '拉取失败。常见原因：该供应商不提供 /models 接口、Key 无权读取模型列表，或网络不通。',
      };

  /// 向当前接口请求 `/models`。
  ///
  /// **不消耗推理额度**：这是元数据接口，只列模型名，不计 token。
  /// 供应商不实现 `/models` 时返回 404，这里如实报错而不是假装成功。
  Future<void> _refreshModels() async {
    final engine = widget.cfg.engine;
    if (engine.baseUrl.trim().isEmpty || engine.apiKey.trim().isEmpty) {
      widget.onWarn('请先在「设置 → 翻译接口」填好 API 地址与 Key。');
      return;
    }
    setState(() {
      _refreshingModels = true;
      _modelRefreshState = _ModelRefreshState.loading;
    });
    try {
      final models = await fetchModelList(
        baseUrl: engine.baseUrl,
        apiKey: engine.apiKey,
      );
      if (!mounted) return;
      setState(() {
        _remoteModels = models;
        _modelRefreshState = _ModelRefreshState.ok;
      });
      widget.onLog('已读取模型列表：${models.length} 个（按新→旧排序）');
    } catch (e) {
      if (!mounted) return;
      setState(() => _modelRefreshState = _ModelRefreshState.error);
      widget.onWarn('拉取模型列表失败：$e');
    } finally {
      if (mounted) setState(() => _refreshingModels = false);
    }
  }

  /// 点远程模型 → 写回翻译配置并保存（皮肤生成立刻用它）。
  Future<void> _applyRemoteModel(String model) async {
    widget.cfg.engine.model = model;
    widget.cfg.saveConfig();
    setState(() {});
    widget.onLog('模型已切换为 $model');
  }

  // ===== 图片制作（本地转换）=====

  Future<void> _pickImage() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
      dialogTitle: '选择一张图片（PNG / JPG / WEBP）',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    try {
      final bytes = await File(path).readAsBytes();
      final base = path.split(Platform.pathSeparator).last;
      final name = base.replaceFirst(RegExp(r'\.[^.]+$'), '');
      setState(() {
        _sourceImage = bytes;
        if (_nameCtrl.text.trim().isEmpty) _nameCtrl.text = name;
        _status = '';
      });
      await _craftFrom(bytes);
    } catch (e) {
      widget.onWarn('读取图片失败：$e');
    }
  }

  /// [manageBusy] 为 false 时由调用方（AI 生成）自己管理 busy 与进度。
  /// [mode] 用于 AI 生成强制走「角色效果」映射，图片制作仍用界面选的 [_mode]。
  ///
  /// 图片制作这条路在 [craftSkinFromImage] 之后多走一步 [craftSkinFromImageStyled]：
  /// 先把贴片结果拿去反推配方，再交给绘制器重绘。**不接绘制器的话，出来
  /// 的是「原图裁块糊在 UV 上」** —— 没有色阶、没有结构光、没有外层壳，
  /// 3D 预览里就是一块贴纸，和 AI 生成那条路的质感差两个档次。
  Future<void> _craftFrom(
    Uint8List bytes, {
    bool manageBusy = true,
    SkinCraftMode? mode,
  }) async {
    if (manageBusy) {
      setState(() {
        _busy = true;
        _status = '正在转换…';
      });
    }
    try {
      final useMode = mode ?? _mode;
      final png = manageBusy
          // 图片制作：贴片 → 配方 → 绘制器（保形状、补层次、长外层）。
          ? await craftSkinFromImageStyled(
              bytes,
              useMode,
              name: _nameCtrl.text.trim().isEmpty
                  ? '图片皮肤'
                  : _nameCtrl.text.trim(),
              keepBase: true,
            )
          // AI 生成走配方那条路，这里只负责「参考图 → 贴图」的降级转换。
          : await craftSkinFromImage(bytes, useMode);
      await _applySkinPng(png);
      if (manageBusy) {
        setState(() => _status = '转换完成：64×64 皮肤贴图（已套用色阶与外层）');
      }
    } catch (e) {
      widget.onWarn('图片转皮肤失败：$e');
      if (manageBusy) setState(() => _status = '转换失败：$e');
    } finally {
      if (manageBusy && mounted) setState(() => _busy = false);
    }
  }

  // ===== 提示词直接生成皮肤 =====

  void _beginProgress(String stage) {
    _progressTimer?.cancel();
    setState(() {
      _genProgress = 0.02;
      _genStage = stage;
    });
    // 等待接口期间缓慢推进，封顶 70%，避免假装完成；真实阶段会覆盖它。
    _progressTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!mounted) return;
      setState(() {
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
      setState(() {
        _genProgress = value;
        _genStage = stage;
      });
    }
  }

  void _clearProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    if (mounted) {
      setState(() {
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
  }) {
    try {
      _genLog.append(
        SkinGenRecord(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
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
  }) {
    try {
      _genLog.append(
        SkinGenRecord(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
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
  static int _countPatternCleared(SkinRecipe? raw, SkinRecipe after) {
    if (raw == null) return 0;
    var n = 0;
    if (raw.body.pattern != 'none' && after.body.pattern == 'none') n++;
    if (raw.arms.pattern != 'none' && after.arms.pattern == 'none') n++;
    if (raw.legs.pattern != 'none' && after.legs.pattern == 'none') n++;
    return n;
  }

  /// 披风是否被本地强制改写（描述里明说要/不要，和模型给的相反）。
  static String? _capeOverrideHint(String input, SkinRecipe after) {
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
    if (input.isEmpty) {
      widget.onWarn('请先输入角色名或提示词，例如：迪迦奥特曼。');
      return;
    }

    final slim = _gender == CharacterGender.female;
    // 皮肤生成模型独立于汉化模型：默认走设置里选的强模型，老配置回退汉化模型。
    final designModel = skinDesignModel(engine, widget.cfg.imageApiExpandModel);
    if (strengthOfExpandModel(designModel) == ExpandStrength.weak) {
      widget.onWarn('当前皮肤生成模型是 ${expandStrengthHint(ExpandStrength.weak)}；'
          '建议到「设置 → 皮肤生成模型」换⭐强模型，配色才稳。');
    }
    setState(() {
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
      SkinRecipe? rawRecipe;
      var fromPreset = false;

      // 主流程必须用扩写后的英文外观描述：原始短输入（如「红发女骑士」）
      // 信息量太少，模型会套用默认英雄配色，画出来跟提示词对不上。
      // 已有本地标准配方的角色（如「超人」）跳过扩写，保持标准造型且省一次调用。
      if (_autoExpand &&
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
          if (mounted) setState(() => _expandedPrompt = expanded);
          widget.onLog('角色描述已扩写：$expanded');
        } catch (e) {
          // 扩写失败不阻断主流程：原输入往往足以让配方模型工作。
          widget.onWarn('扩写失败，改用原提示词直接生成配方：$e');
          expandError = '$e';
          sourceText = input;
        }
        expandMs = watch.elapsedMilliseconds;
      }
      fromPreset = canonicalRecipeFor(input) != null;
      watch
        ..reset()
        ..start();

      _lastPrompt = sourceText;
      final recipe = await generateRecipeFromEngine(
        engine,
        sourceText,
        modelOverride: skinDesignModel(engine, widget.cfg.imageApiExpandModel),
        slim: slim,
        onRawRecipe: (raw) => rawRecipe = raw,
      );
      final recipeMs = watch.elapsedMilliseconds;
      if (!mounted) return;
      _recordGen(
        input: input,
        recipePrompt: sourceText,
        trigger: SkinGenTrigger.create,
        model: designModel,
        expanded: didExpand,
        expandMs: didExpand ? expandMs : null,
        expandError: expandError,
        recipeMs: recipeMs,
        fromPreset: fromPreset,
        raw: rawRecipe,
        recipe: recipe,
        ok: true,
      );
      await _finishRecipe(recipe, slim, label: '生成');
    } on RecipeGenException catch (e) {
      // 配方失败先用原输入重试一次：扩写后的文本可能丢了否定词或过于冗长。
      // 仍失败就**直接报错**，不再降级到文生图。
      if (_lastPrompt.isNotEmpty && _lastPrompt != _promptCtrl.text.trim()) {
        widget.onWarn('配方生成失败（${e.message}），用原输入重试一次…');
        _advanceProgress(0.12, '配方失败，原输入重试…');
        try {
          final retried = await generateRecipeFromEngine(
            engine,
            _promptCtrl.text.trim(),
            slim: slim,
          );
          if (!mounted) return;
          _lastPrompt = _promptCtrl.text.trim();
          await _finishRecipe(retried, slim, label: '生成');
          return;
        } on RecipeGenException catch (e2) {
          _clearProgress();
          final msg = '配方生成失败：${e2.message}';
          widget.onWarn(msg);
          _recordGenFail(
            input: input,
            prompt: _promptCtrl.text.trim(),
            trigger: SkinGenTrigger.retry,
            model: designModel,
            reason: e2.message,
            ok: false,
          );
          if (mounted) setState(() => _status = msg);
          return;
        }
      }
      _clearProgress();
      final msg = '配方生成失败：${e.message}';
      widget.onWarn(msg);
      _recordGenFail(
        input: input,
        prompt: sourceText,
        trigger: SkinGenTrigger.create,
        model: designModel,
        reason: e.message,
        ok: false,
      );
      if (mounted) setState(() => _status = msg);
    } catch (e) {
      _clearProgress();
      widget.onWarn('皮肤生成失败：$e');
      setState(() => _status = '生成失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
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
  Future<_CraftResult> _finishRecipe(
    SkinRecipe recipe,
    bool slim, {
    required String label,
  }) async {
    _advanceProgress(0.55, '配方已生成，${SkinGenSkill.phases[2].label}…');
    widget.onLog('皮肤配方：${recipe.name}（${recipe.palette.length} 色调色板）');
    final png = await paintPixelSkin(recipe);
    Uint8List? capePng;
    if (recipe.cape.enabled) {
      _advanceProgress(0.75, '角色带披风，正在绘制 64×32 披风贴图…');
      capePng = await paintCape(recipe);
      widget.onLog('已为该角色生成披风（${recipe.cape.style}），进游戏自动穿戴。');
    }
    if (!mounted) {
      return _CraftResult(
        recipe: recipe,
        png: png,
        capePng: capePng,
        prompt: _lastPrompt,
        gender: _gender,
        label: label,
      );
    }
    final result = _CraftResult(
      recipe: recipe,
      png: png,
      capePng: capePng,
      prompt: _lastPrompt,
      gender: _gender,
      label: label,
    );
    setState(() {
      _history.add(result);
      _historyIndex = _history.length - 1;
      _skinPng = png;
      _capePng = capePng;
      _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
      _aiImage = null; // 切回配方路线，避免误走图片预览文案
      _status = '${result.label}完成 · ${_gender.label}性 ${slim ? 'Alex' : 'Steve'} 模型';
    });
    _advanceProgress(1, '生成完成 · ${_gender.label}性 ${slim ? 'Alex' : 'Steve'} 模型');
    widget.onLog('${recipe.name} 按 UV 精确绘制完成，硬边色块可直接进游戏。');
    return result;
  }

  /// 换一批：复用已扩写的提示词重新出配方，不再重复扩写扣费。
  Future<void> _regenerate() async {
    final engine = widget.cfg.engine;
    if (engine.baseUrl.trim().isEmpty || engine.apiKey.trim().isEmpty) {
      widget.onWarn('未配置翻译接口：请先到「设置 → 翻译接口」填好 API 地址与 Key。');
      return;
    }
    final prompt = _lastPrompt.isNotEmpty
        ? _lastPrompt
        : _promptCtrl.text.trim();
    if (prompt.isEmpty) {
      widget.onWarn('请先输入角色名或提示词。');
      return;
    }
    setState(() {
      _busy = true;
      _expandedPrompt = '';
    });
    _beginProgress('内置技能 ${SkinGenSkill.name} ${SkinGenSkill.version} 重新设计…');
    try {
      final slim = _gender == CharacterGender.female;
      // 重试直接用上次送模型的文本（含扩写结果），省一次扩写调用。
      SkinRecipe? rawRecipe;
      final watch = Stopwatch()..start();
      final recipe = await generateRecipeFromEngine(
        engine,
        prompt,
        modelOverride: skinDesignModel(engine, widget.cfg.imageApiExpandModel),
        slim: slim,
        onRawRecipe: (raw) => rawRecipe = raw,
      );
      final recipeMs = watch.elapsedMilliseconds;
      if (!mounted) return;
      // 换一批同样会调模型，是猜错率的有效样本，必须记下来——
      // 否则统计会系统性偏向「首次生成」这一种情境。
      _recordGen(
        input: _promptCtrl.text.trim(),
        recipePrompt: prompt,
        trigger: SkinGenTrigger.regenerate,
        model: skinDesignModel(engine, widget.cfg.imageApiExpandModel),
        // 文本是复用上次扩写结果，本次没再调扩写接口。
        expanded: false,
        expandMs: null,
        expandError: null,
        recipeMs: recipeMs,
        fromPreset: canonicalRecipeFor(prompt) != null,
        raw: rawRecipe,
        recipe: recipe,
        ok: true,
      );
      await _finishRecipe(recipe, slim, label: '重试');
    } catch (e) {
      _clearProgress();
      widget.onWarn('重试失败：$e（上次结果已保留）');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 切换到历史中的某一次结果：按配方重绘保证 PNG 与配方一致。
  Future<void> _applyResult(int index) async {
    if (index < 0 || index >= _history.length || _busy) return;
    final r = _history[index];
    setState(() {
      _historyIndex = index;
      _busy = true;
    });
    try {
      final png = r.png; // 历史里已存原图，避免每次切换重绘开销
      if (!mounted) return;
      setState(() {
        _skinPng = png;
        _capePng = r.capePng;
        _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
        _aiImage = null;
        _status = '已回溯第 ${index + 1} 次结果（${r.label}）';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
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

  /// 配方微调：修改调色板色键后本地重绘，不调用模型、不产生费用。
  Future<void> _tunePalette(Map<String, String> overrides) async {
    if (_historyIndex < 0 || _historyIndex >= _history.length) return;
    setState(() => _busy = true);
    try {
      final current = _history[_historyIndex];
      final json = current.recipe.toJson();
      final palette = Map<String, String>.from(json['palette'] as Map);
      palette.addAll(overrides);
      json['palette'] = palette;
      final tuned = SkinRecipe.fromJson(json);
      final slim = current.gender == CharacterGender.female;
      await _finishRecipe(tuned, slim, label: '微调');
    } catch (e) {
      widget.onWarn('微调失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applySkinPng(Uint8List png) async {
    if (!mounted) return;
    setState(() {
      _skinPng = png;
      _skinCacheKey = 'skin_craft_${DateTime.now().microsecondsSinceEpoch}';
    });
  }

  Future<void> _save() async {
    final png = _skinPng;
    if (png == null || _busy) return;
    setState(() => _busy = true);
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
      setState(() => _status = '保存失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('皮肤生成器'),
        actions: [
          IconButton(
            tooltip: '制作教程',
            icon: const Icon(Icons.help_outline),
            onPressed: () => SkinCraftTutorial.show(context),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.auto_awesome_outlined, size: 20, color: c.grass),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '用提示词直接生成皮肤，或把图片做成皮肤',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '用一句话描述角色，AI 负责设计配色与零件，本机按 UV 逐格绘制成 64×64 贴图。'
                      '全程不生成参考图，所以没有「等出图」这一步；图片制作走离线拆件。',
                      style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // 来源切换
          Container(
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _sourceTab(c, _Source.ai, Icons.auto_awesome_outlined, 'AI 设计'),
                ),
                Expanded(
                  child: _sourceTab(c, _Source.image, Icons.image_outlined, '图片制作'),
                ),
                Expanded(
                  child: _sourceTab(c, _Source.manual, Icons.draw_outlined, '手动绘制'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          if (_source == _Source.ai) ...[
            _buildAiSource(c),
          ] else if (_source == _Source.image) ...[
            _buildImageSource(c),
          ] else ...[
            _buildManualSource(c),
          ],
          const SizedBox(height: 20),

          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(_status, style: TextStyle(fontSize: 12, color: c.muted)),
            ),

          // 保存（两条路共用）
          _sectionLabel(c, Icons.save_outlined, '保存并启用'),
          const SizedBox(height: 10),
          TextField(
            key: const Key('skin_craft_name'),
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: '皮肤名称',
              hintText: '例如：我的骑士',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('skin_craft_save'),
            onPressed: _busy || _skinPng == null ? null : _save,
            icon: const Icon(Icons.check, size: 18),
            label: const Text('保存并启用皮肤'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(double.infinity, 44),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '本地皮肤单机可见；普通启动联机时其他玩家也能看到，但工坊「一键 LAN 联机」会强制用默认皮肤。皮肤版权归原作者，请仅个人使用。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget _sourceTab(McColors c, _Source s, IconData icon, String label) {
    final selected = _source == s;
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Material(
        color: selected ? c.card : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _busy
              ? null
              : () {
                  setState(() {
                    _source = s;
                    _status = '';
                  });
                  _clearProgress();
                },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: selected ? c.grass : c.muted),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    color: selected ? c.text : c.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ===== 图片制作区 =====

  Widget _buildImageSource(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(c, Icons.image_outlined, '1 · 选择图片'),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('skin_craft_pick'),
            onPressed: _busy ? null : _pickImage,
            icon: const Icon(Icons.folder_open, size: 18),
            label: const Text('选择本地图片（PNG / JPG / WEBP）'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          if (_sourceImage != null) ...[
            const SizedBox(height: 8),
            Text(
              '已选择图片 · ${_sourceImage!.length ~/ 1024} KB',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ],
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.tune, '2 · 处理方式'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (final mode in SkinCraftMode.values)
                ChoiceChip(
                  key: Key('skin_craft_mode_${mode.name}'),
                  label: Text(mode.label),
                  selected: _mode == mode,
                  onSelected: _busy
                      ? null
                      : (_) {
                          setState(() => _mode = mode);
                          if (_sourceImage != null) _craftFrom(_sourceImage!);
                        },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _mode.description,
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
          ),
          if (_mode == SkinCraftMode.head || _mode == SkinCraftMode.figure)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _mode == SkinCraftMode.figure
                    ? '推荐：用正面站姿角色图，头/身/手/腿会被贴到皮肤对应部位，正面背面都有图案。'
                    : '推荐：图片只占头部，身体是默认配色，进游戏后效果最清楚。',
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5),
              ),
            ),
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.person_outline, '3 · 角色性别'),
          const SizedBox(height: 10),
          _genderSelector(c),
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.visibility_outlined, '4 · 预览'),
          const SizedBox(height: 10),
          _buildPreview(c),
        ],
      );

  // ===== 手动绘制区 =====

  /// 打开手动绘制器：以当前预览的皮肤作底图（没有就从空白开始）。
  Future<void> _openManualPainter() async {
    final result = await Navigator.of(context).push<ManualPaintResult>(
      MaterialPageRoute<ManualPaintResult>(
        fullscreenDialog: true,
        builder: (_) => ManualSkinPainterPage(
          initialPng: _skinPng,
          onWarn: widget.onWarn,
        ),
      ),
    );
    if (result == null || !mounted) return;
    await _applySkinPng(result.png);
    if (mounted) {
      setState(() => _status = '手动绘制完成：64×64 皮肤贴图');
    }
  }

  Widget _buildManualSource(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(c, Icons.draw_outlined, '1 · 像素绘制器'),
          const SizedBox(height: 10),
          Text(
            '直接在 64×64 UV 画布上逐格画。有笔刷、橡皮、长按取色、撤销和部位定位；'
            '要改 AI 设计里哪一笔不对，这条路最快。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('skin_craft_manual_open'),
            onPressed: _busy ? null : _openManualPainter,
            icon: const Icon(Icons.edit, size: 18),
            label: Text(_skinPng == null ? '打开绘制器（空白画布）' : '打开绘制器（以当前皮肤为底图）'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          const SizedBox(height: 8),
          if (_skinPng != null)
            Text(
              '当前已有绘制结果，再打开会以它为底图继续改。',
              style: TextStyle(fontSize: 11.5, color: c.grass, height: 1.5),
            ),
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.person_outline, '2 · 角色性别'),
          const SizedBox(height: 10),
          _genderSelector(c),
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.visibility_outlined, '3 · 预览'),
          const SizedBox(height: 10),
          _buildPreview(c),
        ],
      );

  // ===== AI 生成区：提示词 → 性别 → 生成 → 进度 → 预览 =====

  Widget _buildAiSource(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(c, Icons.edit_outlined, '1 · 描述皮肤'),
        const SizedBox(height: 10),
        TextField(
          key: const Key('skin_ai_prompt'),
          controller: _promptCtrl,
          maxLines: 4,
          decoration: InputDecoration(
            hintText: '例如：迪迦奥特曼、孙悟空、红发女骑士',
            helperText: kSkinPromptHint,
            helperMaxLines: 3,
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: Checkbox(
                key: const Key('skin_ai_auto_expand'),
                value: _autoExpand,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _autoExpand = v ?? true),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                '输入角色名/短描述时，AI 自动扩写成完整角色形象（复用已填的 API Key）',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
              ),
            ),
          ],
        ),
        if (_expandedPrompt.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            key: const Key('skin_ai_expanded'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.grass.withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome, size: 14, color: c.grass),
                    const SizedBox(width: 6),
                    Text(
                      'AI 扩写的角色形象（可直接修改后再生成）',
                      style: TextStyle(fontSize: 11, color: c.grass),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _expandedPrompt,
                  style: TextStyle(fontSize: 11.5, color: c.text, height: 1.5),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: const Key('skin_ai_use_expanded'),
                    onPressed: _busy
                        ? null
                        : () => setState(
                            () => _promptCtrl.text = _expandedPrompt,
                          ),
                    icon: const Icon(Icons.edit_outlined, size: 14),
                    label: const Text('填入提示词框微调'),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        _sectionLabel(c, Icons.person_outline, '2 · 角色性别'),
        const SizedBox(height: 10),
        _genderSelector(c),
        const SizedBox(height: 20),
        Container(
          decoration: BoxDecoration(
            color: c.card2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line2),
          ),
          child: Material(
            color: Colors.transparent,
            child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            iconColor: c.grass,
            collapsedIconColor: c.muted,
            leading: Icon(Icons.auto_awesome_outlined, size: 16, color: c.grass),
            title: Text(
              '内置技能 · ${SkinGenSkill.name} ${SkinGenSkill.version}',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                SkinGenSkill.description,
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
            ),
            children: [
              for (final section in SkinGenSkill.methodology) ...[
                Padding(
                  padding: const EdgeInsets.only(top: 6, bottom: 2),
                  child: Text(
                    section.title,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c.grass),
                  ),
                ),
                for (final point in section.points)
                  Padding(
                    padding: const EdgeInsets.only(left: 8, top: 2),
                    child: Text(
                      '· $point',
                      style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
                    ),
                  ),
              ],
            ],
          ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('skin_ai_generate'),
          onPressed: _busy ? null : _generateAi,
          icon: const Icon(Icons.auto_awesome, size: 18),
          label: Text(_busy ? '正在生成皮肤…' : '生成皮肤'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 44),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('skin_ai_regenerate'),
          onPressed: _busy || _lastPrompt.isEmpty ? null : _regenerate,
          icon: const Icon(Icons.refresh, size: 16),
          label: const Text('换一批（复用提示词，不再扩写扣费）'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(double.infinity, 40),
          ),
        ),
        if (_genStage.isNotEmpty) _buildProgress(c),
        if (_aiImage != null || _skinPng != null) ...[
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.visibility_outlined, '生成预览'),
          const SizedBox(height: 10),
          if (_history.isNotEmpty) _buildHistory(c),
          _buildPreview(c),
          if (_aiImage != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '已按「皮肤制作」方式贴成完整皮肤：正面、背面、展开图都在下方预览。',
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5),
              ),
            ),
        ],
        const SizedBox(height: 20),
        _buildApiSettings(c),
      ],
    );
  }

  Widget _genderSelector(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final g in CharacterGender.values)
                ChoiceChip(
                  key: Key('skin_craft_gender_${g.wire}'),
                  label: Text('${g.label}性 · ${g == CharacterGender.female ? 'Alex' : 'Steve'}'),
                  selected: _gender == g,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                            _gender = g;
                            _status = '';
                          }),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '男 = classic（宽肩宽臂），女 = slim（细臂）；保存的皮肤会用对应模型。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
          ),
        ],
      );

  Widget _buildProgress(McColors c) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(
              key: const Key('skin_ai_progress'),
              value: _genProgress.clamp(0.0, 1.0),
              minHeight: 6,
            ),
            const SizedBox(height: 6),
            Text(
              '${(_genProgress * 100).round()}% · $_genStage',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      );

  /// 接口配置：**只读展示**翻译接口的实际生效值。
  ///
  /// 这里原本是一整块可编辑的「皮肤独立 API 设置」（供应商 Chip 组、Key、
  /// 地址、备用生图模型、扩写模型下拉、保存按钮）。全部删掉了，原因：
  /// 皮肤生成与汉化本来就该用同一套接口，维护两套只会制造错配。
  /// 现在这块只负责「告诉你正在用什么」+「刷新可用模型」。
  Widget _buildApiSettings(McColors c) {
    final engine = widget.cfg.engine;
    final configured =
        engine.baseUrl.trim().isNotEmpty && engine.apiKey.trim().isNotEmpty;
    return ExpansionTile(
      key: const Key('skin_ai_settings'),
      initiallyExpanded: !configured,
      leading: Icon(Icons.settings_outlined, size: 18, color: c.grass),
      title: Text(
        '接口配置 · 跟随翻译 · $provider',
        style: TextStyle(fontSize: 13, color: c.text),
      ),
      subtitle: Text(
        configured ? '已配置（与汉化共用）' : '未配置，请先去设置页填翻译接口',
        style:
            TextStyle(fontSize: 11, color: configured ? c.grass : c.gold),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.grass.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.link_rounded, size: 15, color: c.grass),
                        const SizedBox(width: 6),
                        Text(
                          '与汉化共用同一套接口',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _kvRow(c, '接口地址', engine.baseUrl.trim().isEmpty
                        ? '未填写'
                        : engine.baseUrl.trim()),
                    _kvRow(c, '模型',
                        engine.model.trim().isEmpty ? '未填写' : engine.model.trim()),
                    _kvRow(c, 'API Key',
                        engine.apiKey.trim().isEmpty ? '未填写' : '已配置（存系统凭据库）'),
                    const SizedBox(height: 6),
                    Text(
                      '要改这些值请到「设置 → 翻译接口」。皮肤生成不再单独维护 Key，'
                      '避免出现「Key 是 A 家、地址是 B 家」的错配。',
                      style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '生成方式',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '文本模型输出配色/零件配方 → 本地按 UV 精确绘制硬边像素皮肤。'
                '**不调用生图模型**：图生图那条路出来的图是「概念图硬拆到 64×64」，'
                '质感差一个档次，已经整条移除。配方失败会直接报错，不再静默兜底。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    '可用模型',
                    style: TextStyle(fontSize: 12, color: c.text2),
                  ),
                  const SizedBox(width: 8),
                  if (_modelRefreshState == _ModelRefreshState.loading)
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  const Spacer(),
                  OutlinedButton.icon(
                    key: const Key('skin_ai_refresh_models'),
                    onPressed: _busy || _refreshingModels
                        ? null
                        : _refreshModels,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('刷新模型列表'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _modelRefreshHint,
                style: TextStyle(
                  fontSize: 11,
                  color: _modelRefreshState == _ModelRefreshState.error
                      ? c.gold
                      : c.muted,
                  height: 1.5,
                ),
              ),
              if (_remoteModels.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  '接口返回 ${_remoteModels.length} 个型号（新→旧，点一下直接选用）',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _remoteModels.take(40))
                      InkWell(
                        key: Key('skin_ai_remote_model_${m.id}'),
                        onTap:
                            _busy ? null : () => _applyRemoteModel(m.id),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: m.id == widget.cfg.engine.model
                                ? c.grass.withValues(alpha: 0.18)
                                : c.card,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: m.id == widget.cfg.engine.model
                                  ? c.grass
                                  : c.line,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                m.id,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: c.text,
                                  fontFamily: 'monospace',
                                ),
                              ),
                              if (m.priceLabel.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Text(
                                  m.priceLabel,
                                  style: TextStyle(fontSize: 10, color: c.muted),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                if (_remoteModels.length > 40)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '（只显示最新 40 个，共 ${_remoteModels.length} 个；'
                      '价格为 ¥/百万 token 参考值，仅用于比较量级）',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _kvRow(McColors c, String k, String v) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 62,
              child: Text(
                k,
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ),
            Expanded(
              child: Text(
                v,
                style: TextStyle(
                  fontSize: 11,
                  color: c.text,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
      );


  /// 生成历史：横向缩略图，点选即回溯；「微调配色」走本地重绘不扣费。
  Widget _buildHistory(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.history, size: 14, color: c.muted),
            const SizedBox(width: 6),
            Text(
              '生成历史（${_history.length} 次）',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
            const Spacer(),
            TextButton.icon(
              key: const Key('skin_ai_3d'),
              onPressed: _busy || _skinPng == null ? null : _open3d,
              icon: const Icon(Icons.view_in_ar_outlined, size: 14),
              label: const Text('3D 预览'),
            ),
            TextButton.icon(
              key: const Key('skin_ai_tune'),
              onPressed: _busy || _historyIndex < 0
                  ? null
                  : () => _showTuneDialog(c),
              icon: const Icon(Icons.palette_outlined, size: 14),
              label: const Text('微调配色'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 72,
          child: ListView.builder(
            key: const Key('skin_ai_history'),
            scrollDirection: Axis.horizontal,
            itemCount: _history.length,
            itemBuilder: (context, i) {
              final r = _history[i];
              final selected = i == _historyIndex;
              return GestureDetector(
                key: Key('skin_ai_history_$i'),
                onTap: _busy ? null : () => _applyResult(i),
                child: Container(
                  width: 64,
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: c.card2,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: selected ? c.grass : c.line2,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: Image.memory(
                      r.png,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.none,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '点缩略图可回溯任意一次结果；换一批与微调都会追加新记录，不覆盖旧图。',
          style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  /// 配色微调弹窗：列出当前配方全部色键，改 hex 后本地重绘。
  Future<void> _showTuneDialog(McColors c) async {
    final result = _history[_historyIndex];
    final palette = Map<String, String>.from(result.recipe.palette);
    final controllers = <String, TextEditingController>{
      for (final entry in palette.entries)
        entry.key: TextEditingController(text: entry.value),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('微调配色（本地重绘，不扣费）'),
        content: SizedBox(
          width: 420,
          height: 420,
          child: ListView(
            children: [
              Text(
                '当前配方：${result.recipe.name}。改颜色后点保存立即重绘，'
                '原结果保留在历史里。',
                style: TextStyle(fontSize: 12, color: c.muted, height: 1.4),
              ),
              const SizedBox(height: 10),
              for (final entry in palette.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          entry.key,
                          style: TextStyle(fontSize: 12, color: c.text),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: controllers[entry.key],
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('skin_ai_tune_save'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('保存并重绘'),
          ),
        ],
      ),
    );
    for (final ctrl in controllers.values) {
      ctrl.dispose();
    }
    if (ok != true || !mounted) return;
    final overrides = <String, String>{};
    for (final entry in controllers.entries) {
      final v = entry.value.text.trim();
      if (v.isNotEmpty && v != palette[entry.key]) overrides[entry.key] = v;
    }
    if (overrides.isEmpty) return;
    await _tunePalette(overrides);
  }

  /// 与皮肤库大图预览（showSkinPreviewDialog）共用同一套 SkinFigure 渲染，
  /// 正反面 UV、slim/classic 体型、缩放与背景都完全一致。
  Widget _buildPreview(McColors c) {
    final model = _gender == CharacterGender.female
        ? SkinModel.slim
        : SkinModel.classic;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '${model.label} · 正面 / 背面',
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
              const SizedBox(width: 10),
              // 平面图看不出帽子顶面和外套悬空，3D 才能判断质感对不对。
              OutlinedButton.icon(
                key: const Key('skin_craft_3d'),
                onPressed: _busy || _skinPng == null ? null : _open3d,
                icon: const Icon(Icons.view_in_ar_outlined, size: 15),
                label: const Text('3D 预览'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 30),
                  textStyle: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SkinFigure(
                key: const Key('skin_craft_figure_front'),
                bytes: _skinPng,
                cacheKey: _skinCacheKey,
                model: model,
                showOuter: true,
                width: 96,
                height: 192,
              ),
              const SizedBox(width: 24),
              SkinFigure(
                key: const Key('skin_craft_figure_back'),
                bytes: _skinPng,
                cacheKey: _skinCacheKey,
                model: model,
                back: true,
                showOuter: true,
                width: 96,
                height: 192,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '原始贴图（64×64 展开图）',
            style: TextStyle(fontSize: 12, color: c.muted),
          ),
          const SizedBox(height: 6),
          Container(
            width: 128,
            height: 128,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2),
            ),
            clipBehavior: Clip.antiAlias,
            child: _skinPng == null
                ? Icon(Icons.grid_on, size: 28, color: c.muted)
                : Image.memory(
                    _skinPng!,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.none,
                  ),
          ),
          if (_capePng != null) ...[
            const SizedBox(height: 12),
            Text(
              '披风贴图（64×32 · 进游戏自动穿戴）',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 6),
            Container(
              width: 160,
              height: 80,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.memory(
                _capePng!,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.none,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            '预览为本地渲染，进游戏后光照与模型细节略有差异。',
            style: TextStyle(fontSize: 11, color: c.muted),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 16, color: c.grass),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.text),
          ),
        ],
      );
}
