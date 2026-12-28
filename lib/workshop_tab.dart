import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/api_key_store.dart';
import 'core/api_presets.dart';
import 'core/app_config.dart';
import 'core/backend_factory.dart';
import 'core/one_click_flow.dart';
import 'core/context_prompt.dart';
import 'core/dual_verify.dart';
import 'core/engines.dart' show EngineConfig;
import 'core/openai_translate.dart' show TranslateCache;
import 'core/quality.dart';
import 'core/translation_memory.dart';
import 'core/translation_preflight.dart';
import 'core/workshop_apply.dart';
import 'core/workshop_localizer.dart';
import 'core/workshop_session.dart';
import 'launcher/launcher_store.dart';
import 'qc_review_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/workshop_advanced_options.dart';
import 'ui/workshop_entry_row.dart';

/// 汉化工坊：扫描 Mod → 翻译 → 校对 → 导出汉化资源包。
///
/// 与「批量汉化」的区别：这里不改玩家原 JAR，而是把所有中文语言文件
/// 打成一个可直接放进 resourcepacks 的资源包，更适合先验证再决定应用。
/// 因为原 JAR 完全不动，所以无需 .disabled 备份与还原——移除资源包即恢复原状。
class WorkshopTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 任务对象切换：跳到单文件 / 批量 / 整合包入口（效果图 19 的对象选择卡）。
  final VoidCallback? onOpenJar;
  final VoidCallback? onOpenModpack;

  const WorkshopTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.onOpenJar,
    this.onOpenModpack,
  });

  @override
  WorkshopTabState createState() => WorkshopTabState();
}

class WorkshopTabState extends State<WorkshopTab> {
  /// 扫描目录输入框的拖拽高亮态。
  bool _dirDragOver = false;
  final TextEditingController _dirCtl = TextEditingController();
  final TextEditingController _outCtl = TextEditingController();
  final TextEditingController _versionCtl = TextEditingController();
  final TextEditingController _baseCtl = TextEditingController();
  final TextEditingController _keyCtl = TextEditingController();
  final TextEditingController _modelCtl = TextEditingController();
  final TextEditingController _instanceCtl = TextEditingController();

  // 高级：双模型交叉验证 + 质量增强开关（Key 只有一把，见 AppConfig.apiKeys）
  final TextEditingController _verifyModelCtl = TextEditingController();
  final TextEditingController _verifyBaseCtl = TextEditingController();

  final List<WorkshopEntry> _entries = [];
  bool _running = false;
  bool _obscureKey = true;
  String _phase = '';
  String _filter = 'all';
  String _preset = 'deepseek';

  /// 模型下拉选中「自定义（手填）」时为 true，此时额外渲染手填框。
  bool _customModel = false;

  /// 模型下拉的「自定义」哨兵值。
  static const String _kCustomModel = '__custom__';
  BackendKind _backend = BackendKind.freeOnline;
  WorkshopTranslateMode _mode = WorkshopTranslateMode.append;

  // 质量增强开关（与 cfg 同步）
  bool _useTm = true;
  bool _useContextPrompt = true;
  bool _useDualVerify = false;

  /// 翻译产生了新译文但还没重新导出：此时磁盘上的 zip 是旧包。
  bool _translationDirty = false;

  /// 本次会话里应用到实例的包文件名（用于「移除汉化包」按钮）。
  String? _appliedPack;

  /// 一键汉化（扫描→翻译→导出→应用）的独立状态，与手动分步互不干扰。
  bool _oneClickRunning = false;
  String _oneClickStage = '';
  double _oneClickProgress = 0;
  OneClickResult? _oneClickResult;
  String _oneClickElapsed = ''; // 一键完成耗时（如 12.3 秒），完成汇总用

  /// 启动时检测到的、上次未完成的翻译会话（null 表示没有可恢复的）。
  WorkshopSessionInfo? _resumable;

  /// 翻译记忆库：跨会话复用历史译文 + 模糊匹配。
  late TranslationMemory _tm;

  /// 翻译进度落盘节流时间戳。
  int _lastCheckpointMs = 0;

  /// 后台快照/配置落盘任务：避免高压翻译期间切页时，主线程被同步 JSON
  /// 编码和文件写入卡住。
  Future<void>? _backgroundPersistence;

