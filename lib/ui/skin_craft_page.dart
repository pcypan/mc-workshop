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

part 'skin_craft_models.dart';
part 'skin_craft_generation.dart';
part 'skin_craft_sources.dart';
part 'skin_craft_direct.dart';
part 'skin_craft_ai.dart';
part 'skin_craft_api_settings.dart';
part 'skin_craft_history_preview.dart';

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
  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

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
}
