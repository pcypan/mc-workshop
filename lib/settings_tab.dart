import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/about_info.dart';
import '../core/api_key_store.dart';
import '../core/auto_updater.dart';
import '../core/api_presets.dart';
import '../core/backend_factory.dart';
import '../core/cancel_tasks.dart';
import '../core/cancellable_isolate.dart';
import '../core/backup/config_backup.dart';
import '../core/diagnostics/crash_logger.dart';
import '../core/diagnostics/diagnostic_bundle.dart';
import '../core/engines.dart';
import '../core/prompt_expander.dart'
    show
        ExpandStrength,
        expandProviderForPreset,
        expandStrengthHint,
        expandModelOptionsForUi,
        strengthOfExpandModel;
import '../core/glossary.dart';
import '../core/help_entries.dart' show HelpCategory, kHelpEntries;
import '../core/image_api.dart'
    show T2iModelOption, imagePresetById, kT2iModelOptions;
import '../core/modpack_resources.dart'
    show
        cfApiKeyPool,
        configureCurseForgeApiKey,
        kCommunityCfApiKey,
        parseCfApiKeys;
import '../core/backup/snapshot_manager.dart';
import '../core/target_language.dart';
import '../core/update_checker.dart';
import '../core/web_launcher.dart';
import '../core/stats/usage_stats.dart';
import '../main.dart';
import '../launcher/launcher_store.dart';
import '../ui/color_picker_dialog.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';

/// 强调色选项：(配置值, 显示名, 圆点颜色)。供设置页展示与测试断言复用。
const List<({String value, String label, Color swatch})> kAccentOptions = [
  (value: 'grass', label: '草绿', swatch: Color(0xFF4C8A2B)),
  (value: 'blue', label: '湖蓝', swatch: Color(0xFF2F6FD0)),
  (value: 'purple', label: '堇紫', swatch: Color(0xFF7B4FBF)),
  (value: 'orange', label: '暖橙', swatch: Color(0xFFC97A33)),
  (value: 'cyan', label: '青碧', swatch: Color(0xFF17877F)),
];

/// 界面底色选项：只换中性色，与强调色并列展示。
/// swatch 按当前深浅主题取对应卡片色，深色主题显示深色号、浅色主题显示浅色号。
const List<({String value, String label, Color dark, Color light})>
kSurfaceOptions = [
  (
    value: 'natural',
    label: '原色',
    dark: Color(0xFF1A2126),
    light: Color(0xFFFFFFFF),
  ),
  (
    value: 'cool',
    label: '冷灰',
    dark: Color(0xFF17212A),
    light: Color(0xFFFFFFFF),
  ),
  (
    value: 'warm',
    label: '暖褐',
    dark: Color(0xFF241D19),
    light: Color(0xFFFFFFFF),
  ),
  (
    value: 'slate',
    label: '石板',
    dark: Color(0xFF1D2426),
    light: Color(0xFFFFFFFF),
  ),
  (
    value: 'eye',
    label: '护眼',
    dark: Color(0xFF1C2B24),
    light: Color(0xFFDCE9D9),
  ),
  (
    value: 'navy',
    label: '静谧蓝',
    dark: Color(0xFF18223A),
    light: Color(0xFFDCE4F0),
  ),
  (
    value: 'sand',
    label: '暖沙',
    dark: Color(0xFF29221A),
    light: Color(0xFFEFE7DA),
  ),
];

/// 正文色选项：auto 的色号由当前底色反相实时推导；其余为固定色号档。
/// 每档 swatch 按主题取对应明暗色号，auto 在运行时用当前正文色覆盖。
const List<({String value, String label, Color dark, Color light})>
kTextToneOptions = [
  (
    value: 'auto',
    label: '自动',
    dark: Color(0xFFE6EBE6),
    light: Color(0xFF1A2420),
  ),
  (
    value: 'crisp',
    label: '清晰',
    dark: Color(0xFFF5F8F5),
    light: Color(0xFF0C1611),
  ),
  (
    value: 'soft',
    label: '柔和',
    dark: Color(0xFFD2DBD3),
    light: Color(0xFF36423A),
  ),
  (
    value: 'ink',
    label: '墨黑',
    dark: Color(0xFFFFFFFF),
    light: Color(0xFF080C09),
  ),
  (
    value: 'navy',
    label: '藏青',
    dark: Color(0xFFDCE8FA),
    light: Color(0xFF101E33),
  ),
  (
    value: 'warm',
    label: '暖褐',
    dark: Color(0xFFF6E9D6),
    light: Color(0xFF2B1D10),
  ),
  (
    value: 'violet',
    label: '堇紫',
    dark: Color(0xFFEDDFFF),
    light: Color(0xFF251438),
  ),
];

/// 编辑系统提示词前的风险警告（常量，便于测试断言与复用）。
const String kSystemPromptEditWarning =
    '系统提示词决定翻译风格与占位符保留规则。随意修改可能破坏 %s、{name}、§a 等占位符与颜色码，'
    '导致游戏内文本显示异常，也会让已有翻译缓存与新提示词不匹配。\n\n'
    '修改后必须点「保存」才会生效；直接离开设置页不会保存本次修改。'
    '不确定怎么改时请点「恢复默认」。';

/// 模型列表拉取状态（设置页）。
enum _ModelFetchState { idle, loading, ok, error }

/// 设置页的一级内容分类。侧栏负责分组和单项展示，右侧只构建当前分类。
enum SettingsSection {
  general,
  appearance,
  translation,
  skin,
  downloads,
  data,
  about,
}

/// 插在原有超长设置列表里的分类标记；不改变任何控件和保存逻辑，只用于
/// 把旧列表切成独立分类。
class _SettingsAnchor extends StatelessWidget {
  const _SettingsAnchor(this.section);
  final SettingsSection section;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _SettingsEntry {
  const _SettingsEntry({
    required this.group,
    required this.title,
    required this.description,
    required this.icon,
    required this.section,
    required this.keywords,
  });

  final String group;
  final String title;
  final String description;
  final IconData icon;
  final SettingsSection section;
  final List<String> keywords;
}

const List<_SettingsEntry> _settingsEntries = [
  _SettingsEntry(
    group: '设置',
    title: '通用',
    description: '使用引导、帮助入口与汉化输出方式',
    icon: Icons.tune_rounded,
    section: SettingsSection.general,
    keywords: ['教程', '引导', '帮助', '输出', '资源包', '就地替换'],
  ),
  _SettingsEntry(
    group: '设置',
    title: '外观',
    description: '主题、配色、壁纸与界面尺寸',
    icon: Icons.palette_outlined,
    section: SettingsSection.appearance,
    keywords: ['主题', '强调色', '底色', '壁纸', '字体', '圆角', '深色', '浅色'],
  ),
  _SettingsEntry(
    group: '设置',
    title: '路径与存储',
    description: '所有会写入磁盘或读取资源的位置都在这里；更改后新任务立即使用新路径，已有产物不会被自动移动。',
    icon: Icons.folder_copy_outlined,
    section: SettingsSection.downloads,
    keywords: ['下载', '路径', '目录', '保存位置', '游戏中心', '资源', '整合包', 'curseforge', 'cf', 'api key'],
  ),
  _SettingsEntry(
    group: '设置',
    title: '翻译服务',
    description: '翻译后端、密钥、模型、提示词与质量选项',
    icon: Icons.translate_rounded,
    section: SettingsSection.translation,
    keywords: [
      'api',
      'key',
      'openai',
      'ollama',
      '百度',
      'deepl',
      '翻译',
      '提示词',
      '缓存',
      '术语',
    ],
  ),
  _SettingsEntry(
    group: '设置',
    title: '皮肤模型',
    description: '皮肤工坊的配方模型、图像取色与模型提示；接口地址和密钥共用翻译服务',
    icon: Icons.face_retouching_natural_outlined,
    section: SettingsSection.skin,
    keywords: [
      '皮肤',
      '皮肤工坊',
      '皮肤模型',
      '配方模型',
      '图像取色',
      '多模态',
      '生图',
      '模型',
    ],
  ),
  _SettingsEntry(
    group: '设置',
    title: '数据与备份',
    description: '备份应用配置、查看词库快照并管理匿名使用统计。API Key 不会写入配置备份。',
    icon: Icons.storage_outlined,
    section: SettingsSection.data,
    keywords: ['快照', '备份', '词库', '统计', '匿名', '隐私'],
  ),
  _SettingsEntry(
    group: '设置',
    title: '关于与更新',
    description: '版本、更新、安装包校验、帮助、许可与更新日志',
    icon: Icons.info_outline_rounded,
    section: SettingsSection.about,
    keywords: ['关于', '更新', '版本', '便携版', '校验', '许可', '帮助'],
  ),
];

/// 设置 tab：后端选择 + 各后端参数 + 翻译选项
/// 在独立 isolate 里删除历史快照（纯文件 IO，可发送 plan）。
class SettingsTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final VoidCallback? onThemeChanged;

  /// 打开独立帮助中心页（F1 与设置页共用）。
  final VoidCallback? onOpenHelp;

  /// 打包诊断包时从主界面取最近运行日志（实时取，避免构造时的旧快照）。
  final List<String> Function()? recentLogProvider;

  /// 可从其他入口直达某个设置分类；默认仍为“常规与更新”。
  final SettingsSection initialSection;

  /// 嵌入汉化区“翻译服务”时只渲染当前分类内容，不显示应用设置页头与侧栏。
  final bool embeddedInLocalize;
  const SettingsTab({
    super.key,
    required this.cfg,
    required this.onLog,
    this.onThemeChanged,
    this.onOpenHelp,
    this.recentLogProvider,
    this.initialSection = SettingsSection.general,
    this.embeddedInLocalize = false,
  });

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  final TextEditingController _settingsSearchCtl = TextEditingController();
  SettingsSection _settingsSection = SettingsSection.general;
  String _settingsQuery = '';

  late final TextEditingController _keyCtl;
  late final TextEditingController _cfKeyCtl;
  late final TextEditingController _baseCtl;
  late final TextEditingController _modelCtl;
  late final TextEditingController _tempCtl;
  late final TextEditingController _workersCtl;
  late final TextEditingController _timeoutCtl;
  late final TextEditingController _rpmCtl;
  late final TextEditingController _retriesCtl;
  late final TextEditingController _promptCtl;

  /// 已保存并生效的系统提示词。编辑中的草稿只留在 [_promptCtl]，
  /// 不写这里——否则其他字段的自动保存或离开页面会把未确认草稿带进配置。
  late String _savedPrompt;

  /// 系统提示词是否处于编辑解锁态（默认锁定，需先确认警告）。
  bool _promptUnlocked = false;

  /// 已保存并生效的 CF Key：空串表示使用内置的社区公开 Key。
  /// 与提示词同理，编辑草稿只留在 [_cfKeyCtl]，点「确认」才提交到这里。
  late String _savedCfKey;
  bool _cfKeyUnlocked = false;

  /// CF Key 输入框显示的是当前生效值（未自定义时显示内置公开 Key）。
  String get _cfKeyDisplay =>
      _savedCfKey.isEmpty ? kCommunityCfApiKey : _savedCfKey;

  /// 锁定态的一行摘要：几枚自定义 + 池内实际可用情况。
  String _cfKeySummary() {
    final custom = parseCfApiKeys(_savedCfKey).length;
    final pool = cfApiKeyPool;
    final dead = pool.deadCount;
    final cooling = pool.coolingCount;
    final base = custom == 0 ? '当前使用内置公开 Key' : '当前使用自定义 $custom 枚（限流自动轮换）';
    if (dead > 0) return '$base · $dead 枚已失效';
    if (cooling > 0) return '$base · $cooling 枚冷却中';
    return base;
  }

  String _targetLanguage = kDefaultTargetLanguage;
  late final TextEditingController _ollamaHostCtl;
  late final TextEditingController _ollamaModelCtl;
  late final TextEditingController _baiduAppidCtl;
  late final TextEditingController _baiduSecretCtl;
  late final TextEditingController _deeplKeyCtl;
  late final TextEditingController _myMemoryEmailCtl;
  late final TextEditingController _updateUrlCtl;
  late final TextEditingController _downloadUrlCtl;
  late final TextEditingController _accentCustomCtl;
  late final TextEditingController _surfaceCustomCtl;
  late final TextEditingController _gameCenterDirCtl;
  late final TextEditingController _resourceDirCtl;
  late final TextEditingController _modpackDownloadDirCtl;
  late final TextEditingController _modpackInstallDirCtl;
  bool _checkingUpdate = false;
  bool _verifyingInstaller = false;
  bool _autoUpdating = false;
  String _autoUpdateStatus = '';
  double _autoUpdateProgress = 0;
  String _updateResult = '';
  String _officialSha256 = ''; // 检查更新时从 version.json 读取的官方安装包哈希
  Sha256CheckResult? _lastShaCheck; // 最近一次校验结果，决定失败时展示哪个降级入口
  String _portableUrl = kPortableDownloadUrl; // 便携版下载页，检查更新后可由 version.json 覆盖

  /// 使用教程是否展开（默认收起，避免设置页过长）。
  bool _showGuide = false;

  /// 翻译服务页的高级设置默认折叠，避免性能参数和皮肤模型挤占首屏。
  bool _showTranslationAdvanced = false;

  /// 当前 OpenAI 兼容接口预设（由已保存的地址/模型反推）。
  late String _apiPreset;

  /// 进页面时生效的图像供应商；任何让它变化的操作都要清空皮肤模型槽。
  late String _providerShownAtOpen;

  /// API 地址输入框的焦点。手改地址只有在**编辑结束**（失焦）后才判定成
  /// 「换供应商」：打字过程中的空串/半截 URL 会被推导成别家（空串甚至回落
  /// 成 openai 默认地址），拿它去清模型等于「只是改个地址，皮肤模型没了」。
  final FocusNode _baseFocus = FocusNode();

  /// 模型下拉里选中「自定义（手填）」时为 true，此时额外渲染手填文本框。
  bool _customModel = false;

  /// 皮肤生成模型：与汉化模型分开选。汉化要省钱用小模型，
  /// 皮肤扩写却需要强模型才认得出中文 IP、配色才不飘。
  late final TextEditingController _expandModelCtl;
  bool _customExpandModel = false;

  /// 皮肤图像模型：可选的第二个模型槽。
  ///
  /// 配方模型（LLM / 多模态）只读文字，认不出中文 IP 的配色 —— 钢铁侠被写成
  /// 棕色、初音被写成灰绿都是实测。配上一个 image / 多模态模型后，可以先让它
  /// 画一张角色立绘，再从图里采主色回填给配方模型当硬约束。
  ///
  /// 供应商与接口地址不在这里选：一律跟随翻译接口（只共用一把 Key、一个地址，
  /// 地址一分叉就必然 401，且失败会被旁路静默跳过）。所以这里只剩两件事：
  /// 要不要启用（[_imgEnabled]）、用哪个模型（[_imgModelCtl]）。
  late final TextEditingController _imgModelCtl;
  bool _imgEnabled = false;
  bool _customImgModel = false;

  /// 模型下拉里代表「自定义」的哨兵值。用不可能与真实模型重名的字符串。
  static const String _kCustomModel = '__custom__';

  /// 模型下拉里代表「跟随翻译模型」的哨兵值（真实值是空串）。
  static const String _kFollowModel = '__follow__';

  /// 从接口拉到的真实模型列表（空 = 没拉过）。
  List<RemoteModel> _remoteModels = const [];
  _ModelFetchState _modelFetchState = _ModelFetchState.idle;
  bool _fetchingModels = false;

  /// 快照清理计划（进入设置页时扫描一次）。
  SnapshotCleanupPlan _snapPlan = const SnapshotCleanupPlan();
  String _snapResult = '';
  bool _cleaning = false;

  /// 可取消的快照清理任务；取消时真 kill isolate。
  CancellableTask<dynamic>? _cleanTask;

