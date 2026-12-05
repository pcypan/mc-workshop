/// 皮肤生成器：用提示词直接生成 64×64 皮肤，或把本地图片做成皮肤。
///
/// 两条来源：
/// - AI 生成（推荐）：输入英文提示词 + 选择角色性别 → 出图 → 自动转皮肤贴图。
/// - 图片制作（全程离线）：选本地图片 → 三种处理方式 → 64×64 皮肤贴图。
///
/// 两条路最后都走 craftSkinFromImage + 皮肤库导入，保存逻辑完全共用。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_config.dart';
import '../core/api_key_store.dart';
import '../core/image_api.dart';
import '../core/prompt_expander.dart';
import '../core/recipe_generator.dart';
import '../core/skin_recipe.dart';
import '../core/skin_prompt.dart';
import '../launcher/pixel_skin_painter.dart';
import '../launcher/skin_craft_service.dart';
import '../launcher/skin_gen_skill.dart';
import '../launcher/skin_service.dart';
import 'skin_preview.dart';
import 'skin_tutorial.dart';
import 'theme.dart';

enum _Source { image, ai }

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

  // AI 配置临时态（点保存配置才写回 cfg + 凭据库）
  late String _provider;
  late TextEditingController _baseCtrl;
  late TextEditingController _t2iCtrl;
  late TextEditingController _keyCtrl;
  late String _expandModel;
  bool _showKey = false;

  @override
  void initState() {
    super.initState();
    _provider = widget.cfg.imageApiProvider.isEmpty
        ? 'siliconflow'
        : widget.cfg.imageApiProvider;
    _baseCtrl = TextEditingController(text: widget.cfg.imageApiBaseUrl);
    final savedT2i = widget.cfg.imageApiT2iModel.trim();
    _t2iCtrl = TextEditingController(
      text: savedT2i.isEmpty ? defaultT2iModelFor(_provider) : savedT2i,
    );
    _keyCtrl = TextEditingController(text: widget.cfg.imageApiKey);
    final savedExpand = widget.cfg.imageApiExpandModel.trim();
    if (savedExpand.isEmpty) {
      _expandModel = defaultExpandModelFor(_provider);
    } else {
      // 老配置可能存了跨供应商的模型 id（下拉混排时代的产物）。现在模型列表
      // 按供应商过滤，必须把供应商与接口地址一起切到模型所属那家，否则会出现
      // 「模型是 A 家、地址是 B 家」必然请求失败的错配。
      final owner = providerForExpandModel(savedExpand);
      if (owner != null && owner != _provider) {
        _provider = owner;
        final ownerPreset = imagePresetById(owner);
        if (ownerPreset != null) _baseCtrl.text = ownerPreset.baseUrl;
        _t2iCtrl.text = defaultT2iModelFor(owner);
      }
      _expandModel = savedExpand;
    }
  }

  @override
  void dispose() {
    _progressTimer?.cancel();
    _nameCtrl.dispose();
    _promptCtrl.dispose();
    _baseCtrl.dispose();
    _t2iCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  /// Key / 接口地址留空时继承翻译（engine）那套配置，用户只需填一次。
  /// 皮肤页单独填过的值优先。模型字段仍各自独立。
  ({String baseUrl, String apiKey}) get _connection {
    final preset = imagePresetById(_provider);
    final resolved = AppConfig.resolveApiConnection(
      ownBaseUrl: _baseCtrl.text,
      ownApiKey: _keyCtrl.text,
      sharedBaseUrl: widget.cfg.engine.baseUrl,
      sharedApiKey: widget.cfg.engine.apiKey,
    );
    // 地址回退链：皮肤输入 → 翻译地址 → 当前供应商预设地址。
    final base = resolved.baseUrl.isNotEmpty
        ? resolved.baseUrl
        : (preset?.baseUrl ?? '');
    return (baseUrl: base, apiKey: resolved.apiKey);
  }

  ImageApiConfig get _aiConfig {
    final preset = imagePresetById(_provider);
    final conn = _connection;
    final t2i = _t2iCtrl.text.trim().isEmpty
        ? (preset?.t2iModel ?? '')
        : _t2iCtrl.text.trim();
    return ImageApiConfig(
      provider: _provider,
      baseUrl: conn.baseUrl,
      t2iModel: t2i,
      i2iModel: preset?.i2iModel ?? '',
      apiKey: conn.apiKey,
    );
  }

  /// 当前 Key / 地址是否来自翻译配置（用于 UI 提示）。
  bool get _keyInherited => _keyCtrl.text.trim().isEmpty;
  bool get _baseInherited => _baseCtrl.text.trim().isEmpty;

  ImageApiPreset? get _preset => imagePresetById(_provider);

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
      final png = await craftSkinFromImage(bytes, mode ?? _mode);
      await _applySkinPng(png);
      if (manageBusy) setState(() => _status = '转换完成：64×64 皮肤贴图');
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

  Future<void> _generateAi() async {
    final cfg = _aiConfig;
    if (!cfg.configured) {
      widget.onWarn('请先填写 API Key 和接口地址（下方「API 设置」）。');
      return;
    }
    final input = _promptCtrl.text.trim();
    if (input.isEmpty) {
      widget.onWarn('请先输入角色名或提示词，例如：迪迦奥特曼。');
      return;
    }

    final slim = _gender == CharacterGender.female;
    setState(() {
      _busy = true;
      _status = '';
      _expandedPrompt = '';
      _aiImage = null;
      _skinPng = null;
      _capePng = null;
      _skinCacheKey = null;
    });

    // 配方实际消费的文本：先扩写再出配方，降级时也复用，避免二次扩写/收费。
    var sourceText = input;

    try {
      // === 主流程：文本模型出 JSON 配方 → 本地按 UV 精确画皮肤 ===
      // 复刻豆包 make_tiga_skin.py：不调用生图模型，按 UV 坐标填色块，
      // 彻底避免「概念图拆到 64×64 上糊成一团」的问题。
      _beginProgress('内置技能 ${SkinGenSkill.name} ${SkinGenSkill.version} 正在设计像素皮肤…');
      _advanceProgress(0.1, '${SkinGenSkill.phases[1].label}：规划角色配色与零件…');
      // 主流程必须用扩写后的英文外观描述：原始短输入（如「红发女骑士」）
      // 信息量太少，模型会套用默认英雄配色，画出来跟提示词对不上。
      // 已有本地标准配方的角色（如「超人」）跳过扩写，保持标准造型且省一次调用。
      if (_autoExpand &&
          canonicalRecipeFor(input) == null &&
          shouldExpandPrompt(sourceText)) {
        _advanceProgress(0.16, '${SkinGenSkill.phases[0].label}…');
        try {
          final expanded = await PromptExpander().expand(
            PromptExpandConfig.fromImageApi(cfg, modelOverride: _expandModel),
            sourceText,
            slim: slim,
          );
          sourceText = expanded;
          if (mounted) setState(() => _expandedPrompt = expanded);
          widget.onLog('角色描述已扩写：$expanded');
        } catch (e) {
          // 扩写失败不再直接降级文生图：原输入往往足以让配方模型工作。
          widget.onWarn('扩写失败，改用原提示词直接生成配方：$e');
          sourceText = input;
        }
      }
      _lastPrompt = sourceText;
      final recipe = await generateRecipe(
        cfg,
        sourceText,
        model: _expandModel,
        slim: slim,
      );
      if (!mounted) return;
      await _finishRecipe(recipe, slim, label: '生成');
    } on RecipeGenException catch (e) {
      // 配方失败先用原输入重试一次：扩写后的文本可能丢了否定词或过于冗长。
      // 仍失败才降级回旧文生图流程，不让用户卡住。
      if (_lastPrompt.isNotEmpty && _lastPrompt != _promptCtrl.text.trim()) {
        widget.onWarn('配方生成失败（${e.message}），用原输入重试一次…');
        _advanceProgress(0.12, '配方失败，原输入重试…');
        try {
          final retried = await generateRecipe(
            cfg,
            _promptCtrl.text.trim(),
            model: _expandModel,
            slim: _gender == CharacterGender.female,
          );
          if (!mounted) return;
          _lastPrompt = _promptCtrl.text.trim();
          await _finishRecipe(retried, _gender == CharacterGender.female, label: '生成');
          return;
        } catch (e2) {
          widget.onWarn('原输入重试仍失败（$e2），改用图像模型出图。');
        }
      } else {
        widget.onWarn('配方生成失败（${e.message}），已改用图像模型出图。');
      }
      _advanceProgress(0.12, '配方失败，改用图像模型…');
      await _generateFallbackImage(cfg, sourceText, slim, needExpand: false);
    } catch (e) {
      _clearProgress();
      widget.onWarn('皮肤生成失败：$e');
      setState(() => _status = '生成失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 兜底：旧文生图 + figure 拆件流程（配方接口不可用时使用）。
  Future<void> _generateFallbackImage(
    ImageApiConfig cfg,
    String input,
    bool slim, {
    required bool needExpand,
  }) async {
    const skill = SkinGenSkill();
    var sourceText = input;
    if (needExpand && shouldExpandPrompt(sourceText)) {
      try {
        final expanded = await PromptExpander().expand(
          PromptExpandConfig.fromImageApi(cfg, modelOverride: _expandModel),
          sourceText,
          slim: slim,
        );
        sourceText = expanded;
        if (mounted) setState(() => _expandedPrompt = expanded);
        widget.onLog('角色描述已扩写：$expanded');
      } catch (e) {
        widget.onWarn('扩写失败，已用原提示词继续生成：$e');
      }
    }
    final plan = skill.plan(sourceText, _gender);
    try {
      _advanceProgress(0.3, '等待图像服务出图（通常 10–60 秒）…');
      final bytes = await ImageApiClient().textToImage(
        cfg,
        plan.prompt,
        negativePrompt: plan.negativePrompt,
      );
      _advanceProgress(0.75, '出图成功，正在转换为皮肤贴图…');
      if (!mounted) return;
      setState(() => _aiImage = bytes);
      await _craftFrom(bytes, manageBusy: false, mode: plan.mode);
      if (_skinPng == null) {
        _clearProgress();
        return;
      }
      _advanceProgress(1, '生成完成 · ${_gender.label}性 ${slim ? 'Alex' : 'Steve'} 模型');
      widget.onLog('图像模型兜底生成完成。');
    } on ImageApiException catch (e) {
      _clearProgress();
      widget.onWarn('AI 生成失败：${e.message}');
      if (mounted) setState(() => _status = '生成失败：${e.message}');
    } catch (e) {
      _clearProgress();
      widget.onWarn('AI 生成失败：$e');
      if (mounted) setState(() => _status = '生成失败：$e');
    }
  }

  Future<void> _saveAiConfig() async {
    widget.cfg
      ..imageApiProvider = _provider
      ..imageApiBaseUrl = _baseCtrl.text.trim()
      ..imageApiT2iModel = _t2iCtrl.text.trim()
      ..imageApiKey = _keyCtrl.text.trim()
      ..imageApiExpandModel = _expandModel.trim();
    final ok = await saveApiKeys(widget.cfg);
    if (!ok) {
      widget.onWarn('API Key 未能安全保存，请重试；配置未写入。');
      return;
    }
    widget.cfg.saveConfig();
    setState(() => _status = 'API 设置已保存（Key 存系统凭据库，不写配置文件）。');
    widget.onLog('皮肤生成器 API 设置已保存：$_provider');
  }

  String get provider => _preset?.label ?? _provider;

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
    final cfg = _aiConfig;
    if (!cfg.configured) {
      widget.onWarn('请先填写 API Key 和接口地址（下方「API 设置」）。');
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
      final recipe = await generateRecipe(
        cfg,
        prompt,
        model: _expandModel,
        slim: slim,
      );
      if (!mounted) return;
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
                      'AI 生成直接产出 64×64 皮肤贴图；图片制作全程离线。'
                      '生成时选的角色性别决定皮肤模型：男 Steve（classic）、女 Alex（slim）。',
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
                  child: _sourceTab(c, _Source.ai, Icons.auto_awesome_outlined, 'AI 生成'),
                ),
                Expanded(
                  child: _sourceTab(c, _Source.image, Icons.image_outlined, '图片制作'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          if (_source == _Source.ai) ...[
            _buildAiSource(c),
          ] else ...[
            _buildImageSource(c),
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

  Widget _buildApiSettings(McColors c) {
    return ExpansionTile(
      key: const Key('skin_ai_settings'),
      initiallyExpanded: !_aiConfig.configured,
      leading: Icon(Icons.settings_outlined, size: 18, color: c.grass),
      title: Text(
        'API 设置 · $provider',
        style: TextStyle(fontSize: 13, color: c.text),
      ),
      subtitle: Text(
        _aiConfig.configured ? '已配置' : '未配置，需填写后才能生成',
        style: TextStyle(fontSize: 11, color: _aiConfig.configured ? c.grass : c.gold),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '供应商',
                style: TextStyle(fontSize: 12, color: c.text2),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final p in kImageApiPresets)
                    ChoiceChip(
                      label: Text(p.label.split('（').first),
                      selected: _provider == p.id,
                      onSelected: _busy
                          ? null
                          : (_) {
                              setState(() {
                                _provider = p.id;
                                _baseCtrl.text = p.baseUrl;
                                _t2iCtrl.text = defaultT2iModelFor(p.id);
                                // 模型列表按供应商过滤，切供应商必须同步切到
                                // 该家默认扩写模型，避免旧模型 id 留在别家列表里。
                                _expandModel = defaultExpandModelFor(p.id);
                              });
                            },
                    ),
                ],
              ),
              if (_preset?.note.isNotEmpty ?? false) ...[
                const SizedBox(height: 8),
                Text(
                  _preset!.note,
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
              ],
              const SizedBox(height: 12),
              // 与翻译 API 共用连接配置的说明 + 一键继承入口。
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
                          '与翻译共用 API',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '下面 Key 和接口地址留空即自动使用「翻译」里的配置，只需填一次；'
                      '单独填写则只用于皮肤生成。模型各自独立。',
                      style: TextStyle(
                        fontSize: 11,
                        color: c.muted,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '当前生效：Key ${_keyInherited ? "来自翻译" : "皮肤独立"} · '
                            '地址 ${_baseInherited ? "来自翻译/预设" : "皮肤独立"}',
                            style: TextStyle(fontSize: 11, color: c.text2),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                  _keyCtrl.clear();
                                  _baseCtrl.clear();
                                }),
                          icon: const Icon(Icons.link_off_rounded, size: 15),
                          label: const Text('共用翻译配置'),
                          style: TextButton.styleFrom(
                            foregroundColor: c.grass,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _keyCtrl,
                obscureText: !_showKey,
                onChanged: (_) => setState(() {}), // 刷新「当前生效来源」提示。
                decoration: InputDecoration(
                  labelText: 'API Key（留空 = 用翻译的）',
                  hintText: widget.cfg.engine.apiKey.trim().isNotEmpty
                      ? '已继承翻译配置，留空即可'
                      : 'sk-...',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showKey ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _showKey = !_showKey),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _baseCtrl,
                onChanged: (_) => setState(() {}), // 刷新「当前生效来源」提示。
                decoration: InputDecoration(
                  labelText: '接口地址（留空 = 用翻译的/预设）',
                  hintText: widget.cfg.engine.baseUrl.trim().isNotEmpty
                      ? widget.cfg.engine.baseUrl
                      : 'https://api.deepseek.com/v1',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '生成方式：文本模型设计皮肤 → 本地按 UV 精确绘制',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '主流程不调用生图模型：文本模型输出配色/零件配方后，本地画成硬边像素皮肤。'
                '只有配方接口失败时才用下面的备用生图模型兜底。'
                '扩写模型列表只显示上方所选供应商自家的模型（按参考价从低到高，⭐ 为性价比首选），'
                '切换供应商会自动换成本家的接口地址和默认模型，不会混进别家的模型。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 12),
              Text(
                '扩写提示词模型（文本 · 按价格低→高，⭐ 性价比首选）',
                style: TextStyle(fontSize: 12, color: c.text2),
              ),
              const SizedBox(height: 6),
              _buildExpandModelSelector(c),
              const SizedBox(height: 6),
              Text(
                isWeakExpandModel(_expandModel)
                    ? '当前是旧版小模型：不认识「迪迦奥特曼」这类角色名，配色容易画错。建议换成推荐项。'
                    : '强模型认得知名角色并保留标志性配色；一次生成只占很少文本额度。',
                style: TextStyle(
                  fontSize: 11,
                  color: isWeakExpandModel(_expandModel) ? c.gold : c.muted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 14),
              Divider(color: c.line2, height: 1),
              const SizedBox(height: 12),
              Text(
                '备用生图模型（仅配方失败时兜底，一般不用改）',
                style: TextStyle(fontSize: 12, color: c.text2),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _t2iCtrl,
                decoration: const InputDecoration(
                  labelText: '生图模型（可留空用预设）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 6),
              _buildT2iModelSelector(c),
              const SizedBox(height: 10),
              Text(
                'Key 存系统凭据管理器，不写 config.json；主流程消耗的是文本额度，'
                '只有兜底生图才会消耗图像额度。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('skin_ai_save_config'),
                onPressed: _busy ? null : _saveAiConfig,
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('保存 API 设置'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 备用生图模型下拉列表：只在文本配方接口失败时兜底，可自定义。
  Widget _buildT2iModelSelector(McColors c) {
    final options = <T2iModelOption>[
      ...(kT2iModelOptions[_provider] ?? const <T2iModelOption>[]),
    ];
    final typed = _t2iCtrl.text.trim();
    if (typed.isNotEmpty && !options.any((o) => o.model == typed)) {
      options.add(T2iModelOption(typed, '自定义：$typed', '使用上面填写的模型名'));
    }
    if (options.isEmpty) {
      options.add(
        T2iModelOption(
          defaultT2iModelFor(_provider),
          '默认（${defaultT2iModelFor(_provider)}）',
          '当前供应商未配置推荐列表，使用默认模型',
        ),
      );
    }
    final selected = options.any((o) => o.model == typed)
        ? typed
        : options.first.model;
    return Container(
      key: const Key('skin_ai_t2i_model'),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(4),
      ),
      child: DropdownButton<String>(
        key: ValueKey('t2i_$selected'),
        value: selected,
        isExpanded: true,
        underline: const SizedBox.shrink(),
        style: TextStyle(fontSize: 12, color: c.text),
        dropdownColor: c.card,
        items: [
          for (final o in options)
            DropdownMenuItem<String>(
              value: o.model,
              child: Tooltip(
                message: o.note,
                child: Text(
                  o.label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.text),
                ),
              ),
            ),
        ],
        onChanged: _busy
            ? null
            : (v) {
                if (v == null) return;
                setState(() => _t2iCtrl.text = v);
              },
      ),
    );
  }

  /// 扩写提示词模型下拉：只列当前供应商自家的在售文本模型，按参考价低→高排序，
  /// ⭐ 标出该家性价比首选。不同家的模型不会混排，避免选到别家模型却用本家 Key。
  Widget _buildExpandModelSelector(McColors c) {
    final options = <ExpandModelOption>[...expandModelOptionsForUi(_provider)];
    // 用户填了列表外的模型名时，补一个临时项，避免下拉显示空白。
    if (_expandModel.trim().isNotEmpty &&
        !options.any((o) => o.model == _expandModel.trim())) {
      options.add(
        ExpandModelOption(
          _expandModel.trim(),
          '自定义：${_expandModel.trim()}',
          '使用上面填写的兼容 chat 接口模型名',
        ),
      );
    }
    final selected = options.any((o) => o.model == _expandModel)
        ? _expandModel
        : options.first.model;
    return Container(
      key: const Key('skin_ai_expand_model'),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(4),
      ),
      child: DropdownButton<String>(
        key: ValueKey(selected),
        value: selected,
        isExpanded: true,
        underline: const SizedBox.shrink(),
        style: TextStyle(fontSize: 12, color: c.text),
        dropdownColor: c.card,
        items: [
          for (final o in options)
            DropdownMenuItem<String>(
              value: o.model,
              child: Tooltip(
                message: o.valuePick
                    ? '⭐ 性价比首选 · ${o.note}\n参考价 ${o.priceLabel} / 百万 token（输入/输出）'
                    : '${o.note}\n参考价 ${o.priceLabel} / 百万 token（输入/输出）',
                child: Row(
                  children: [
                    if (o.valuePick) ...[
                      Icon(Icons.star_rounded, size: 14, color: c.gold),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        o.label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: o.valuePick ? c.gold : c.text,
                          fontWeight:
                              o.valuePick ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (o.priceLabel.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Text(
                          o.priceLabel,
                          style: TextStyle(fontSize: 10, color: c.muted),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
        onChanged: _busy
            ? null
            : (v) {
                if (v == null) return;
                setState(() => _expandModel = v);
              },
      ),
    );
  }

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
          Text(
            '${model.label} · 正面 / 背面',
            style: TextStyle(fontSize: 12, color: c.muted),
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
