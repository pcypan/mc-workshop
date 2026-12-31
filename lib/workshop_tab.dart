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

part 'workshop_config.dart';
part 'workshop_io.dart';
part 'workshop_translate.dart';
part 'workshop_dialogs.dart';
part 'workshop_views.dart';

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

  /// 供「整合包汉化」调用：带入解包目录并立即持久化。
  void useInputDir(String dir) {
    if (dir.isEmpty) return;
    _loadInputDir(dir, log: '汉化工坊已载入整合包目录：$dir');
  }

  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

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
    // 同一 JAR 可拆成多个语言目标行，KPI 的「扫描模组」按 JAR 去重计数。
    final scannedMods = _entries.map((e) => e.path).toSet().length;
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
                ('扫描模组', '$scannedMods', '个'),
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