  /// 匿名使用统计：当前去重设备数（进入设置页/点刷新时读取）。
  int? _usageCount;
  bool _usageLoading = false;
  String _usageResult = '';

  /// 配置备份/导入的就地结果（持久、非阻塞，区别于瞬时 SnackBar）。
  String _configBackupResult = '';
  bool _configBackupOk = true;

  @override
  void initState() {
    super.initState();
    _settingsSection = widget.initialSection;
    final e = widget.cfg.engine;
    _keyCtl = TextEditingController(text: e.apiKey);
    _savedCfKey = widget.cfg.curseforgeApiKey;
    _cfKeyCtl = TextEditingController(text: _cfKeyDisplay);
    _baseCtl = TextEditingController(text: e.baseUrl);
    _modelCtl = TextEditingController(text: e.model);
    _apiPreset = presetIdFromUrlAndModel(e.baseUrl, e.model);
    // 已存的模型不在预设清单里 → 直接进「自定义」态，避免下拉显示成清单第一项
    // 从而让人误以为配置被改过。
    final initPreset = presetById(_apiPreset);
    final initModel = e.model.trim();
    _customModel =
        initPreset != null &&
        initPreset.models.isNotEmpty &&
        !initPreset.models.contains(initModel);

    // 供应商切换清空模型：记下进页面时的供应商，任何让地址指向别家的操作
    // （下拉切预设 / 手改地址）都要把皮肤相关模型槽清空并提示重新下拉，
    // 否则会出现「模型名还是 A 家的、请求已经打到 B 家」的 404。
    _providerShownAtOpen = widget.cfg.effectiveImageProvider;

    // 地址框失焦 = 这次改地址定稿了，补一次落盘，让「换家清空」在那时判定
    // （打字过程中不判，见 `_syncFields` 里的说明）。
    _baseFocus.addListener(() {
      if (!_baseFocus.hasFocus) _schedulePersist();
    });

    // 皮肤生成模型：老配置没填过就不预设具体值（留空 = 跟随汉化接口的强模型兜底），
    // 但界面要能显示当前 provider 的推荐项作为占位提示。填过则原样恢复。
    final savedExpand = widget.cfg.imageApiExpandModel.trim();
    _expandModelCtl = TextEditingController(text: savedExpand);
    final expandOpts = expandModelOptionsForUi(
      expandProviderForPreset(_apiPreset),
    );
    final expandIds = expandOpts.map((o) => o.model).toList();
    _customExpandModel =
        savedExpand.isNotEmpty && !expandIds.contains(savedExpand);

    // 图像取色（可选第二槽）：供应商与地址一律跟随翻译接口，这里只剩
    // 「要不要用」「用哪个模型」。
    //
    // 判断「配过没有」只看模型名：AppConfig 里 imageApiProvider 的历史默认值是
    // 'siliconflow'，拿它判断会变成「所有人都默认开了图像模型」，升级后平白
    // 多出按张计费的调用。模型名为空才是真的没配过。
    final savedImgModel = widget.cfg.imageApiT2iModel.trim();
    final imgIds = _imageOptionsFor(widget.cfg.effectiveImageProvider)
        .map((o) => o.model)
        .toList();
    _imgEnabled = savedImgModel.isNotEmpty;
    _imgModelCtl = TextEditingController(text: savedImgModel);
    // 不在当前供应商清单里 = 用户手填的自定义模型（老配置跨供应商的已在
    // AppConfig.load 里对齐过，不会走到这里）。
    _customImgModel = _imgEnabled && !imgIds.contains(savedImgModel);

    _tempCtl = TextEditingController(text: e.temperature.toString());
    _workersCtl = TextEditingController(text: e.maxWorkers.toString());
    _timeoutCtl = TextEditingController(text: e.timeoutSeconds.toString());
    _rpmCtl = TextEditingController(text: e.requestsPerMinute.toString());
    _retriesCtl = TextEditingController(text: e.maxRetries.toString());
    _savedPrompt = e.systemPrompt;
    _promptCtl = TextEditingController(text: _savedPrompt);
    _targetLanguage = normalizeTargetLanguage(e.targetLanguage);
    _ollamaHostCtl = TextEditingController(text: e.ollamaHost);
    _ollamaModelCtl = TextEditingController(text: e.ollamaModel);
    _baiduAppidCtl = TextEditingController(text: e.baiduAppid);
    _baiduSecretCtl = TextEditingController(text: e.baiduSecret);
    _deeplKeyCtl = TextEditingController(text: e.deeplKey);
    _myMemoryEmailCtl = TextEditingController(text: e.myMemoryEmail);
    _updateUrlCtl = TextEditingController(text: widget.cfg.updateUrl);
    _downloadUrlCtl = TextEditingController(text: widget.cfg.downloadUrl);
    _accentCustomCtl = TextEditingController(
      text: widget.cfg.accentCustomHex,
    );
    _surfaceCustomCtl = TextEditingController(
      text: widget.cfg.surfaceCustomHex,
    );
    // 输入框直接显示解析后的实际路径：字段留空（= 跟随安装目录）时显示的
    // 就是当前生效的默认值；玩家看到的就是不会错的那条路径。
    final cfg = widget.cfg;
    _gameCenterDirCtl = TextEditingController(
      text: cfg.gameCenterRoot(_defaultGameRoot()),
    );
    _resourceDirCtl = TextEditingController(text: cfg.resourceDownloadRoot());
    _modpackDownloadDirCtl = TextEditingController(
      text: cfg.modpackDownloadRoot(),
    );
    _modpackInstallDirCtl = TextEditingController(
      text: cfg.modpackInstallRoot(),
    );
    _refreshSnapshotPlan();
    _refreshUsageCount();
  }

