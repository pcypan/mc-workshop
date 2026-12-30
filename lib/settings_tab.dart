import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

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

part 'settings_appearance.dart';
part 'settings_backup.dart';
part 'settings_models.dart';
part 'settings_paths.dart';
part 'settings_data.dart';
part 'settings_about.dart';
part 'settings_layout.dart';
part 'settings_translation.dart';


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

  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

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
