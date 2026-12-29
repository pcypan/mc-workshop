/// 皮肤生成器：用提示词设计 64×64 皮肤，或编辑现成皮肤换色，或手动逐格画。
///
/// 三条来源（2026-12-11：「图片制作」入口已替换为「皮肤编辑」——把皮肤库/
/// 文件夹里的现成 PNG 加载进来智能换色，不再做「普通照片转贴图」）：
/// - AI 设计（推荐）：输入描述**或传一张参考图** + 选角色性别 → 文本模型出
///   JSON 配方 → **本机按 UV 逐像素绘制**。全程不生成图片，失败直接报错不降级。
///   参考图走「多模态模型看图 → 分层描述 + 分区色 → 配方模型出配方」，
///   两个模型各干一件事（单模型直出配方实测 93.9 秒且配色退化，见
///   AppConfig.skinVisionModel 的注释）。
/// - 皮肤编辑：加载现成皮肤 → 智能换色（同色系含阴影一起换）→ 改色结果。
/// - 手动绘制：逐格编辑，改 AI 设计稿里个别笔触。
///
/// 三条路的保存逻辑共用（写皮肤库 + 同步到实例）：都先落到 [_skinPng]，
/// 再由「保存并启用」统一 `importBytes` + `setCurrent`。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';

import '../core/app_config.dart';
import '../core/api_presets.dart';
import '../core/diagnostics/skin_gen_diagnostics.dart';
import '../core/direct_skin_catalog.dart';
import '../core/direct_skin_engine.dart';
import '../core/direct_skin_spec.dart';
import '../core/direct_spec_writer.dart';
import '../core/prompt_expander.dart';
import '../core/recipe_generator.dart';
import '../core/image_api.dart' show ImageApiConfig;
import '../core/skin_image_channel.dart';
import '../core/skin_reference.dart';
import '../core/skin_batch.dart';
import '../core/skin_aesthetics.dart';
import '../core/skin_recipe.dart';
import '../core/vision_chat.dart';
import '../launcher/pixel_skin_painter.dart';
import '../launcher/skin_look_review.dart';
import '../launcher/skin_review.dart';
import '../core/skin_family.dart';
import '../launcher/skin_import.dart';
import '../launcher/skin_turnaround.dart';
import 'draggable_app_bar.dart';
import 'manual_skin_painter_page.dart';
import 'skin_editor_page.dart';
import 'skin_craft_stage.dart';
import '../launcher/skin_preview_page.dart';
import '../launcher/skin_gen_skill.dart';
import '../launcher/skin_service.dart';
import 'skin_preview.dart';
import 'skin_tutorial.dart';
import 'theme.dart';
import 'wheel_scroll.dart';

enum _Source { image, ai, manual }

/// 从启动页皮肤舞台直接进入某一条创作路径；默认仍为原「皮肤编辑」入口。
enum SkinCraftStartMode { ai, edit, manual }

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
    this.lockTone = false,
    this.review,
    this.repaired = false,
  });

  final SkinRecipe recipe;
  final Uint8List png;
  final Uint8List? capePng;
  final String prompt; // 实际送给配方模型的文本（扩写后或原输入）
  final CharacterGender gender;
  final String label; // '生成' / '重试' / '微调'

  /// 成图审查结论（null = 没审）。
  final SkinReviewReport? review;

  /// 这一张是否走过定向回炉。
  final bool repaired;
  /// 这张图是否关掉了明暗哈希配额（参考图出的图 = true）。微调重绘要沿用它，
  /// 否则改一个颜色会把整张图的明暗重新洗一遍。
  final bool lockTone;

  DateTime get at => _at;
  final DateTime _at = DateTime.now();
}

/// AI 直绘的一张候选。只存已经编码好的 PNG（预览/3D/入库都要 PNG 字节），
/// 不存 IR —— 同一份 IR 换色板就能重算，没必要在内存里留两套表示。
class _DirectCard {
  _DirectCard({
    required this.entry,
    required this.paletteLabel,
    required this.png,
    required this.capePng,
  });

  final DirectSkinEntry entry;
  final String paletteLabel;
  final Uint8List png;
  final Uint8List? capePng;

  String get title => '${entry.display} · $paletteLabel';
}