  Future<void> _refreshUsageCount() async {
    setState(() => _usageLoading = true);
    try {
      final n = await fetchUsageCount();
      if (!mounted) return;
      setState(() {
        _usageCount = n;
        _usageResult = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _usageResult = '读取失败：$e');
    } finally {
      if (mounted) setState(() => _usageLoading = false);
    }
  }

  void _toggleUsageStats(bool value) {
    setState(() => widget.cfg.usageStatsEnabled = value);
    widget.cfg.saveConfig();
    widget.onLog(value ? '已开启匿名使用统计' : '已关闭匿名使用统计');
  }

  void _toggleAutoCheckUpdate(bool value) {
    setState(() => widget.cfg.autoCheckUpdate = value);
    widget.cfg.saveConfig();
    widget.onLog(value ? '已开启启动自动检查更新' : '已关闭启动自动检查更新');
  }

  void _refreshSnapshotPlan() {
    try {
      _snapPlan = planSnapshotCleanup(widget.cfg.dataDir);
    } catch (_) {
      _snapPlan = const SnapshotCleanupPlan();
    }
  }

  Future<void> _cleanSnapshots() async {
    if (_snapPlan.isEmpty) return;
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理历史备份', style: TextStyle(fontSize: 15)),
        content: Text(
          '将永久删除 ${_snapPlan.toDelete.length} 个历史备份，释放 '
          '${formatSnapshotBytes(_snapPlan.freedBytes)}。\n'
          '此操作不可恢复，确定继续吗？',
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定清理'),
          ),
        ],
      ),
    );
    if (r != true || !mounted) return;
    setState(() => _cleaning = true);
    try {
      final task = await cleanSnapshotsCancellable(_snapPlan);
      _cleanTask = task;
      final n = await task.future;
      if (!mounted) return;
      _snapResult =
          '已清理 $n 个历史备份，释放 '
          '${formatSnapshotBytes(_snapPlan.freedBytes)}';
      widget.onLog(_snapResult);
      _refreshSnapshotPlan();
    } on IsolateCancelled {
      // kill 可能发生在删了一部分之后，重新扫描反映真实状态。
      _snapResult = '清理已取消';
      _refreshSnapshotPlan();
    } catch (e) {
      _snapResult = '清理失败：$e';
      widget.onLog(_snapResult);
    } finally {
      _cleanTask?.dispose();
      _cleanTask = null;
      if (mounted) setState(() => _cleaning = false);
    }
  }

  @override
  void dispose() {
    _settingsSearchCtl.dispose();
    // 离开设置页时把最后的输入落盘，避免防抖未触发就丢失。
    _cancelPendingPersist();
    // 先收焦点再同步：`_syncFields` 只在地址框失焦时判定是否换了供应商，
    // 带着焦点走会漏掉这次判定，留下一份「模型是 A 家、地址是 B 家」的配置。
    //
    // 注意 `unfocus()` 会让地址框的焦点监听同步补一次 `_schedulePersist`，
    // 页面即将销毁，这个定时器不能再跑（否则 300ms 后回调里 `mounted` 为
    // false，`_persist` 什么也不做，还会拿着已释放的控制器去读）。所以
    // unfocus 之后要再取消一次。
    _baseFocus.unfocus();
    _cancelPendingPersist();
    if (mounted) _syncFields(strictNumbers: true);
    widget.cfg.saveConfig();
    for (final c in [
      _keyCtl,
      _cfKeyCtl,
      _baseCtl,
      _modelCtl,
      _expandModelCtl,
      _imgModelCtl,
      _tempCtl,
      _workersCtl,
      _timeoutCtl,
      _rpmCtl,
      _retriesCtl,
      _promptCtl,
      _ollamaHostCtl,
      _ollamaModelCtl,
      _baiduAppidCtl,
      _baiduSecretCtl,
      _deeplKeyCtl,
      _myMemoryEmailCtl,
      _updateUrlCtl,
      _downloadUrlCtl,
      _accentCustomCtl,
      _surfaceCustomCtl,
      _gameCenterDirCtl,
      _resourceDirCtl,
      _modpackDownloadDirCtl,
      _modpackInstallDirCtl,
    ]) {
      c.dispose();
    }
    _baseFocus.dispose();
    super.dispose();
  }

  Widget _themeModeCard(McColors c, String value, String label) {
    final selected = widget.cfg.themeMode == value;
    Widget pane(bool dark) => Container(
      color: dark ? const Color(0xFF222E38) : const Color(0xFFF1F4F8),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 16,
            height: 5,
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF3A4A57) : const Color(0xFFD7DEE7),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 5),
          Container(
            width: 28,
            height: 5,
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF33434F) : const Color(0xFFE0E6ED),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
    return InkWell(
      key: Key('settings_theme_$value'),
      borderRadius: BorderRadius.circular(9),
      onTap: () {
        if (selected) return;
        setState(() => widget.cfg.themeMode = value);
        widget.cfg.saveConfig();
        widget.onLog('主题模式已切换为：$label');
        widget.onThemeChanged?.call();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 112,
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected ? c.grass : c.line2,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 40,
                child: value == 'system'
                    ? Row(
                        children: [
                          Expanded(child: pane(false)),
                          Expanded(child: pane(true)),
                        ],
                      )
                    : pane(value == 'dark'),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.grassDeep : c.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _accentDot(String value, String label, Color swatch) {
    final selected = widget.cfg.accentColor == value;
    return Tooltip(
      message: label,
      child: InkWell(
        key: Key('settings_accent_$value'),
        customBorder: const CircleBorder(),
        onTap: () {
          if (selected) return;
          setState(() => widget.cfg.accentColor = value);
          widget.cfg.saveConfig();
          widget.onLog('强调色 已切换为：$label');
          widget.onThemeChanged?.call();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 30,
          height: 30,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? swatch : Colors.transparent,
              width: 2,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }

  Widget _appearanceRow(
    McColors c, {
    required String title,
    required String subtitle,
    required Widget trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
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
                Text(subtitle, style: TextStyle(fontSize: 11, color: c.muted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          trailing,
        ],
      ),
    );
  }

  /// 配色色块：强调色 / 界面底色 / 正文色共用同一套外观与交互。
  /// 选中态加外圈 + 色点，切换后重建 MaterialApp 即时生效。
  Widget _toneChip({
    required String group,
    required String value,
    required String label,
    required Color swatch,
    VoidCallback? onTap,
  }) {
    final selected = switch (group) {
      'accent' => widget.cfg.accentColor == value,
      'surface' => widget.cfg.surfaceColor == value,
      _ => widget.cfg.textColor == value,
    };
    final groupLabel = switch (group) {
      'accent' => '强调色',
      'surface' => '界面底色',
      _ => '正文色',
    };
    final c = McColors.of(context);
    final lowContrast = swatch.computeLuminance() > 0.9;
    return InkWell(
      key: Key('settings_${group}_$value'),
      borderRadius: BorderRadius.circular(20),
      onTap:
          onTap ??
          () {
            if (selected) return;
            setState(() {
              switch (group) {
                case 'accent':
                  widget.cfg.accentColor = value;
                case 'surface':
                  widget.cfg.surfaceColor = value;
                default:
                  widget.cfg.textColor = value;
              }
            });
            widget.cfg.saveConfig();
            widget.onLog('$groupLabel 已切换为：$label');
            widget.onThemeChanged?.call();
          },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? swatch.withValues(alpha: 0.12)
              : (lowContrast ? c.page : Theme.of(context).cardTheme.color),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? c.grass
                : (lowContrast ? c.line2 : swatch.withValues(alpha: 0.35)),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 13,
              height: 13,
              decoration: BoxDecoration(
                color: swatch,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.5)),
              ),
            ),
            const SizedBox(width: 7),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: selected ? (lowContrast ? c.grassDeep : swatch) : null,
                fontWeight: selected ? FontWeight.w600 : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _accentPreviewColor() {
    final hex = mcParseSurfaceHex(widget.cfg.accentCustomHex);
    if (hex != null) return hex;
    final current = widget.cfg.accentColor;
    for (final opt in kAccentOptions) {
      if (opt.value == current) return opt.swatch;
    }
    return McColors.of(context).grass;
  }

  /// 打开可视化拾色器设置自定义强调色；确认后写回配置并即时重建主题。
  Future<void> _pickCustomAccentColor() async {
    final current = _accentPreviewColor();
    final picked = await ColorPickerDialog.show(
      context,
      initialColor: current,
      title: '选择强调色',
    );
    if (picked == null || !mounted) return;
    final hex = mcColorToHex(picked);
    setState(() {
      widget.cfg.accentCustomHex = hex;
      widget.cfg.accentColor = 'custom';
      _accentCustomCtl.text = hex;
    });
    widget.cfg.saveConfig();
    widget.onLog('强调色已切换为：$hex');
    widget.onThemeChanged?.call();
  }

  /// 打开可视化拾色器设置界面底色；确认后写回配置并即时重建主题。
  Future<void> _pickCustomSurfaceColor() async {
    final current =
        mcParseSurfaceHex(widget.cfg.surfaceCustomHex) ??
        McColors.of(context).card;
    final picked = await ColorPickerDialog.show(
      context,
      initialColor: current,
      title: '选择界面底色',
    );
    if (picked == null || !mounted) return;
    final hex = mcColorToHex(picked);
    setState(() {
      widget.cfg.surfaceCustomHex = hex;
      widget.cfg.surfaceColor = 'custom';
      _surfaceCustomCtl.text = hex;
    });
    widget.cfg.saveConfig();
    widget.onLog('界面底色已切换为：$hex');
    widget.onThemeChanged?.call();
  }

  Future<void> _pickWallpaper() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择壁纸图片',
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
    );
    if (result == null || result.files.single.path == null) return;
    setState(() => widget.cfg.wallpaperPath = result.files.single.path!);
    widget.cfg.saveConfig();
    widget.onLog('已设置壁纸：${widget.cfg.wallpaperPath}');
    widget.onThemeChanged?.call();
  }

  /// 打开崩溃日志所在目录（userdata/logs），让用户查看历史崩溃记录。
  Future<void> _openCrashLogs() async {
    final logPath = currentCrashLogPath;
    final dir = logPath.isEmpty
        ? '${widget.cfg.dataDir}${Platform.pathSeparator}logs'
        : File(logPath).parent.path;
    final d = Directory(dir);
    if (!d.existsSync()) {
      widget.onLog('还没有崩溃日志目录：程序至今未发生未捕获异常');
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂无崩溃日志，说明运行很稳定')));
      return;
    }
    try {
      await Process.start('explorer', [dir]);
    } catch (e) {
      widget.onLog('打开日志目录失败：$e');
    }
  }

  /// 把当前会话的崩溃日志另存到用户指定位置，方便反馈问题时附上。
  Future<void> _exportCrashLog() async {
    final logPath = currentCrashLogPath;
    if (logPath.isEmpty || !File(logPath).existsSync()) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂无崩溃日志可导出')));
      return;
    }
    try {
      final dest = await FilePicker.platform.saveFile(
        dialogTitle: '导出崩溃日志',
        fileName: 'MC汉化启动器_崩溃日志.txt',
      );
      if (dest == null) return;
      await File(logPath).copy(dest);
      widget.onLog('崩溃日志已导出：$dest');
    } catch (e) {
      widget.onLog('导出崩溃日志失败：$e');
    }
  }

  /// 一键打包诊断信息：脱敏配置 + 最近崩溃日志 + 实例/Mod 清单。
  Future<void> _packDiagnostic() async {
    final result = buildDiagnosticBundle(
      widget.cfg,
      options: DiagnosticBundleOptions(
        recentLog: widget.recentLogProvider?.call() ?? const [],
      ),
    );
    widget.onLog(result.message);
    if (!mounted) return;
    if (!result.ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(result.message)));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        action: SnackBarAction(
          label: '打开目录',
          onPressed: () async {
            try {
              final dir = File(result.path).parent.path;
              await Process.start('explorer', [dir]);
            } catch (_) {}
          },
        ),
      ),
    );
  }

  /// 备份配置到用户指定位置（已脱敏，API Key 不写入备份）。
  Future<void> _backupConfig() async {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final dest = await FilePicker.platform.saveFile(
      dialogTitle: '备份配置（API Key 已脱敏，可安全分享）',
      fileName: 'MC汉化启动器_配置备份_$stamp.zip',
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (dest == null) return;
    final r = exportConfigBackup(
      widget.cfg,
      options: ConfigBackupOptions(outputPath: dest),
    );
    widget.onLog(r.message);
    _showConfigResult(r.message, r.ok);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(r.message),
        action: r.ok
            ? SnackBarAction(
                label: '打开目录',
                onPressed: () async {
                  try {
                    await Process.start('explorer', [File(r.path).parent.path]);
                  } catch (_) {}
                },
              )
            : null,
      ),
    );
  }

  /// 从备份 zip 恢复配置：先预览清单并确认，覆盖前自动留 .before_import 备份。
  Future<void> _importConfig() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择配置备份 zip',
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (picked == null || picked.files.single.path == null) return;
    final path = picked.files.single.path!;
    final preview = inspectConfigBackup(path, widget.cfg.dataDir);
    if (!preview.ok) {
      widget.onLog('无法导入配置备份：${preview.message}');
      _showConfigResult('无法导入：${preview.message}', false);
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认导入配置备份'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '将恢复以下文件：',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ...preview.entries.map(
                (e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    '• ${e.name}（${(e.size / 1024).toStringAsFixed(0)} KB）'
                    '${e.overwrites ? ' — 覆盖现有文件（会自动备份）' : ' — 新建'}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '覆盖前会自动生成 .before_import_* 备份；导入后需重启生效。'
                '配置备份已脱敏、不含 API Key，恢复后需在设置页重新填写密钥。',
                style: TextStyle(
                  fontSize: 12,
                  color: McColors.of(context).muted,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认导入'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final r = importConfigBackup(path, widget.cfg);
    widget.onLog(r.message);
    _showConfigResult(r.message, r.ok);
  }

  void _showConfigResult(String msg, bool ok) {
    if (!mounted) return;
    setState(() {
      _configBackupResult = msg;
      _configBackupOk = ok;
    });
  }

  Widget _configResultCard() {
    if (_configBackupResult.isEmpty) return const SizedBox.shrink();
    final c = McColors.of(context);
    final color = _configBackupOk ? c.grass : c.red;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        border: Border.all(color: color.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _configBackupOk ? Icons.check_circle_outline : Icons.error_outline,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _configBackupResult,
              style: TextStyle(fontSize: 12, color: color, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }

  /// 把文本框内容同步回 cfg。字符串即时写；数字仅在可解析时写回，
  /// 避免用户删空/输入中间态时被默认值打断（同资源搜索的防打断原则）。
  void _syncFields({bool strictNumbers = false}) {
    final e = widget.cfg.engine;
    e.apiKey = _keyCtl.text.trim();
    // 只读已保存值：CF Key 的未确认草稿由「确认」按钮单独提交。
    widget.cfg.curseforgeApiKey = _savedCfKey;
    configureCurseForgeApiKey(_savedCfKey);
    e.baseUrl = _baseCtl.text.trim().isEmpty
        ? 'https://api.openai.com/v1'
        : _baseCtl.text.trim();
    e.model = _modelCtl.text.trim().isEmpty
        ? 'gpt-4o-mini'
        : _modelCtl.text.trim();
    // 手改地址也算换供应商：地址指向别家就先把两个皮肤模型槽清掉再写 cfg，
    // 否则写下去的是一份「模型名还是 A 家的、地址已经是 B 家」的自相矛盾配置。
    //
    // 但**只在地址编辑定下来之后才判**（失焦、选预设、离开页面），不按 300ms
    // 防抖判：用户全选删除重打时中间态是空串，空串会被回落成 openai 默认
    // 地址，供应商随推导成 openai —— 于是「只是改个地址」也会清掉皮肤模型，
    // 还弹一句错误的「已切换到 OpenAI」。输入框里正在敲的东西不代表最终选择。
    if (_baseCtl.text.trim().isNotEmpty && !_baseFocus.hasFocus) {
      _blankSkinModelsOnProviderSwitch(
        AppConfig.imageProviderForBaseUrl(e.baseUrl),
      );
    }
    // 皮肤生成模型：留空 = 直接用翻译模型（「尽量保持一致」的默认行为），
    // 只有翻译模型撑不住时才在这里单独换强模型。
    widget.cfg.imageApiExpandModel = _expandModelCtl.text.trim();
    // 图像取色：供应商与地址一律跟随翻译接口，只留模型名。
    // 关掉时把模型/图生图一并清空，让链路退回纯文字配方，而不是留一份半配的
    // 残留把人误导成「配过了」。
    final imgProvider = widget.cfg.effectiveImageProvider;
    widget.cfg.imageApiProvider = imgProvider;
    widget.cfg.imageApiBaseUrl = '';
    widget.cfg.imageApiT2iModel = _imgEnabled ? _imgModelCtl.text.trim() : '';
    widget.cfg.imageApiI2iModel = _imgEnabled
        ? (imagePresetById(imgProvider)?.i2iModel ?? '')
        : '';
    // 全系统只有一把 Key：老配置里残留的独立图像 Key 一律清空，避免它以后
    // 被当成「自己有一把」而绕开统一入口。真实值若在凭据库里，下次启动会重新注入。
    widget.cfg.imageApiKey = '';
    final temp = double.tryParse(_tempCtl.text.trim());
    if (temp != null || !strictNumbers) e.temperature = temp ?? 0.3;
    final workers = int.tryParse(_workersCtl.text.trim());
    if (workers != null || !strictNumbers) {
      e.maxWorkers = (workers ?? 8).clamp(1, 24);
    }
    final timeout = int.tryParse(_timeoutCtl.text.trim());
    if (timeout != null || !strictNumbers) e.timeoutSeconds = timeout ?? 120;
    final rpm = int.tryParse(_rpmCtl.text.trim());
    if (rpm != null || !strictNumbers) {
      e.requestsPerMinute = rpm == null ? 0 : (rpm < 0 ? 0 : rpm);
    }
    final retries = int.tryParse(_retriesCtl.text.trim());
    if (retries != null || !strictNumbers) {
      e.maxRetries = retries == null ? 2 : (retries < 0 ? 0 : retries);
    }
    // 只读已保存值：编辑中的草稿必须点「保存」才进入这里。
    e.systemPrompt = _savedPrompt.trim().isEmpty
        ? defaultSystemPrompt
        : _savedPrompt.trim();
    e.targetLanguage = normalizeTargetLanguage(_targetLanguage);
    e.ollamaHost = _ollamaHostCtl.text.trim().isEmpty
        ? 'http://127.0.0.1:11434'
        : _ollamaHostCtl.text.trim();
    e.ollamaModel = _ollamaModelCtl.text.trim().isEmpty
        ? 'qwen2.5:7b'
        : _ollamaModelCtl.text.trim();
    e.baiduAppid = _baiduAppidCtl.text.trim();
    e.baiduSecret = _baiduSecretCtl.text.trim();
    e.deeplKey = _deeplKeyCtl.text.trim();
    e.myMemoryEmail = _myMemoryEmailCtl.text.trim();
    widget.cfg.updateUrl = _updateUrlCtl.text.trim().isEmpty
        ? kDefaultUpdateUrl
        : _updateUrlCtl.text.trim();
    widget.cfg.downloadUrl = _downloadUrlCtl.text.trim();
    // 路径项：输入框里还是默认值时存空串，保持「留空 = 跟随安装目录」，
    // 否则每动一次设置就把默认路径物化成绝对路径，换目录又跟不上了。
    // 比较基线必须是「不读字段」的纯默认值，否则玩家自定义的路径会被当成默认清掉。
    widget.cfg.gameCenterDownloadDir = _storeOrEmpty(
      _gameCenterDirCtl.text,
      _defaultGameRoot(),
    );
    widget.cfg.resourceDownloadDir = _storeOrEmpty(
      _resourceDirCtl.text,
      AppConfig.resourceDownloadDefault(),
    );
    widget.cfg.modpackDownloadDir = _storeOrEmpty(
      _modpackDownloadDirCtl.text,
      AppConfig.modpackDownloadDefault(),
    );
    widget.cfg.modpackInstallDir = _storeOrEmpty(
      _modpackInstallDirCtl.text,
      AppConfig.modpackInstallDefault(),
    );
  }

  /// 与 main 启动时一致：优先用启动器记录的游戏根，探测不到再回落数据目录。
  String _defaultGameRoot() {
    try {
      final launcher = LauncherStore.load(widget.cfg.dataDir);
      final root = launcher.minecraftDir.trim();
      if (root.isNotEmpty) return root;
    } catch (_) {}
    return '${widget.cfg.dataDir}${Platform.pathSeparator}.minecraft';
  }

  /// 输入值与默认值等价时存空串，让该项继续跟随安装目录。
  String _storeOrEmpty(String text, String defaultValue) {
    final t = text.trim();
    if (t.isEmpty) return '';
    return AppConfig.samePath(t, defaultValue) ? '' : t;
  }

  Timer? _saveDebounce;

  /// 清掉挂起的防抖落盘（页面销毁前必须调用，否则定时器会在 dispose 之后
  /// 触发，去读已释放的控制器）。
  void _cancelPendingPersist() => _saveDebounce?.cancel();

  /// 落盘：先严格写凭据库（回读确认），成功才把 config.json 写成占位符。
  /// 凭据失败时**不写 config**，保留原配置（可能是明文），并明确告警，
  /// 杜绝「占位符已落盘、凭据库没写进去」导致 Key 两头丢。
  void _persist({bool syncText = true}) {
    if (syncText) _syncFields(strictNumbers: true);
    // 玩家改完默认路径后立刻建好目录，不必手动创建。
    widget.cfg.ensureDefaultDownloadDirs();
    unawaited(_persistSecurely());
  }

  Future<void> _persistSecurely() async {
    bool keysOk;
    try {
      keysOk = await saveApiKeys(widget.cfg);
    } catch (_) {
      keysOk = false;
    }
    if (!mounted) return;
    if (!keysOk) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('API Key 未能写入系统凭据库，本次密钥未保存。请检查凭据服务后重试，勿关闭程序。'),
          duration: Duration(seconds: 8),
        ),
      );
      return; // 不写 config.json：避免 Key 被占位符覆盖后两头丢
    }
    final ok = widget.cfg.saveConfig();
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('设置保存失败，请检查数据目录是否可写')));
      }
      return;
    }
    // 落盘时也可能改掉皮肤模型：手改地址（失焦判定换家）走的是 `_persist`
    // 这条路，不经过 `_blankSkinModelsOnProviderSwitch` 的 SnackBar。saveConfig
    // 里的 normalizeImageProvider 会把清空/恢复记进 pendingSkinModelReset，
    // 这里立刻取走并提示，别让它留到下次启动才被看见（那期间用户只会觉得
    // 「设置页怎么变了」）。设置页内的切换已经自己弹过提示，没有残留。
    final skinReset = widget.cfg.takePendingSkinModelReset();
    if (!skinReset.isEmpty && mounted) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      messenger.showSnackBar(
        SnackBar(
          content: Text(skinReset.message),
          duration: const Duration(seconds: 6),
        ),
      );
    }
  }

  /// 文本框防抖落盘：300ms 内的连续输入合并为一次写盘。
  void _schedulePersist() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _persist();
    });
  }

  /// 供应商变了就清空皮肤的两个模型槽，并提示用户重新下拉选择。
  ///
  /// 为什么不是「替用户选新家的默认模型」（早先的做法）：那等于静默改配置，
  /// 用户下次只会看到 404，或者惊讶「我的模型名怎么变了」。而保留旧名更糟 ——
  /// 拿 A 家的模型名请求 B 家是必然 404。所以统一清空 + 明说一句，让选择回到
  /// 用户手里。自定义网关没有下拉清单，清空后就是空着手填框，同样合理。
  ///
  /// 只在真的换家时动手（同一家改地址、补 `/v1` 之类不触发），避免用户连改
  /// 几个字符就把模型清掉。
  void _blankSkinModelsOnProviderSwitch(String newProvider) {
    if (newProvider == _providerShownAtOpen) return;
    // 先把「走之前这家用的是什么」记下来：刚选完的模型可能还在 300ms 防抖里
    // 没落盘，直接清控制器就把它丢了，下次切回来就找不回来。
    widget.cfg.rememberSkinModels(
      _providerShownAtOpen,
      t2i: _imgModelCtl.text.trim(),
      i2i: widget.cfg.imageApiI2iModel,
      expand: _expandModelCtl.text.trim(),
    );
    _providerShownAtOpen = newProvider;
    final label = newProvider.isEmpty
        ? '（接口地址还没填）'
        : (imagePresetById(newProvider)?.label ?? '自定义网关');

    // 这家配过：直接把上次那套填回去。清空的本意只是「别拿 A 家的模型名请求
    // B 家」，而这家自己用过的名字不会 404，让人每次来回切都重选一遍是白折腾。
    final memo = widget.cfg.skinModelMemory[newProvider];
    if (memo != null && !memo.isEmpty) {
      final expandOpts = expandModelOptionsForUi(
        expandProviderForPreset(newProvider),
      );
      final t2iOpts = _imageOptionsFor(newProvider);
      setState(() {
        _expandModelCtl.text = memo.expand;
        _customExpandModel =
            memo.expand.isNotEmpty &&
            !expandOpts.any((o) => o.model == memo.expand);
        _imgModelCtl.text = memo.t2i;
        _customImgModel =
            memo.t2i.isNotEmpty && !t2iOpts.any((o) => o.model == memo.t2i);
        _imgEnabled = memo.t2i.isNotEmpty;
      });
      if (mounted) {
        final names = <String>[
          if (memo.expand.isNotEmpty) '生成模型 ${memo.expand}',
          if (memo.t2i.isNotEmpty) '图像模型 ${memo.t2i}',
        ];
        final messenger = ScaffoldMessenger.of(context);
        // 连着切两家时，后一句才是用户该看的；默认会排队等前一条播完（最长
        // 6 秒），那时状态早就又变了，等于看一句过期的提示。
        messenger.clearSnackBars();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '已切换到$label：已恢复上次用的皮肤模型'
              '（${names.join('、')}），要改再下拉。',
            ),
            duration: const Duration(seconds: 5),
          ),
        );
      }
      _schedulePersist();
      return;
    }

    final hadExpand = _expandModelCtl.text.trim().isNotEmpty;
    final hadImg = _imgModelCtl.text.trim().isNotEmpty;
    setState(() {
      _expandModelCtl.text = '';
      _customExpandModel = false;
      _imgModelCtl.text = '';
      _imgEnabled = false;
      _customImgModel = false;
    });
    if (!mounted) return;
    if (!hadExpand && !hadImg) return;
    // 这家人根本不卖生图（如 DeepSeek 官方）：图像模型槽留空就是终态，不该再
    // 叫人「去下拉里重新选」，那两项里本来就没有可选项。皮肤照常能出 ——
    // 配方由文本模型出 JSON，本地渲染成像素，图像取色只是额外的取色一步。
    final noImageHere =
        imagePresetById(newProvider) != null &&
        _imageOptionsFor(newProvider).isEmpty;
    final message = noImageHere
        ? '已切换到$label：这家不提供生图接口，图像模型已留空；'
              '皮肤仍由配方模型出配方、本地渲染，照常能生成。'
        : '已切换到$label：皮肤生成模型与皮肤图像模型已清空，'
              '请重新在下面两个下拉里选择。';
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 6)),
    );
  }

  /// 模型选择：预设供应商给下拉清单，选「自定义」才出文本框手填。
  ///
  /// 为什么要两态而不是「下拉里塞一个可编辑项」：Flutter 的 DropdownButtonFormField
  /// 没有内置可编辑模式，硬做要自己起 Overlay。宁可显式切成两态，行为更好理解。
  Widget _buildModelPicker() {
    final preset = presetById(_apiPreset);
    final cur = _modelCtl.text.trim();

    // 预设为「自定义」或该预设没有清单：只出手填框。
    if (preset == null || preset.models.isEmpty) {
      return TextField(
        key: const Key('settings_model_custom'),
        controller: _modelCtl,
        onChanged: (_) => _schedulePersist(),
        decoration: const InputDecoration(
          labelText: '模型名称',
          hintText: '自行填写，例如 gpt-4o-mini / deepseek-flash',
          border: OutlineInputBorder(),
        ),
      );
    }

    // 值不在清单里（早先手填的 / 厂商新增型号）时把它插到最前，
    // 否则 DropdownButtonFormField 会因为 initialValue 不在 items 里而断言失败。
    final choices = modelChoicesFor(_apiPreset, cur);
    final selected = _customModel ? _kCustomModel : cur;
    final safeSelected = selected.isNotEmpty && selected != _kCustomModel
        ? (choices.models.contains(selected) ? selected : choices.models.first)
        : _kCustomModel;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const Key('settings_model_choice'),
          isExpanded: true,
          initialValue: safeSelected,
          decoration: const InputDecoration(
            labelText: '模型',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem(
              value: _kCustomModel,
              child: Text('自定义（手填）'),
            ),
            for (final m in choices.models)
              DropdownMenuItem(
                value: m,
                child: Text(presetModelLabel(_apiPreset, m)),
              ),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() {
              if (v == _kCustomModel) {
                _customModel = true;
                // 进入手填时保留原值作起点，用户可改可删。
              } else {
                _customModel = false;
                _modelCtl.text = v;
              }
            });
            _schedulePersist();
          },
        ),
        if (_customModel) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('settings_model_custom'),
            controller: _modelCtl,
            onChanged: (_) => _schedulePersist(),
            decoration: const InputDecoration(
              labelText: '模型名称',
              hintText: '该供应商支持的任意型号',
              border: OutlineInputBorder(),
            ),
          ),
        ] else if (choices.includesCustom) ...[
          const SizedBox(height: 6),
          Text(
            '当前型号不在预设清单内，已作为选项保留；重新选一项即可覆盖。',
            style: TextStyle(fontSize: 11, color: McColors.of(context).muted),
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                _modelFetchHint,
                style: TextStyle(
                  fontSize: 11,
                  color: _modelFetchState == _ModelFetchState.error
                      ? McColors.of(context).gold
                      : McColors.of(context).muted,
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              key: const Key('settings_refresh_models'),
              onPressed: _fetchingModels ? null : _fetchModels,
              icon: _fetchingModels
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 15),
              label: const Text('刷新列表', style: TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
          ],
        ),
        if (_remoteModels.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in _remoteModels.take(30))
                InkWell(
                  key: Key('settings_remote_model_${m.id}'),
                  onTap: () {
                    setState(() {
                      _modelCtl.text = m.id;
                      _customModel = false;
                    });
                    _schedulePersist();
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: m.id == _modelCtl.text.trim()
                          ? McColors.of(context).grass.withValues(alpha: 0.18)
                          : McColors.of(context).card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: m.id == _modelCtl.text.trim()
                            ? McColors.of(context).grass
                            : McColors.of(context).line,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          m.id,
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                          ),
                        ),
                        if (m.priceLabel.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Text(
                            m.priceLabel,
                            style: TextStyle(
                              fontSize: 10,
                              color: McColors.of(context).muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (_remoteModels.length > 30)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '（只显示最新 30 个，共 ${_remoteModels.length} 个；'
                '已按新→旧排序；价格为 ¥/百万 token 参考值）',
                style: TextStyle(
                  fontSize: 10.5,
                  color: McColors.of(context).muted,
                ),
              ),
            ),
        ],
      ],
    );
  }

  /// 某供应商的文生图模型清单（未知供应商返回空表）。
  static List<T2iModelOption> _imageOptionsFor(String provider) =>
      kT2iModelOptions[provider] ?? const <T2iModelOption>[];

  /// 皮肤图像模型（可选）：第二个模型槽，image / 多模态。
  ///
  /// 与上面那个配方模型是两件事：配方模型读文字、出 JSON 配方；图像模型看
  /// 画面、提供配色事实。两个都配了才是「双模型」；只配配方模型就是原来的
  /// 纯文字链路，行为完全不变。
  ///
  /// 供应商不再由这里选：它由翻译接口地址推导（见
  /// `AppConfig.effectiveImageProvider`）。UI 只摊开「跟随的是哪一家」，让人
  /// 一眼知道模型名该填哪一家的货。
  Widget _buildImageModelPicker(McColors c) {
    final provider = widget.cfg.effectiveImageProvider;
    final opts = _imageOptionsFor(provider);
    final ids = opts.map((o) => o.model).toList();
    final cur = _imgModelCtl.text.trim();
    // 认不出的网关没有内置清单，不能凭空填一个别家的模型名（必然 404），
    // 只给空着让用户自己填。
    final fallback = opts.isEmpty ? '' : opts.first.model;
    final effective = cur.isEmpty ? fallback : cur;
    final selected = (_customImgModel || !ids.contains(cur))
        ? _kCustomModel
        : cur;
    final providerLabel =
        imagePresetById(provider)?.label.split('（').first ??
        (provider.isEmpty ? '未配置' : '自定义兼容接口');
    // 翻译接口那家根本不提供生图（如 DeepSeek 官方）：开关直接禁用，
    // 而不是让人打开后每次静默跳过。
    final noImageHere = provider.isNotEmpty && opts.isEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const Key('settings_image_model_provider'),
          contentPadding: EdgeInsets.zero,
          value: _imgEnabled && !noImageHere,
          title: const Text('启用图像取色（跟随翻译供应商）'),
          subtitle: Text(
            '供应商：$providerLabel · 地址与 Key 与翻译接口同一份，不能分家',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          onChanged: noImageHere
              ? null
              : (v) {
                  setState(() {
                    _imgEnabled = v;
                    _customImgModel = false;
                    _imgModelCtl.text = v ? fallback : '';
                  });
                  _schedulePersist();
                },
        ),
        if (noImageHere)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '$providerLabel 不提供生图接口 —— 「图像模型」这一项就留空，'
              '不影响出皮肤：配方由上面的皮肤配方模型（LLM）出 JSON、本地渲染成像素，'
              '图像取色只是额外多一步。真要开它再把翻译接口换到'
              '硅基流动 / 通义万相 / 智谱 / OpenAI 中的任意一家。',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ),
        if (_imgEnabled && !noImageHere) ...[
          const SizedBox(height: 4),
          if (opts.isNotEmpty)
            DropdownButtonFormField<String>(
              key: const Key('settings_image_model_choice'),
              isExpanded: true,
              initialValue: selected,
              decoration: const InputDecoration(
                labelText: '图像模型',
                border: OutlineInputBorder(),
              ),
              items: [
                const DropdownMenuItem(
                  value: _kCustomModel,
                  child: Text('自定义（手填）'),
                ),
                for (final o in opts)
                  DropdownMenuItem(value: o.model, child: Text(o.label)),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  if (v == _kCustomModel) {
                    _customImgModel = true;
                  } else {
                    _customImgModel = false;
                    _imgModelCtl.text = v;
                  }
                });
                _schedulePersist();
              },
            ),
          if (_customImgModel || opts.isEmpty) ...[
            const SizedBox(height: 8),
            TextField(
              key: const Key('settings_image_model_custom'),
              controller: _imgModelCtl,
              onChanged: (_) {
                setState(() {});
                _schedulePersist();
              },
              decoration: InputDecoration(
                labelText: '图像模型名称',
                hintText: '兼容 images 接口的模型 id',
                helperText: '必须是 $providerLabel 这家提供的模型',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 8),
          _buildImageKeyRow(c),
          if (cur.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '还没填图像模型名 —— 现在不会调用图像接口（链路照常按纯文字配方跑）。',
                style: TextStyle(fontSize: 11, color: c.gold),
              ),
            ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.palette, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '开启后会先用它画一张角色立绘，从图里采主色，再把配色作为硬约束交给'
                  '配方模型（治「钢铁侠画成棕色」这类错色）。出图或取色失败会自动跳过，'
                  '不影响生成。每次生成会多一次图像调用（按张计费）。',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
            ],
          ),
          if (opts.any((o) => o.note.isNotEmpty)) ...[
            const SizedBox(height: 4),
            Text(
              opts
                  .firstWhere(
                    (o) => o.model == effective,
                    orElse: () => opts.first,
                  )
                  .note,
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
        ],
      ],
    );
  }

  /// 图像接口的密钥行。
  ///
  /// 全系统只有一把 Key（翻译 / 皮肤设计 / 视觉审查 / 图像取色 / 复核），
  /// 这里不再给输入框，只把「当前这把是谁」摊开给用户看。地址也已经跟着翻译
  /// 接口走，所以不存在「跨供应商发错 Key」这条坑了。
  Widget _buildImageKeyRow(McColors c) {
    final shared = _keyCtl.text.trim();
    final masked = shared.length >= 4
        ? '****${shared.substring(shared.length - 4)}'
        : (shared.isEmpty ? '未填写' : '****');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('settings_image_model_key_shared'),
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
          decoration: BoxDecoration(
            border: Border.all(color: c.muted.withValues(alpha: 0.5)),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              Icon(Icons.key, size: 15, color: c.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '图像接口密钥：复用翻译接口的 Key（$masked），全系统共用这一把',
                  style: TextStyle(fontSize: 13, color: c.muted),
                ),
              ),
            ],
          ),
        ),
        if (shared.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '翻译接口还没填 Key，图像接口调不起来 —— 先在「OpenAI 兼容接口」里把 Key 填上。',
              style: TextStyle(fontSize: 11, color: c.gold),
            ),
          ),
      ],
    );
  }

  /// 皮肤生成模型选择。
  ///
  /// 默认就是**跟随翻译模型**（同一个模型、同一家、同一把 Key），这是「尽量
  /// 保持一致」的落地：不额外配就能跑，出问题时也只有一处可查。
  ///
  /// 为什么还留一个独立槽：汉化追求省钱会用小模型，而小模型（如 Qwen2.5-7B）
  /// 认不出中文 IP 名、同一角色多次生成配色会飘，扩写出配方质量明显更差。
  /// 所以允许单独换一个强模型，并在弱模型上给出明确提醒 —— 但不强制。
  Widget _buildExpandModelPicker(McColors c) {
    final provider = expandProviderForPreset(_apiPreset);
    final opts = expandModelOptionsForUi(provider);
    final ids = opts.map((o) => o.model).toList();
    final cur = _expandModelCtl.text.trim();
    final translationModel = widget.cfg.engine.model.trim();
    // 真正生效的值：留空 = 翻译模型（见 skinDesignModel）。
    final effective = cur.isEmpty ? translationModel : cur;
    final selected = cur.isEmpty
        ? _kFollowModel
        : (_customExpandModel || !ids.contains(cur) ? _kCustomModel : cur);
    final strength = strengthOfExpandModel(effective);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const Key('settings_expand_model_choice'),
          isExpanded: true,
          initialValue: selected,
          decoration: const InputDecoration(
            labelText: '皮肤配方模型（LLM / 多模态）',
            border: OutlineInputBorder(),
          ),
          items: [
            DropdownMenuItem(
              value: _kFollowModel,
              child: Text(
                translationModel.isEmpty
                    ? '跟随翻译模型'
                    : '跟随翻译模型（$translationModel）',
              ),
            ),
            for (final o in opts)
              DropdownMenuItem(
                value: o.model,
                child: Text('${o.valuePick ? '⭐ ' : ''}${o.label}'),
              ),
            const DropdownMenuItem(
              value: _kCustomModel,
              child: Text('自定义（手填）'),
            ),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() {
              if (v == _kFollowModel) {
                _customExpandModel = false;
                _expandModelCtl.text = '';
              } else if (v == _kCustomModel) {
                _customExpandModel = true;
              } else {
                _customExpandModel = false;
                _expandModelCtl.text = v;
              }
            });
            _schedulePersist();
          },
        ),
        if (_customExpandModel) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('settings_expand_model_custom'),
            controller: _expandModelCtl,
            onChanged: (_) => _schedulePersist(),
            decoration: const InputDecoration(
              labelText: '皮肤生成模型名称',
              hintText: '兼容 chat 接口的模型 id',
              border: OutlineInputBorder(),
            ),
          ),
        ],
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              strength == ExpandStrength.weak
                  ? Icons.warning_amber_rounded
                  : Icons.check_circle_outline,
              size: 14,
              color: strength == ExpandStrength.weak ? c.gold : c.grass,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                cur.isEmpty
                    ? '${expandStrengthHint(strength)}（当前跟随翻译模型，'
                          '同一把 Key、同一处配置；要更稳的配色可在上面单挑⭐强模型）'
                    : expandStrengthHint(strength),
                style: TextStyle(
                  fontSize: 11,
                  color: strength == ExpandStrength.weak ? c.gold : c.muted,
                ),
              ),
            ),
          ],
        ),
        if (opts.any((o) => o.priceLabel.isNotEmpty)) ...[
          const SizedBox(height: 4),
          Text(
            '价格为 ¥/百万 token 参考值；汉化模型可以省钱用小模型，皮肤生成建议用⭐强模型锁配色。',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ],
      ],
    );
  }

  String get _modelFetchHint => switch (_modelFetchState) {
    _ModelFetchState.idle => '预设清单是内置的；点「刷新列表」可读取该账号真实可用的型号（按新→旧排序，带价格）。',
    _ModelFetchState.loading => '正在请求模型列表…',
    _ModelFetchState.ok => '已读取 ${_remoteModels.length} 个型号，最新的排在最前，点一下即可切换。',
    _ModelFetchState.error => '拉取失败（该接口可能不提供 /models，或 Key 无权读取）。',
  };

  /// 拉取当前接口的真实模型列表。
  ///
  /// **不消耗推理额度**：`/models` 只是元数据接口，不计 token。
  Future<void> _fetchModels() async {
    final base = _baseCtl.text.trim();
    final key = _keyCtl.text.trim().isEmpty
        ? widget.cfg.engine.apiKey.trim()
        : _keyCtl.text.trim();
    if (base.isEmpty || key.isEmpty) {
      widget.onLog('请先填写 API 地址与密钥，再刷新模型列表。');
      return;
    }
    setState(() {
      _fetchingModels = true;
      _modelFetchState = _ModelFetchState.loading;
    });
    try {
      final models = await fetchModelList(baseUrl: base, apiKey: key);
      if (!mounted) return;
      setState(() {
        _remoteModels = models;
        _modelFetchState = _ModelFetchState.ok;
      });
      widget.onLog('已读取 ${models.length} 个可用模型（按新→旧排序）。');
    } catch (e) {
      if (!mounted) return;
      setState(() => _modelFetchState = _ModelFetchState.error);
      widget.onLog('拉取模型列表失败：$e');
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  /// 点「编辑」：先弹出风险警告，确认后才解锁输入框。
  Future<void> _requestPromptEdit() async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑系统提示词', style: TextStyle(fontSize: 15)),
        content: const SingleChildScrollView(
          child: Text(
            kSystemPromptEditWarning,
            style: TextStyle(fontSize: 12.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('我已知晓，继续编辑'),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    setState(() => _promptUnlocked = true);
  }

  /// 点「保存」：把草稿提交为已保存值、落盘并重新锁定。
  void _savePrompt() {
    if (!_promptUnlocked) return;
    final text = _promptCtl.text.trim();
    setState(() {
      _savedPrompt = text.isEmpty ? defaultSystemPrompt : text;
      _promptCtl.text = _savedPrompt;
      _promptUnlocked = false;
    });
    _persist();
    if (mounted) widget.onLog('系统提示词已保存');
  }

  /// 点「恢复默认」：写回内置提示词、落盘并重新锁定（编辑中也可用）。
  void _resetPrompt() {
    setState(() {
      _savedPrompt = defaultSystemPrompt;
      _promptCtl.text = defaultSystemPrompt;
      _promptUnlocked = false;
    });
    _persist();
    if (mounted) widget.onLog('系统提示词已恢复默认');
  }

  /// 点「编辑」：说明当前 Key 状态后解锁输入框。
  Future<void> _requestCfKeyEdit() async {
    final agreed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          '编辑 CurseForge API Key',
          style: TextStyle(fontSize: 15),
        ),
        content: const SingleChildScrollView(
          child: Text(
            '当前默认使用内置的社区公开 Key（Prism 等开源启动器通用），留空即可，无需申请。\n\n'
            '可填入自己的 Key：镜像没同步新 Mod 时会回退官方 API，下载统计也归属你自己。\n\n'
            '修改后必须点「确认」才会生效；点「重置默认」恢复为公开 Key。',
            style: TextStyle(fontSize: 12.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('继续编辑'),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    setState(() => _cfKeyUnlocked = true);
  }

  /// 点「确认」：提交草稿、落盘并重新锁定。填入公开 Key 等同于恢复默认。
  ///
  /// 支持一次填多枚（每行一枚，或逗号 / 分号分隔）。CF 的限流按 Key 计，
  /// 多枚轮换能把整包补下从「撞 429 就停」变成「换一枚继续跑」。
  /// 只做宽松校验（长度、无空格）：Key 的真实有效性由 CF 返回 401/403 判定，
  /// 本地按格式猜反而容易把有效 Key 拦掉。
  void _confirmCfKey() {
    if (!_cfKeyUnlocked) return;
    final parsed = parseCfApiKeys(_cfKeyCtl.text)
        .where((k) => k != kCommunityCfApiKey)
        .toList();
    final normalized = parsed.join('\n');
    setState(() {
      _savedCfKey = normalized;
      _cfKeyCtl.text = _cfKeyDisplay;
      _cfKeyUnlocked = false;
    });
    _persist();
    if (mounted) {
      widget.onLog('CurseForge API Key 已保存');
      if (parsed.length > 1) {
        widget.onLog('已配置 ${parsed.length} 枚 Key，撞限流时自动轮换');
      }
    }
  }

  /// 点「重置默认」：清空自定义 Key（回落到内置公开 Key）、落盘并锁定。
  void _resetCfKey() {
    setState(() {
      _savedCfKey = '';
      _cfKeyCtl.text = kCommunityCfApiKey;
      _cfKeyUnlocked = false;
    });
    _persist();
    if (mounted) widget.onLog('CurseForge API Key 已重置为公开 Key');
  }

  /// 一条路径配置：输入框 + 浏览 + 恢复默认。
  /// [defaultValue] 是恢复按钮要填回的内置默认路径（可为空串）。
  Future<void> _openFolder(String path) async {
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      if (Platform.isWindows) {
        await Process.run('explorer', [path]);
      } else {
        await Process.run('open', [path]);
      }
    } catch (e) {
      widget.onLog('打开目录失败：$e');
    }
  }

  /// 路径行（效果图 31）：左侧标题+说明，中间路径框，右侧「更改 / 打开 / 恢复默认」。
  Widget _pathRowV2({
    required String label,
    required String subtitle,
    TextEditingController? ctl,
    String readOnlyPath = '',
    String defaultValue = '',
    void Function(String value)? apply,
    String? pickerTitle,
  }) {
    final c = McColors.of(context);
    final editable = ctl != null && apply != null;
    final display = editable ? ctl.text : readOnlyPath;
    final canReset = editable && display != defaultValue;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 188,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 10, color: c.muted, height: 1.25),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2),
              ),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, size: 15, color: c.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: editable
                        ? TextField(
                            controller: ctl,
                            onChanged: (v) {
                              apply(v);
                              _schedulePersist();
                            },
                            decoration: const InputDecoration(
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              isDense: true,
                              contentPadding: EdgeInsets.zero,
                            ),
                            style: TextStyle(fontSize: 11.5, color: c.text),
                          )
                        : Text(
                            display,
                            style: TextStyle(fontSize: 11.5, color: c.text2),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 34,
            child: TextButton(
              onPressed: editable
                  ? () async {
                      final dir = await FilePicker.platform.getDirectoryPath(
                        dialogTitle: pickerTitle ?? '选择$label',
                      );
                      if (dir == null || !mounted) return;
                      ctl.text = dir;
                      apply(dir);
                      _persist();
                    }
                  : null,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('更改', style: TextStyle(fontSize: 11)),
            ),
          ),
          SizedBox(
            width: 34,
            child: TextButton(
              onPressed: () => _openFolder(display),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('打开', style: TextStyle(fontSize: 11)),
            ),
          ),
          SizedBox(
            width: 52,
            child: TextButton(
              onPressed: canReset
                  ? () {
                      ctl.text = defaultValue;
                      apply(defaultValue);
                      _persist();
                    }
                  : null,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('恢复默认', style: TextStyle(fontSize: 11)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pathGroupTitle(McColors c, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: c.muted,
        ),
      ),
    );
  }

  /// 路径与存储（效果图 31）：按「应用数据 / 游戏与下载 / 运行创作导出」三组。
  Widget _downloadPathsBlock() {
    final c = McColors.of(context);
    final cfg = widget.cfg;
    final sep = Platform.pathSeparator;
    final gameRootDefault = _defaultGameRoot();
    final gameRoot = cfg.gameCenterRoot(gameRootDefault);
    final installDir = AppConfig.appInstallDir();
    final gcSuspect = AppConfig.gameCenterDirSuspect(cfg.gameCenterDownloadDir);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _pathGroupTitle(c, '应用数据'),
        _pathRowV2(
          label: '应用数据目录',
          subtitle: '配置、词库、日志、皮肤缓存',
          readOnlyPath: cfg.dataDir,
        ),
        _pathGroupTitle(c, '游戏与下载'),
        _pathRowV2(
          label: '默认游戏根目录',
          subtitle: '扫描和查找游戏版本',
          ctl: _gameCenterDirCtl,
          defaultValue: gameRootDefault,
          apply: (v) =>
              cfg.gameCenterDownloadDir = _storeOrEmpty(v, _defaultGameRoot()),
        ),
        if (gcSuspect != null)
          Container(
            margin: const EdgeInsets.fromLTRB(198, 0, 0, 6),
            padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
            decoration: BoxDecoration(
              color: c.gold.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.gold.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '这一项按设计应指向游戏根（.minecraft），当前值可能不是。'
                  '若下载落空，多半是这里填错了。',
                  style: TextStyle(fontSize: 11, color: c.gold),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () {
                        setState(() {
                          _gameCenterDirCtl.text = gcSuspect;
                          cfg.gameCenterDownloadDir = gcSuspect;
                        });
                        _persist();
                      },
                      child: Text(
                        '改为 $gcSuspect',
                        style: const TextStyle(fontSize: 10.5),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _gameCenterDirCtl.text = '';
                          cfg.gameCenterDownloadDir = '';
                        });
                        _persist();
                      },
                      child: const Text(
                        '清空跟随默认',
                        style: TextStyle(fontSize: 10.5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        _pathRowV2(
          label: '原版游戏安装目录',
          subtitle: '原版与加载器版本保存在其下 versions',
          readOnlyPath: '$gameRoot${sep}versions',
        ),
        _pathRowV2(
          label: '资源下载目录',
          subtitle: 'Mod、资源包、光影和数据包',
          ctl: _resourceDirCtl,
          defaultValue: AppConfig.resourceDownloadDefault(),
          apply: (v) => cfg.resourceDownloadDir = _storeOrEmpty(
            v,
            AppConfig.resourceDownloadDefault(),
          ),
        ),
        _pathRowV2(
          label: '整合包下载目录',
          subtitle: '下载的 .mrpack 与整合包 zip',
          ctl: _modpackDownloadDirCtl,
          defaultValue: AppConfig.modpackDownloadDefault(),
          apply: (v) => cfg.modpackDownloadDir = _storeOrEmpty(
            v,
            AppConfig.modpackDownloadDefault(),
          ),
        ),
        _pathRowV2(
          label: '整合包安装目录',
          subtitle: '安装后的整合包实例',
          ctl: _modpackInstallDirCtl,
          defaultValue: AppConfig.modpackInstallDefault(),
          apply: (v) => cfg.modpackInstallDir = _storeOrEmpty(
            v,
            AppConfig.modpackInstallDefault(),
          ),
        ),
        _pathGroupTitle(c, '运行、创作与导出'),
        _pathRowV2(
          label: 'Java 运行时目录',
          subtitle: '自动下载的 JDK / JRE 保存在这里',
          readOnlyPath: '$installDir${sep}java',
        ),
        _pathRowV2(
          label: '皮肤库目录',
          subtitle: '导入、下载与生成的本地皮肤',
          readOnlyPath: '${cfg.dataDir}${sep}skins',
        ),
        _pathRowV2(
          label: '备份与导出默认目录',
          subtitle: '实例备份、配置备份和打包产物',
          readOnlyPath: '${cfg.dataDir}${sep}backups',
        ),
        _pathRowV2(
          label: '汉化资源包默认导出',
          subtitle: '新建汉化任务时预填的保存位置',
          readOnlyPath: '$installDir${sep}exports${sep}resourcepacks',
        ),
      ],
    );
  }

  ({int total, int bytes}) _snapshotUsage() {
    final dir = Directory(widget.cfg.dataDir);
    if (!dir.existsSync()) return (total: 0, bytes: 0);
    var total = 0;
    var bytes = 0;
    try {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        final matched = kSnapshotRules.any(
          (r) => RegExp(r.pattern).hasMatch(name),
        );
        if (!matched && !isPinnedBackup(name)) continue;
        total++;
        try {
          bytes += e.lengthSync();
        } catch (_) {}
      }
    } catch (_) {}
    return (total: total, bytes: bytes);
  }

  Widget _actionTile(
    McColors c, {
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    return Material(
      color: c.card,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            children: [
              Icon(icon, size: 17, color: c.text2),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }

  Widget _dataSectionHeader(McColors c, String title, String right) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const Spacer(),
          Text(right, style: TextStyle(fontSize: 10.5, color: c.muted)),
        ],
      ),
    );
  }

  Widget _snapshotStatCard(
    McColors c, {
    required String label,
    required String value,
    required String caption,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: c.page.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.line2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: c.text,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              caption,
              style: TextStyle(fontSize: 9.5, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  /// 数据与备份（效果图 32）。
  Widget _dataBackupBlock() {
    final c = McColors.of(context);
    final usage = _snapshotUsage();
    final keepRolling = kSnapshotRules[0].keep;
    final keepFix = kSnapshotRules[1].keep;
    final keepConfig = kSnapshotRules[2].keep;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dataSectionHeader(c, '应用配置备份', '可跨设备恢复'),
        Row(
          children: [
            Expanded(
              child: _actionTile(
                c,
                icon: Icons.save_outlined,
                title: '备份配置',
                subtitle: '生成脱敏 zip：配置、用户词库、皮肤元数据',
                onTap: _backupConfig,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _actionTile(
                c,
                icon: Icons.settings_backup_restore,
                title: '导入配置备份',
                subtitle: '先预览覆盖清单，覆盖前自动保留旧文件',
                onTap: _importConfig,
              ),
            ),
          ],
        ),
        if (_configBackupResult.isNotEmpty) ...[
          const SizedBox(height: 8),
          _configResultCard(),
        ],
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: c.gold.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(Icons.verified_user_outlined, size: 15, color: c.gold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '配置备份不包含明文 API Key、密码和邮箱凭据。换机恢复后，需要在“翻译服务”和“账户”中重新填写。',
                  style: TextStyle(fontSize: 11, color: c.gold),
                ),
              ),
            ],
          ),
        ),
        _dataSectionHeader(c, '词库与配置快照', '自动保留策略'),
        Row(
          children: [
            _snapshotStatCard(
              c,
              label: '词库滚动快照',
              value: '最近 $keepRolling 份',
              caption: '自动回收超额文件',
            ),
            const SizedBox(width: 8),
            _snapshotStatCard(
              c,
              label: '词库修复备份',
              value: '$keepFix 份',
              caption: '审计与自动修复前',
            ),
            const SizedBox(width: 8),
            _snapshotStatCard(
              c,
              label: '配置备份',
              value: '$keepConfig 份',
              caption: 'config.before_*',
            ),
            const SizedBox(width: 8),
            _snapshotStatCard(
              c,
              label: '固定回退点',
              value: '1 份',
              caption: 'glossary.backup.json',
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _actionTile(
                c,
                icon: Icons.folder_open_outlined,
                title: '查看快照占用',
                subtitle:
                    '当前共 ${usage.total} 份 · 约 ${formatSnapshotBytes(usage.bytes)}',
                onTap: () => _openFolder(widget.cfg.dataDir),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _actionTile(
                c,
                icon: _cleaning
                    ? Icons.hourglass_top_outlined
                    : Icons.cleaning_services_outlined,
                title: _cleaning ? '清理中…' : '立即清理超出策略的备份',
                subtitle: _snapPlan.isEmpty
                    ? '备份数量都在保留范围内；固定回退点永不自动删除'
                    : '可清理 ${_snapPlan.toDelete.length} 个 · 释放 ${formatSnapshotBytes(_snapPlan.freedBytes)}',
                onTap: _cleaning || _snapPlan.isEmpty ? null : _cleanSnapshots,
                trailing: _cleaning
                    ? TextButton(
                        onPressed: () {
                          _cleanTask?.cancel();
                          if (mounted) setState(() => _snapResult = '正在取消…');
                        },
                        child: const Text('取消'),
                      )
                    : null,
              ),
            ),
          ],
        ),
        if (_snapResult.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            _snapResult,
            style: TextStyle(
              fontSize: 11.5,
              color: _snapPlan.isEmpty ? c.muted : Colors.orange.shade700,
            ),
          ),
        ],
        _dataSectionHeader(c, '使用统计与隐私', '仅统计设备数'),
        Container(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '匿名使用统计',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: c.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _usageResult.isNotEmpty
                                ? _usageResult
                                : _usageCount == null
                                ? (_usageLoading ? '正在读取…' : '尚未读取')
                                : '累计 $_usageCount 台设备 · 不含账号、IP、路径',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: widget.cfg.usageStatsEnabled,
                      onChanged: _toggleUsageStats,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.line2),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '手动刷新统计数字',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c.text2,
                        ),
                      ),
                    ),
                    Text(
                      '需要联网',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: _usageLoading ? null : _refreshUsageCount,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      child: Text(
                        _usageLoading ? '刷新中…' : '刷新',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: c.grassSoft.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(Icons.shield_outlined, size: 15, color: c.grassDeep),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '关闭后不再上报。随机设备 ID 只用于服务端去重计数，不写访问日志。',
                  style: TextStyle(fontSize: 11, color: c.grassDeep),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openUrl(String url) async {
    if (!isHttpUrl(url)) {
      widget.onLog('打开链接失败：不是有效的 http(s) 地址');
      return;
    }
    await openWebUrl(url);
  }

  Future<void> _checkUpdate() async {
    // 用户没填时用内置默认地址（开箱即用）。
    var url = _updateUrlCtl.text.trim();
    if (url.isEmpty) url = kDefaultUpdateUrl;
    if (url.isEmpty) {
      setState(
        () => _updateResult =
            '尚未配置更新地址。可填一个返回纯 JSON 的直链，'
            '例如自己 GitHub 公开仓库的 raw 链接；'
            'version.json 格式见本页说明。或直接从上方「打开下载页」获取最新版。',
      );
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      setState(() => _updateResult = '地址需以 http:// 或 https:// 开头');
      return;
    }
    // 地址随设置一起持久化，避免每次重新输入。
    widget.cfg.updateUrl = url;
    widget.cfg.saveConfig();
    setState(() {
      _checkingUpdate = true;
      _updateResult = '正在检查更新…';
    });
    try {
      final info = await checkForUpdateWithFallback(url, kAppVersionShort);
      if (!mounted) return;
      setState(() {
        _officialSha256 = info?.sha256 ?? '';
        _lastShaCheck = null;
        _updateResult = info == null
            ? '✅ 已是最新版本（v$kAppVersionShort）'
            : '🆕 发现新版本 v${info.version}'
                  '${info.notes.isNotEmpty ? '\n${info.notes}' : ''}'
                  '${info.url.isNotEmpty ? '\n下载地址：${info.url}' : ''}'
                  '${info.sha256.isNotEmpty ? '\n官方 SHA256：${info.sha256}\n（下载后可用下方「校验安装包」核对完整性）' : ''}';
        // 发现新版本且 version.json 提供了下载地址时，自动填入下载页输入框，
        // 让「打开下载页」一键可用，无需用户手动复制 URL。
        if (info != null && info.url.isNotEmpty) {
          _downloadUrlCtl.text = info.url;
          widget.cfg.downloadUrl = info.url;
          widget.cfg.saveConfig();
        }
        // version.json 可单独指定便携版下载页；没有就用内置常量。
        if (info != null && info.portableUrl.isNotEmpty) {
          _portableUrl = info.portableUrl;
        }
      });
      widget.onLog(info == null ? '检查更新：已是最新' : '检查更新：发现 v${info.version}');
      // 发现新版且有直链时直接下载安装，不再只停在「提示 + 手动打开下载页」。
      // 不 await：让「检查中」状态立刻结束，后续进度由 _autoUpdateStatus 接管。
      if (info != null) _autoUpdate(info);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      setState(() => _updateResult = '检查失败：$msg\n（请确认地址可访问且返回 version.json）');
      widget.onLog('检查更新失败：$msg');
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  /// 发现新版后自动下载安装包、校验官方哈希并启动安装程序。
  ///
  /// 没有直链（例如自建更新源只给了分享页）时只写状态，不打断手动下载入口。
  Future<void> _autoUpdate(UpdateInfo info) async {
    if (info.installerDownloadUrl.isEmpty) {
      if (!mounted) return;
      setState(() => _autoUpdateStatus = '新版本未提供安装包直链，请点「打开下载页」手动安装。');
      widget.onLog('自动更新：无安装包直链，转手动下载');
      return;
    }
    if (!mounted) return;
    setState(() {
      _autoUpdating = true;
      _autoUpdateProgress = 0;
      _autoUpdateStatus = '正在准备下载 v${info.version}…';
    });

    final saveDir = '${widget.cfg.dataDir}${Platform.pathSeparator}updates';
    const updater = AutoUpdater();
    final result = await updater.run(
      info: info,
      saveDir: saveDir,
      onProgress: (step, downloaded, total) {
        if (!mounted) return;
        setState(() {
          switch (step) {
            case AutoUpdateStep.preparing:
              _autoUpdateStatus = '正在准备下载 v${info.version}…';
            case AutoUpdateStep.downloading:
              _autoUpdateProgress = total > 0
                  ? (downloaded / total).clamp(0.0, 1.0).toDouble()
                  : 0;
              _autoUpdateStatus = total > 0
                  ? '正在下载 v${info.version}：'
                        '${(_autoUpdateProgress * 100).toStringAsFixed(0)}%'
                  : '正在下载 v${info.version}：'
                        '${(downloaded / 1024 / 1024).toStringAsFixed(1)} MB';
            case AutoUpdateStep.verifying:
              _autoUpdateStatus = '正在校验安装包…';
            case AutoUpdateStep.launching:
              _autoUpdateStatus = '正在启动安装程序…';
            case AutoUpdateStep.done:
            case AutoUpdateStep.failed:
              break;
          }
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _autoUpdating = false;
      _autoUpdateStatus = result.message;
      if (result.ok) _autoUpdateProgress = 1;
    });
    widget.onLog('自动更新：${result.step.name} · ${result.message}');
  }

  /// 选择本地安装包并与 version.json 提供的官方 SHA256 比对。
  Future<void> _verifyInstaller() async {
    if (_officialSha256.isEmpty) {
      setState(
        () => _updateResult =
            '尚未获取官方 SHA256。请先点「检查更新」，确认 version.json 含 sha256 字段后再校验。',
      );
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['exe'],
      dialogTitle: '选择已下载的安装包',
    );
    final path = result?.files.single.path;
    if (path == null) return;
    setState(() {
      _verifyingInstaller = true;
      _updateResult = '正在计算安装包 SHA256…';
    });
    try {
      final check = await verifyInstallerSha256(path, _officialSha256);
      if (!mounted) return;
      final name = result!.files.single.name;
      setState(() {
        _lastShaCheck = check;
        _updateResult = formatSha256CheckMessage(
          check,
          fileName: name,
          officialSha256: _officialSha256,
          downloadUrl: _downloadUrlCtl.text.trim().isEmpty
              ? kDefaultDownloadUrl
              : _downloadUrlCtl.text.trim(),
        );
      });
      widget.onLog('安装包校验：${check.name} · $name');
    } catch (e) {
      if (!mounted) return;
      setState(() => _updateResult = '校验失败：$e');
      widget.onLog('安装包校验失败：$e');
    } finally {
      if (mounted) setState(() => _verifyingInstaller = false);
    }
  }

  /// 「关于」区块：品牌 + 一站式定位 + 版本 + 活跃维护信号 + 更新日志入口。
  Widget _aboutUpdateBlock(BuildContext context) {
    final c = McColors.of(context);
    final glossaryCounts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _brandCard(context),
        const SizedBox(height: 10),
        _updateCard(c),
      ],
    );
    final right = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _helpCard(c),
        const SizedBox(height: 10),
        _licenseCard(c),
        const SizedBox(height: 10),
        _changelogCard(c, glossaryCounts),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 820) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [left, const SizedBox(height: 10), right],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 6, child: left),
            const SizedBox(width: 12),
            Expanded(flex: 5, child: right),
          ],
        );
      },
    );
  }

  Widget _brandCard(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        color: c.grassSoft.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.grass.withValues(alpha: 0.18)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const McBrandMark(size: 50),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MC 汉化启动器',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '版本 v$kAppVersionShort · Windows 10 / 11 · x64',
                  style: TextStyle(fontSize: 11, color: c.text2),
                ),
                const SizedBox(height: 2),
                Text(
                  '启动、下载、整合包、汉化与配套工具 · 一站式',
                  style: TextStyle(fontSize: 11, color: c.text2),
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 12,
                  runSpacing: 2,
                  children: [
                    Text(
                      '最后更新 $kLastUpdated',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                    Text(
                      '持续维护中 · 意见反馈 QQ 1329915479',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cardBox(
    McColors c, {
    required Widget child,
    EdgeInsetsGeometry? padding,
  }) {
    return Container(
      padding: padding ?? const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: child,
    );
  }

  Widget _cardTitle(McColors c, String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: c.text,
      ),
    );
  }

  Widget _updateCard(McColors c) {
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(c, '检查更新'),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '启动时自动检查',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '仅发现新版本时提示',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              Transform.scale(
                scale: 0.82,
                child: Switch(
                  value: widget.cfg.autoCheckUpdate,
                  onChanged: _toggleAutoCheckUpdate,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const Key('settings_check_update'),
                onPressed: _checkingUpdate ? null : _checkUpdate,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                icon: _checkingUpdate
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.system_update_alt, size: 15),
                label: Text(
                  _checkingUpdate ? '检查中' : '检查更新',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () {
                  final u = _downloadUrlCtl.text.trim();
                  if (u.isEmpty) {
                    setState(() => _updateResult = '请先填写下载页地址');
                    return;
                  }
                  widget.cfg.downloadUrl = u;
                  widget.cfg.saveConfig();
                  _openUrl(u);
                },
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.cloud_download_outlined, size: 15),
                label: const Text('打开下载页', style: TextStyle(fontSize: 11.5)),
              ),
              TextButton(
                key: const Key('settings_download_portable'),
                onPressed: () => _openUrl(_portableUrl),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('下载便携版', style: TextStyle(fontSize: 11.5)),
              ),
              TextButton(
                onPressed: _verifyingInstaller ? null : _verifyInstaller,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  _verifyingInstaller ? '校验中…' : '校验安装包',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '已内置官方更新地址；下载完成后会依据官方 SHA256 校验值检查完整性。',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
          const SizedBox(height: 6),
          Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              children: [
                Icon(Icons.lock_outline, size: 13, color: c.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _downloadUrlCtl,
                    readOnly: true,
                    enableInteractiveSelection: true,
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                      hintText: 'https://pan.quark.cn/s/xxxx',
                    ),
                    style: TextStyle(fontSize: 10.5, color: c.text2),
                  ),
                ),
                if (kDefaultDownloadUrl.isNotEmpty)
                  Tooltip(
                    message: '恢复内置夸克链接',
                    child: InkWell(
                      onTap: () => setState(() {
                        _downloadUrlCtl.text = kDefaultDownloadUrl;
                        widget.cfg.downloadUrl = kDefaultDownloadUrl;
                        widget.cfg.saveConfig();
                      }),
                      borderRadius: BorderRadius.circular(4),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        child: Text(
                          '恢复内置链接',
                          style: TextStyle(fontSize: 10, color: c.diamond),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_updateResult.isNotEmpty || _autoUpdateStatus.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: c.card2,
                border: Border.all(color: c.line2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_updateResult.isNotEmpty)
                    Text(
                      _updateResult,
                      style: TextStyle(fontSize: 11, color: c.text2),
                    ),
                  if (_autoUpdateStatus.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      _autoUpdateStatus,
                      key: const Key('settings_auto_update_status'),
                      style: TextStyle(
                        fontSize: 11,
                        color: _autoUpdating ? c.gold : c.text2,
                        fontWeight: _autoUpdating ? FontWeight.w600 : null,
                      ),
                    ),
                  ],
                  if (_autoUpdating) ...[
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      key: const Key('settings_auto_update_progress'),
                      value: _autoUpdateProgress > 0
                          ? _autoUpdateProgress
                          : null,
                      minHeight: 4,
                    ),
                  ],
                  if (_lastShaCheck == Sha256CheckResult.mismatch ||
                      _lastShaCheck == Sha256CheckResult.noBaseline) ...[
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      key: const Key('settings_verify_redownload'),
                      onPressed: () {
                        final u = _downloadUrlCtl.text.trim().isEmpty
                            ? kDefaultDownloadUrl
                            : _downloadUrlCtl.text.trim();
                        _openUrl(u);
                      },
                      icon: const Icon(Icons.cloud_download_outlined, size: 14),
                      label: const Text(
                        '打开下载页重新获取',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _helpCard(McColors c) {
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(c, '帮助与反馈'),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                '帮助中心',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                '分类、搜索、常见问题 · F1',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: widget.onOpenHelp,
                style: OutlinedButton.styleFrom(
                  backgroundColor: c.grassSoft.withValues(alpha: 0.45),
                  foregroundColor: c.grassDeep,
                  side: BorderSide(color: c.grass.withValues(alpha: 0.2)),
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.help_outline, size: 15),
                label: const Text('打开帮助中心', style: TextStyle(fontSize: 11.5)),
              ),
              OutlinedButton.icon(
                onPressed: _packDiagnostic,
                style: OutlinedButton.styleFrom(
                  backgroundColor: c.grassSoft.withValues(alpha: 0.45),
                  foregroundColor: c.grassDeep,
                  side: BorderSide(color: c.grass.withValues(alpha: 0.2)),
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.archive_outlined, size: 15),
                label: const Text('打包诊断包', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 2,
            children: [
              TextButton.icon(
                onPressed: _openCrashLogs,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                icon: const Icon(Icons.folder_open, size: 14),
                label: const Text('打开日志目录'),
              ),
              TextButton.icon(
                onPressed: _exportCrashLog,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                icon: const Icon(Icons.ios_share, size: 14),
                label: const Text('导出当前日志'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _licenseCard(McColors c) {
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(c, '许可与第三方声明'),
          const SizedBox(height: 6),
          Text(
            '软件本体免费使用，不允许商业用途；内置词库与皮肤素材保留各自署名和许可。Minecraft 是 Mojang AB 的商标，本工具为非官方第三方项目。',
            style: TextStyle(fontSize: 10.5, color: c.text2, height: 1.55),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: _showChangelog,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '查看完整声明与第三方组件',
              style: TextStyle(fontSize: 10.5, color: c.diamond),
            ),
          ),
        ],
      ),
    );
  }

  Widget _changelogCard(McColors c, GlossarySourceCounts glossaryCounts) {
    final latest = kChangelog.isNotEmpty ? kChangelog.first : null;
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(c, '更新日志'),
          const SizedBox(height: 6),
          Text(
            latest == null
                ? '当前版本 v$kAppVersionShort'
                : 'v${latest.version} · ${latest.date}：${latest.notes}',
            style: TextStyle(fontSize: 10.5, color: c.text2, height: 1.5),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 3),
          Text(
            '当前词库生效 ${glossaryCounts.effective} 条 · 完整历史与第三方组件清单可随时离线查看。',
            style: TextStyle(fontSize: 10, color: c.muted, height: 1.4),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _showChangelog,
            style: OutlinedButton.styleFrom(
              backgroundColor: c.grassSoft.withValues(alpha: 0.4),
              foregroundColor: c.grassDeep,
              side: BorderSide(color: c.grass.withValues(alpha: 0.18)),
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: const Text('查看关于与更新日志', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  /// 关于区的一条法务语句：`标签：正文`，标签用强调色便于扫读。
  Widget _legalLine(BuildContext context, String tag, String body) {
    final c = McColors.of(context);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$tag：',
            style: TextStyle(
              fontSize: 10.5,
              color: c.text2,
              fontWeight: FontWeight.w600,
              height: 1.5,
            ),
          ),
          TextSpan(
            text: body,
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5),
          ),
        ],
      ),
    );
  }

  /// 使用教程：可折叠分组，覆盖各模块及推荐的汉化工作流。
  /// 默认收起，避免把设置页撑得过长。
  Widget _guideBlock(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            onTap: () => setState(() => _showGuide = !_showGuide),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  Icon(
                    Icons.school_outlined,
                    size: 19,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      '使用教程',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    _showGuide ? '收起' : '展开',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: McColors.of(context).text2,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    _showGuide ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: McColors.of(context).text2,
                  ),
                ],
              ),
            ),
          ),
          if (_showGuide) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final e in kHelpEntries.where(
                    (e) => e.category != HelpCategory.faq,
                  )) ...[
                    _guideTip(
                      icon: _helpIcon(e.icon),
                      title: e.title,
                      body: e.body,
                      highlight: e.highlight,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (widget.onOpenHelp != null) ...[
                    const SizedBox(height: 2),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: widget.onOpenHelp,
                        icon: const Icon(Icons.open_in_new, size: 14),
                        label: const Text('打开帮助中心（可搜索 / 常见问题）'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  IconData _helpIcon(String name) => switch (name) {
    'bolt' => Icons.bolt,
    'construction' => Icons.construction_outlined,
    'quiz' => Icons.quiz_outlined,
    'menu_book' => Icons.menu_book_outlined,
    'download' => Icons.download_outlined,
    'health' => Icons.health_and_safety_outlined,
    'keyboard' => Icons.keyboard_outlined,
    _ => Icons.help_outline,
  };

  Widget _guideTip({
    required IconData icon,
    required String title,
    required String body,
    bool highlight = false,
  }) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: highlight
            ? primary.withValues(alpha: 0.07)
            : Theme.of(context).colorScheme.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlight
              ? primary.withValues(alpha: 0.3)
              : Theme.of(context).dividerColor.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.65,
                    color: McColors.of(context).text2,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 内置「关于与更新日志」弹窗（离线可看）。
  ///
  /// 上半部是授权 / 素材 / 非官方声明，下半部是更新日志。合成一屏而不是
  /// 分开两个入口：用户点「更新日志」时通常就是想确认「这软件能不能用、
  /// 里面装的是谁的东西」，这两件事本就该在同一处回答。
  /// 不放进设置页正文，是因为正文纵向高度被几处 UI 测试按滚动命中位置依赖。
  void _showChangelog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('关于与更新日志'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 授权 / 素材 / 非官方声明放在更新日志顶部：这里是「关于本软件」
                // 的集中入口，用户打开就想知道能怎么用、装了什么。
                // 不放进设置页正文，是因为正文纵向高度被几处 UI 测试依赖。
                for (final line in <(String, String)>[
                  ('授权', kLicenseNotice),
                  ('素材', kThirdPartyAssetNotice),
                  ('声明', kDisclaimerNotice),
                ]) ...[
                  _legalLine(ctx, line.$1, line.$2),
                  const SizedBox(height: 5),
                ],
                _legalLine(
                  ctx,
                  '详情',
                  '完整声明见安装目录 THIRD_PARTY_DATA.md 与 assets/builtin_skins/SOURCE.md。',
                ),
                const SizedBox(height: 6),
                _legalLine(ctx, '组件', kComponentCredits),
                const Divider(height: 22),
                for (final entry in kChangelog) ...[
                  Text(
                    'v${entry.version} · ${entry.date}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    entry.notes,
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 14),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  List<_SettingsEntry> get _filteredSettingsEntries {
    final q = _settingsQuery.trim().toLowerCase();
    if (q.isEmpty) return _settingsEntries;
    return _settingsEntries
        .where((entry) {
          return entry.title.toLowerCase().contains(q) ||
              entry.description.toLowerCase().contains(q) ||
              entry.group.toLowerCase().contains(q) ||
              entry.keywords.any((k) => k.toLowerCase().contains(q));
        })
        .toList(growable: false);
  }

  _SettingsEntry get _currentSettingsEntry =>
      _settingsEntries.firstWhere((e) => e.section == _settingsSection);

  void _onSettingsSearchChanged(String value) {
    final next = value.trim().toLowerCase();
    setState(() {
      _settingsQuery = value;
      if (next.isEmpty) return;
      final matches = _filteredSettingsEntries;
      if (matches.isNotEmpty &&
          !matches.any((e) => e.section == _settingsSection)) {
        _settingsSection = matches.first.section;
      }
    });
  }

  Widget _settingsSidebar(McColors c) {
    final entries = _filteredSettingsEntries;
    return Container(
      width: 216,
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: SizedBox(
              height: 34,
              child: TextField(
                key: const Key('settings_search'),
                controller: _settingsSearchCtl,
                onChanged: _onSettingsSearchChanged,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  hintText: '搜索设置',
                  hintStyle: TextStyle(fontSize: 12, color: c.muted),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 15,
                    color: c.muted,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 30,
                    minHeight: 30,
                  ),
                  suffixIcon: _settingsQuery.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.close_rounded, size: 14),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: () {
                            _settingsSearchCtl.clear();
                            _onSettingsSearchChanged('');
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: c.page,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.line2),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.line2),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: entries.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(18),
                    child: Text(
                      '没有匹配的设置分类，换个关键词试试。',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 8, top: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final entry in entries)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Material(
                              color: entry.section == _settingsSection
                                  ? c.grassSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                              child: InkWell(
                                key: Key('settings_nav_${entry.section.name}'),
                                borderRadius: BorderRadius.circular(9),
                                onTap: () => setState(
                                  () => _settingsSection = entry.section,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        entry.icon,
                                        size: 17,
                                        color: entry.section == _settingsSection
                                            ? c.grassDeep
                                            : c.muted,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          entry.title,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight:
                                                entry.section ==
                                                    _settingsSection
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color:
                                                entry.section ==
                                                    _settingsSection
                                                ? c.grassDeep
                                                : c.text2,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 从原长列表中仅取出当前分类。锚点本身不渲染，因此不会出现分隔线或
  /// 空白占位；所有字段控制器和回调仍是原来那一份。
  List<Widget> _visibleSettingsChildren(List<Widget> all) {
    final visible = <Widget>[];
    SettingsSection? current;
    for (final child in all) {
      if (child is _SettingsAnchor) {
        current = child.section;
        continue;
      }
      if (current == _settingsSection) visible.add(child);
    }
    return visible;
  }

  Widget _settingsLayout(McColors c, List<Widget> allChildren) {
    final entry = _currentSettingsEntry;
    final visible = _visibleSettingsChildren(allChildren);
    if (widget.embeddedInLocalize) {
      return ColoredBox(
        color: c.page,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 22),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  entry.title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  entry.description,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
                const SizedBox(height: 14),
                ...visible,
              ],
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: c.page,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '应用设置',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '全局偏好集中在这里。当前实例的 Java、内存与启动参数仍归“实例设置”。',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _settingsSidebar(c),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.line2),
                      ),
                      child: Material(
                        color: c.card,
                        child: ListView(
                          key: PageStorageKey<String>(
                            'settings_${entry.section.name}',
                          ),
                          padding: const EdgeInsets.fromLTRB(26, 22, 26, 28),
                          children: [
                            Row(
                              key: Key(
                                'settings_content_${entry.section.name}',
                              ),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        entry.title,
                                        style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w800,
                                          color: c.text,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        entry.description,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: c.muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            ...visible,
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 汉化输出方式属于全局通用偏好，不放在外观页。
  Widget _outputModeBlock(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '汉化输出位置',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          '就地替换 JAR：中文版直接占用原文件名（不带 zh_cn），原版自动另存为 xxx.jar.disabled，'
          '点「还原备份」可恢复。标准资源包 ZIP：原 JAR 完全不动、不产生 .disabled，'
          '把 ZIP 放入实例 resourcepacks 即可启用，移除即恢复。',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const Key('settings_output_mode'),
          initialValue: widget.cfg.outputMode,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: '输出模式',
          ),
          items: const [
            DropdownMenuItem(value: 'inPlace', child: Text('就地替换 JAR（默认）')),
            DropdownMenuItem(
              value: 'resourcePack',
              child: Text('标准资源包 ZIP（非侵入）'),
            ),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() => widget.cfg.outputMode = v);
            _persist();
          },
        ),
      ],
    );
  }

  /// CurseForge API Key（整合包补下）。与翻译无关，从翻译服务页独立出来，
  /// 归到“路径与存储”分类底部，避免挤占翻译配置首屏。
  Widget _cfKeyBlock(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'CurseForge API Key（整合包补下）',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          '公益镜像没同步新 Mod 时回退官方 API。默认使用内置公开 Key，无需申请。',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
        const SizedBox(height: 2),
        Text(
          '可以填多枚（每行一枚，或逗号分隔）：CF 的限流按 Key 计，'
          '一枚撞 429 会自动换下一枚继续解析。',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('settings_cf_api_key'),
          controller: _cfKeyCtl,
          enabled: _cfKeyUnlocked,
          minLines: 1,
          maxLines: 4,
          decoration: InputDecoration(
            labelText: 'CurseForge API Key',
            hintText: '一枚起，多枚自动轮换',
            border: const OutlineInputBorder(),
            suffixIcon: Icon(
              _cfKeyUnlocked ? Icons.lock_open : Icons.lock,
              size: 18,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _cfKeyUnlocked
              ? '编辑中：点「确认」后生效；点「重置默认」恢复为内置公开 Key。'
              : "已锁定：${_cfKeySummary()}，点「编辑」可修改。",
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('settings_cf_key_edit'),
                onPressed: _cfKeyUnlocked ? null : _requestCfKeyEdit,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('编辑'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('settings_cf_key_confirm'),
                onPressed: _cfKeyUnlocked ? _confirmCfKey : null,
                icon: const Icon(Icons.check_circle_outline, size: 16),
                label: const Text('确认'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('settings_cf_key_reset'),
                onPressed: _resetCfKey,
                icon: const Icon(Icons.restore, size: 16),
                label: const Text('重置默认'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 翻译服务页的分组卡片：把原来平铺的长列表拆成「翻译连接 / 常用选项 /
  /// 高级设置」三块，视觉上先看重点，再按需展开细节。
  Widget _translationCard(
    BuildContext context, {
    Key? key,
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    final c = McColors.of(context);
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: c.card2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.line2),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Row(
            children: [
              Container(
                width: 3,
                height: 15,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color: c.grass,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.only(left: 11),
              child: Text(
                subtitle,
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ),
          ],
          const SizedBox(height: 10),
          ...children,
            ],
          ),
        ),
      ),
    );
  }

  /// 统一压缩开关行的高度和说明文字，避免翻译选项区变成一大段说明文。
  Widget _translationSwitch(
    McColors c, {
    Key? key,
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      key: key,
      contentPadding: EdgeInsets.zero,
      dense: true,
      visualDensity: const VisualDensity(vertical: -2),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: c.text,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _advancedSubTitle(McColors c, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: c.text2,
      ),
    ),
  );

  /// 翻译服务页：翻译连接 + 常用选项 + 默认折叠的高级设置。
  /// 设置页和汉化区嵌入页共用这一份构建逻辑。
  Widget _translationServiceContent(
    BuildContext context,
    EngineConfig e,
  ) {
    final c = McColors.of(context);
    final advancedOpen = _showTranslationAdvanced;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _translationCard(
          context,
          key: const Key('translation_connection_card'),
          title: '翻译连接',
          subtitle: '选择翻译后端并填写这一家的地址、密钥和模型',
          children: [
            DropdownButtonFormField<BackendKind>(
              key: const Key('settings_backend'),
              initialValue: widget.cfg.backend,
              isDense: true,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '翻译后端',
              ),
              items: const [
                DropdownMenuItem(
                  value: BackendKind.freeOnline,
                  child: Text('免费聚合（MyMemory→Google）'),
                ),
                DropdownMenuItem(
                  value: BackendKind.openai,
                  child: Text('OpenAI 兼容'),
                ),
                DropdownMenuItem(
                  value: BackendKind.ollama,
                  child: Text('本地 Ollama'),
                ),
                DropdownMenuItem(value: BackendKind.baidu, child: Text('百度翻译')),
                DropdownMenuItem(value: BackendKind.deepl, child: Text('DeepL')),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => widget.cfg.backend = v);
                _persist();
              },
            ),
            if (widget.cfg.backend == BackendKind.openai) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                key: const Key('settings_api_preset'),
                isExpanded: true,
                isDense: true,
                initialValue: _apiPreset,
                decoration: const InputDecoration(
                  labelText: '服务商预设（一键填入地址与模型）',
                  border: OutlineInputBorder(),
                ),
                items: [
                  ...kApiPresets.map(
                    (p) => DropdownMenuItem(value: p.id, child: Text(p.label)),
                  ),
                  const DropdownMenuItem(
                    value: 'custom',
                    child: Text('自定义（下面手填）'),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  final preset = presetById(v);
                  setState(() {
                    _apiPreset = v;
                    // 切供应商后汉化模型一律回到「选清单」态：新预设的默认模型确定可用。
                    _customModel = false;
                    if (preset != null) {
                      _baseCtl.text = preset.baseUrl;
                      _modelCtl.text = preset.model;
                    }
                  });
                  // 换了家：皮肤那两个模型槽跟着清空并提示重新选（见函数注释）。
                  // 自定义预设没有地址，按「认不出家门」记为 custom。
                  _blankSkinModelsOnProviderSwitch(
                    preset != null
                        ? AppConfig.imageProviderForBaseUrl(preset.baseUrl)
                        : 'custom',
                  );
                  if (preset != null && preset.note.isNotEmpty) {
                    widget.onLog('${preset.label}：${preset.note}');
                  }
                  _persist();
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _baseCtl,
                focusNode: _baseFocus,
                onChanged: (_) => _schedulePersist(),
                decoration: const InputDecoration(
                  labelText: 'API 地址',
                  hintText: 'https://api.openai.com/v1',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('autosave_api_key'),
                controller: _keyCtl,
                onChanged: (_) => _schedulePersist(),
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'API 密钥',
                  hintText: 'sk-...',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              _buildModelPicker(),
            ],
            if (widget.cfg.backend == BackendKind.ollama) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ollamaHostCtl,
                      onChanged: (_) => _schedulePersist(),
                      decoration: const InputDecoration(
                        labelText: 'Ollama 地址',
                        hintText: 'http://127.0.0.1:11434',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _ollamaModelCtl,
                      onChanged: (_) => _schedulePersist(),
                      decoration: const InputDecoration(
                        labelText: '模型',
                        hintText: 'qwen2.5:7b',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (widget.cfg.backend == BackendKind.baidu) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _baiduAppidCtl,
                      onChanged: (_) => _schedulePersist(),
                      decoration: const InputDecoration(
                        labelText: '应用 ID',
                        hintText: '百度翻译开放平台',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _baiduSecretCtl,
                      onChanged: (_) => _schedulePersist(),
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: '密钥',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (widget.cfg.backend == BackendKind.deepl) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _deeplKeyCtl,
                onChanged: (_) => _schedulePersist(),
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'DeepL 密钥',
                  hintText: '免费版 / 付费版均可',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('使用 DeepL 免费接口'),
                value: e.deeplFree,
                onChanged: (v) {
                  setState(() => e.deeplFree = v);
                  _persist();
                },
              ),
            ],
            if (widget.cfg.backend == BackendKind.freeOnline) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('MyMemory（国内稳定，免 Key）'),
                value: e.useMyMemory,
                onChanged: (v) {
                  setState(() => e.useMyMemory = v);
                  _persist();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Google 翻译（需可访问谷歌）'),
                value: e.useGoogle,
                onChanged: (v) {
                  setState(() => e.useGoogle = v);
                  _persist();
                },
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _myMemoryEmailCtl,
                onChanged: (_) => _schedulePersist(),
                decoration: const InputDecoration(
                  labelText: 'MyMemory 邮箱（填写后额度提升 10 倍）',
                  hintText: '任意邮箱即可，如 yourname@example.com',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: const Key('settings_target_language'),
              initialValue: _targetLanguage,
              isDense: true,
              decoration: const InputDecoration(
                labelText: '翻译目标语言',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final lang in kTargetLanguages)
                  DropdownMenuItem(value: lang, child: Text(lang)),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() => _targetLanguage = v);
                _schedulePersist();
              },
            ),
            if (widget.cfg.backend == BackendKind.openai) ...[
              const SizedBox(height: 8),
              Text(
                '支持任意 OpenAI 兼容接口（OpenAI / DeepSeek / 硅基流动 / Moonshot 等）。',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ],
        ),
        _translationCard(
          context,
          key: const Key('translation_common_card'),
          title: '常用选项',
          subtitle: '日常使用只需要关心这几项，其余收在高级设置里',
          children: [
            _translationSwitch(
              c,
              title: '启用内置词库（约 10 万条，含 CFPA 标准词库）',
              subtitle: 'MC 术语优先按内置词库对照',
              value: widget.cfg.useBuiltinGlossary,
              onChanged: (v) {
                setState(() => widget.cfg.useBuiltinGlossary = v);
                _persist();
              },
            ),
            Row(
              children: [
                Expanded(
                  child: _translationSwitch(
                    c,
                    title: '启用翻译缓存',
                    subtitle: '相同原文直接命中，所有后端生效',
                    value: widget.cfg.useCache,
                    onChanged: (v) {
                      setState(() => widget.cfg.useCache = v);
                      _persist();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  key: const Key('settings_clear_translate_cache'),
                  onPressed: () {
                    final ok = widget.cfg.clearTranslationCache();
                    widget.onLog(ok ? '已清除当前配置的翻译缓存' : '清除翻译缓存失败');
                  },
                  icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                  label: const Text(
                    '清除当前翻译缓存',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ],
            ),
            _translationSwitch(
              c,
              key: const Key('settings_use_online_dict'),
              title: '在线标准译文',
              subtitle: '先查社区标准词典（dict.vmct.top），命中直接用；离线自动降级',
              value: widget.cfg.useOnlineDict,
              onChanged: (v) {
                setState(() => widget.cfg.useOnlineDict = v);
                _persist();
              },
            ),
            _translationSwitch(
              c,
              title: '翻译后弹预览确认',
              subtitle: '打包前看原文/译文对比，可逐条修改',
              value: widget.cfg.showPreview,
              onChanged: (v) {
                setState(() => widget.cfg.showPreview = v);
                _persist();
              },
            ),
          ],
        ),
        _translationCard(
          context,
          key: const Key('settings_translation_advanced_card'),
          title: '高级设置',
          subtitle: advancedOpen
              ? '系统提示词、术语匹配与性能参数'
              : '系统提示词、术语匹配、性能参数（点击展开）',
          children: [
            InkWell(
              key: const Key('settings_translation_advanced_toggle'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() {
                _showTranslationAdvanced = !_showTranslationAdvanced;
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      advancedOpen
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: c.muted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      advancedOpen ? '收起高级设置' : '展开高级设置',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.grassDeep,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (advancedOpen)
              Column(
                key: const Key('translation_advanced_body'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  if (widget.cfg.backend == BackendKind.openai) ...[
                    _advancedSubTitle(c, '系统提示词'),
                    TextField(
                      key: const Key('settings_prompt_field'),
                      controller: _promptCtl,
                      enabled: _promptUnlocked,
                      minLines: 3,
                      maxLines: 6,
                      decoration: InputDecoration(
                        labelText: '自定义翻译风格',
                        alignLabelWithHint: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: Icon(
                          _promptUnlocked ? Icons.lock_open : Icons.lock,
                          size: 18,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _promptUnlocked
                          ? '编辑中：点「保存」后生效；点「恢复默认」还原为内置提示词。'
                          : '已锁定：点「编辑」解锁后可修改；修改需点「保存」才会生效。',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('settings_prompt_edit'),
                            onPressed: _promptUnlocked ? null : _requestPromptEdit,
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            label: const Text('编辑'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('settings_prompt_save'),
                            onPressed: _promptUnlocked ? _savePrompt : null,
                            icon: const Icon(Icons.save_outlined, size: 16),
                            label: const Text('保存'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('settings_prompt_reset'),
                            onPressed: _resetPrompt,
                            icon: const Icon(Icons.restore, size: 16),
                            label: const Text('恢复默认'),
                          ),
                        ),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Divider(height: 1),
                    ),
                  ],
                  _advancedSubTitle(c, '术语匹配'),
                  _translationSwitch(
                    c,
                    key: const Key('autosave_use_fuzzy'),
                    title: '模糊匹配术语（子短语替换）',
                    subtitle: '在长句中替换已收录的子短语',
                    value: widget.cfg.useFuzzy,
                    onChanged: (v) {
                      setState(() => widget.cfg.useFuzzy = v);
                      _persist();
                    },
                  ),
                  _translationSwitch(
                    c,
                    title: '翻译后回填术语表',
                    subtitle: '把本次译文收录进本地术语表',
                    value: widget.cfg.mergeBack,
                    onChanged: (v) {
                      setState(() => widget.cfg.mergeBack = v);
                      _persist();
                    },
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Divider(height: 1),
                  ),
                  _advancedSubTitle(c, '性能与限流'),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('autosave_temperature'),
                          controller: _tempCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '温度 (0~2)',
                            hintText: '0.3',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _workersCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '并发数 (1~24，建议 8)',
                            hintText: '8',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _timeoutCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '超时秒数',
                            hintText: '120',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _rpmCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '每分钟请求上限 (0=不限)',
                            hintText: '0',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _retriesCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '429/5xx 重试次数',
                            hintText: '2',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '限流遇 429 会按响应 Retry-After 或指数退避自动重试；0 次重试=遇到限流直接保留原文。',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  /// 皮肤模型页：皮肤工坊专用的配方模型与图像取色设置。
  /// 接口地址与密钥仍复用「翻译服务」，这里只负责模型和对应提示。
  Widget _skinModelContent(BuildContext context) {
    final c = McColors.of(context);
    final backendLabel = switch (widget.cfg.backend) {
      BackendKind.freeOnline => '免费聚合（MyMemory→Google）',
      BackendKind.openai => 'OpenAI 兼容',
      BackendKind.ollama => '本地 Ollama',
      BackendKind.baidu => '百度翻译',
      BackendKind.deepl => 'DeepL',
    };
    final isOpenAi = widget.cfg.backend == BackendKind.openai;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('skin_model_api_hint'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: BoxDecoration(
            color: c.card2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Icons.link_rounded, size: 16, color: c.grass),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '皮肤工坊与汉化共用同一套接口',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'API 地址与密钥在「翻译服务」中修改；这里只配置皮肤配方模型、图像取色和皮肤工坊使用的模型提示。',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.muted,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                key: const Key('skin_model_open_translation'),
                onPressed: () => setState(
                  () => _settingsSection = SettingsSection.translation,
                ),
                icon: const Icon(Icons.arrow_forward_rounded, size: 15),
                label: const Text('去翻译服务'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
            ],
          ),
        ),
        if (!isOpenAi)
          Container(
            key: const Key('skin_model_backend_hint'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
            decoration: BoxDecoration(
              color: c.gold.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.gold.withValues(alpha: 0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: c.gold),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '皮肤模型需要 OpenAI 兼容接口；当前翻译后端是「$backendLabel」。'
                    '下方选项仍会保存，请先在「翻译服务」切换为 OpenAI 兼容后生效。',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: c.text2,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        _translationCard(
          context,
          key: const Key('translation_skin_card'),
          title: '皮肤模型',
          subtitle: '不设置时默认跟随翻译模型和翻译接口；修改后立即保存',
          children: [
            _buildExpandModelPicker(c),
            const SizedBox(height: 12),
            _buildImageModelPicker(c),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.cfg.engine;
    final c = McColors.of(context);
    final allChildren = <Widget>[
      const _SettingsAnchor(SettingsSection.general),
      _guideBlock(context),
      const Divider(height: 20),
      _outputModeBlock(context),
      const Divider(height: 20),
      const _SettingsAnchor(SettingsSection.about),
      _aboutUpdateBlock(context),
      const SizedBox(height: 12),
      const Divider(height: 20),
      const _SettingsAnchor(SettingsSection.downloads),
      _downloadPathsBlock(),
      const Divider(height: 20),
      const SizedBox(height: 12),
      const Divider(height: 20),
      _cfKeyBlock(context),
      const Divider(height: 20),
      const _SettingsAnchor(SettingsSection.data),
      _dataBackupBlock(),
      const Divider(height: 20),
      const _SettingsAnchor(SettingsSection.appearance),
      const Text(
        '主题模式',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          _themeModeCard(c, 'system', '跟随系统'),
          const SizedBox(width: 10),
          _themeModeCard(c, 'light', '浅色'),
          const SizedBox(width: 10),
          _themeModeCard(c, 'dark', '深色'),
        ],
      ),
      const SizedBox(height: 16),
      Divider(height: 1, color: c.line2),
      const SizedBox(height: 16),
      const Text(
        '强调色',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          for (final opt in kAccentOptions)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: _accentDot(opt.value, opt.label, opt.swatch),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _toneChip(
            group: 'accent',
            value: 'custom',
            label: '自定义',
            swatch: _accentPreviewColor(),
            onTap: _pickCustomAccentColor,
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 150,
            child: TextField(
              key: const Key('settings_accent_custom_hex'),
              controller: _accentCustomCtl,
              decoration: const InputDecoration(
                labelText: 'HEX 强调色',
                hintText: '#2F6FD0',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) {
                if (mcParseSurfaceHex(v) == null) return;
                setState(() {
                  widget.cfg.accentCustomHex = v.trim();
                  widget.cfg.accentColor = 'custom';
                });
                widget.cfg.saveConfig();
                widget.onThemeChanged?.call();
              },
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            key: const Key('settings_accent_pick_color'),
            tooltip: '可视化拾色',
            icon: const Icon(Icons.colorize_outlined, size: 18),
            color: McColors.of(context).muted,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            onPressed: _pickCustomAccentColor,
          ),
        ],
      ),
      const SizedBox(height: 16),
      Divider(height: 1, color: c.line2),
      const SizedBox(height: 14),
      const Text(
        '界面',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 4),
      _appearanceRow(
        c,
        title: '卡片圆角',
        subtitle: '${widget.cfg.uiCardRadius.round()} px · 拖动可调整整体形状',
        trailing: SizedBox(
          width: 190,
          child: Row(
            children: [
              Expanded(
                child: Slider(
                  key: const Key('settings_card_radius'),
                  value: widget.cfg.uiCardRadius.clamp(6.0, 20.0),
                  min: 6,
                  max: 20,
                  divisions: 14,
                  label: '${widget.cfg.uiCardRadius.round()} px',
                  onChanged: (v) {
                    setState(() => widget.cfg.uiCardRadius = v);
                    widget.cfg.saveConfig();
                    widget.onThemeChanged?.call();
                  },
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  '${widget.cfg.uiCardRadius.round()} px',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
            ],
          ),
        ),
      ),
      Divider(height: 1, color: c.line2),
      _appearanceRow(
        c,
        title: '界面字号',
        subtitle: '${(widget.cfg.uiTextScale * 100).round()}% · 同时作用于页面与弹窗',
        trailing: SizedBox(
          width: 190,
          child: Row(
            children: [
              Expanded(
                child: Slider(
                  key: const Key('settings_text_scale'),
                  value: widget.cfg.uiTextScale.clamp(0.85, 1.3),
                  min: 0.85,
                  max: 1.3,
                  divisions: 9,
                  label: '${(widget.cfg.uiTextScale * 100).round()}%',
                  onChanged: (v) {
                    setState(() => widget.cfg.uiTextScale = v);
                    widget.cfg.saveConfig();
                    widget.onThemeChanged?.call();
                  },
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  '${(widget.cfg.uiTextScale * 100).round()}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
            ],
          ),
        ),
      ),
      Divider(height: 1, color: c.line2),
      _appearanceRow(
        c,
        title: '壁纸背景',
        subtitle: widget.cfg.wallpaperPath.isNotEmpty
            ? '当前壁纸：${widget.cfg.wallpaperPath.split(Platform.pathSeparator).last}'
            : '当前未设置，使用纯色背景',
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton.icon(
              onPressed: _pickWallpaper,
              icon: const Icon(Icons.wallpaper, size: 15),
              label: const Text('选择壁纸'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                textStyle: const TextStyle(fontSize: 12),
              ),
            ),
            if (widget.cfg.wallpaperPath.isNotEmpty) ...[
              const SizedBox(width: 6),
              IconButton(
                tooltip: '清除壁纸',
                onPressed: () {
                  setState(() => widget.cfg.wallpaperPath = '');
                  widget.cfg.saveConfig();
                  widget.onLog('已清除壁纸');
                  widget.onThemeChanged?.call();
                },
                icon: const Icon(Icons.close, size: 16),
              ),
            ],
          ],
        ),
      ),
      Divider(height: 1, color: c.line2),
      _appearanceRow(
        c,
        title: '壁纸透明度',
        subtitle: '透明度越高壁纸越明显，默认 18%；无壁纸时不可调',
        trailing: SizedBox(
          width: 190,
          child: Row(
            children: [
              Expanded(
                child: Slider(
                  key: const Key('settings_wallpaper_opacity'),
                  value: widget.cfg.wallpaperOpacity.clamp(0.0, 1.0),
                  min: 0,
                  max: 1,
                  divisions: 20,
                  label: '${(widget.cfg.wallpaperOpacity * 100).round()}%',
                  onChanged: widget.cfg.wallpaperPath.isEmpty
                      ? null
                      : (v) {
                          setState(() => widget.cfg.wallpaperOpacity = v);
                          widget.cfg.saveConfig();
                          widget.onThemeChanged?.call();
                        },
                ),
              ),
              SizedBox(
                width: 40,
                child: Text(
                  '${(widget.cfg.wallpaperOpacity * 100).round()}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 10),
      Divider(height: 1, color: c.line2),
      const SizedBox(height: 14),
      const Text(
        '更多配色',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 8),
      const Text('界面底色', style: TextStyle(fontSize: 12.5)),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final opt in kSurfaceOptions)
            _toneChip(
              group: 'surface',
              value: opt.value,
              label: opt.label,
              swatch: Theme.of(context).brightness == Brightness.dark
                  ? opt.dark
                  : opt.light,
            ),
        ],
      ),
      const SizedBox(height: 12),
      Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _toneChip(
            group: 'surface',
            value: 'custom',
            label: '自定义',
            swatch:
                mcParseSurfaceHex(widget.cfg.surfaceCustomHex) ??
                McColors.of(context).card,
            onTap: _pickCustomSurfaceColor,
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 150,
            child: TextField(
              key: const Key('settings_surface_custom_hex'),
              controller: _surfaceCustomCtl,
              decoration: const InputDecoration(
                labelText: 'HEX 底色',
                hintText: '#1A2620',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) {
                if (mcParseSurfaceHex(v) == null) return;
                setState(() {
                  widget.cfg.surfaceCustomHex = v.trim();
                  widget.cfg.surfaceColor = 'custom';
                });
                widget.cfg.saveConfig();
                widget.onThemeChanged?.call();
              },
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            key: const Key('settings_surface_pick_color'),
            tooltip: '可视化拾色',
            icon: const Icon(Icons.colorize_outlined, size: 18),
            color: McColors.of(context).muted,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            onPressed: _pickCustomSurfaceColor,
          ),
        ],
      ),
      const SizedBox(height: 12),
      const Text('正文色 · 自动档色号随底色反相', style: TextStyle(fontSize: 12.5)),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final opt in kTextToneOptions)
            _toneChip(
              group: 'text',
              value: opt.value,
              label: opt.label,
              swatch: opt.value == 'auto'
                  ? McColors.of(context).text
                  : (Theme.of(context).brightness == Brightness.dark
                        ? opt.dark
                        : opt.light),
            ),
        ],
      ),
      const SizedBox(height: 14),
      const Divider(height: 20),
      const _SettingsAnchor(SettingsSection.translation),
      _translationServiceContent(context, e),
      const _SettingsAnchor(SettingsSection.skin),
      _skinModelContent(context),
    ];
    return _settingsLayout(c, allChildren);
  }
}