  void _reportProgress(int done, int total) {
    if (mounted) {
      setState(() => _phase = '正在翻译 $done / $total…');
    }
    // 每 3 秒落一次盘：崩溃后最多丢 3 秒内已写入的译文，
    // 翻译缓存仍能命中，重跑很快。太频繁会让 JSON 写入拖慢翻译。
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastCheckpointMs > 3000) {
      _lastCheckpointMs = now;
      _saveSession();
    }
  }

  @override
  void initState() {
    super.initState();
    final cfg = widget.cfg;
    _dirCtl.text = cfg.workshopInputDir;
    _outCtl.text = cfg.workshopOutputDir.isEmpty
        ? defaultWorkshopPackName(cfg.dataDir)
        : cfg.workshopOutputDir;
    _versionCtl.text = cfg.workshopMcVersion;
    _baseCtl.text = cfg.engine.baseUrl;
    _keyCtl.text = cfg.engine.apiKey;
    _modelCtl.text = cfg.engine.model;
    _verifyModelCtl.text = cfg.verifyModel;
    _verifyBaseCtl.text = cfg.verifyBaseUrl;
    if (const [
      'all',
      'pending',
      'done',
      'failed',
      'qc',
    ].contains(cfg.workshopFilter)) {
      _filter = cfg.workshopFilter;
    }
    _useTm = cfg.useTranslationMemory;
    _useContextPrompt = cfg.useContextPrompt;
    _useDualVerify = cfg.useDualVerification;
    _preset = _presetFrom(cfg.engine.baseUrl, cfg.engine.model);
    _backend = cfg.backend;
    _mode = workshopTranslateModeFromName(cfg.workshopTranslateMode);
    final launcher = LauncherStore.load(cfg.dataDir);
    final localRoot = launcher.minecraftDir.trim();
    final storedInstance = cfg.workshopInstanceDir.trim();
    final derivedInstance = _deriveInstanceDir(_dirCtl.text.trim());
    // 旧版本可能把 PCL2 等外部目录写进了 workshopInstanceDir；启动器已有
    // 自己的 .minecraft 时，优先跟随当前启动器/扫描目录对应的实例目录。
    final storedIsLocal =
        storedInstance.isNotEmpty &&
        (localRoot.isEmpty || _isSameOrChildPath(storedInstance, localRoot));
    _instanceCtl.text = storedIsLocal
        ? storedInstance
        : (derivedInstance ??
              (localRoot.isNotEmpty ? localRoot : storedInstance));
    if (_instanceCtl.text.isNotEmpty) {
      final name = _outCtl.text.split(RegExp(r'[\\/]')).last;
      if (isWorkshopPackApplied(_instanceCtl.text, name)) {
        _appliedPack = name;
      } else {
        // 整合包安装 / 一键链路走的是文件夹形态（mcworkshop_zh），
        // 工坊页重开时也要认出它，才能点「移除汉化包」。
        final ownId = findOwnLocalizePackId(_instanceCtl.text);
        if (ownId != null &&
            isWorkshopPackApplied(
              _instanceCtl.text,
              ownId.startsWith('file/') ? ownId.substring(5) : ownId,
            )) {
          _appliedPack = ownId.startsWith('file/') ? ownId.substring(5) : ownId;
        }
      }
    }
    _resumable = readWorkshopSessionInfo(cfg.dataDir);
    // 存盘失败必须让用户看见；内存态仍保留，不会静默丢译文。
    void onTmSaveError(String msg) => widget.onWarn(msg);
    _tm = cfg.useTranslationMemory
        ? TranslationMemory.fromFile(
            cfg.translationMemoryPath,
            onSaveError: onTmSaveError,
          )
        : TranslationMemory(onSaveError: onTmSaveError);
    // 进入工坊时自动扫描已有目录，避免顶部一直显示「0 个对象」。
    // 有可恢复会话时先不覆盖，让用户选择继续还是重扫。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _resumable != null || _entries.isNotEmpty) return;
      final dir = _dirCtl.text.trim();
      if (dir.isNotEmpty && _dirHasScanTargets(dir)) {
        unawaited(_scan());
      }
    });
  }

  /// 统一路径分隔符，便于判断目录归属。
  String _normPath(String p) =>
      p.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '');

  bool _isSameOrChildPath(String child, String parent) {
    final c = _normPath(child).toLowerCase();
    final p = _normPath(parent).toLowerCase();
    if (c == p) return true;
    if (p.endsWith(':')) return c.startsWith(p);
    return c.startsWith('$p/');
  }

  /// 从扫描目录推导对应的游戏实例目录：
  /// - `.../versions/<版本>/mods` 或 `.../versions/<版本>` → 版本目录
  /// - `.../.minecraft/mods` 或 `.../.minecraft` → `.minecraft`
  String? _deriveInstanceDir(String inputDir) {
    final norm = _normPath(inputDir.trim());
    if (norm.isEmpty) return null;
    final parts = norm.split('/');
    for (var i = parts.length - 2; i >= 0; i--) {
      if (parts[i].toLowerCase() == 'versions' &&
          i + 1 < parts.length &&
          parts[i + 1].isNotEmpty) {
        return parts.sublist(0, i + 2).join(Platform.pathSeparator);
      }
    }
    final lower = norm.toLowerCase();
    if (lower.endsWith('/mods') && parts.length > 1) {
      return parts.sublist(0, parts.length - 1).join(Platform.pathSeparator);
    }
    if (lower.endsWith('/.minecraft')) return norm;
    return null;
  }

  bool _dirHasScanTargets(String dir) {
    try {
      for (final e in Directory(dir).listSync(followLinks: false)) {
        if (e is Directory) return true;
        if (e is File && e.path.toLowerCase().endsWith('.jar')) return true;
      }
    } catch (_) {}
    return false;
  }

  /// 扫描目录变化时，自动把「游戏实例目录」同步到本地软件对应目录。
  void _syncInstanceDirFromInput(String inputDir) {
    final derived = _deriveInstanceDir(inputDir);
    if (derived != null && _instanceCtl.text.trim() != derived) {
      _instanceCtl.text = derived;
    }
  }

  void _loadInputDir(String dir, {String? log}) {
    setState(() {
      _dirCtl.text = dir;
      _syncInstanceDirFromInput(dir);
    });
    _persist();
    if (log != null) widget.onLog(log);
    if (_dirHasScanTargets(dir)) unawaited(_scan());
  }

  @override
  void dispose() {
    unawaited(_backgroundPersistence ?? Future<void>.value());
    _dirCtl.dispose();
    _outCtl.dispose();
    _versionCtl.dispose();
    _baseCtl.dispose();
    _keyCtl.dispose();
    _modelCtl.dispose();
    _instanceCtl.dispose();
    _verifyModelCtl.dispose();
    _verifyBaseCtl.dispose();
    super.dispose();
  }

  String get _backendHint => switch (_backend) {
    BackendKind.freeOnline =>
      '免费在线后端：无需 API Key，开箱即用。默认匿名额度 5,000 字符/天；'
          '在设置页填任意邮箱并保存可提升到 50,000/天（10 倍），邮箱只用于提额、不发送邮件。'
          '受免费额度限制，翻译失败时保留英文原文。',
    BackendKind.ollama => '本地 Ollama：请在设置页配置服务地址与模型，无需 API Key。',
    BackendKind.baidu => '百度翻译：请在设置页填写 AppID 与密钥。',
    BackendKind.deepl => 'DeepL：请在设置页填写 Auth Key。',
    BackendKind.openai => '',
  };

  String _presetFrom(String base, String model) =>
      presetIdFromUrlAndModel(base, model);

  void _applyPreset(String value) {
    setState(() {
      _preset = value;
      // 切供应商后回到「选清单」态，新预设的默认模型确定可用。
      _customModel = false;
    });
    final preset = presetById(value);
    if (preset == null) {
      // custom：保留用户手填，但模型要切成手填态才好编辑。
      setState(() => _customModel = true);
      return;
    }
    _baseCtl.text = preset.baseUrl;
    _modelCtl.text = preset.model;
    if (preset.note.isNotEmpty) widget.onWarn('${preset.label}：${preset.note}');
  }

  /// 模型选择：预设供应商给下拉清单，选「自定义」才出文本框手填。
  Widget _buildModelPicker(McColors c, bool enabled) {
    final preset = presetById(_preset);
    final cur = _modelCtl.text.trim();

    if (preset == null || preset.models.isEmpty) {
      return TextField(
        key: const Key('workshop_model_custom'),
        controller: _modelCtl,
        enabled: enabled,
        decoration: const InputDecoration(
          isDense: true,
          labelText: '模型',
          hintText: '自行填写该接口支持的型号',
          border: OutlineInputBorder(),
        ),
      );
    }

    // 当前型号不在清单里时插到最前，避免 initialValue 不在 items 里的断言。
    final choices = modelChoicesFor(_preset, cur);
    final safeSelected = _customModel
        ? _kCustomModel
        : (choices.models.contains(cur) ? cur : choices.models.first);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const Key('workshop_model_choice'),
          isExpanded: true,
          initialValue: safeSelected,
          decoration: const InputDecoration(
            isDense: true,
            labelText: '模型',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem(
              value: _kCustomModel,
              child: Text('自定义（手填）'),
            ),
            for (final m in choices.models)
              DropdownMenuItem(value: m, child: Text(m)),
          ],
          onChanged: !enabled
              ? null
              : (v) {
                  if (v == null) return;
                  setState(() {
                    if (v == _kCustomModel) {
                      _customModel = true;
                    } else {
                      _customModel = false;
                      _modelCtl.text = v;
                    }
                  });
                },
        ),
        if (_customModel) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('workshop_model_custom'),
            controller: _modelCtl,
            enabled: enabled,
            decoration: const InputDecoration(
              isDense: true,
              labelText: '模型名称',
              hintText: '该供应商支持的任意型号',
              border: OutlineInputBorder(),
            ),
          ),
        ] else if (choices.includesCustom) ...[
          const SizedBox(height: 4),
          Text(
            '当前型号不在预设清单内，已作为选项保留。',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      ],
    );
  }

  void _persist() {
    final cfg = widget.cfg;
    cfg.workshopInputDir = _dirCtl.text.trim();
    cfg.workshopOutputDir = _outCtl.text.trim();
    cfg.workshopMcVersion = _versionCtl.text.trim().isEmpty
        ? '1.20.4'
        : _versionCtl.text.trim();
    cfg.workshopInstanceDir = _instanceCtl.text.trim();
    cfg.workshopTranslateMode = workshopTranslateModeName(_mode);
    cfg.backend = _backend;
    // 只有 OpenAI 兼容接口才需要这三个字段；免费/其他后端不覆盖用户设置。
    if (_backend == BackendKind.openai) {
      cfg.engine.baseUrl = _baseCtl.text.trim().isEmpty
          ? 'https://api.deepseek.com/v1'
          : _baseCtl.text.trim();
      cfg.engine.apiKey = _keyCtl.text.trim();
      cfg.engine.model = _modelCtl.text.trim().isEmpty
          ? 'deepseek-chat'
          : _modelCtl.text.trim();
    }
    // 高级：双模型 / 质量增强开关。Key 只有一把，老的 extra/verify/image 槽位不再写值。
    cfg.verifyModel = _verifyModelCtl.text.trim();
    cfg.verifyBaseUrl = _verifyBaseCtl.text.trim();
    cfg.useDualVerification = _useDualVerify;
    cfg.useTranslationMemory = _useTm;
    cfg.useContextPrompt = _useContextPrompt;
    // 先严格写凭据库，成功才把 config.json 写成占位符；失败保留原配置并告警。
    unawaited(_persistSecurely(cfg));
  }

  Future<void> _persistSecurely(AppConfig cfg) async {
    bool ok;
    try {
      ok = await saveApiKeys(cfg);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      widget.onWarn('API Key 未能写入系统凭据库，本次密钥未保存。请检查凭据服务后重试，勿关闭程序。');
      return; // 不写 config.json：避免占位符覆盖后 Key 两头丢
    }
    cfg.saveConfig();
  }

  /// 把当前扫描/翻译进度写成会话快照，崩溃后可恢复。
  ///
  /// 条目和中间译文是引用快照；后台序列化只读取，不在后台写回 State。
  /// 连续多次触发时，后一次会等待前一次落盘完成，避免临时文件互相覆盖。
  void _saveSession({bool completed = false}) {
    if (_entries.isEmpty) return;
    final data = WorkshopSessionData.snapshot(
      _entries,
      inputDir: _dirCtl.text.trim(),
      outputPath: _outCtl.text.trim(),
      mcVersion: _versionCtl.text.trim(),
      instanceDir: _instanceCtl.text.trim(),
      backendName: backendKindName(_backend),
      modeName: workshopTranslateModeName(_mode),
      savedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
      completed: completed,
    );
    final dataDir = widget.cfg.dataDir;
    final previous = _backgroundPersistence ?? Future<void>.value();
    _backgroundPersistence = previous.then((_) async {
      try {
        await Isolate.run(() => saveWorkshopSession(dataDir, data));
        if (completed && mounted) {
          setState(() => _resumable = null);
        }
      } catch (e) {
        if (mounted) widget.onLog('翻译进度快照保存失败：$e');
      }
    });
  }

  /// 恢复上次未完成的翻译会话：重建条目与配置快照。
  Future<void> _resumeSession() async {
    final data = await loadWorkshopSessionAsync(widget.cfg.dataDir);
    if (data == null) {
      widget.onWarn('会话快照已损坏或版本不匹配，无法恢复。');
      if (mounted) setState(() => _resumable = null);
      return;
    }
    if (!mounted) return;
    setState(() {
      _entries
        ..clear()
        ..addAll(data.entries);
      if (data.inputDir.isNotEmpty) _dirCtl.text = data.inputDir;
      if (data.outputPath.isNotEmpty) _outCtl.text = data.outputPath;
      if (data.mcVersion.isNotEmpty) _versionCtl.text = data.mcVersion;
      if (data.instanceDir.isNotEmpty) _instanceCtl.text = data.instanceDir;
      _backend = backendKindFromName(data.backendName);
      _mode = workshopTranslateModeFromName(data.modeName);
      _preset = _presetFrom(_baseCtl.text, _modelCtl.text);
      _resumable = null;
      _filter = 'all';
      _translationDirty = data.entries.any((e) => e.doneKeys > 0);
    });
    widget.onLog(
      '已恢复翻译会话：${data.entries.length} 个 Mod，'
      '${data.info.translatedKeys} 条译文，${data.info.failedKeys} 条失败。',
    );
  }

  /// 切换条目筛选并持久化（只影响展示）。
  void _setFilter(String value) {
    if (_filter == value) return;
    setState(() => _filter = value);
    widget.cfg.workshopFilter = value;
    widget.cfg.saveConfig();
  }

  void _dismissResume() {
    clearWorkshopSession(widget.cfg.dataDir);
    setState(() => _resumable = null);
  }

  /// 用资源管理器打开一键产出的资源包所在目录（就地结果卡用）。
  void _openOneClickOutput() {
    final path = _oneClickResult?.packPath;
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      final dir = file.existsSync() ? file.parent.path : path;
      Process.start('explorer', [dir]);
    } catch (_) {}
  }

  Future<void> _pickInputDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 .minecraft 或 mods 文件夹',
    );
    if (dir == null || !mounted) return;
    _loadInputDir(dir);
  }

  /// 拖入目录/文件到扫描目录框：目录直接用，文件取其所在目录。
  /// 与 modpack_tab 的「整合包文件」语义不同——这里要的是可扫描的 mod 集合，
  /// 所以拖单个 jar 时取其父目录（mods），符合工坊「整包扫描」的定位。
  void _handleDirDrop(List<String> paths) {
    if (paths.isEmpty || !mounted) return;
    var dir = paths.first;
    if (!Directory(dir).existsSync()) {
      final parent = _parentOf(dir);
      if (parent != null) dir = parent;
    }
    if (!Directory(dir).existsSync()) {
      widget.onWarn('拖入的不是可扫描的目录：$dir');
      return;
    }
    _loadInputDir(dir, log: '汉化工坊已载入拖入目录：$dir');
  }

  String? _parentOf(String path) {
    final sep = Platform.pathSeparator;
    final i = path.lastIndexOf(sep);
    if (i <= 0) return null;
    return path.substring(0, i);
  }

  /// 供「整合包汉化」调用：带入解包目录并立即持久化。
  void useInputDir(String dir) {
    if (dir.isEmpty) return;
    _loadInputDir(dir, log: '汉化工坊已载入整合包目录：$dir');
  }

  void _useLauncherDir() {
    final store = LauncherStore.load(widget.cfg.dataDir);
    if (store.minecraftDir.isEmpty) {
      widget.onWarn('启动器还没有设置 Minecraft 目录，请先在「游戏启动」里选择。');
      return;
    }
    _loadInputDir(
      store.minecraftDir,
      log: '汉化工坊已载入启动器目录：${store.minecraftDir}',
    );
  }

  Future<void> _pickOutputFile() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择资源包导出目录',
    );
    if (dir == null || !mounted) return;
    setState(
      () => _outCtl.text = '$dir${Platform.pathSeparator}MC汉化启动器汉化包.zip',
    );
    _persist();
  }

  Future<void> _pickInstanceDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择游戏实例目录（.minecraft 或版本目录）',
    );
    if (dir == null || !mounted) return;
    setState(() => _instanceCtl.text = dir);
    _persist();
  }

  void _useLauncherInstance() {
    final store = LauncherStore.load(widget.cfg.dataDir);
    if (store.minecraftDir.isEmpty) {
      widget.onWarn('启动器还没有设置 Minecraft 目录，请先手动选择实例目录。');
      return;
    }
    setState(() => _instanceCtl.text = store.minecraftDir);
    _persist();
    widget.onLog('已载入启动器游戏目录：${store.minecraftDir}');
  }

  /// 一键汉化：扫描目录 → 翻译 → 导出资源包 → 应用到实例，一条龙跑完。
  /// 这是把 one_click_flow 的现成编排接进 UI，保留下方手动分步入口供精细控制。
  Future<void> _oneClickLocalize() async {
    if (_running || _oneClickRunning) return;
    final dir = _dirCtl.text.trim();
    if (dir.isEmpty || !Directory(dir).existsSync()) {
      widget.onWarn('请先选择存在的 Mod 目录（.minecraft / mods / 整合包目录）。');
      return;
    }
    if (!_ensureApiReady()) return;
    _persist();

    final stopwatch = Stopwatch()..start();
    setState(() {
      _oneClickRunning = true;
      _oneClickStage = oneClickStageLabel(OneClickStage.scanning);
      _oneClickProgress = 0.05;
      _oneClickResult = null;
      _oneClickElapsed = '';
    });
    final cfg = widget.cfg;
    final instance = _instanceCtl.text.trim();
    final applyToInstance =
        instance.isNotEmpty && Directory(instance).existsSync();
    try {
      final result = await runOneClickLocalize(
        cfg: cfg,
        modsDir: dir,
        instanceDir: instance,
        gameVersion: _versionCtl.text.trim().isEmpty
            ? '1.20.4'
            : _versionCtl.text.trim(),
        onStage: (stage) {
          if (!mounted) return;
          setState(() {
            _oneClickStage = oneClickStageLabel(stage);
            switch (stage) {
              case OneClickStage.scanning:
                _oneClickProgress = 0.05;
              case OneClickStage.translating:
                _oneClickProgress = 0.1;
              case OneClickStage.exporting:
                _oneClickProgress = 0.92;
              case OneClickStage.applying:
                _oneClickProgress = 0.96;
              case OneClickStage.done:
                _oneClickProgress = 1;
            }
          });
        },
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            // 翻译阶段占 10%~90%。
            _oneClickProgress = total <= 0
                ? 0.1
                : 0.1 + (done / total).clamp(0.0, 1.0) * 0.8;
          });
        },
        applyToInstance: applyToInstance,
      );
      if (!mounted) return;
      final seconds = (stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1);
      setState(() {
        _oneClickResult = result;
        _oneClickElapsed = seconds;
        _oneClickStage = result.ok
            ? (applyToInstance ? '一键完成：已翻译并装入实例' : '一键完成：已翻译并导出资源包')
            : '一键失败：${result.error}';
      });
      if (result.ok) {
        // 一键链路可能改了配置（词库回填）与实例包，同步就地标识。
        // packPath 现在是文件夹形态（resourcepacks/mcworkshop_zh），不是 zip，
        // 上次用 File(...).uri 取名字会拿到「mcworkshop_zh」但语义对不上；
        // 统一让 core 的 helper 给出资源包 ID 去掉 file/ 的名字。
        if (applyToInstance) {
          final ownId = result.packPath == null
              ? null
              : findOwnLocalizePackId(instance);
          if (ownId != null) {
            final name = ownId.startsWith('file/') ? ownId.substring(5) : ownId;
            setState(() => _appliedPack = name);
          } else if (result.packPath != null) {
            setState(
              () =>
                  _appliedPack = result.packPath!.split(RegExp(r'[\\/]')).last,
            );
          }
        }
        _translationDirty = false;
        widget.onLog(
          '一键汉化完成：${result.modCount} 个 Mod，新译 ${result.appliedKeys} 条，'
          '校验拦截 ${result.rejectedKeys} 条，耗时 $_oneClickElapsed 秒，'
          '资源包：${result.packPath ?? '-'}',
        );
        // 合并调用后 warnings 可能上百条（保留原文 / 同名不同译跳过等），
        // 普通提示写日志防刷屏；含「失败」的可操作错误仍弹 Toast。
        for (final w in result.warnings) {
          if (w.contains('失败')) {
            widget.onWarn(w);
          } else {
            widget.onLog('⚠ $w');
          }
        }
      } else {
        widget.onWarn('一键汉化失败：${result.error}');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _oneClickStage = '一键失败：$e');
      widget.onWarn('一键汉化失败：$e');
    } finally {
      if (mounted) setState(() => _oneClickRunning = false);
    }
  }

  Future<void> _applyToInstance() async {
    if (_running) return;
    final zip = _outCtl.text.trim();
    if (zip.isEmpty || !File(zip).existsSync()) {
      widget.onWarn('资源包还没导出，请先点「导出资源包」。');
      return;
    }
    final instance = _instanceCtl.text.trim();
    if (instance.isEmpty || !Directory(instance).existsSync()) {
      widget.onWarn('请先选择存在的游戏实例目录（.minecraft 或版本目录）。');
      return;
    }
    if (_translationDirty) {
      widget.onWarn(
        '检测到翻译后尚未重新导出：现在应用的是上一次导出的旧包。'
        '请先点「导出资源包」覆盖生成新包，再应用到实例。',
      );
      return;
    }
    setState(() {
      _running = true;
      _phase = '正在应用到游戏实例…';
    });
    try {
      final result = await applyWorkshopPackInIsolate(
        sourceZip: zip,
        instanceDir: instance,
      );
      if (!mounted) return;
      final name = File(zip).uri.pathSegments.last;
      setState(() {
        _appliedPack = name;
        _phase = '';
      });
      widget.onLog(
        '已应用到实例：$instance —— ${result.packId}'
        '${result.copied ? '（已复制 zip）' : '（文件已是最新）'}，'
        '${result.optionsUpdated ? '已自动启用' : '启用列表无需改动'}。'
        '启动游戏即可验证。',
      );
      for (final warning in result.warnings) {
        widget.onWarn(warning);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _phase = '');
      widget.onWarn('应用到实例失败：$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _removeFromInstance() async {
    if (_running) return;
    final instance = _instanceCtl.text.trim();
    final name = _appliedPack;
    if (instance.isEmpty || !Directory(instance).existsSync() || name == null) {
      widget.onWarn('当前实例没有已应用的汉化包。');
      return;
    }
    final messenger = ScaffoldMessenger.of(context); // await 前捕获
    setState(() {
      _running = true;
      _phase = '正在移除汉化包…';
    });
    try {
      final result = removeWorkshopPack(
        instanceDir: instance,
        packFileName: name,
      );
      if (!mounted) return;
      setState(() {
        _appliedPack = null;
        _phase = '';
      });
      final isFolder = !name.toLowerCase().endsWith('.zip');
      widget.onLog(
        '已从实例移除汉化包：$instance —— ${result.packId}'
        '${result.backupPath == null ? '' : '（${isFolder ? '文件夹' : 'zip'} 已移到隐藏备份目录，未删除）'}。',
      );
      for (final warning in result.warnings) {
        widget.onWarn(warning);
      }
      // 移除是可逆的（zip 移到隐藏备份），直接执行 + 撤销条。
      messenger.showSnackBar(
        SnackBar(
          content: const Text('已移除实例汉化包'),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              final undo = undoRemoveWorkshopPack(
                instanceDir: instance,
                packFileName: name,
                movedTo: result.backupPath,
              );
              if (mounted) setState(() => _appliedPack = name);
              for (final w in undo.warnings) {
                widget.onWarn(w);
              }
              widget.onLog('已撤销移除，汉化包重新启用：${undo.packId}');
            },
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _phase = '');
      widget.onWarn('移除汉化包失败：$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _scan() async {
    if (_running) return;
    final dir = _dirCtl.text.trim();
    if (dir.isEmpty || !Directory(dir).existsSync()) {
      widget.onWarn('请先选择存在的项目目录（.minecraft / mods / 整合包目录）。');
      return;
    }
    // 手工输入目录后点扫描时，如果实例目录还是旧的外部路径（如旧版 PCL2），
    // 同步成本地启动器/当前版本对应的目录。
    final derivedInstance = _deriveInstanceDir(dir);
    final localRoot = LauncherStore.load(widget.cfg.dataDir).minecraftDir
        .trim();
    final currentInstance = _instanceCtl.text.trim();
    if (derivedInstance != null &&
        (currentInstance.isEmpty ||
            (localRoot.isNotEmpty &&
                !_isSameOrChildPath(currentInstance, localRoot)))) {
      _instanceCtl.text = derivedInstance;
    }
    _persist();
    setState(() {
      _running = true;
      _phase = '正在扫描语言文件…';
      _entries.clear();
    });
    try {
      // 先把「正在扫描」这一帧画出来，再取生效词库（启动时已在后台预热，
      // 缓存未命中也会走后台 isolate 合并，不在主线程卡顿）。
      await Future<void>.delayed(Duration.zero);
      final glossary = await widget.cfg.effectiveGlossaryAsync();
      var lastPhaseMs = 0;
      final result = await scanWorkshopDirectory(
        dir,
        glossary: glossary,
        useFuzzy: widget.cfg.useFuzzy,
        termTypes: widget.cfg.fuzzyTermTypes,
        progressCb: (done, total) {
          if (!mounted) return;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (done != total && now - lastPhaseMs < 120) return;
          lastPhaseMs = now;
          setState(() => _phase = '正在扫描语言文件 $done / $total…');
        },
      );
      if (!mounted) return;
      setState(() {
        _entries
          ..clear()
          ..addAll(result.entries);
        _phase = '';
      });
      widget.onLog(
        '汉化工坊扫描完成：${result.entries.length} 个 Mod，'
        '跳过汉化包 ${result.skippedLocalized} 个 / 禁用 ${result.skippedDisabled} 个。',
      );
      if (result.truncated) {
        widget.onWarn('目录条目超过扫描上限，结果可能不完整，请缩小目录范围。');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _phase = '');
      widget.onWarn('扫描失败：$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  bool _ensureApiReady() {
    final cfg = widget.cfg;
    switch (_backend) {
      case BackendKind.freeOnline:
        // 免费在线后端开箱即用，无需 Key；连通性失败时引擎会保留英文原文。
        return true;
      case BackendKind.openai:
        if (_keyCtl.text.trim().isEmpty) {
          widget.onWarn('请填写 API Key。密钥只存在本机，但会随翻译请求发送给上面填写的接口。');
          return false;
        }
        if (_baseCtl.text.trim().isEmpty || _modelCtl.text.trim().isEmpty) {
          widget.onWarn('请填写接口地址和模型名。');
          return false;
        }
        if (_useDualVerify && _verifyModelCtl.text.trim().isEmpty) {
          widget.onWarn('已开启双模型交叉验证，请填写复核模型名，或关闭该选项。');
          return false;
        }
        return true;
      case BackendKind.ollama:
        if (cfg.engine.ollamaHost.trim().isEmpty) {
          widget.onWarn('请先在设置页填写 Ollama 服务地址。');
          return false;
        }
        return true;
      case BackendKind.baidu:
        if (cfg.engine.baiduAppid.trim().isEmpty ||
            cfg.engine.baiduSecret.trim().isEmpty) {
          widget.onWarn('请先在设置页填写百度翻译的 AppID 与密钥。');
          return false;
        }
        return true;
      case BackendKind.deepl:
        if (cfg.engine.deeplKey.trim().isEmpty) {
          widget.onWarn('请先在设置页填写 DeepL Auth Key。');
          return false;
        }
        return true;
    }
  }

  Future<void> _translate() => _translateWithMode(_mode);

  /// 仅重试上次翻译失败的键：复用翻译流程，但强制以 retryFailed 模式运行。
  /// 没有失败键时给出提示，不浪费请求。
  Future<void> _retryFailed() async {
    final hasFailed = _entries.any((e) => e.failedKeys.isNotEmpty);
    if (!hasFailed) {
      widget.onWarn('没有可重试的失败项。翻译失败（空译文 / 占位符丢失 / 网络异常）的键会列在这里。');
      return;
    }
    await _translateWithMode(WorkshopTranslateMode.retryFailed);
  }

  Future<void> _translateWithMode(WorkshopTranslateMode mode) async {
    if (_running) return;
    if (!_ensureApiReady()) return;
    final selected = _entries.where((e) => e.selected).toList();
    if (selected.isEmpty) {
      widget.onWarn('请先扫描并勾选至少一个 Mod。');
      return;
    }
    _persist();
    // 翻译前先落一份完整扫描快照，中途崩溃也能恢复到「已扫描未翻译」状态。
    _saveSession();
    _lastCheckpointMs = DateTime.now().millisecondsSinceEpoch;
    setState(() {
      _running = true;
      _phase = '正在翻译 0 / 0…';
    });
    try {
      final cfg = widget.cfg;
      final engineConfig = cfg.engine;
      final engine = buildEngine(_backend, engineConfig);
      final cache = await TranslateCache.loadAsync(cfg.cachePath);
      // force 模式必须绕过缓存，否则会命中旧译文，强制重译失效。
      final force = mode == WorkshopTranslateMode.force;
      // 上下文提示词增强：注入术语表 + 同批词条，提升术语一致性。
      final glossary = await cfg.effectiveGlossaryAsync();
      String Function(String, List<String>)? promptBuilder;
      if (cfg.useContextPrompt && glossary.isNotEmpty) {
        promptBuilder = (base, batchKeys) =>
            buildContextPrompt(base, glossary: glossary, batchKeys: batchKeys);
      }
      VerifyBackend coreBackend = engineToBackend(
        engine,
        engineConfig,
        cache: cache,
        useCache: cfg.useCache && !force,
        progressCb: _reportProgress,
        apiKeys: cfg.apiKeys,
        verifyModel: cfg.verifyModel,
        verifyApiKey: cfg.effectiveVerifyApiKey,
        verifyBaseUrl: cfg.verifyBaseUrl,
        promptBuilder: promptBuilder,
      );

      // 双模型交叉验证：次模型复核主译文，成本翻倍但更准。
      if (cfg.useDualVerification &&
          cfg.verifyModel.trim().isNotEmpty &&
          _backend == BackendKind.openai) {
        final verifyCfg = EngineConfig()
          ..apiKey = cfg.effectiveVerifyApiKey
          ..baseUrl = cfg.verifyBaseUrl.trim().isEmpty
              ? cfg.engine.baseUrl
              : cfg.verifyBaseUrl.trim()
          ..model = cfg.verifyModel.trim()
          ..temperature = cfg.engine.temperature
          ..systemPrompt = cfg.engine.systemPrompt
          ..maxWorkers = cfg.engine.maxWorkers
          ..timeoutSeconds = cfg.engine.timeoutSeconds;
        final verifyEngine = buildEngine(BackendKind.openai, verifyCfg);
        // 次引擎不挂缓存、不重复计入进度，纯复核。
        final secondary = engineToBackend(
          verifyEngine,
          verifyCfg,
          cache: null,
          useCache: false,
          promptBuilder: promptBuilder,
        );
        coreBackend = withDualVerification(coreBackend, secondary);
      }

      // 翻译记忆包装在最外层：命中的键不再发请求，未命中翻译后回填。
      final backend = cfg.useTranslationMemory
          ? withTranslationMemory(
              coreBackend,
              _tm,
              onNotes: (notes) {
                if (notes.isNotEmpty) {
                  widget.onLog('TM 记忆复用 ${notes.length} 条');
                }
              },
            )
          : coreBackend;

      final result = await translateWorkshopEntries(
        _entries,
        backend,
        mode: mode,
      );
      // 记忆库落盘，供下次会话/其他 Mod 复用（后台写，不卡 UI）。
      if (cfg.useTranslationMemory) {
        await _tm.saveAsync(cfg.translationMemoryPath);
      }
      final learned = collectWorkshopLearnedTerms(_entries);
      final added = cfg.mergeBackGlossary(learned);
      // 18 万条用户词库同步排序 + 缩进编码 + 写盘实测 0.5s 以上，正好卡在
      // 「翻译刚结束、用户想切页」的时机；改后台写，失败只记日志不打断流程。
      unawaited(
        cfg.persistGlossaryInBackground().catchError((Object e) {
          if (mounted) widget.onLog('词库后台保存失败：$e');
        }),
      );
      cfg.saveConfig();
      if (!mounted) return;
      setState(() {
        _phase = '';
        // 有新译文落盘，磁盘上的旧 zip 已过期，必须重新导出再应用。
        if (result.appliedKeys > 0) _translationDirty = true;
      });
      // 翻译成功后更新快照（此时还没导出，崩溃后仍需能恢复译文继续导出）。
      _saveSession();
      final modeLabel = switch (mode) {
        WorkshopTranslateMode.append => '增量（只翻未译）',
        WorkshopTranslateMode.skipCovered => '跳过高覆盖',
        WorkshopTranslateMode.force => '强制全量重译',
        WorkshopTranslateMode.retryFailed => '仅重试失败项',
      };
      final extra = switch (mode) {
        WorkshopTranslateMode.skipCovered =>
          '，跳过 ${result.skippedEntries} 个已达标 Mod',
        WorkshopTranslateMode.force => '，覆盖旧译文 ${result.overwrittenKeys} 条',
        _ => '',
      };
      final failHint = result.failedKeys > 0
          ? '，仍有 ${result.failedKeys} 条失败可再重试'
          : '';
      final verb = switch (mode) {
        WorkshopTranslateMode.force => '重译',
        WorkshopTranslateMode.retryFailed => '重试成功',
        _ => '新译',
      };
      widget.onLog(
        '汉化工坊翻译完成（$modeLabel）：处理 ${result.changedEntries} 个 Mod，'
        '$verb ${result.appliedKeys} 条，'
        '校验拦截 ${result.rejectedKeys} 条$extra$failHint，回填词库 $added 条。',
      );
    } catch (e) {
      if (!mounted) return;
      // 把错误留在状态栏，用户不必切到「日志」页才知道失败了。
      setState(() => _phase = '翻译失败：$e');
      widget.onWarn('翻译失败：$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  /// 高级选项：TM 记忆 / 上下文提示词 / 多 Key 轮询 / 双模型交叉验证。
  Widget _buildAdvancedOptions(McColors c) {
    return WorkshopAdvancedOptions(
      c: c,
      running: _running,
      useTm: _useTm,
      useContextPrompt: _useContextPrompt,
      useDualVerify: _useDualVerify,
      verifyModelCtl: _verifyModelCtl,
      verifyBaseCtl: _verifyBaseCtl,
      onUseTmChanged: (v) => setState(() => _useTm = v),
      onUseContextPromptChanged: (v) => setState(() => _useContextPrompt = v),
      onUseDualVerifyChanged: (v) => setState(() => _useDualVerify = v),
    );
  }

  Future<void> _openPreflight() async {
    if (_entries.isEmpty) {
      widget.onWarn('请先扫描 Mod 目录，再做翻译前预检。');
      return;
    }
    final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
    final report = buildPreflightReport(
      _entries,
      cacheHas: (src) => cache.get(src)?.isNotEmpty ?? false,
    );
    if (!mounted) return;
    final c = McColors.of(context);
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('翻译前预检'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '共 ${report.totalKeys} 条 · 需联网翻译 ${report.needTranslate} 条 · '
                '缓存命中 ${report.cacheHits} 条 · 词库预填 ${report.prefilled} 条 · '
                '可跳过 ${report.skipCount} 个 Mod',
              ),
              const SizedBox(height: 6),
              Text(
                '预估消耗约 ${report.estimatedTokens} tokens。',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '额度视角：${report.offlinePercent}% 的条目（自带中文 / 词库 / 缓存）'
                  '无需联网，不消耗免费额度；只有 ${report.onlinePercent}% '
                  '（${report.needTranslate} 条）需要联网。'
                  '免费通道匿名额度 5,000 字符/天，填邮箱后 50,000/天。',
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
              if (widget.cfg.preflightSkipLocalized && report.skipCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '提示：${report.skipCount} 个 Mod 已自带中文或已被词库/缓存完全覆盖，'
                    '增量模式下会自动跳过，不消耗额度。',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              const SizedBox(height: 12),
              ...report.items
                  .take(12)
                  .map(
                    (i) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${i.name}：自带 ${i.existingZh} · 预填 ${i.prefilled} · '
                        '缓存 ${i.cacheHits} · 需译 ${i.needTranslate}'
                        '${i.canSkip ? '（可跳过）' : ''}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
              if (report.items.length > 12)
                Text(
                  '…另有 ${report.items.length - 12} 个 Mod',
                  style: const TextStyle(fontSize: 12),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 打开质检校对对话框：汇总所有已质检 Mod 的问题，逐条改译文后写回。
  Future<void> _openQcReview() async {
    final qcEntries = _entries.where((e) => e.qc != null).toList();
    if (qcEntries.isEmpty) {
      widget.onWarn('还没有质检结果，请先翻译 Mod。');
      return;
    }
    final totalIssues = qcEntries.fold<int>(
      0,
      (sum, e) => sum + e.qc!.issues.length,
    );
    if (totalIssues == 0) {
      widget.onLog('质检通过：未发现明显问题。');
    }
    await showDialog<void>(
      context: context,
      builder: (_) => QcReviewDialog(
        entries: qcEntries,
        onConfirm: (changes) {
          if (changes.isEmpty) return;
          var applied = 0;
          final reviewedTerms = <String, String>{};
          for (final e in _entries) {
            final byKey = changes[e.path];
            if (byKey == null || e.prep == null) continue;
            e.translations.addAll(byKey);
            // 改完即时复检，让徽标与报告反映最新译文。
            e.qc = checkQuality(e.prep!.baseFlat, e.translations);
            applied += byKey.length;
            // 反馈闭环：把人工校对结果按原文回填到记忆库 + 词库候选。
            byKey.forEach((key, zh) {
              final src = e.prep!.baseFlat[key];
              if (src != null &&
                  src.trim().isNotEmpty &&
                  zh.trim().isNotEmpty) {
                _tm.remember(src, zh);
                reviewedTerms[src] = zh;
              }
            });
          }
          if (widget.cfg.useTranslationMemory) {
            unawaited(_tm.saveAsync(widget.cfg.translationMemoryPath));
          }
          // 一键回填「我的词库」：只增不覆盖用户手改词条。
          var glossaryAdded = 0;
          if (reviewedTerms.isNotEmpty) {
            glossaryAdded = widget.cfg.mergeBackGlossary(reviewedTerms);
            if (glossaryAdded > 0) {
              unawaited(
                widget.cfg.persistGlossaryInBackground().catchError((Object e) {
                  widget.onLog('词库后台保存失败：$e');
                }),
              );
              widget.cfg.saveConfig();
            }
          }
          if (applied > 0 && mounted) {
            setState(() => _translationDirty = true);
            final feedback = glossaryAdded > 0 ? '，并回填词库 $glossaryAdded 条' : '';
            widget.onLog('质检校对：已保存 $applied 条修改$feedback，需重新导出资源包。');
          }
        },
      ),
    );
  }

  Future<void> _export() async {
    if (_running) return;
    final exportable = _entries
        .where((e) => e.selected && e.prep != null)
        .toList();
    if (exportable.isEmpty) {
      widget.onWarn('没有可导出的 Mod，请先扫描。');
      return;
    }
    _persist();
    final out = _outCtl.text.trim().isEmpty
        ? defaultWorkshopPackName(widget.cfg.dataDir)
        : _outCtl.text.trim();
    if (!out.toLowerCase().endsWith('.zip')) {
      widget.onWarn('导出路径需要以 .zip 结尾。');
      return;
    }
    setState(() {
      _running = true;
      _phase = '正在生成资源包…';
    });
    try {
      final format = workshopPackFormatForVersion(_versionCtl.text);
      final result = await exportWorkshopResourcePack(
        _entries,
        out,
        packFormat: format,
      );
      if (!mounted) return;
      setState(() {
        _phase = '';
        _translationDirty = false; // 新包已落盘，陈旧告警解除。
        _resumable = null;
      });
      clearWorkshopSession(widget.cfg.dataDir);
      widget.onLog(
        '资源包已导出：$out（${result.entryCount} 个 Mod / '
        '${result.fileCount} 个语言文件，pack_format=$format）',
      );
      for (final warning in result.warnings) {
        widget.onWarn(warning);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _phase = '');
      widget.onWarn('资源包导出失败：$e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<bool> _confirm(String title, String content) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Text(
          content,
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  Future<void> _clear() async {
    if (_entries.isEmpty) return;
    final ok = await _confirm(
      '清空扫描结果',
      '将清除 ${_entries.length} 个 Mod 的扫描与翻译结果，此操作不可撤销。\n'
          '已经导出的资源包文件不受影响。确定要继续吗？',
    );
    if (!ok || !mounted) return;
    setState(() {
      _entries.clear();
      _phase = '';
      _resumable = null;
    });
    clearWorkshopSession(widget.cfg.dataDir);
  }

  List<WorkshopEntry> get _visibleEntries {
    return switch (_filter) {
      'pending' =>
        _entries.where((e) => e.status == WorkshopEntryStatus.scanned).toList(),
      'done' =>
        _entries.where((e) => e.status == WorkshopEntryStatus.done).toList(),
      'failed' => _entries.where((e) => e.failedKeys.isNotEmpty).toList(),
      'qc' => _entries.where((e) => e.qcActionable > 0).toList(),
      _ => _entries,
    };
  }

  /// 由当前阶段文案与条目状态推断步骤条位置：0 选目录 → 1 扫描 → 2 翻译 → 3 导出 → 4 应用。
  int _currentStepIndex() {
    final p = _phase;
    if (p.contains('应用') || p.contains('移除汉化')) return 4;
    if (p.contains('资源包') || p.contains('导出')) return 3;
    if (p.contains('翻译')) return 2;
    if (p.contains('扫描')) return 1;
    // 无阶段文案时按已有数据推断，让用户一进来就看到进度位置。
    if (_entries.isNotEmpty) return 2;
    if (_dirCtl.text.trim().isNotEmpty) return 1;
    return 0;
  }

  /// 效果图 19：未扫描前的当前实例任务页。左侧是对象选择、运行方式与开始按钮，
  /// 右侧是任务摘要；扫描后切回原有的分步工作台。
  Widget _buildSetupView(McColors c, bool uiBusy) {
    final rawDir = _dirCtl.text.trim();
    final dirName = rawDir.isEmpty
        ? '尚未选择目录'
        : rawDir.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).last;
    final modeText = switch (_mode) {
      WorkshopTranslateMode.append => '增量翻译 · 只处理未译内容',
      WorkshopTranslateMode.skipCovered => '跳过已覆盖 · 保留已有译文',
      WorkshopTranslateMode.force => '强制重译 · 覆盖已有译文',
      WorkshopTranslateMode.retryFailed => '仅重试失败 · 补齐遗留条目',
    };
    Widget selectorCard({
      required IconData icon,
      required String title,
      required String subtitle,
      required bool active,
      VoidCallback? onTap,
    }) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.only(right: 10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: uiBusy ? null : onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: active ? const Color(0xFFF2F7FF) : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active
                      ? const Color(0xFF4C8EDB)
                      : const Color(0xFFD8E3EE),
                  width: active ? 1.5 : 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 20,
                    color: active
                        ? const Color(0xFF246FBD)
                        : const Color(0xFF6D8194),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: active
                                ? const Color(0xFF1E5FA8)
                                : const Color(0xFF31475B),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF788B9C),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget sectionTitle(String n, String text) => Row(
      children: [
        Container(
          width: 21,
          height: 21,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: Color(0xFF3F86D6),
            shape: BoxShape.circle,
          ),
          child: Text(
            n,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: Color(0xFF2A4055),
          ),
        ),
      ],
    );

    final left = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE0E9F2)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A1D3855),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionTitle('1', '选择要汉化的对象'),
          const SizedBox(height: 10),
          Row(
            children: [
              selectorCard(
                icon: Icons.view_in_ar_outlined,
                title: '当前实例',
                subtitle: '翻译整个 Mods 目录',
                active: true,
                onTap: _pickInputDir,
              ),
              selectorCard(
                icon: Icons.description_outlined,
                title: 'JAR 文件',
                subtitle: '一个或多个文件',
                active: false,
                onTap: widget.onOpenJar ?? () => _pickInputDir(),
              ),
              selectorCard(
                icon: Icons.inventory_2_outlined,
                title: '整合包',
                subtitle: '解包、汉化并重打包',
                active: false,
                onTap: widget.onOpenModpack ?? _pickInputDir,
              ),
            ],
          ),
          const SizedBox(height: 12),
          DropTarget(
            enable: !uiBusy,
            onDragEntered: (_) => setState(() => _dirDragOver = true),
            onDragExited: (_) => setState(() => _dirDragOver = false),
            onDragDone: (details) {
              setState(() => _dirDragOver = false);
              _handleDirDrop(details.files.map((f) => f.path).toList());
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _dirDragOver
                    ? const Color(0xFFEAF4FF)
                    : const Color(0xFFF6F9FC),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _dirDragOver
                      ? const Color(0xFF4C8EDB)
                      : const Color(0xFFDCE6F0),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFF3F7FCA),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.folder_open_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          dirName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF243B50),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          rawDir.isEmpty
                              ? '选择 .minecraft / mods / 整合包目录'
                              : '${_entries.length} 个对象 · $rawDir',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF718596),
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: uiBusy ? null : _pickInputDir,
                    child: const Text('切换对象'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _dirCtl,
            enabled: !uiBusy,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              _persist();
              _scan();
            },
            decoration: InputDecoration(
              isDense: true,
              labelText: _dirDragOver
                  ? '松开鼠标载入此目录'
                  : '扫描目录（.minecraft / mods / 整合包目录，可拖入）',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          sectionTitle('2', '确认本次运行方式'),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FBFE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFDCE6F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '翻译服务',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8194A5),
                        ),
                      ),
                      const SizedBox(height: 5),
                      const Text(
                        '翻译后端',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8194A5),
                        ),
                      ),
                      Text(
                        _backend == BackendKind.freeOnline
                            ? '免费在线后端'
                            : _backend == BackendKind.openai
                            ? 'OpenAI 兼容接口'
                            : _backend == BackendKind.ollama
                            ? '本地 Ollama'
                            : _backend == BackendKind.baidu
                            ? '百度翻译'
                            : 'DeepL',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF2B4257),
                        ),
                      ),
                      const SizedBox(height: 6),
                      _buildModelPicker(c, !uiBusy),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  constraints: const BoxConstraints(minHeight: 64),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FBFE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFDCE6F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '翻译模式',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8194A5),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        modeText,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF2B4257),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: uiBusy ? null : _openPreflight,
              child: const Text('展开高级设置：输出位置、模型、并发、质检与双模型复核。'),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              FilledButton.icon(
                key: const Key('workshop_start_localize'),
                onPressed: uiBusy ? null : _oneClickLocalize,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF2E7DD1),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 14,
                  ),
                ),
                icon: McBusyIcon(
                  busy: _oneClickRunning,
                  icon: Icons.play_arrow,
                ),
                label: const Text('开始汉化'),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: uiBusy ? null : _oneClickLocalize,
                child: const Text('一键汉化'),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: uiBusy ? null : _openPreflight,
                child: const Text('先运行翻译预检'),
              ),
            ],
          ),
          const Divider(height: 24),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: uiBusy ? null : _scan,
                icon: const Icon(Icons.manage_search, size: 16),
                label: const Text('扫描 Mod'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _translate,
                icon: const Icon(Icons.auto_awesome, size: 16),
                label: const Text('开始翻译'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _retryFailed,
                icon: const Icon(Icons.replay_outlined, size: 16),
                label: const Text('重试失败'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _openQcReview,
                icon: const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('质检校对'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _export,
                icon: const Icon(Icons.inventory_2_outlined, size: 16),
                label: const Text('导出资源包'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _applyToInstance,
                icon: const Icon(Icons.sports_esports_outlined, size: 16),
                label: const Text('应用到实例'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '游戏实例目录（.minecraft / 版本目录）',
            style: TextStyle(fontSize: 11.5, color: Color(0xFF718596)),
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _instanceCtl,
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    );

    Widget summaryItem(String label, String value, String note) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: Color(0xFF8194A5)),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: Color(0xFF20384E),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            note,
            style: const TextStyle(fontSize: 11.5, color: Color(0xFF74889A)),
          ),
        ],
      ),
    );

    final right = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFD7E7FA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '任务摘要',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFF4B7FB5),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            '开始前，确认这三件事',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Color(0xFF20384E),
            ),
          ),
          const Text(
            '其余选项会在需要时展开。',
            style: TextStyle(fontSize: 12, color: Color(0xFF718596)),
          ),
          const Divider(height: 28),
          summaryItem('结果如何交付', '资源包 → 应用到实例', '导出后可一键装进当前游戏实例'),
          summaryItem('运行中可控制', '暂停 · 恢复 · 取消', '进度会保留在活动中心，切页不丢'),
          summaryItem('完成后可继续', '预览 · 质检 · 重试失败 · 还原', '先看未翻译报告，再决定是否应用'),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFD7E7FA)),
            ),
            child: const Text(
              '开始后可以切换到其他页面，进度会保留在活动中心。完成后先预览，再决定是否应用到实例。',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: Color(0xFF4C657D),
              ),
            ),
          ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        if (!wide) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [left, const SizedBox(height: 12), right],
            ),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 7, child: left),
              const SizedBox(width: 14),
              Expanded(
                flex: 3,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 540),
                  child: IntrinsicHeight(child: right),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final uiBusy = _running || _oneClickRunning;
    if (_entries.isEmpty &&
        !uiBusy &&
        _oneClickResult == null &&
        _resumable == null) {
      return _buildSetupView(c, uiBusy);
    }
    final done = _entries
        .where((e) => e.status == WorkshopEntryStatus.done)
        .length;
    final failed = _entries
        .where((e) => e.status == WorkshopEntryStatus.failed)
        .length;
    final selected = _entries.where((e) => e.selected).length;
    final applied = _entries.fold<int>(0, (sum, e) => sum + e.doneKeys);
    final failedKeysTotal = _entries.fold<int>(
      0,
      (sum, e) => sum + e.failedKeys.length,
    );
    // 工具栏分组分隔线：准备 / 执行 / 交付 / 一键入口，避免 11 个按钮糊成一片。
    final toolSep = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Container(width: 1, height: 18, color: c.line),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 步骤条 + KPI 前置（借鉴 PCL2/Pakku 关键数据前置）。
        // 窗口高度不足时自动收起，避免挤爆下方主内容区。
        if (MediaQuery.of(context).size.height >= 720) ...[
          McStepper(
            labels: const ['选择目录', '扫描 Mod', '翻译', '导出', '应用'],
            activeIndex: _currentStepIndex(),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: McKpiStrip(
              items: [
                ('扫描模组', '${_entries.length}', '个'),
                ('已选', '$selected', '个'),
                ('已处理', '$done', '个'),
                ('失败', '$failed', '个'),
                ('新译', '$applied', '条'),
              ],
            ),
          ),
        ],
        McToolbar(
          verticalPadding: 8,
          children: [
            FilledButton.icon(
              onPressed: (_running || _oneClickRunning)
                  ? null
                  : _oneClickLocalize,
              icon: McBusyIcon(busy: _oneClickRunning, icon: Icons.bolt),
              label: const Text('一键汉化'),
            ),
            toolSep,
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _pickInputDir,
              icon: const Icon(Icons.folder_open),
              label: const Text('选择目录'),
            ),
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _useLauncherDir,
              icon: const Icon(Icons.launch),
              label: const Text('用启动器·扫描目录'),
            ),
            toolSep,
            // 手动分步与主入口「一键汉化」区分层级：这里统一用次要按钮。
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _scan,
              icon: McBusyIcon(
                busy: _phase.contains('扫描'),
                icon: Icons.manage_search,
              ),
              label: const Text('扫描 Mod'),
            ),
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _translate,
              icon: McBusyIcon(
                busy: _phase.contains('翻译'),
                icon: Icons.auto_awesome,
              ),
              label: const Text('开始翻译'),
            ),
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _retryFailed,
              icon: const Icon(Icons.replay_outlined),
              label: Text(
                failedKeysTotal == 0 ? '重试失败' : '重试失败 ($failedKeysTotal)',
              ),
            ),
            IconButton(
              onPressed: uiBusy ? null : _openPreflight,
              tooltip: '翻译前预检',
              icon: const Icon(Icons.tune_outlined),
            ),
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _openQcReview,
              icon: const Icon(Icons.fact_check_outlined),
              label: const Text('质检校对'),
            ),
            toolSep,
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _export,
              icon: McBusyIcon(
                busy: _phase.contains('资源包'),
                icon: Icons.inventory_2_outlined,
              ),
              label: const Text('导出资源包'),
            ),
            OutlinedButton.icon(
              onPressed: uiBusy ? null : _applyToInstance,
              icon: McBusyIcon(
                busy: _phase.contains('实例'),
                icon: Icons.sports_esports_outlined,
              ),
              label: const Text('应用到实例'),
            ),
            toolSep,
            TextButton.icon(
              onPressed: uiBusy ? null : () => _clear(),
              icon: const Icon(Icons.clear_all, size: 16),
              label: const Text('清空'),
            ),
          ],
        ),
        // 一键汉化进行中：就地显示阶段 + 实时百分比进度条。
        if (_oneClickRunning)
          Container(
            margin: const EdgeInsets.fromLTRB(24, 10, 24, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: c.grass.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.grass.withValues(alpha: 0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _oneClickStage,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: c.grass,
                        ),
                      ),
                    ),
                    Text(
                      '${(_oneClickProgress * 100).round()}%',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: _oneClickProgress.clamp(0.0, 1.0),
                  minHeight: 6,
                  color: c.grass,
                ),
              ],
            ),
          ),
        // 一键汉化完成/失败：就地结果卡，不再只写全局日志。
        if (!_oneClickRunning && _oneClickResult != null)
          Container(
            margin: const EdgeInsets.fromLTRB(24, 10, 24, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _oneClickResult!.ok
                  ? c.grass.withValues(alpha: 0.08)
                  : c.red.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: (_oneClickResult!.ok ? c.grass : c.red).withValues(
                  alpha: 0.4,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _oneClickResult!.ok
                      ? Icons.check_circle
                      : Icons.error_outline,
                  size: 18,
                  color: _oneClickResult!.ok ? c.grass : c.red,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _oneClickResult!.ok
                        ? '一键完成：${_oneClickResult!.modCount} 个 Mod · '
                              '新译 ${_oneClickResult!.appliedKeys} 条 · '
                              '拦截 ${_oneClickResult!.rejectedKeys} 条 · '
                              '耗时 $_oneClickElapsed 秒'
                        : '一键失败：${_oneClickResult!.error}（耗时 $_oneClickElapsed 秒）',
                    style: TextStyle(
                      fontSize: 12,
                      color: _oneClickResult!.ok ? c.grass : c.red,
                    ),
                  ),
                ),
                if (_oneClickResult!.ok && _oneClickResult!.packPath != null)
                  TextButton.icon(
                    onPressed: _openOneClickOutput,
                    icon: const Icon(Icons.folder_open, size: 15),
                    label: const Text('打开资源包'),
                  ),
                if (!_oneClickResult!.ok)
                  TextButton.icon(
                    onPressed: uiBusy ? null : _oneClickLocalize,
                    icon: const Icon(Icons.refresh, size: 15),
                    label: const Text('重试'),
                  ),
                IconButton(
                  onPressed: () => setState(() => _oneClickResult = null),
                  tooltip: '关闭',
                  icon: const Icon(Icons.close, size: 15),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        if (_resumable != null && !uiBusy)
          Container(
            margin: const EdgeInsets.fromLTRB(24, 10, 24, 0),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: c.gold.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.gold.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: [
                Icon(Icons.restore_outlined, size: 18, color: c.gold),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '发现上次未完成的翻译：${_resumable!.entryCount} 个 Mod / '
                    '${_resumable!.translatedKeys} 条译文'
                    '${_resumable!.failedKeys > 0 ? ' / ${_resumable!.failedKeys} 条失败' : ''}'
                    '（保存于 ${_resumable!.savedAt.toString().substring(0, 16)}）',
                    style: TextStyle(fontSize: 12, color: c.gold),
                  ),
                ),
                TextButton.icon(
                  onPressed: _dismissResume,
                  icon: const Icon(Icons.close, size: 15),
                  label: const Text('忽略'),
                ),
                FilledButton.icon(
                  onPressed: _resumeSession,
                  icon: const Icon(Icons.restore, size: 15),
                  label: const Text('恢复会话'),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
          child: DropTarget(
            enable: !uiBusy,
            onDragEntered: (_) => setState(() => _dirDragOver = true),
            onDragExited: (_) => setState(() => _dirDragOver = false),
            onDragDone: (details) {
              setState(() => _dirDragOver = false);
              _handleDirDrop(details.files.map((f) => f.path).toList());
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              decoration: BoxDecoration(
                color: _dirDragOver
                    ? c.grassSoft.withValues(alpha: 0.4)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                border: _dirDragOver
                    ? Border.all(color: c.grass, width: 1.5)
                    : null,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _dirCtl,
                      enabled: !uiBusy,
                      onSubmitted: (_) {
                        _persist();
                        _scan();
                      },
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: _dirDragOver
                            ? '松开鼠标载入此目录'
                            : '扫描目录（.minecraft / mods / 整合包目录，可拖入）',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 1000;
                final sideHeight = constraints.maxHeight < 700 ? 190.0 : 260.0;
                final listPanel = McPanel(
                  title: 'Mod 列表',
                  note: '勾选要翻译的条目，底部可一键全选 / 反选',
                  icon: Icons.extension_outlined,
                  fill: true,
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            McChip(
                              label: '全部',
                              icon: Icons.apps_outlined,
                              count: _entries.length,
                              selected: _filter == 'all',
                              onTap: () => _setFilter('all'),
                            ),
                            McChip(
                              label: '待翻译',
                              icon: Icons.schedule,
                              count: _entries
                                  .where(
                                    (e) =>
                                        e.status == WorkshopEntryStatus.scanned,
                                  )
                                  .length,
                              selected: _filter == 'pending',
                              onTap: () => _setFilter('pending'),
                            ),
                            McChip(
                              label: '已处理',
                              icon: Icons.check_circle_outline,
                              count: done,
                              selected: _filter == 'done',
                              onTap: () => _setFilter('done'),
                            ),
                            McChip(
                              label: '失败',
                              icon: Icons.error_outline,
                              count: _entries
                                  .where((e) => e.failedKeys.isNotEmpty)
                                  .length,
                              selected: _filter == 'failed',
                              onTap: () => _setFilter('failed'),
                            ),
                            McChip(
                              label: '待校对',
                              icon: Icons.fact_check_outlined,
                              count: _entries
                                  .where((e) => e.qcActionable > 0)
                                  .length,
                              selected: _filter == 'qc',
                              onTap: () => _setFilter('qc'),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: c.line2)),
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 24,
                              child: Checkbox(
                                value:
                                    _entries.isNotEmpty &&
                                    _entries.every((e) => e.selected),
                                tristate: true,
                                onChanged: uiBusy
                                    ? null
                                    : (v) => setState(() {
                                        for (final e in _entries) {
                                          e.selected = v == true;
                                        }
                                      }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Expanded(
                              child: Text(
                                'Mod',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(
                              width: 82,
                              child: Text(
                                '进度',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(
                              width: 76,
                              child: Text(
                                '状态',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: _visibleEntries.isEmpty
                            ? McEmpty(
                                _entries.isEmpty
                                    ? '选择 .minecraft / mods 目录后点击「扫描 Mod」\n'
                                          '会读取 JAR 内的语言文件，不会修改原文件'
                                    : '当前筛选下没有条目',
                                icon: Icons.extension_off_outlined,
                                // 就近给出行动入口，不用回到顶部工具栏找按钮。
                                child: _entries.isEmpty
                                    ? OutlinedButton.icon(
                                        onPressed: uiBusy
                                            ? null
                                            : _pickInputDir,
                                        icon: const Icon(
                                          Icons.folder_open,
                                          size: 15,
                                        ),
                                        label: const Text('去选择目录'),
                                      )
                                    : null,
                              )
                            : ListView.builder(
                                itemCount: _visibleEntries.length,
                                itemBuilder: (context, i) =>
                                    _row(c, _visibleEntries[i]),
                              ),
                      ),
                    ],
                  ),
                );

                final sidePanel = McPanel(
                  title: '翻译、导出与应用',
                  note: _backend == BackendKind.freeOnline
                      ? '免费后端开箱即用'
                      : '密钥仅存本机',
                  icon: Icons.tune,
                  fill: true,
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DropdownButtonFormField<BackendKind>(
                          key: ValueKey(_backend),
                          isExpanded: true,
                          initialValue: _backend,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: '翻译后端',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: BackendKind.freeOnline,
                              child: Text('免费在线（推荐，无需 Key）'),
                            ),
                            DropdownMenuItem(
                              value: BackendKind.openai,
                              child: Text('自定义 AI 接口（需 Key）'),
                            ),
                            DropdownMenuItem(
                              value: BackendKind.ollama,
                              child: Text('本地 Ollama'),
                            ),
                            DropdownMenuItem(
                              value: BackendKind.baidu,
                              child: Text('百度翻译（需 Key）'),
                            ),
                            DropdownMenuItem(
                              value: BackendKind.deepl,
                              child: Text('DeepL（需 Key）'),
                            ),
                          ],
                          onChanged: uiBusy
                              ? null
                              : (v) {
                                  if (v != null) {
                                    setState(() => _backend = v);
                                    _persist();
                                  }
                                },
                        ),
                        const SizedBox(height: 8),
                        DropdownButtonFormField<WorkshopTranslateMode>(
                          key: ValueKey(_mode),
                          isExpanded: true,
                          initialValue: _mode,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: '翻译模式',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: WorkshopTranslateMode.append,
                              child: Text('增量翻译（只翻未译）'),
                            ),
                            DropdownMenuItem(
                              value: WorkshopTranslateMode.skipCovered,
                              child: Text('跳过高覆盖 Mod'),
                            ),
                            DropdownMenuItem(
                              value: WorkshopTranslateMode.force,
                              child: Text('强制全量重译'),
                            ),
                          ],
                          onChanged: uiBusy
                              ? null
                              : (v) {
                                  if (v != null) {
                                    setState(() => _mode = v);
                                    _persist();
                                  }
                                },
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(switch (_mode) {
                            WorkshopTranslateMode.append => '保留已有译文，最省请求。',
                            WorkshopTranslateMode.skipCovered =>
                              '已译覆盖率 ≥90% 的 Mod 整个跳过，适合整合包小版本升级。',
                            WorkshopTranslateMode.force =>
                              '忽略缓存与旧译文，全部重新翻译并覆盖旧译文。',
                            WorkshopTranslateMode.retryFailed => '只重试上次翻译失败的键。',
                          }, style: TextStyle(fontSize: 11, color: c.muted)),
                        ),
                        if (_backend == BackendKind.openai) ...[
                          const SizedBox(height: 8),
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            initialValue: _preset,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: '接口预设',
                              border: OutlineInputBorder(),
                            ),
                            items: [
                              ...kApiPresets.map(
                                (p) => DropdownMenuItem(
                                  value: p.id,
                                  child: Text(p.label),
                                ),
                              ),
                              const DropdownMenuItem(
                                value: 'custom',
                                child: Text('自定义兼容接口'),
                              ),
                            ],
                            onChanged: uiBusy
                                ? null
                                : (v) {
                                    if (v != null) _applyPreset(v);
                                  },
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _baseCtl,
                            enabled: !uiBusy,
                            decoration: const InputDecoration(
                              isDense: true,
                              labelText: '接口地址',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          _buildModelPicker(c, !uiBusy),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _keyCtl,
                            enabled: !uiBusy,
                            obscureText: _obscureKey,
                            decoration: InputDecoration(
                              isDense: true,
                              labelText: 'API Key',
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                tooltip: _obscureKey ? '显示密钥' : '隐藏密钥',
                                icon: Icon(
                                  _obscureKey
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                  size: 18,
                                ),
                                onPressed: () =>
                                    setState(() => _obscureKey = !_obscureKey),
                              ),
                            ),
                          ),
                          const SizedBox(height: 6),
                          _buildAdvancedOptions(c),
                        ],
                        if (_backend != BackendKind.openai) ...[
                          const SizedBox(height: 8),
                          Text(
                            _backendHint,
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ],
                        const SizedBox(height: 8),
                        TextField(
                          controller: _versionCtl,
                          enabled: !uiBusy,
                          decoration: InputDecoration(
                            isDense: true,
                            labelText:
                                '目标 MC 版本（pack_format=${workshopPackFormatForVersion(_versionCtl.text)}）',
                            border: const OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _outCtl,
                          enabled: !uiBusy,
                          decoration: InputDecoration(
                            isDense: true,
                            labelText: '资源包导出路径（.zip）',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: '选择导出目录',
                              icon: const Icon(Icons.folder_open, size: 18),
                              onPressed: uiBusy ? null : _pickOutputFile,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _instanceCtl,
                          enabled: !uiBusy,
                          decoration: InputDecoration(
                            isDense: true,
                            labelText: '游戏实例目录（.minecraft / 版本目录）',
                            border: const OutlineInputBorder(),
                            suffixIcon: IconButton(
                              tooltip: '选择实例目录',
                              icon: const Icon(Icons.folder_open, size: 18),
                              onPressed: uiBusy ? null : _pickInstanceDir,
                            ),
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Wrap(
                            spacing: 2,
                            children: [
                              TextButton.icon(
                                onPressed: uiBusy ? null : _useLauncherInstance,
                                icon: const Icon(
                                  Icons.sports_esports,
                                  size: 16,
                                ),
                                label: const Text('用启动器·实例目录'),
                              ),
                              TextButton.icon(
                                onPressed: uiBusy ? null : _persist,
                                icon: const Icon(Icons.save_outlined, size: 16),
                                label: const Text('保存设置'),
                              ),
                              if (_appliedPack != null)
                                TextButton.icon(
                                  onPressed: uiBusy
                                      ? null
                                      : _removeFromInstance,
                                  icon: const Icon(Icons.undo, size: 16),
                                  label: const Text('移除汉化包'),
                                ),
                            ],
                          ),
                        ),
                        // 步骤条已表达全流程，这里只保留它没覆盖的「移除不删原 Mod」。
                        const McNote('移除汉化包只取消启用、把 zip 移入隐藏备份目录，不删原 Mod。'),
                      ],
                    ),
                  ),
                );

                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 3, child: listPanel),
                      const SizedBox(width: 14),
                      SizedBox(width: 320, child: sidePanel),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: listPanel),
                    const SizedBox(height: 12),
                    SizedBox(height: sideHeight, child: sidePanel),
                  ],
                );
              },
            ),
          ),
        ),
        // 底部保留阶段文案，统计已前置到顶部 KPI（借鉴 PCL2/Pakku 关键数据前置）。
        if (_phase.isNotEmpty) McStatusBar(items: [McT(_phase, bold: true)]),
      ],
    );
  }

  Widget _row(McColors c, WorkshopEntry entry) {
    return WorkshopEntryRow(
      c: c,
      entry: entry,
      running: _running,
      onToggleSelected: (v) => setState(() => entry.selected = v == true),
    );
  }
}