class SkinCraftPage extends StatefulWidget {
  const SkinCraftPage({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onSaved,
    this.startMode = SkinCraftStartMode.edit,
    this.autoOpenEditor = false,
    this.onOpenAccount,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final SkinCraftStartMode startMode;
  final bool autoOpenEditor;

  /// 从皮肤编辑器顶部「账户」页签跳转时回调（由主壳层切到账户页）。
  final VoidCallback? onOpenAccount;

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

  _Source _source = _Source.image; // 默认「皮肤编辑」入口（原图片制作位）

  @override
  void initState() {
    super.initState();
    _source = switch (widget.startMode) {
      SkinCraftStartMode.ai => _Source.ai,
      SkinCraftStartMode.edit => _Source.image,
      SkinCraftStartMode.manual => _Source.manual,
    };
    if (widget.autoOpenEditor && widget.startMode == SkinCraftStartMode.edit) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final applied = await _openSkinEditor();
        if (mounted && !applied) Navigator.of(context).maybePop();
      });
    }
  }
  Uint8List? _aiImage; // 废弃：图片制作时代的字段，保留避免大范围改动
  Uint8List? _skinPng; // 最终 64×64 皮肤贴图（三条来源统一落到这张）
  Uint8List? _capePng; // 可选 64×32 披风贴图
  String? _skinCacheKey; // 每次生成换新 key，确保 SkinFigure 刷新缓存
  CharacterGender _gender = CharacterGender.male;
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _promptCtrl = TextEditingController();
  final GlobalKey<SkinCraftStageState> _craftStageKey =
      GlobalKey<SkinCraftStageState>();
  bool _busy = false;
  String _status = '';

  // ===== AI 直绘（本机逐像素，不联网、不调模型）=====
  //
  // 和渲染器是两条并列路线：渲染器吃 SkinRecipe 现算像素，直绘吃 ops IR。
  // 产物归一：都落成 _skinPng/_capePng，后面的预览、3D、入库完全共用。
  // 直绘不进 _history —— 历史是"配方可重绘"的语义，直绘要靠 IR 重绘，
  // 混进去会让微调按钮对一个没有配方的产物按配方重画。
  List<_DirectCard> _directCards = const [];
  int _directIndex = -1;
  bool _directBusy = false;

  // 生成历史：每次成功生成/重试/微调都留一份，可回溯、可切换、可再次微调。
  final List<_CraftResult> _history = <_CraftResult>[];
  int _historyIndex = -1;
  String _lastPrompt = ''; // 最近一次实际送模型的文本，重试时复用（不再扩写扣费）
  /// 上一次生成是否走的参考图路线。「换一批」要沿用同一条路线：
  /// 否则图出的配方会被 canonical 预设或明暗配额悄悄改掉。
  bool _lastWasReference = false;

  // AI 自动扩写：短输入/中文角色名先让文本模型补成完整英文角色形象。
  bool _autoExpand = true;
  String _expandedPrompt = ''; // 最近一次扩写结果（展示 + 让用户微调）

  // ===== 参考图（可选）=====
  //
  // 有图时整条链路换一种走法：图 → 视觉模型看懂 → 描述 + 分区色 → 配方。
  // 与文字路线有三处必须不同的地方，都写在这里免得后人踩回去：
  // 1) 跳过扩写：图已经把「长什么样」说清了，再让文本模型补写只会引入
  //    与图不一致的臆测（尤其角色名对不上时）；
  // 2) 跳过文生图取色：那一步是为「文字路线没见过角色」准备的，有真图时
  //    再画一张纯属多花一次钱、且画出来的色会盖掉原图；
  // 3) 关掉 canonical 预设 + 关掉明暗配额（lockTone）：图里的配色是事实，
  //    不能被「我们以为这个角色长什么样」和「随机哈希压暗」改掉。
  Uint8List? _refImage;
  String _refName = '';
  SkinReferenceAnalysis? _refAnalysis;
  bool _analyzingRef = false;

  /// 命中内置标准配方时，用户选「用内置」而不是「按图重设计」。
  /// 只在参考图卡片里显示，且只有当输入的角色名确实有内置配方时才出现。
  bool _refUsePreset = false;

  /// 参考图模式两个可调开关（只影响本次页面会话，不改生成器配方）：
  ///
  /// 1. [_refFullPrior]：命中内置配方且选了「按图重设计」时，把内置配方的
  ///    整份配色当作全量软先验交给配方模型（不只半身像的缺失部位）。
  ///    默认关——多数图看得清，全量先验反而可能把图上的颜色拉向标准造型。
  bool _refFullPrior = false;

  /// 2. [_refCapBatch]：带参考图时把「一次出几张」压到最多 2 张。
  ///    参考图路线的每张候选都带着较长的描述 + 分区色提示词，3 张并发
  ///    更贵也更容易撞限流；默认开，想凑满 3 张可关掉。
  bool _refCapBatch = true;

  /// 带参考图时「一次出几张」的实际张数（受 [_refCapBatch] 上限约束）。
  int get _refBatchCount =>
      (_refImage != null && _refCapBatch && _batchCount > 2) ? 2 : _batchCount;

  /// 视觉模型名输入框：留空 = 按接口地址自动推一个（见
  /// AppConfig.effectiveSkinVisionModel），所以这里不需要默认值。
  late final TextEditingController _visionModelCtrl =
      TextEditingController(text: widget.cfg.skinVisionModel);

  // 一次生成出几张候选：扩写只做一次，配方并发 N 次，结果全进历史任挑。
  // 上限 3：再多会瞬间吃掉 N 倍额度、且容易撞供应商限流（429）。
  int _batchCount = 3;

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
      widget.onWarn('请先在「设置 → 翻译服务」填好 API 地址与 Key。');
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

  /// 视觉模型名落盘。留空是合法操作：等于「按接口地址自动挑」。
  void _saveVisionModel() {
    widget.cfg.skinVisionModel = _visionModelCtrl.text.trim();
    widget.cfg.saveConfig();
    setState(() {});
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
    setState(() {
      _refAnalysis = null; // 换模型后旧结论不再可信
    });
    widget.onLog('视觉模型已切换为 $model');
    if (_refImage != null) await _analyzeReference();
  }

  /// 名字看起来像多模态模型（给「挑一个」列表用）。
  ///
  /// 判断逻辑放在 AppConfig 里，和视觉模型的第三档兜底（翻译模型本身就是
  /// 多模态时直接用）共用同一份规则，免得两处各写一套、越走越偏。
  static bool _looksLikeVisionModel(String id) =>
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
    setState(() {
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

    setState(() => _analyzingRef = true);
    widget.onLog('正在用 ${cfg.model} 识别参考图…');
    try {
      final analysis = await analyzeSkinReference(
        cfg,
        imageBytes: image,
        hintText: _promptCtrl.text.trim(),
      );
      if (!mounted) return null;
      setState(() => _refAnalysis = analysis);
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
      if (mounted) setState(() => _analyzingRef = false);
    }
  }

  void _clearReference() {
    if (_busy || _analyzingRef) return;
    setState(() {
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

  /// 仅测试：绕过系统选图框直接塞一张参考图（可选连带识别结果）。
  @visibleForTesting
  void debugSetReference(
    Uint8List bytes, {
    String name = 'ref.png',
    SkinReferenceAnalysis? analysis,
  }) {
    setState(() {
      _refImage = bytes;
      _refName = name;
      _refAnalysis = analysis;
    });
  }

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
    setState(() => _gender = result.model == SkinModel.slim
        ? CharacterGender.female
        : CharacterGender.male);
    await _applySkinPng(png,
        updateCape: true, capePng: result.capePng);
    if (mounted) {
      setState(() => _status = '皮肤编辑完成：已载入换色结果'
          '${result.capePng != null ? '（含披风）' : ''}');
    }
    return true;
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
            if (mounted) setState(() => _expandedPrompt = '');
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
            if (mounted) setState(() => _status = '参考图解析失败');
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
    setState(() {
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
      setState(() => _status = '本批全部失败，已保留上一次结果');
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
    setState(() {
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
    setState(() {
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

  /// 同族配色变体：拿当前选中的配方换一套色板重画 3 张，不调模型、不花钱。
  ///
  /// 只换色不换造型 —— 队伍 / 阵营 / 同一批怪物要的正是「一眼看出是一家」，
  /// 不是三个新角色。造型相关的哈希（外层覆盖率、发型、免帽子）按
  /// `skinNameSeed` 去掉变体后缀，保证同族的衣服件数完全一致。
  Future<void> _spawnFamily() async {
    if (_busy || _historyIndex < 0 || _historyIndex >= _history.length) return;
    final current = _history[_historyIndex];
    setState(() => _busy = true);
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
      setState(() {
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
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 反推配方：把当前这张 64×64 皮肤还原成可编辑的配方。
  ///
  /// 用途是「接手别人的皮肤」：以前只能进编辑器改像素，现在反推完就能调色板、
  /// 出同族、跟新角色对齐风格。还原度会明确报给用户——低于阈值时只当配色参考。
  Future<void> _importCurrentSkin() async {
    final png = _skinPng;
    if (_busy || png == null) return;
    setState(() => _busy = true);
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
      // 微调只是换色，配方来源没变：参考图出的那张要继续关掉明暗配额，
      // 否则"改个色"会顺带把整张图的明暗重新洗一遍，色改对了整体却变了。
      await _finishRecipe(tuned, slim, label: '微调', lockTone: current.lockTone);
    } catch (e) {
      widget.onWarn('微调失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applySkinPng(Uint8List png,
      {bool updateCape = false, Uint8List? capePng}) async {
    if (!mounted) return;
    setState(() {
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
      appBar: DraggableAppBar(
        title: Row(
          children: [
            TextButton.icon(
              key: const Key('skin_craft_back_library'),
              onPressed: () => Navigator.of(context).pop('library'),
              icon: const Icon(Icons.chevron_left_rounded, size: 18),
              label: const Text('返回皮肤库'),
              style: TextButton.styleFrom(
                foregroundColor: c.text2,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '角色与皮肤',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '皮肤工坊 · 创作并保存你的角色皮肤',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '制作教程',
            icon: const Icon(Icons.help_outline),
            onPressed: () => SkinCraftTutorial.show(context),
          ),
        ],
      ),
      body: LayoutBuilder(builder: (context, cons) {
        final scroll = ListView(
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
                      '用提示词生成皮肤，或编辑现成皮肤换色',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '输入一句描述即可让 AI 设计配色与零件，本机按 UV 逐格绘制；也可附参考图或载入现成皮肤换色。',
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
                  child: _sourceTab(c, _Source.image, Icons.swap_horiz, '皮肤编辑'),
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

          // 保存（两条路共用）：没有成品前不占地方，生成/载入后再出现。
          if (_skinPng != null) ...[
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
              onPressed: _busy ? null : _save,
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
        ],
      );
        final wide = cons.maxWidth >= 980;
        if (!wide) return scroll;
        return Container(
          color: c.page,
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 5,
                child: Container(
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: c.line2.withValues(alpha: 0.7)),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x0F2B547D),
                        blurRadius: 18,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Material(color: Colors.transparent, child: scroll),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(flex: 4, child: _buildCraftPreviewCard(c)),
            ],
          ),
        );
      }),
    );
  }

  Widget _buildCraftPreviewCard(McColors c) {
    final hasPreview = _skinPng != null;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF8FBFF), Color(0xFFEAF4FF), Color(0xFFD3E8FC)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white, width: 1.2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14355E8A),
            blurRadius: 22,
            offset: Offset(0, 10),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '生成预览 · 3D',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1F3850),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                hasPreview ? '拖动旋转 · 滚轮缩放' : '候选生成后在此展示',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF6B859E),
                ),
              ),
              const Spacer(),
              TextButton.icon(
                key: const Key('skin_craft_reset_view'),
                onPressed: hasPreview
                    ? () => _craftStageKey.currentState?.resetView()
                    : null,
                icon: const Icon(Icons.threed_rotation, size: 15),
                label: const Text('复位视角'),
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: const Color(0xFF2F5F96),
                  backgroundColor: Colors.white.withValues(alpha: 0.82),
                  disabledForegroundColor: const Color(0xFF8FB4DA),
                  textStyle: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: hasPreview
                ? SkinCraftStage(
                    key: _craftStageKey,
                    skinPng: _skinPng!,
                    capePng: _capePng,
                    slim: _gender == CharacterGender.female,
                    name: _nameCtrl.text.trim().isEmpty
                        ? '新皮肤'
                        : _nameCtrl.text.trim(),
                    revision:
                        '${_skinCacheKey ?? ''}_${_skinPng!.length}_${_skinPng!.hashCode}',
                  )
                : Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.auto_awesome_outlined,
                            size: 54,
                            color: const Color(0xFF8FB4DA).withValues(alpha: 0.8)),
                        const SizedBox(height: 14),
                        const Text(
                          '等待创作第一张皮肤',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF41698F),
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          '在左侧输入描述或选择参考图，\n生成候选后会在这里实时预览。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.6,
                            color: Color(0xFF6B859E),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
          if (!hasPreview) ...[
            const SizedBox(height: 8),
            const Center(
              child: Text(
                '生成或载入皮肤后，可拖动旋转、切换动作与 2D 正反面',
                style: TextStyle(fontSize: 11, color: Color(0xFF6B859E)),
              ),
            ),
          ],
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

  // ===== 皮肤编辑区 =====

  Widget _buildImageSource(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(c, Icons.swap_horiz, '皮肤编辑'),
          const SizedBox(height: 10),
          Text(
            '从皮肤库或文件夹载入现成皮肤，智能换色（同色系连阴影一起换），'
            '还能编辑披风、看实时 3D 预览。改完点「用这张」回来，'
            '在页面底部保存并启用。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const Key('skin_craft_edit_open'),
            onPressed: _busy ? null : _openSkinEditor,
            icon: const Icon(Icons.edit, size: 18),
            label: Text(_skinPng == null
                ? '打开皮肤编辑器（选皮肤库 / 文件夹里的 PNG）'
                : '打开皮肤编辑器（以当前皮肤为底图）'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          if (_skinPng != null) ...[
            const SizedBox(height: 12),
            Text(
              '当前已有皮肤${_capePng != null ? '（含披风）' : ''}；打开编辑器会以它为底图，'
              '不带走则直接打开空白选择。',
              style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
            ),
          ],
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
          initialCapePng: _capePng,
          initialModel: _gender.expectedModel,
          allowRecolorJump: true,
          onWarn: widget.onWarn,
        ),
      ),
    );
    if (result == null || !mounted) return;
    await _applySkinPng(result.png,
        updateCape: true, capePng: result.capePng);
    if (!mounted) return;
    setState(() => _status = '手动绘制完成'
        '${result.capePng != null ? '（含披风）' : ''}');
    // 「保存并去换色」：画完直接接皮肤编辑器，省得退回再找入口。
    if (result.openRecolor) await _openSkinEditor();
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

  // ===== AI 生成区：参考图 → 提示词 → 性别 → 生成 → 进度 → 预览 =====

  /// 参考图卡片：选图 / 显示识别结果 / 重识别 / 移除。
  ///
  /// 为什么把「识别结果」摊在界面上而不是藏着：配色对不对，用户一眼就能
  /// 判断；藏起来的话只能靠"生成完发现皮肤颜色不对"反推，代价是几十秒和
  /// 一次调用费。分区色小色块就是给人看这个的。
  Widget _buildReferenceCard(McColors c) {
    final image = _refImage;
    final analysis = _refAnalysis;
    return Container(
      key: const Key('skin_ai_reference'),
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: image == null ? c.line2 : c.grass.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.image_outlined, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Text(
                '参考图（可选）',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(width: 6),
              if (image != null)
                Text(
                  '按图配色 · 不套内置配方',
                  style: TextStyle(fontSize: 10.5, color: c.grass),
                ),
              const Spacer(),
              if (image == null)
                OutlinedButton.icon(
                  key: const Key('skin_ai_ref_pick'),
                  onPressed: _busy || _analyzingRef ? null : _pickReferenceImage,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 15),
                  label: const Text('选图'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                )
              else ...[
                TextButton(
                  key: const Key('skin_ai_ref_reanalyze'),
                  onPressed: _busy || _analyzingRef
                      ? null
                      : () => _analyzeReference(force: true),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                  child: const Text('重新识别'),
                ),
                IconButton(
                  key: const Key('skin_ai_ref_clear'),
                  onPressed: _busy || _analyzingRef ? null : _clearReference,
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: '移除参考图',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ],
            ],
          ),
          if (image != null && _canonicalHit) ...[
            const SizedBox(height: 8),
            _buildRefModeChoice(c),
          ],
          if (image == null) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '传角色立绘或剧照，识别分层外观与主色后按图配色。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.line2),
                  ),
                  clipBehavior: Clip.antiAlias,
                  // 缩略图只有 72×72，按展示尺寸解码：手机原图十几 MB 按原分辨率
                  // 解码会在每次重绘时吃掉几十 MB 内存并卡住界面。
                  child: Image.memory(
                    image,
                    fit: BoxFit.contain,
                    cacheWidth: 216,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _refName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: c.text),
                      ),
                      const SizedBox(height: 4),
                      if (_analyzingRef)
                        Row(
                          children: [
                            SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: c.grass,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '视觉模型正在看图…',
                              style: TextStyle(fontSize: 11, color: c.grass),
                            ),
                          ],
                        )
                      else if (analysis != null)
                        Text(
                          '识别为：${analysis.subject.trim().isEmpty ? '未命名角色' : analysis.subject}'
                          '${analysis.tags.isEmpty ? '' : ' · ${analysis.tags.take(4).join(' / ')}'}',
                          style: TextStyle(fontSize: 11, color: c.text2, height: 1.4),
                        )
                      else
                        Text(
                          '尚未识别（识别失败不影响点生成，届时会用文字描述）',
                          style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
                        ),
                      if (analysis != null && analysis.isPartialFrame) ...[
                        const SizedBox(height: 4),
                        Text(
                          '这张图只看到头部/上半身：下半身（裤子、靴子）配色由模型补全，'
                          '可能与原角色不符。',
                          style: TextStyle(fontSize: 10.5, color: c.gold, height: 1.4),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (analysis != null && analysis.colors.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final entry in analysis.colors.entries)
                    _refSwatch(
                      c,
                      SkinReferenceAnalysis.zoneLabels[entry.key] ?? entry.key,
                      entry.value,
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// 输入的角色名是否有内置标准配方 —— 有才需要「用内置 / 按图重设计」这个选择。
  bool get _canonicalHit => canonicalRecipeFor(_promptCtrl.text.trim()) != null;

  /// 二选一：按参考图重设计 / 用内置标准配方。
  ///
  /// 为什么必须给这个选择：内置配方是手工调过的（配色、外层档位、明暗都按
  /// 配额校准过），稳定但"不像照片"；按图重设计贴图但会继承照片的瑕疵。
  /// 这两个诉求是冲突的，只能让用户当场选，不能替他猜。
  Widget _buildRefModeChoice(McColors c) {
    final name = _promptCtrl.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '「$name」有内置标准配方，选一种走法：',
          style: TextStyle(fontSize: 11, color: c.text2, height: 1.4),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              key: const Key('skin_ai_ref_mode_design'),
              label: const Text('按参考图重设计'),
              selected: !_refUsePreset,
              onSelected: _busy
                  ? null
                  : (_) => setState(() => _refUsePreset = false),
            ),
            ChoiceChip(
              key: const Key('skin_ai_ref_mode_preset'),
              label: const Text('用内置标准配方'),
              selected: _refUsePreset,
              onSelected:
                  _busy ? null : (_) => setState(() => _refUsePreset = true),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          _refUsePreset
              ? '将直接使用内置配方，不看这张图、也不调视觉模型（最省、最稳）；'
                  '图和内置造型的差异会被忽略。'
              : '看这张图取配色与款式，输出会贴图但不与内置造型一致；'
                  '会多一次视觉模型调用。',
          style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
        ),
        if (!_refUsePreset) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  '把内置配色当作全量软先验',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                ),
              ),
              Switch(
                key: const Key('skin_ai_ref_full_prior'),
                value: _refFullPrior,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _refFullPrior = v),
              ),
            ],
          ),
          Text(
            '图上看清的颜色仍优先；只在图上看不清或被遮挡的部位向内置标准配色靠拢（默认关）。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
        ],
      ],
    );
  }

  /// 参考图识别到的一个分区色：小色块 + 中文字段名 + hex。
  Widget _refSwatch(McColors c, String label, String hex) {
    final color = _parseHexColor(hex) ?? c.muted;
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 3, 7, 3),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: c.line),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 10.5, color: c.text2)),
          const SizedBox(width: 4),
          Text(
            hex.toLowerCase(),
            style: TextStyle(
              fontSize: 10,
              color: c.muted,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }

  /// `#RRGGBB` / `RRGGBB` / `#AARRGGBB` → Color；认不出来返回 null。
  static Color? _parseHexColor(String hex) {
    var s = hex.trim().replaceAll('#', '');
    if (s.length == 6) s = 'FF$s';
    if (s.length != 8) return null;
    final v = int.tryParse(s, radix: 16);
    return v == null ? null : Color(v);
  }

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
    setState(() {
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
    setState(() {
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
  static String _describeSpec(DirectSpec s) {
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
    setState(() {
      _directIndex = i;
      _skinPng = card.png;
      _capePng = card.capePng;
      _skinCacheKey = 'skin_direct_${DateTime.now().microsecondsSinceEpoch}';
      _aiImage = null;
      _status = '直绘 · ${card.title}';
    });
    widget.onLog('已选用：${card.title}');
  }

  Widget _advancedSubLabel(McColors c, String text) => Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: c.text2,
        ),
      );

  Widget _aiPanel(
    McColors c, {
    Key? key,
    required IconData icon,
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: c.grass),
              const SizedBox(width: 7),
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }

  Widget _compactSwitch(
    McColors c, {
    required Key key,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(key: key, value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _buildAiAdvanced(McColors c) {
    return Material(
      color: c.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.line2),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('skin_ai_advanced'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          dense: true,
          leading: Icon(Icons.tune_rounded, size: 16, color: c.grass),
          title: Text(
            '高级选项',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          subtitle: Text(
            '出图复查、自动回炉、同族变体',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
          children: [
            _compactSwitch(
              c,
              key: const Key('skin_ai_look_review'),
              title: '出图后用视觉模型复查',
              subtitle: '检查脸型、背面和立体感；会多一次视觉调用',
              value: widget.cfg.skinLookReview,
              onChanged: _busy
                  ? null
                  : (v) {
                      widget.cfg.skinLookReview = v;
                      widget.cfg.saveConfig();
                      setState(() {});
                    },
            ),
            Divider(height: 1, color: c.line2),
            _compactSwitch(
              c,
              key: const Key('skin_ai_repair_round'),
              title: '不合格自动回炉一次',
              subtitle: '带着问题清单重生成一次；结果更好才替换',
              value: widget.cfg.skinRepairRound,
              onChanged: _busy
                  ? null
                  : (v) {
                      widget.cfg.skinRepairRound = v;
                      widget.cfg.saveConfig();
                      setState(() {});
                    },
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('skin_ai_family'),
                  onPressed: (_busy || _history.isEmpty) ? null : _spawnFamily,
                  icon: const Icon(Icons.groups_outlined, size: 16),
                  label: const Text('同族变体 ×3'),
                ),
                OutlinedButton.icon(
                  key: const Key('skin_ai_import'),
                  onPressed:
                      (_busy || _skinPng == null) ? null : _importCurrentSkin,
                  icon: const Icon(Icons.settings_backup_restore, size: 16),
                  label: const Text('反推配方'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _history.isEmpty
                  ? '先出一张，再按它的造型换色'
                  : '换色不花钱；反推会把当前图还原成可编辑配方',
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAiSkillTile(McColors c) {
    return Material(
      color: c.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.line2),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('skin_ai_skill'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          dense: true,
          leading: Icon(Icons.auto_awesome_outlined, size: 16, color: c.grass),
          title: Text(
            '内置技能 · ${SkinGenSkill.name} ${SkinGenSkill.version}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          subtitle: Text(
            '生成时自动调用：先定配色与零件，再按 UV 逐像素绘制',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
          children: [
            for (final section in SkinGenSkill.methodology) ...[
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 2),
                child: Text(
                  section.title,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: c.grass,
                  ),
                ),
              ),
              for (final point in section.points)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 2),
                  child: Text(
                    '· $point',
                    style: TextStyle(
                      fontSize: 11,
                      color: c.muted,
                      height: 1.4,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAiSource(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _aiPanel(
          c,
          key: const Key('skin_ai_panel_prompt'),
          icon: Icons.edit_outlined,
          title: '角色描述',
          subtitle: '写一句角色名或外观描述，也可附一张参考图',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('skin_ai_prompt'),
                controller: _promptCtrl,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: '例如：迪迦奥特曼、孙悟空、红发女骑士',
                  helperText: '写清角色名、主色和标志性细节即可',
                  helperMaxLines: 1,
                  border: OutlineInputBorder(),
                  isDense: true,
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
                      onChanged: _busy || _refImage != null
                          ? null
                          : (v) => setState(() => _autoExpand = v ?? true),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _refImage != null
                          ? '已有参考图，跳过自动扩写'
                          : '短描述自动扩写为完整角色设定',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.muted,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _buildReferenceCard(c),
              if (_expandedPrompt.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  key: const Key('skin_ai_expanded'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.card,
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
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.text,
                          height: 1.5,
                        ),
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
            ],
          ),
        ),
        const SizedBox(height: 12),
        _aiPanel(
          c,
          key: const Key('skin_ai_panel_options'),
          icon: Icons.tune_outlined,
          title: '生成设置',
          subtitle: '选择体型和一次生成的数量',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (ctx, box) {
                  final gender = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _advancedSubLabel(c, '角色性别'),
                      const SizedBox(height: 8),
                      _genderSelector(c),
                    ],
                  );
                  final batch = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _advancedSubLabel(c, '一次出几张'),
                      const SizedBox(height: 8),
                      _batchCountSelector(c),
                    ],
                  );
                  if (box.maxWidth >= 460) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: gender),
                        const SizedBox(width: 18),
                        Expanded(child: batch),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      gender,
                      const SizedBox(height: 14),
                      batch,
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              _buildAiAdvanced(c),
            ],
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('skin_ai_generate'),
          onPressed: _busy ? null : _generateAi,
          icon: Icon(
            _refImage != null ? Icons.image_search : Icons.auto_awesome,
            size: 18,
          ),
          label: Text(_busy
              ? '正在生成皮肤…'
              : _refImage != null && _refUsePreset && _canonicalHit
                  ? '用内置标准配方生成'
                  : _refImage != null
                      ? (_refBatchCount > 1
                          ? '按参考图生成 $_refBatchCount 张候选'
                          : '按参考图生成皮肤')
                      : (_batchCount > 1
                          ? '生成 $_batchCount 张候选皮肤'
                          : '生成皮肤')),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 46),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('skin_ai_regenerate'),
          onPressed: _busy || _lastPrompt.isEmpty ? null : _regenerate,
          icon: const Icon(Icons.refresh, size: 16),
          label: Text(_lastWasReference
              ? '换一批（复用参考图描述）'
              : '换一批（复用提示词）'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(double.infinity, 40),
          ),
        ),
        const SizedBox(height: 12),
        _buildDirectCard(c),
        const SizedBox(height: 12),
        _buildAiSkillTile(c),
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
        const SizedBox(height: 12),
        _buildApiSettings(c),
      ],
    );
  }

  /// 「AI 直绘」分支：和上面那个联网生成按钮并列的第二条路。
  ///
  /// 刻意做成一张有边框的卡而不是一个复选框：这两条路线产物形态一样、
  /// 价格差两个数量级（这边 0 token），必须让人一眼看出是两回事。
  Widget _buildDirectCard(McColors c) {
    final entry = directSkinFor(_promptCtrl.text);
    final hasName = _promptCtrl.text.trim().isNotEmpty;
    final enabled = !_busy && !_directBusy && hasName;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.brush_outlined, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Text(
                'AI 直绘',
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: c.grass.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '本机 · 0 token',
                  style: TextStyle(fontSize: 10, color: c.grass),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            entry != null
                ? '已认出「${entry.display}」，可直接出 ${entry.palettes.length} 张同造型配色候选。'
                : '定稿角色 0 token 出图：${kDirectSkins.map((e) => e.display).join('、')}；'
                    '其他名字让模型写规格后本机绘制。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in kDirectSkins)
                InkWell(
                  key: Key('skin_direct_pick_${e.id}'),
                  onTap: _busy || _directBusy
                      ? null
                      : () => setState(() => _promptCtrl.text = e.display),
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: entry?.id == e.id
                          ? c.grass.withValues(alpha: 0.18)
                          : c.card,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: entry?.id == e.id ? c.grass : c.line2,
                      ),
                    ),
                    child: Text(
                      e.display,
                      style: TextStyle(
                        fontSize: 11,
                        color: entry?.id == e.id ? c.grass : c.text,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('skin_direct_generate'),
            onPressed: enabled ? _generateDirect : null,
            icon: Icon(
              _directBusy ? Icons.hourglass_empty : Icons.auto_fix_high,
              size: 16,
            ),
            label: Text(_directBusy
                ? '正在出图…'
                : !hasName
                    ? '先输一个角色名'
                    : entry != null
                        ? '直绘出 ${entry.palettes.length} 张候选（0 token）'
                        : '让模型写规格，直绘 3 张'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 38),
            ),
          ),
          if (_directCards.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              '点一张选用（只换配色，不改造型）',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < _directCards.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      key: Key('skin_direct_card_$i'),
                      onTap: () => _selectDirect(i),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: c.card,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _directIndex == i ? c.grass : c.line2,
                            width: _directIndex == i ? 1.6 : 1,
                          ),
                        ),
                        child: Column(
                          children: [
                            SkinFigure(
                              bytes: _directCards[i].png,
                              cacheKey:
                                  'direct_${_directCards[i].title}_$i',
                              model: _gender == CharacterGender.female
                                  ? SkinModel.slim
                                  : SkinModel.classic,
                              showOuter: true,
                              width: 64,
                              height: 128,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _directCards[i].paletteLabel,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: _directIndex == i ? c.grass : c.muted,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            if (_directCards[i].capePng != null)
                              Text(
                                '含披风',
                                style:
                                    TextStyle(fontSize: 9.5, color: c.muted),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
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
                  label: Text(
                    '${g.label}性 · ${g == CharacterGender.female ? 'Alex' : 'Steve'}',
                  ),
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
          const SizedBox(height: 4),
          Text(
            '男 = classic（宽肩）· 女 = slim（细臂）',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      );

  /// 一次生成出几张候选：扩写只做一次，配方并发 N 次，结果全进历史任挑。
  /// 上限 3——再多会瞬间吃掉 N 倍额度、且容易撞供应商限流。
  Widget _batchCountSelector(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final n in const [1, 2, 3])
                ChoiceChip(
                  key: Key('skin_ai_batch_$n'),
                  label: Text('$n 张'),
                  selected: _batchCount == n,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() => _batchCount = n),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _batchCount == 1
                ? '只出 1 张，最省额度。'
                : _refImage != null && _refCapBatch && _batchCount > 2
                    ? '默认最多 2 张，可在下方关闭上限。'
                    : '并发出 $_batchCount 张候选，扩写只扣一次费，生成后任挑。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
          ),
          if (_refImage != null && _batchCount > 2) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '参考图模式最多出 2 张',
                    style: TextStyle(fontSize: 11.5, color: c.text2),
                  ),
                ),
                Switch(
                  key: const Key('skin_ai_ref_cap_batch'),
                  value: _refCapBatch,
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _refCapBatch = v),
                ),
              ],
            ),
          ],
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
                      '要改接口地址与 Key 请到「设置 → 翻译服务」；配方模型与图像取色在「设置 → 皮肤模型」。'
                      '皮肤生成不再单独维护 Key，避免了「Key 是 A 家、地址是 B 家」的错配。',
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
                '不调用生图模型：图生图那条路出来的图是「概念图硬拆到 64×64」，'
                '质感差一个档次，已经整条移除。配方失败会直接报错，不再静默兜底。'
                '传了参考图时，只会多一次「看图」调用（视觉模型），配方与绘制完全不变。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 12),
              Text(
                '视觉模型（参考图用）',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '只有上传参考图时才会调用这一步。地址与 Key 仍复用上面的翻译接口，'
                '这里只单独挑「看图」的模型——看图要的是多模态，出配方要的是长文本，'
                '两类模型各干各的才不会互相打折（实测让多模态模型直接出配方：93.9 秒、'
                '两万输入 token，配色还退化成纯红纯蓝）。留空时按三档回落：这家供应商的'
                '默认视觉模型 → 翻译模型本身（若它是多模态）→ 都没有则跳过并在日志里说明原因，'
                '不会一声不响。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('skin_ai_vision_model'),
                      controller: _visionModelCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: widget.cfg.effectiveSkinVisionModel.isEmpty
                            ? '例如 Qwen/Qwen3-VL-32B-Instruct'
                            : '留空 = ${widget.cfg.effectiveSkinVisionModel}',
                        helperText: widget.cfg.effectiveSkinVisionModel.isEmpty
                            ? '当前没有可用视觉模型：${widget.cfg.skinVisionModelGapHint}'
                            : '当前生效：${widget.cfg.effectiveSkinVisionModel}',
                        border: const OutlineInputBorder(),
                      ),
                      style: const TextStyle(fontSize: 12),
                      onChanged: (v) => widget.cfg.skinVisionModel = v.trim(),
                      onSubmitted: (_) => _saveVisionModel(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const Key('skin_ai_vision_model_save'),
                    onPressed: _saveVisionModel,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('保存'),
                  ),
                ],
              ),
              if (_remoteModels.where((m) => _looksLikeVisionModel(m.id)).isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '从列表里挑一个多模态型号（点即生效）',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _remoteModels
                        .where((m) => _looksLikeVisionModel(m.id))
                        .take(12))
                      InkWell(
                        key: Key('skin_ai_vision_pick_${m.id}'),
                        onTap: _busy || _analyzingRef
                            ? null
                            : () => _applyVisionModel(m.id),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: m.id == widget.cfg.effectiveSkinVisionModel
                                ? c.grass.withValues(alpha: 0.18)
                                : c.card,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: m.id == widget.cfg.effectiveSkinVisionModel
                                  ? c.grass
                                  : c.line,
                            ),
                          ),
                          child: Text(
                            m.id,
                            style: TextStyle(
                              fontSize: 11,
                              color: c.text,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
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
              '生成历史（${_history.length} 张）',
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
        WheelScrollView(
          axis: Axis.horizontal,
          extent: 72,
          scrollKey: const Key('skin_ai_history'),
          child: Row(
            children: [
              for (var i = 0; i < _history.length; i++)
                Builder(builder: (_) {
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
                }),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '点缩略图可任挑本批候选、也能回溯历史；换一批与微调都会追加新记录，不覆盖旧图。',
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


