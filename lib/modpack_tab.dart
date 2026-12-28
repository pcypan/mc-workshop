/// 整合包汉化：识别 / 解包 / 汉化工坊翻译 / 补下缺失 Mod / 重打包 / 安装。
///
/// 从「资源获取」迁到「汉化工具」分组；在线下载交给资源获取栏的
/// 「整合包下载」入口。本地处理沿用 core/modpack.dart，
/// 下载安装统一走自包含安装：在目标目录建同名子目录并备齐游戏版本。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart' show sha1;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/disk_space.dart';
import 'core/modpack.dart';
import 'core/modpack_pipeline_steps.dart';
import 'core/modpack_resources.dart';
import 'core/modpack_share.dart';
import 'core/modrinth_hash_lookup.dart' show lookupModrinthVersions;
import 'core/modrinth_pack_export.dart';
import 'core/one_click_flow.dart';
import 'core/safe_fs.dart';
import 'core/stats/stats.dart';
import 'launcher/channel_health.dart' show ChannelHealth;
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/game_root_discovery.dart' show GameRootDiscovery;
import 'launcher/download_registry.dart'
    show DownloadItemStatus, DownloadSession;
import 'launcher/downloader.dart';
import 'launcher/instance.dart' show defaultWorkDirFor, isVersionsDirPath;
import 'launcher/launcher_store.dart';
import 'launcher/selfcontained_modpack.dart'
    show
        PackRequirement,
        copyGameRootInIsolate,
        copySharedVanillaRootInIsolate,
        findExactInstance,
        findReusableVanillaSource,
        gameRootOfInstance,
        hasManifestLoader,
        safePackFolderName;
import 'launcher/net_engine.dart' show DlSources, FileChecker, NetFile;
import 'main.dart';
import 'ui/download_session_cards.dart' show DownloadSessionCards;
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 把清单里的多个候选地址统一按域名镜像规则展开、去重。
List<String> _unifiedUrls(List<String> urls) {
  final out = <String>[];
  for (final u in urls) {
    for (final r in DlSources.forFile(u)) {
      if (!out.contains(r)) out.add(r);
    }
  }
  return out;
}

/// 翻译阶段两条并列进度：Mod 词条 / 手册类（Patchouli + FTB Quests）。
/// 独立成公开组件，便于 widget 测试直接验证「两条进度条上下并列」。
class TranslateProgressCard extends StatelessWidget {
  final double? modProgress;
  final String modStage;
  final double? manualProgress;
  final String manualStage;
  final int bookCount;
  final int ftbFiles;
  final int textCount;
  final bool running;

  const TranslateProgressCard({
    super.key,
    this.modProgress,
    this.modStage = '',
    this.manualProgress,
    this.manualStage = '',
    this.bookCount = 0,
    this.ftbFiles = 0,
    this.textCount = 0,
    this.running = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final modP = modProgress;
    final manualP = manualProgress;
    if (modP == null && manualP == null) return const SizedBox.shrink();
    final parts = <String>[];
    if (bookCount > 0) parts.add('Patchouli $bookCount 本');
    if (ftbFiles > 0) parts.add('FTB 任务 $ftbFiles 份');
    final manualNote = parts.isEmpty
        ? ''
        : '（${parts.join(' · ')}，待译 $textCount 条）';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.translate, size: 15, color: c.muted),
              const SizedBox(width: 6),
              Text(
                '翻译进度',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              if (manualNote.isNotEmpty)
                Text(
                  manualNote,
                  style: TextStyle(fontSize: 10, color: c.muted),
                ),
            ],
          ),
          if (modP != null) ...[
            const SizedBox(height: 8),
            _ProgressRow(
              label: 'Mod 词条翻译',
              icon: Icons.extension_outlined,
              progress: modP,
              stage: modStage,
              active: running && modP < 1,
            ),
          ],
          if (manualP != null) ...[
            const SizedBox(height: 8),
            _ProgressRow(
              label: '手册类翻译',
              icon: Icons.menu_book_outlined,
              progress: manualP,
              stage: manualStage,
              active: running && manualP < 1,
            ),
          ],
        ],
      ),
    );
  }
}

/// 翻译进度条单行（与资源下载条同款视觉，独立以便公开组件复用）。
class _ProgressRow extends StatelessWidget {
  final String label;
  final IconData icon;
  final double progress;
  final String stage;
  final bool active;

  const _ProgressRow({
    required this.label,
    required this.icon,
    required this.progress,
    required this.stage,
    required this.active,
  });

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final p = progress.clamp(0.0, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: c.muted),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 11, color: c.text2)),
            const Spacer(),
            Text(
              '${(p * 100).round()}%',
              style: TextStyle(fontSize: 11, color: p >= 1 ? c.grass : c.text2),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(2),
          child: LinearProgressIndicator(
            value: p,
            minHeight: 5,
            color: p >= 1 ? c.grass : c.diamond,
            backgroundColor: c.line2,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          stage,
          style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.3),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }
}

class ModpackTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 从主界面跳到资源获取栏的整合包下载。
  final VoidCallback? onNavigateDownload;

  /// 把解包目录带到「汉化工坊」开始翻译。
  final void Function(String dir)? onOpenWorkshop;

  /// 把可安装的整合包产物带到「游戏中心」安装（重打包产物优先）。
  final void Function(String packPath)? onInstallInLauncher;

  /// 从「资源获取 → 整合包下载」带入的新下载包路径；变化时自动预填。
  /// 走参数而不是外部调用 State 方法，保证首次懒加载时也能收到。
  final String? pendingPackPath;

  const ModpackTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.onNavigateDownload,
    this.onOpenWorkshop,
    this.onInstallInLauncher,
    this.pendingPackPath,
  });

  @override
  State<ModpackTab> createState() => _ModpackTabState();
}

class _ModpackTabState extends State<ModpackTab> {
  String? _packPath;
  ModpackInfo? _info;
  String _status = '';
  String _mcDir = '';
  final TextEditingController _mcCtl = TextEditingController();
  String? _unpackDir;
  bool _cancelRequested = false;
  bool _over = false;

  // 缺失资源分类（必要依赖 / Mod 文件），选中包或解包后刷新
  ModpackResourceReport? _resources;

  /// 下载资源时的独立忙碌标记（与一键汉化流水线互不干扰）
  String _resourceDownloading = ''; // '' / 'dependency' / 'mod'

  /// 依赖 / Mod 两批下载的进度条状态（0~1 / 阶段文字），由一键汉化流水线驱动。
  double? _depProgress;
  String _depStage = '';
  double? _modProgress;
  String _modStage = '';

  /// 补下失败的具体 Mod 清单（PCL 同款：失败不留静默计数，明确列出可重试）。
  /// 直链解析失败记 label，下载失败记文件名；重跑流水线会逐项重试。
  final List<String> _modFetchFailures = <String>[];

  /// 是否把清单标记为 optional 的 Mod 一并补下（PCL 默认不装，供用户勾选）。
  bool _includeOptionalMods = false;

  /// 补下已完成、等待单独汉化（工作目录可复用，不再解包/下载）。
  bool _fetchDoneAwaitingLocalize = false;

  /// 翻译阶段两条独立进度：Mod 词条 / 手册类（Patchouli + FTB / BQ 任务书）。
  /// 旧版把手册进度并进 Mod 进度里，界面只显示一条，手册翻译没有可见反馈。
  double? _translateModProgress;
  String _translateModStage = '';

  /// 本轮 Mod 翻译是否收到过后端批次进度；用于把条目结算接到批次进度之后，
  /// 保证卡片进度和流水线进度都单调不倒退。
  bool _modBatchProgressSeen = false;
  double? _translateManualProgress;
  String _translateManualStage = '';
  int _manualBookCount = 0;
  int _manualFtbFiles = 0;
  int _manualBqFiles = 0;
  int _manualShaders = 0;
  int _manualScripts = 0;
  int _manualPlugins = 0;
  int _manualTextCount = 0;

  // 一键汉化状态（分步流程：解包 → 汉化 → 重打包）
  PackPipelinePhase? _pipelinePhase;
  String _pipelineDetail = ''; // 当前步骤的细分说明
  bool _pipelineFailed = false;
  final Map<PackPipelinePhase, double> _phaseProgress = {};

  // 重打包状态
  String? _repackedPackPath; // 最近一次重打包产物，供「去资源下载页安装」使用

  /// 「按配置补充成完整包」的产物：含全部实际文件、无需再联网下载的 zip。
  String? _completePackPath;

  /// 该完整包是否为「汉化失败时自动留存」：汉化成功后要删掉，只留汉化包。
  /// 用户主动点按钮生成的完整包不受此标记影响（不会被自动删）。
  bool _completePackFromFailure = false;

  /// 当前跑的是「补充为完整包」而非四步汉化流水线：步骤卡文案不适用，
  /// 改为只显示一条总进度。
  bool _bundleMode = false;

  // 放入即一键汉化流水线状态（解包 → 补下 → 汉化 → 重打包，全自动）
  bool _pipelineRunning = false;
  double? _pipelineProgress; // 0~1 流水线总进度

  /// 本次流水线自己创建的下载会话（依赖阶段会话 + Mod 批量会话）。
  ///
  /// 取消按钮只能取消这些：早先直接用 `cancelAllActive()` 会把「资源下载中心」
  /// 等其它页面正在跑的无关会话一起掐掉——用户在整合包页点取消，结果游戏
  /// 本体或 Java 下载也停了。会话自己结束后留在集合里也无害（取消已完成的
  /// 会话是空操作），每轮流水线开始时清空。
  final Set<DownloadSession> _pipelineSessions = <DownloadSession>{};

  // 分享 / 增量更新状态
  ShareManifest? _localManifest;
  ShareManifest? _incomingManifest;
  String? _incomingZipPath;
  ShareDiff? _shareDiff;
  bool _sharingBusy = false;
  bool _includeConfig = false;

  @override
  void initState() {
    super.initState();
    // 补依赖 / 导出都以「一台实例」为单位，默认落到当前实例；绝不取
    // modpackInstallRoot()（= <.minecraft>/versions，那是放包根的父目录，
    // 拿它当游戏根会把 assets/libraries/versions 写进 versions 里）。
    _mcDir = _defaultWorkDir();
    _mcCtl.text = _mcDir;
    // 首次懒加载时若已带入路径，等首帧后再识别，避免 initState 里 setState。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybeAcceptPendingPack(),
    );
  }

  /// 「补依赖 / 导出」用的当前实例目录：启动器里有当前实例就用它，否则用
  /// 游戏根（`<安装目录>/.minecraft`）。两者都是能直接读 `mods/` 的目录。
  String _defaultWorkDir() {
    try {
      final store = LauncherStore.load(widget.cfg.dataDir);
      return defaultWorkDirFor(
        store.minecraftDir,
        store.selectedVersion,
        fallback: AppConfig.defaultMinecraftRoot(),
      );
    } catch (_) {
      // 读启动器配置失败就退回游戏根，不影响本页其它功能。
      return AppConfig.defaultMinecraftRoot();
    }
  }

  /// 当前实例目录能不能用来补依赖 / 导出。
  ///
  /// 主要挡「`…/versions`」这种包根父目录：它既不是游戏根也不是实例，
  /// 往里装原版会生成一批孤儿目录，往里读 mods 永远读空。
  String _workDirProblem() {
    if (_mcDir.trim().isEmpty) return '请先设置实例目录';
    if (isVersionsDirPath(_mcDir)) {
      return '「$_mcDir」是游戏根的 versions 目录（里面放的是各个整合包/版本），'
          '不能当实例目录用。请改选 .minecraft 本身，或某个 versions/<实例>。';
    }
    return '';
  }

  @override
  void didUpdateWidget(covariant ModpackTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pendingPackPath != oldWidget.pendingPackPath) {
      _maybeAcceptPendingPack();
    }
  }

  void _maybeAcceptPendingPack() {
    final p = widget.pendingPackPath;
    if (p != null && p.isNotEmpty) acceptPackPath(p);
  }

  @override
  void dispose() {
    _mcCtl.dispose();
    super.dispose();
  }

  bool get _busy => _sharingBusy || _pipelineRunning;

  /// 识别一个路径（文件或目录）并刷新界面。
  void _detectAndShow(String p) {
    final info = detectModpack(p);
    setState(() {
      _packPath = p;
      _info = info;
      _unpackDir = null;
      // 换包后「补下完成待汉化」的中间态必须一起作废，否则会残留一个指向
      // 上一个包工作目录的「继续汉化」按钮，点了只会报「没有可复用目录」。
      _fetchDoneAwaitingLocalize = false;
      _completePackPath = null;
      _completePackFromFailure = false;
      _bundleMode = false;
      _repackedPackPath = null;
      _pipelineProgress = null;
      _pipelinePhase = null;
      _pipelineDetail = '';
      _pipelineFailed = false;
      _phaseProgress.clear();
      _pipelinePhase = null;
      _depProgress = null;
      _modProgress = null;
      _status = info.ok
          ? '识别成功：${info.kindLabel} · ${info.modCount} Mods'
          : '识别失败：${info.error}';
    });
    widget.onLog(
      '整合包识别：${info.kindLabel} '
      '${info.name} ${info.mcVersion} ${info.loader} ${info.modCount} mods',
    );
    _refreshResources();
  }

  /// 清空已选整合包及派生的解包 / 汉化 / 重打包 / 安装状态，
  /// 回到「还没选择文件」时的初始页面。安装目录属于玩家偏好，保留不清。
  void _clearPack() {
    setState(() {
      _packPath = null;
      _info = null;
      _resources = null;
      _unpackDir = null;
      _repackedPackPath = null;
      _status = '';
      _cancelRequested = false;
      _over = false;
      _depProgress = null;
      _depStage = '';
      _modProgress = null;
      _modStage = '';
      _translateModProgress = null;
      _modBatchProgressSeen = false;
      _translateModStage = '';
      _translateManualProgress = null;
      _translateManualStage = '';
      _manualBookCount = 0;
      _manualFtbFiles = 0;
      _manualBqFiles = 0;
      _manualShaders = 0;
      _manualScripts = 0;
      _manualPlugins = 0;
      _manualTextCount = 0;
      _pipelinePhase = null;
      _pipelineDetail = '';
      _pipelineFailed = false;
      _phaseProgress.clear();
      _pipelineRunning = false;
      _pipelineProgress = null;
      _resourceDownloading = '';
      _fetchDoneAwaitingLocalize = false;
      _completePackPath = null;
      _completePackFromFailure = false;
      _bundleMode = false;
      _localManifest = null;
      _incomingManifest = null;
      _incomingZipPath = null;
      _shareDiff = null;
      _sharingBusy = false;
    });
    widget.onLog('已清除所选整合包，回到选择文件前的状态');
  }

  /// 只清「一键汉化」完成态的进度卡 / 产物行 / 成功文案，保留已选整合包、
  /// 解包目录与安装目录（玩家偏好），清完可立即再次汉化。
  void _clearPipelineResult() {
    setState(() {
      _repackedPackPath = null;
      _status = '';
      _pipelinePhase = null;
      _pipelineDetail = '';
      _pipelineFailed = false;
      _pipelineProgress = null;
      _pipelineRunning = false;
      _phaseProgress.clear();
      _depProgress = null;
      _depStage = '';
      _modProgress = null;
      _modStage = '';
      _translateModProgress = null;
      _modBatchProgressSeen = false;
      _translateModStage = '';
      _translateManualProgress = null;
      _translateManualStage = '';
      _manualBookCount = 0;
      _manualFtbFiles = 0;
      _manualBqFiles = 0;
      _manualShaders = 0;
      _manualScripts = 0;
      _manualPlugins = 0;
      _manualTextCount = 0;
      _fetchDoneAwaitingLocalize = false;
      // 只清界面状态，磁盘上的完整包留给用户自己处置。
      _completePackPath = null;
      _completePackFromFailure = false;
      _bundleMode = false;
    });
    widget.onLog('已清除汉化完成状态的界面显示');
  }

  /// 刷新缺失资源分类。必要依赖检查用最终安装位置 [_depInstallTarget]，
  /// 这样"必要依赖是否已装"的判断与下载/安装阶段的实际目标一致；目标算
  /// 不出来（还没选包/安装根为空）时才退回当前实例目录 [_mcDir]。
  void _refreshResources() {
    final info = _info;
    if (info == null || !info.ok) {
      _resources = null;
      return;
    }
    // CurseForge 清单只有数字 ID，没有文件名。解析过直链的条目已把真实
    // 文件名写进缓存，这里交给分析逻辑，包内自带的 Mod 就不会再报缺失。
    var cfNames = const <String, String>{};
    final dataDir = widget.cfg.dataDir;
    if (info.kind == ModpackKind.curseforge && dataDir.isNotEmpty) {
      try {
        cfNames = CfLinkCache(
          '$dataDir${Platform.pathSeparator}cf_link_cache.json',
        ).knownFileNames();
      } catch (_) {}
    }
    final depTarget = _depInstallTarget;
    _resources = analyzeModpackResources(
      info: info,
      // 选的是「整合包目录」时，它本身就是解包后的内容，直接当本地扫描根；
      // 但不登记成工作目录——汉化会原地改写文件，不能动用户的源目录。
      unpackDir:
          _unpackDir ?? (info.kind == ModpackKind.directory ? info.path : ''),
      gameRoot: depTarget.isNotEmpty ? depTarget : _mcDir,
      archivePath: (_unpackDir == null && _packPath != null) ? _packPath! : '',
      cfFileNames: cfNames,
    );
  }

  /// 供主界面从「资源获取 → 整合包下载」跳转时预填刚下载的整合包。
  /// 路径无效时只给提示，不破坏当前界面状态。
  void acceptPackPath(String path) {
    if (path.trim().isEmpty || !File(path).existsSync()) {
      widget.onWarn('整合包文件不存在：$path');
      return;
    }
    if (!mounted) return;
    _detectAndShow(path);
    setState(() {
      _status =
          '已带入刚下载的整合包：${path.split(Platform.pathSeparator).last}'
          ' · 可开始一键解析与汉化';
    });
  }

  /// 可安装的包：优先最近一次重打包产物，其次当前选中的原始整合包文件。
  String? get _installablePackPath {
    final repacked = _repackedPackPath;
    if (repacked != null && File(repacked).existsSync()) return repacked;
    final raw = _packPath;
    if (raw != null && File(raw).existsSync()) return raw;
    return null;
  }

  void _goInstallInLauncher() {
    final path = _installablePackPath;
    if (path == null) {
      widget.onWarn('请先选择整合包文件或完成一键重打包');
      return;
    }
    widget.onInstallInLauncher?.call(path);
  }

  Future<void> _pickPack() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择整合包（.mrpack / .zip）',
      type: FileType.custom,
      allowedExtensions: ['mrpack', 'zip'],
      allowMultiple: false,
    );
    if (result == null || result.files.single.path == null) return;
    _detectAndShow(result.files.single.path!);
  }

  Future<void> _pickDirectory() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择整合包目录',
    );
    if (dir == null) return;
    _detectAndShow(dir);
  }

  Future<void> _pickMcDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择整合包安装目录',
    );
    if (dir == null) return;
    setState(() {
      _mcDir = dir;
      _mcCtl.text = dir;
    });
    _refreshResources();
  }

  /// 恢复为默认实例目录（当前实例 → 游戏根，可在设置页改游戏目录）。
  void _useDefaultDir() {
    setState(() {
      _mcDir = _defaultWorkDir();
      _mcCtl.text = _mcDir;
    });
    _refreshResources();
  }

  void _useLauncherDir() {
    final dir = LauncherStore.load(widget.cfg.dataDir).minecraftDir;
    if (dir.isEmpty) {
      widget.onWarn('启动器里还没有设置游戏目录，请先在「游戏启动 → 设置」里选一次');
      return;
    }
    setState(() {
      _mcDir = dir;
      _mcCtl.text = dir;
    });
    _refreshResources();
  }

  /// 整合包「最终安装位置」——与安装链路 `installSelfContainedModpack` 的口径
  /// **完全一致**：`<整合包安装根>/<清洗后的包名>`。
  ///
  /// 「必要依赖」必须装到这里而不是「当前实例目录」[_mcDir]：否则汉化阶段把
  /// 原版 + 加载器下到当前实例，真正安装时又按新实例目录重下一遍（实测白下
  /// assets ~127MB + libraries ~75MB）。两边口径统一后，安装阶段命中
  /// [findExactInstance] / [findSharedVanillaRoot] 直接复用，不再重下。
  String get _depInstallTarget {
    final info = _info;
    if (info == null || !info.ok) return '';
    final root = widget.cfg.modpackInstallRoot();
    if (root.trim().isEmpty) return '';
    return safeModpackTarget(root, safePackFolderName(info.name)) ?? '';
  }

  /// 本机可用于复用原版资源的游戏根，与安装卡片传给
  /// `installSelfContainedModpack` 的搜索源保持同一口径（安装根、当前游戏根、
  /// 游戏库、历史打开过的 .minecraft，以及扫盘发现的外部启动器根）。
  Future<List<String>> _localGameSearchRoots() async {
    final roots = <String>{widget.cfg.modpackInstallRoot(), _mcDir};
    try {
      final store = LauncherStore.load(widget.cfg.dataDir);
      roots.add(store.minecraftDir);
      for (final e in store.gameLibrary) {
        roots.add(e.root);
      }
      roots.addAll(
        GameRootDiscovery.rootsFromHistory(store.assetIndexCheckedAt.keys),
      );
    } catch (_) {
      // 读启动器配置失败不影响按已有路径继续找。
    }
    try {
      roots.addAll(
        await GameRootDiscovery.discover(dataDir: widget.cfg.dataDir),
      );
    } catch (_) {
      // 扫盘失败不阻塞依赖准备。
    }
    roots.removeWhere((r) => r.trim().isEmpty);
    return roots.toList();
  }

  /// 下载必要依赖类：把整合包声明的 Minecraft 版本 + 加载器装进
  /// **整合包最终安装位置**（见 [_depInstallTarget]）。
  /// 本机已有完全一致的可启动实例时不会重复下载。
  ///
  /// [onPhaseProgress] 供一键汉化流水线把下载进度并入「补下资源」阶段。
  Future<void> _downloadDependencies({
    void Function(double ratio, String detail)? onPhaseProgress,
  }) async {
    final info = _info;
    if (info == null || !info.ok) {
      widget.onWarn('请先选择有效的整合包');
      return;
    }
    if (info.mcVersion.isEmpty) {
      widget.onWarn('整合包未声明 Minecraft 版本，无法自动下载必要依赖');
      return;
    }
    // 依赖装到整合包最终安装位置，而不是当前实例目录：安装阶段的目标就是
    // 这里，装对了位置安装时才能直接复用、不重下（见 [_depInstallTarget]）。
    final depRoot = _depInstallTarget;
    if (depRoot.isEmpty) {
      widget.onWarn('请先在「游戏启动 → 设置」里设置整合包安装目录');
      return;
    }
    final workProblem = _workDirProblem();
    if (workProblem.isNotEmpty) {
      widget.onWarn(workProblem);
      return;
    }
    final loaderKind = normalizeLoaderKind(info.loader);
    final loaderVer = loaderKind == 'vanilla'
        ? ''
        : extractLoaderVersion(info.loader);
    final req = PackRequirement(
      name: info.name,
      mcVersion: info.mcVersion,
      loader: loaderKind,
      loaderVersion: loaderVer,
      bundled: false,
    );
    // 依赖已齐时给出提示，不重复下载。
    // 用与安装链路相同的 hasManifestLoader 判定：Forge 版本的 client.jar
    // 在父版本目录（inheritsFrom），只看版本目录内 jar 会误判成「缺依赖」。
    // PCL/HMCL 完整包自带 .minecraft/versions 时，一键汉化只处理包内文件，
    // 不需要为了「将来能安装」把原版资源文件（约 3600 个）再下一遍。
    final gameRootReady = hasManifestLoader(depRoot, req);
    final packRootReady = packRootHasEnvironment(
      _unpackDir ?? '',
      info.mcVersion,
      loaderKind,
      loaderVer,
    );
    if (gameRootReady || packRootReady) {
      final where = packRootReady && !gameRootReady ? '（整合包自带）' : '';
      widget.onLog(
        '必要依赖已就绪$where：Minecraft ${info.mcVersion}'
        '${info.loader.isNotEmpty ? ' · ${info.loader}' : ''}',
      );
      return;
    }
    // 解包目录结构不规范时，读原始 zip 内的版本 json 兜底，避免
    // 「检查卡说已齐、流水线却在下 3600 个原版资源」。这一步放后台 isolate，
    // 只在前面都没识别到时才跑，正常完整包不会为此再读一遍 1~2 GB 大包。
    final zipReady = await zipPackHasEnvironmentInIsolate(
      _packPath ?? '',
      info.mcVersion,
      loaderKind,
      loaderVer,
    );
    if (zipReady) {
      widget.onLog(
        '必要依赖已就绪（整合包自带）：Minecraft ${info.mcVersion}'
        '${info.loader.isNotEmpty ? ' · ${info.loader}' : ''}',
      );
      return;
    }

    setState(() {
      _resourceDownloading = 'dependency';
      _cancelRequested = false; // 取消标记与流水线共用，开始前复位避免误取消。
      _depProgress = 0;
      _depStage = '正在读取版本清单…';
      _status = '正在下载必要依赖：Minecraft ${info.mcVersion}…';
    });
    // 登记成 PCL 式阶段会话：下载管理页与本页内嵌卡片都能看到逐阶段进度。
    //
    // 只预置「版本清单」这一个真正会上报的阶段：installVanilla / install*Like
    // 内部报的是「版本描述 / 客户端 / 依赖库 / 资源索引 / 加载器」等名字，
    // 预置「原版」这类不存在的名字会留下永远 0% 的僵尸阶段，失败时还会被
    // tracker.fail 一并标红，看起来像「4 个阶段全失败」。
    final tracker = DownloadManager.instance.startStaged(
      '整合包依赖 · Minecraft ${info.mcVersion}',
      stages: const ['版本清单'],
    );
    _pipelineSessions.add(tracker.session);
    final source = const DownloadSource();
    bool cancel() => _cancelRequested || tracker.cancelled;
    try {
      Directory(depRoot).createSync(recursive: true);
      // ⓪ 先复用本机已有版本，避免明明本地有 1.20.1 却整套重下 600MB。
      // 与安装链路 installSelfContainedModpack 用同一套查找/复制函数。
      final searchRoots = await _localGameSearchRoots();
      final exact = findExactInstance(searchRoots, req);
      if (exact != null) {
        final srcRoot = gameRootOfInstance(exact);
        if (srcRoot != null) {
          tracker.report(
            const DownloadTaskProgress('复用原版资源', 0, 1, '复制本地同版本实例中的文件…'),
          );
          final copied = await copyGameRootInIsolate(
            srcRoot,
            depRoot,
            exact.id,
          );
          if (hasManifestLoader(depRoot, req)) {
            onPhaseProgress?.call(0.5, '必要依赖就绪（已复用本地版本）');
            tracker.report(
              const DownloadTaskProgress('复用原版资源', 1, 1, '已复用本地同版本实例'),
            );
            tracker.finish();
            if (!mounted) return;
            _refreshResources();
            setState(() {
              _depProgress = 1;
              _depStage = '完成：复用本地 ${exact.id}';
              _status = '必要依赖已复用本地同版本实例：${exact.id}';
            });
            widget.onLog(
              '必要依赖复用本地同版本实例：${exact.id}（复制 $copied 个文件，未联网下载）→ $depRoot',
            );
            return;
          }
        }
      }
      final reuseSource = findReusableVanillaSource(
        searchRoots,
        info.mcVersion,
      );
      if (reuseSource != null) {
        tracker.report(
          DownloadTaskProgress(
            '复用原版资源',
            0,
            1,
            '复用 ${reuseSource.label} 的库与资源文件…',
          ),
        );
        final copied = await copySharedVanillaRootInIsolate(
          reuseSource.root,
          depRoot,
          info.mcVersion,
        );
        if (copied > 0) {
          widget.onLog(
            '必要依赖复用本地原版资源：${reuseSource.label}（复制 $copied 个文件，免下 assets/libraries）',
          );
        }
        tracker.report(
          DownloadTaskProgress(
            '复用原版资源',
            1,
            1,
            '已复用 ${reuseSource.label} 的库与资源',
          ),
        );
        onPhaseProgress?.call(0.1, '复用本地资源 ${reuseSource.label}');
        if (mounted) {
          setState(() {
            _depProgress = 0.1;
            _depStage = '已复用 ${reuseSource.label} 的库与资源';
            _status = '正在复用本地原版资源：${reuseSource.label}';
          });
        }
      }
      // ① 原版：从版本清单找到目标版本。
      tracker.report(const DownloadTaskProgress('版本清单', 0, 1, '获取版本清单…'));
      final versions = await fetchVersionManifest(source, cancel: cancel);
      tracker.report(const DownloadTaskProgress('版本清单', 1, 1, '版本清单就绪'));
      final rv = versions.where((v) => v.id == info.mcVersion).toList();
      if (rv.isEmpty) {
        widget.onWarn('版本清单里没有 ${info.mcVersion}，请确认版本号是否正确');
        tracker.fail('版本清单里没有 ${info.mcVersion}');
        return;
      }
      final target = rv.firstWhere((v) => v.isRelease, orElse: () => rv.first);
      await installVanilla(
        depRoot,
        target,
        source,
        onProgress: (p) {
          tracker.report(p);
          // 原版占依赖下载的 0~0.7，加载器占 0.7~1.0。
          // 补下阶段内部：依赖整体占 0~0.5，其中原版占前半。
          onPhaseProgress?.call(
            p.ratio * 0.25,
            '原版 · ${p.stage} ${p.done}/${p.total}',
          );
          if (!mounted) return;
          setState(() {
            _depProgress = p.ratio * 0.7;
            _depStage = '原版 · ${p.stage} ${p.done}/${p.total}';
            _status = '必要依赖 · ${p.stage} ${p.done}/${p.total}';
          });
        },
        cancel: cancel,
        gate: tracker.gate.gate,
      );

      // ② 加载器：Forge/NeoForge 需要 Java，Fabric/Quilt 不需要。
      if (loaderKind == 'forge' || loaderKind == 'neoforge') {
        final store = LauncherStore.load(widget.cfg.dataDir);
        // 与安装链路共用同一套 Java 解析：用户没在设置里手动指定时按版本
        // 自动探测本机运行时，不能因为「没选过」就把补下卡死在第一步。
        final installerJava = await resolveInstallerJava(
          depRoot,
          info.mcVersion,
          store.javaPath,
        );
        if (!installerJava.ok) {
          widget.onWarn(
            '安装 ${loaderKind.toUpperCase()} 需要 Java ${installerJava.need}，'
            '本机没探测到可用运行时，请到「游戏启动 → 设置」指定 java.exe',
          );
          tracker.fail('缺少 Java ${installerJava.need}');
          return;
        }
        await installForgeLike(
          depRoot,
          mcVersion: info.mcVersion,
          loaderVersion: loaderVer,
          javaPath: installerJava.path,
          neoForge: loaderKind == 'neoforge',
          source: source,
          onProgress: (p) {
            tracker.report(p);
            // 补下阶段内部：加载器占 0.25~0.5。
            onPhaseProgress?.call(
              0.25 + p.ratio * 0.25,
              '加载器 · ${p.stage} ${p.done}/${p.total}',
            );
            if (!mounted) return;
            setState(() {
              _depProgress = 0.7 + p.ratio * 0.3;
              _depStage = '加载器 · ${p.stage} ${p.done}/${p.total}';
              _status = '加载器 · ${p.stage} ${p.done}/${p.total}';
            });
          },
          cancel: cancel,
          gate: tracker.gate.gate,
        );
      } else if (loaderKind == 'fabric' || loaderKind == 'quilt') {
        await installFabricLike(
          depRoot,
          mcVersion: info.mcVersion,
          quilt: loaderKind == 'quilt',
          loaderVersion: loaderVer,
          source: source,
          onProgress: (p) {
            tracker.report(p);
            // 补下阶段内部：加载器占 0.25~0.5。
            onPhaseProgress?.call(
              0.25 + p.ratio * 0.25,
              '加载器 · ${p.stage} ${p.done}/${p.total}',
            );
            if (!mounted) return;
            setState(() {
              _depProgress = 0.7 + p.ratio * 0.3;
              _depStage = '加载器 · ${p.stage} ${p.done}/${p.total}';
              _status = '加载器 · ${p.stage} ${p.done}/${p.total}';
            });
          },
          cancel: cancel,
          gate: tracker.gate.gate,
        );
      }
      onPhaseProgress?.call(0.5, '必要依赖就绪');
      tracker.finish();
      if (!mounted) return;
      _refreshResources();
      setState(() {
        _depProgress = 1;
        _depStage =
            '完成：Minecraft ${info.mcVersion}'
            '${info.loader.isNotEmpty ? ' · ${info.loader}' : ''}';
        _status = '必要依赖已下载到 $depRoot';
      });
      widget.onLog(
        '必要依赖下载完成：Minecraft ${info.mcVersion} · ${info.loader} → $depRoot',
      );
    } catch (e) {
      tracker.fail(e);
      if (!mounted) return;
      widget.onWarn('下载必要依赖失败：$e');
      setState(() => _status = '下载必要依赖失败：$e');
    } finally {
      if (mounted) setState(() => _resourceDownloading = '');
    }
  }

  /// 下载 Mod 文件类：mrpack 走清单直链；CurseForge 先联网解析 projectID/fileID。
  /// 下载到解包目录（若尚未解包则先解包），供汉化扫描与重打包带走。
  ///
  /// [onPhaseProgress] 供一键汉化流水线把下载进度并入「补下资源」阶段
  /// （Mod 部分占该阶段的 0.5~1.0）。
  Future<void> _downloadMissingMods({
    void Function(double ratio, String detail)? onPhaseProgress,
  }) async {
    final info = _info;
    final pack = _packPath;
    if (info == null || !info.ok || pack == null) {
      widget.onWarn('请先选择有效的整合包');
      return;
    }
    setState(() {
      _resourceDownloading = 'mod';
      _cancelRequested = false;
      _modProgress = 0;
      _modStage = '正在检查 Mod 缺失…';
      _status = '正在检查 Mod 缺失…';
      _modFetchFailures.clear();
    });
    try {
      // 尚未解包时先解到工作目录。
      var root = _unpackDir;
      if (root == null || !Directory(root).existsSync()) {
        if (mounted) setState(() => _modStage = '正在解包整合包…');
        root = modpackWorkDir(
          widget.cfg.dataDir,
          info.name.isNotEmpty ? info.name : pack.split(RegExp(r'[\\/]')).last,
        );
        final (_, msg, stats) = await unpackModpackWithRetry(
          pack,
          root,
          onRetry: (attempt, error) {
            if (mounted) {
              setState(() => _modStage = '解包被占用，第 $attempt 次重试…');
            }
          },
        );
        if (stats.files == 0) {
          widget.onWarn('解包未得到任何文件：$msg');
          return;
        }
        if (!mounted) return;
        setState(() => _unpackDir = root);
      }
      _refreshResources();
      final report = _resources;
      if (report == null || !report.hasMissingMod) {
        // 完整包「包内自带」时直接走这里。必须把进度条置为完成态，
        // 否则它会一直停在「正在检查 Mod 缺失 0%」，而步骤条早已进入汉化，
        // 看起来像「一边汉化一边还在检查 Mod」的假象。
        final declared = report?.declaredModCount ?? 0;
        final finishStage = declared > 0
            ? '完成：包内自带 $declared 个 Mod，无需补下'
            : '完成：清单里的 Mod 均已在本地';
        if (mounted) {
          setState(() {
            _modProgress = 1;
            _modStage = finishStage;
            _status = finishStage;
          });
        }
        return;
      }

      final rootDir = root; // 闭包里 root 不会被提升为非空，固定一份 final 引用。
      // 新一轮补下 = 用户主动重试：清掉上一轮留下的 Key 冷却 / 失效标记，
      // 否则「稍后重跑」会一上来就撞上一次的冷却，看起来像怎么重试都没用。
      resetCurseForgeApiKeys();
      // 整批下载共用一个缓存实例：命中不查 API，成功结果逐条落盘。
      final cfCache = CfLinkCache(
        '${widget.cfg.dataDir}${Platform.pathSeparator}cf_link_cache.json',
      );
      // 可选 Mod 默认不装（PCL 同款）；用户在资源卡勾选后并入补下清单。
      final toFetch = <MissingModResource>[
        ...report.mods,
        if (_includeOptionalMods) ...report.optionalMods,
      ];
      final tasks = <NetFile>[];
      // 整批共享一个通道健康表：某条通道连续失败后，后续文件直接跳过它，
      // 不再每个文件都把镜像和原址的超时各等一遍（300 个 Mod 会等于卡死）。
      final health = ChannelHealth();
      var unresolved = 0;
      var rateLimited = 0;
      // 连续「非限流」的解析失败（镜像 30 秒超时 / 官方 API 不通）。
      // 429 有 Key 池轮换与止损，超时没有——这条计数补的就是那个缺口。
      var resolveStall = 0;
      // 同一 Mod 只记一次失败，但把原因带上（限流 / 404 / 无下载地址）。
      final failedLabels = <String>{};
      // 本地已有 Mod：除了按文件名精确比对，还按「去掉加载器段」的身份键
      // 比对，避免同一 Mod 换个命名就重复下一份（mods 里两份同 Mod 会崩）。
      final localNames = localModFileNames(rootDir);
      final localKeys = <String>{for (final n in localNames) modNameKey(n)};
      // CurseForge 只给数字 ID，被改成中文名的 jar 靠文件名完全认不出来；
      // 读一遍本地 jar 的 modId，用文件名首段（项目 slug）对一次。
      final localIds = <String>{};
      if (toFetch.any((m) => m.needsResolve) && localNames.isNotEmpty) {
        if (mounted) setState(() => _modStage = '正在核对本地 Mod（读 jar 元数据）…');
        final paths = localModJarPaths(rootDir);
        // 几百个 jar 逐个解中央目录，放 isolate 里跑，避免界面卡住。
        try {
          localIds.addAll(
            await Isolate.run(() {
              final ids = <String>{};
              for (final p in paths) {
                final id = readSelfModId(p);
                if (id.isNotEmpty) ids.add(id);
              }
              return ids;
            }),
          );
        } catch (_) {}
      }
      bool alreadyThere(String fileName) {
        final base = fileName
            .replaceAll('\\', '/')
            .split('/')
            .last
            .toLowerCase();
        if (localNames.contains(base) || localKeys.contains(modNameKey(base))) {
          return true;
        }
        // 文件名首段就是 CF 的 project slug（`jei-1.20.1-forge-...` → `jei`）。
        return localIds.contains(modNameKey(base).split('-').first);
      }

      // 先做本地判定（不联网）：已存在的跳过，带直链的直接入队，
      // 其余需要解析 CurseForge 直链的收集起来统一并发解析。
      final toResolve = <MissingModResource>[];
      for (final m in toFetch) {
        // 已存在则跳过（幂等，重复点不会重复下载）。
        final out = resolvePackModPath(rootDir, m.relativePath);
        if (alreadyThere(m.relativePath) || File(out).existsSync()) continue;
        if (m.hasUrl) {
          tasks.add(
            NetFile(
              _unifiedUrls(m.urls),
              out,
              checker: FileChecker(actualSize: m.size, hash: m.sha1),
              health: health,
            ),
          );
        } else if (m.needsResolve) {
          toResolve.add(m);
        }
      }
      // 进度分母与「其余 N 个」都按实际进入解析队列的条数算：
      // 本地已有、被跳过的条目不应被计入待解析数。
      final resolveTotal = toResolve.length;
      // 并发解析 CurseForge 直链：每个条目至少一次镜像往返，逐个 await 在
      // 300 个 Mod 的包上要几分钟。固定并发池同时查；失败条目到达止损阈值
      // 后置 aborted，池里还没开始的条目直接跳过。
      // 池内含 try/catch：任何 worker 异常都按失败写入清单，不再被静默吞掉。
      var aborted = false;
      var abortRate = false;
      var finished = 0;
      if (toResolve.isNotEmpty) {
        final poolErrors = await runPool<MissingModResource>(
          toResolve,
          (m) async {
            if (aborted) return;
            if (mounted) {
              final text = '解析直链 $finished/$resolveTotal · ${m.label}';
              onPhaseProgress?.call(
                0.5 + (finished / resolveTotal) * 0.1,
                text,
              );
              setState(() {
                _modStage = text;
                _status = text;
                _modProgress = (finished / resolveTotal) * 0.3;
              });
            }
            var failReason = '';
            CfModLink? link;
            Object? error;
            try {
              link = await resolveCfModLink(
                m.projectId,
                m.fileId,
                cache: cfCache,
                onFail: (reason) => failReason = reason,
              );
            } catch (e) {
              error = e;
            }
            finished++;
            if (link == null) {
              unresolved++;
              if (error != null) {
                resolveStall++;
                if (failedLabels.add(m.label)) {
                  _modFetchFailures.add(
                    '${m.label}（CF #${m.projectId}/${m.fileId}）｜解析异常：$error',
                  );
                }
                if (resolveStall >= 3) aborted = true;
                return;
              }
              if (failReason.contains('429')) {
                rateLimited++;
                resolveStall = 0;
              } else {
                resolveStall++;
              }
              if (failedLabels.add(m.label)) {
                var label = m.projectId > 0
                    ? '${m.label}（CF #${m.projectId}/${m.fileId}）'
                    : m.label;
                if (m.projectId > 0) {
                  try {
                    final slug = await resolveCfSlug(
                      m.projectId,
                      cache: cfCache,
                    );
                    label =
                        '$label → ${cfFilePageUrl(m.projectId, m.fileId, slug: slug)}';
                  } catch (_) {
                    // slug 只影响链接是否可点，拿不到就用搜索页兜底。
                  }
                }
                _modFetchFailures.add(
                  failReason.isEmpty ? label : '$label｜$failReason',
                );
              }
              // 提前止损：只有**整池 Key 都在限流冷却**时继续请求才是白跑。
              // 池里还有能用的 Key 就让它继续轮换——换一枚账号 Key 通常能接着跑完。
              if (rateLimited >= 3 && cfApiKeyPool.allThrottled) {
                aborted = true;
                abortRate = true;
                return;
              }
              // 通道级熔断：连续 3 个 Mod 都是「非限流」的解析失败（镜像与官方
              // 都等满了超时），继续跑只是把后面每个 Mod 的超时再重复一遍。
              // 429 由上面的 Key 池止损负责，这里只管超时/不通。
              if (resolveStall >= 3) {
                aborted = true;
              }
              return;
            }
            resolveStall = 0;
            // 解析出的真实文件名可能与占位名不同，用真实名重建目标路径；
            // 包内已自带（含只差加载器段的命名变体）就直接跳过，不重复下载。
            try {
              final realOut = resolvePackModPath(
                rootDir,
                'mods/${link.fileName}',
              );
              if (alreadyThere(link.fileName) || File(realOut).existsSync()) {
                return;
              }
              tasks.add(
                NetFile(
                  DlSources.forFile(link.url),
                  realOut,
                  checker: FileChecker(actualSize: link.size),
                  health: health,
                ),
              );
            } catch (e) {
              // 结果落地（路径/入队）异常同样记失败，不静默漏掉。
              unresolved++;
              if (failedLabels.add(m.label)) {
                _modFetchFailures.add(
                  '${m.label}（CF #${m.projectId}/${m.fileId}）｜加入下载队列异常：$e',
                );
              }
            }
          },
          concurrency: 8,
          cancel: () => aborted,
        );
        // 池兜底：worker 内部已捕获常见异常，这里防止更外层异常被静默丢弃。
        for (final e in poolErrors) {
          unresolved++;
          _modFetchFailures.add('CurseForge 直链解析异常：$e');
        }
        if (aborted) {
          final rest = resolveTotal - finished;
          if (rest > 0) {
            _modFetchFailures.add(
              abortRate
                  ? '其余 $rest 个 Mod 因 CurseForge Key 限流未解析，稍后重跑即可'
                  : '其余 $rest 个 Mod 因 CurseForge 通道连续无响应未解析，稍后重跑即可',
            );
          }
          widget.onWarn(
            abortRate
                ? (cfApiKeyPool.total > 1
                      ? 'CurseForge Key 池（${cfApiKeyPool.total} 枚）已全部限流，先停在已解析的部分。'
                            '等 1–2 分钟重跑会从断点继续；填一枚自己的 Key 可立即恢复。'
                      : 'CurseForge 直链解析连续限流（HTTP 429），先停在已解析的部分。'
                            '等 1–2 分钟重跑会从断点继续；'
                            '或在设置页填一枚自己的 Key 立即恢复。')
                : 'CurseForge 直链解析连续 3 次无响应（公益镜像与官方 API 均未返回），'
                      '已提前停止解析，避免每个 Mod 都等满超时。'
                      '稍后重跑会从断点继续。',
          );
        }
      }
      if (!mounted) return;

      if (tasks.isEmpty) {
        final msg = unresolved > 0
            ? '没有可下载的 Mod（$unresolved 个直链解析失败）'
            : '没有可下载的 Mod';
        setState(() => _status = msg);
        widget.onWarn(msg);
        return;
      }

      setState(() {
        _modStage = '正在探测下载通道…';
        _status = _modStage;
      });
      // 批次级探测：3 秒定下这一批走哪条路。探不出来的通道直接标记，
      // 后面每个文件都不再把它的超时等一遍。
      final probeUrls = <String>[];
      final seenChannels = <String>{};
      for (final f in tasks) {
        final u = f.sources.isEmpty ? '' : f.sources.first;
        if (u.isEmpty) continue;
        if (seenChannels.add(ChannelHealth.channelOf(u))) probeUrls.add(u);
      }
      if (probeUrls.isNotEmpty) {
        await health.probe(probeUrls, timeout: const Duration(seconds: 3));
      }

      setState(() {
        _modStage = '正在下载 ${tasks.length} 个 Mod…';
        _modProgress = resolveTotal > 0 ? 0.3 : 0;
        _status = _modStage;
      });
      // 登记成 PCL 式逐文件会话：下载管理页与本页内嵌卡片都能看到每个
      // Mod 一条独立进度条（含速度 / 分块 / 暂停 / 单条重试）。
      final session = await DownloadManager.instance.runNetTask(
        '整合包 Mod（${tasks.length} 个）',
        tasks,
        concurrency: 16,
        onProgress: (p) {
          final downloadPart = p.total > 0 ? p.done / p.total : 0.0;
          // 合并阶段报的是「分片 i/n」，不是字节，别拿它算百分比，
          // 否则进度条会从 100% 掉回 0。
          final stageText = p.stage == '合并'
              ? p.message
              : '下载 Mod ${p.done}/${p.total}'
                    '${health.disabledChannels.isEmpty ? '' : ' · ${health.describe()}'}';
          // 补下阶段内部：Mod 下载占 0.6~1.0。
          onPhaseProgress?.call(0.6 + downloadPart * 0.4, stageText);
          if (!mounted) return;
          setState(() {
            _modProgress =
                (resolveTotal > 0 ? 0.3 : 0) +
                downloadPart * (resolveTotal > 0 ? 0.7 : 1);
            _modStage = stageText;
            _status = _modStage;
          });
        },
        cancel: () => _cancelRequested,
        onSessionReady: (s) => _pipelineSessions.add(s),
      );
      if (!mounted) return;
      _refreshResources();
      final remain = _resources?.hasMissingMod ?? false;
      final failed = session.failedFiles;
      // 下载失败的条目记进清单，与直链解析失败一并展示；带上引擎给出的
      // 具体原因（HTTP 403 / 校验不符 / 超时），用户才知道该重试还是手动下。
      // session.failedFiles 只是数量；具体名字在 session.items 里。
      for (final item in session.items) {
        if (item.status != DownloadItemStatus.failed) continue;
        if (!failedLabels.add(item.label)) continue;
        final err = item.error.trim();
        _modFetchFailures.add(err.isEmpty ? item.label : '${item.label}｜$err');
      }
      setState(() {
        _modProgress = 1;
        _modStage =
            '完成：成功 ${tasks.length - failed}/${tasks.length}'
            '${unresolved > 0 ? '，$unresolved 个直链解析失败' : ''}'
            '${remain ? '（仍有缺失，可重试）' : ''}';
        _status = 'Mod 下载完成：$_modStage';
      });
      widget.onLog(
        'Mod 下载完成：成功 ${tasks.length - failed}/${tasks.length}，'
        '失败 $failed，解析失败 $unresolved',
      );
      if (_modFetchFailures.isNotEmpty) {
        // SnackBar 只列名称（原因在资源卡的失败清单里完整展示），避免超长提示。
        final names = _modFetchFailures
            .map((e) => e.split('｜').first)
            .take(10)
            .join('、');
        widget.onWarn(
          '以下 ${_modFetchFailures.length} 个 Mod 未补下（重跑一键汉化会重试）：'
          '$names${_modFetchFailures.length > 10 ? ' 等' : ''}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      widget.onWarn('下载 Mod 失败：$e');
      setState(() => _status = '下载 Mod 失败：$e');
    } finally {
      if (mounted) setState(() => _resourceDownloading = '');
    }
  }

  /// 设置当前流水线阶段 + 该步子进度（0~1），同步驱动总进度条与步骤条。
  void _setPipelinePhase(PackPipelinePhase phase, double ratio, String detail) {
    if (!mounted) return;
    setState(() {
      _pipelinePhase = phase;
      _pipelineDetail = detail;
      _phaseProgress[phase] = ratio.clamp(0.0, 1.0);
      _pipelineProgress = packPhaseToOverall(phase, ratio);
    });
  }

  /// 打包前检查目标卷剩余空间；不够时把「还差多少」直接写进状态与日志。
  ///
  /// 只在能探测到时判定（[freeBytesAvailable] 返回 null 一律放行），
  /// 避免因为查不到空间把功能锁死。返回 false 表示调用方应放弃本次打包。
  Future<bool> _checkSpaceForPack(String workDir, String outPath) async {
    final parent = File(outPath).parent.path;
    final free = freeBytesAvailable(parent);
    if (free == null) return true;
    // 让出一帧：下面的同步遍历在几百 MB 的包上要几百毫秒，
    // 先让 UI 把「正在检查空间」画出来，才不会看着像卡住。
    if (mounted) setState(() => _pipelineDetail = '正在检查磁盘剩余空间…');
    await Future<void>.delayed(Duration.zero);
    final srcBytes = dirSizeBytes(workDir);
    final need = estimatePackNeedBytes(srcBytes);
    if (hasEnoughDiskSpace(freeBytes: free, needBytes: need)) {
      widget.onLog('空间预检通过：需要约 ${formatBytes(need)}，剩余 ${formatBytes(free)}');
      return true;
    }
    final msg =
        '磁盘空间不足：打包约需 ${formatBytes(need)}，'
        '$parent 所在盘仅剩 ${formatBytes(free)}。'
        '请清理空间后重试（可用下方「清理解包缓存」腾出几十 GB）。';
    if (mounted) setState(() => _status = msg);
    widget.onWarn(msg);
    widget.onLog('空间预检未通过：$outPath need=$need free=$free');
    return false;
  }

  /// 清理 `modpack_work/` 下除当前包以外的解包缓存。
  ///
  /// 保留当前目录：它可能刚补下完、正等着「继续汉化」，删了就白下几百个 Mod。
  /// 其它包的解包目录只是压缩中间态，删掉不影响已生成的汉化包 / 完整包。
  Future<void> _cleanWorkCache() async {
    final base = '${widget.cfg.dataDir}${Platform.pathSeparator}modpack_work';
    final root = Directory(base);
    if (!root.existsSync()) {
      widget.onWarn('没有解包缓存可清理');
      return;
    }
    final keep = _unpackDir?.toLowerCase();
    final targets = <({Directory dir, int bytes})>[];
    var total = 0;
    try {
      for (final e in root.listSync()) {
        if (e is! Directory) continue;
        if (keep != null && e.path.toLowerCase() == keep) continue;
        final size = dirSizeBytes(e.path);
        targets.add((dir: e, bytes: size));
        total += size;
      }
    } catch (e) {
      widget.onWarn('统计解包缓存失败：$e');
      return;
    }
    if (targets.isEmpty) {
      widget.onWarn(
        '没有可清理的解包缓存'
        '${keep != null ? '（当前包的目录已保留）' : ''}',
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理解包缓存'),
        content: Text(
          '将删除 ${targets.length} 个解包目录，约 ${formatBytes(total)}。\n\n'
          '只删中间态文件，已生成的汉化包与完整包不受影响；'
          '${keep != null ? '当前正在用的包已跳过。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    var freed = 0;
    var failed = 0;
    for (final t in targets) {
      // 删除要复查：安全软件的文档保护会让 deleteSync 静默成功但文件仍在，
      // 不校验就会报「已释放 N GB」而磁盘毫无变化。
      final outcome = deleteTreeVerified(t.dir.path);
      if (outcome == DeleteOutcome.blocked) {
        failed++;
      } else {
        freed += t.bytes;
      }
    }
    widget.onLog(
      '解包缓存清理完成：删除 ${targets.length - failed} 个目录，'
      '释放约 ${formatBytes(freed)}'
      '${failed > 0 ? '，$failed 个被系统拦截未删（请关闭安全软件的文件保护后重试）' : ''}',
    );
    if (mounted) {
      setState(() {
        _status =
            '已清理解包缓存，释放约 ${formatBytes(freed)}'
            '${failed > 0 ? '（$failed 个被系统拦截）' : ''}';
      });
      if (failed > 0) {
        widget.onWarn(
          '有 $failed 个解包目录无法删除：删除请求被系统静默拦截，'
          '通常是安全软件的文档保护所致。已改名隔离，重启后可手动清理。',
        );
      }
    }
  }

  /// 把当前工作目录（已按清单补齐）另存为「完整包」zip。
  ///
  /// 两个用途：
  /// 1. 用户点「补充为完整包」：生成可直接导入、无需再联网下载的包；
  /// 2. 汉化 / 重打包失败时自动留存（[fromFailure]）：下次直接选这个包重跑，
  ///    不必再下一遍几百个 Mod。
  ///
  /// [force] 为 false 时，磁盘上的完整包若不比工作目录旧就直接复用，省一次
  /// GB 级压缩；[fromFailure] 的包会在汉化成功后按「只留汉化包」清掉。
  ///
  /// [outPath] 用于指定非默认落盘位置（失败留存时避免覆盖用户主动生成的包）。
  Future<String?> _saveCompletePack(
    String root, {
    bool force = false,
    bool fromFailure = false,
    String? outPath,
  }) async {
    final pack = _packPath;
    if (pack == null) return null;
    final out =
        outPath ??
        modpackCompletePackOutputPath(pack, fallbackDir: widget.cfg.dataDir);
    if (!force && isCompletePackUpToDate(out, root)) {
      if (mounted) {
        setState(() {
          _completePackPath = out;
          // 复用已存在的包时不动来源标记：它可能是用户主动生成的，
          // 标成「失败留存」会导致下次汉化成功时把它删掉。
        });
      }
      widget.onLog('完整包已是最新，跳过重新打包：$out');
      return out;
    }
    _setPipelinePhase(PackPipelinePhase.repack, 0, '正在保存完整包…');
    // 先查空间再压：GB 级包压到一半才失败，等于让用户白等几分钟。
    if (!await _checkSpaceForPack(root, out)) return null;
    widget.onLog('保存完整包：$root → $out');
    final (path, msg) = await packModpack(
      root,
      out,
      kind: 'zip',
      progressCb: (done, total, phase) {
        _setPipelinePhase(
          PackPipelinePhase.repack,
          total > 0 ? done / total : 0.05,
          '完整包 $phase $done/$total',
        );
      },
    );
    if (path == null) {
      widget.onWarn('完整包保存失败：$msg');
      return null;
    }
    if (mounted) {
      setState(() {
        _completePackPath = path;
        _completePackFromFailure = fromFailure;
        _pipelineProgress = 1;
      });
    }
    widget.onLog('完整包已保存：$path');
    return path;
  }

  /// 汉化 / 重打包失败时留存完整包，让已下好的 Mod 不白费。
  ///
  /// 用户主动取消时不打包——那是明确要停，不宜再压几分钟 GB 级包。
  /// 若用户在本次会话已主动生成过完整包，则另存一份「_补下留存」而不是覆盖它：
  /// 覆盖后一旦下次汉化成功，按「只留汉化包」会把他的产物一起删掉。
  Future<void> _saveCompletePackOnFailure(String? root) async {
    if (_cancelRequested) return;
    if (root == null || !isUnpackedWorkDir(root)) return;
    if (!mounted) return;
    setState(() {
      _pipelineDetail = '正在留存完整包，下次拖进整合包框即可复用…';
      _status = '正在保存完整包（下次不必重新下载）…';
    });
    final pack = _packPath;
    String? outOverride;
    if (pack != null) {
      final base = modpackCompletePackOutputPath(
        pack,
        fallbackDir: widget.cfg.dataDir,
      );
      outOverride = completePackRetentionPath(
        defaultPath: base,
        currentIsRetention: _completePackFromFailure,
        currentPath: _completePackPath,
      );
    }
    await _saveCompletePack(
      root,
      force: true,
      fromFailure: true,
      outPath: outOverride,
    );
  }

  /// 汉化成功后清掉「失败时留存」的完整包，做到成功只留汉化包。
  ///
  /// 只删自己自动留的那份；用户主动点按钮生成的完整包不动。
  Future<void> _dropFailureCompletePack() async {
    if (!_completePackFromFailure) return;
    final p = _completePackPath;
    if (p == null) return;
    try {
      final f = File(p);
      if (f.existsSync()) {
        final outcome = deleteFileVerified(p);
        if (outcome == DeleteOutcome.blocked) {
          widget.onWarn('完整包删除被系统拦截（文件仍在）：$p');
          return;
        }
      }
      widget.onLog('汉化成功，已清掉失败时留存的完整包：$p');
    } catch (e) {
      widget.onLog('完整包清理失败（可手动删除）：$p · $e');
    }
    if (mounted) {
      setState(() {
        _completePackPath = null;
        _completePackFromFailure = false;
      });
    }
  }

  /// 放入整合包后点一次，全自动走完 ① 解包 → ② 汉化 → ③ 重打包。
  ///
  /// 三个步骤各自有独立进度区间（见 modpack_pipeline_steps.dart），界面上
  /// 逐步显示「等待 / 进行中 / 完成 / 失败」，不再只有一个笼统百分比。
  /// 解包输出目录、重打包保存路径都不再弹窗；最终产物直接落到
  /// 「安装整合包」要用的位置。任一步失败都会停在本步并标红该步骤。
  Future<void> _oneClickPipeline({
    bool fetchOnly = false,
    bool resumeLocalize = false,
    bool buildCompleteOnly = false,
  }) async {
    // 同步重入守卫：完整包解包耗时长，UI 来不及重建禁用按钮，重复点击会
    // 并发跑两条流水线写同一工作目录，导致状态错乱甚至白屏闪退。
    // 这里在入口立即置位，先于任何 setState / await，确保只跑一条。
    if (_pipelineRunning) return;
    final pack = _packPath;
    final info = _info;
    if (pack == null || info == null || !info.ok) {
      widget.onWarn('请先选择有效的整合包文件（.mrpack / .zip / 目录）');
      return;
    }
    // 从「待汉化」续跑：必须有已补下的工作目录，跳过解包与补下。
    if (resumeLocalize &&
        (_unpackDir == null || !Directory(_unpackDir!).existsSync())) {
      widget.onWarn('没有可复用的工作目录，请先执行补下');
      return;
    }
    setState(() {
      _pipelineRunning = true;
      _pipelineProgress = 0;
      _pipelinePhase = resumeLocalize
          ? PackPipelinePhase.localize
          : PackPipelinePhase.unpack;
      _pipelineDetail = resumeLocalize ? '复用已补下目录…' : '准备解包…';
      _pipelineFailed = false;
      _phaseProgress.clear();
      _repackedPackPath = null;
      _cancelRequested = false;
      _pipelineSessions.clear();
      _fetchDoneAwaitingLocalize = false;
      _bundleMode = buildCompleteOnly;
      _status = buildCompleteOnly
          ? '正在按配置补充完整包…'
          : fetchOnly
          ? '仅补下中…'
          : '一键汉化中…';
      // 每次开跑都清空翻译进度，避免上一轮的手册条残留。
      _translateModProgress = null;
      _modBatchProgressSeen = false;
      _translateModStage = '';
      _translateManualProgress = null;
      _translateManualStage = '';
      _manualBookCount = 0;
      _manualFtbFiles = 0;
      _manualBqFiles = 0;
      _manualShaders = 0;
      _manualScripts = 0;
      _manualPlugins = 0;
      _manualTextCount = 0;
    });
    final String root;
    // 解包成功后即为有效工作目录；失败路径（含 catch）据此决定要不要留存完整包。
    String? rootForBundle;
    var fetchNote = '';
    try {
      if (resumeLocalize) {
        // 续跑：直接用已补下的工作目录，不删、不解压、不重新下载。
        root = _unpackDir!;
        rootForBundle = root;
        // 标记补下/解包两步已完成，让步骤条显示正确状态。
        _setPipelinePhase(PackPipelinePhase.unpack, 1, '复用已补下目录');
        _setPipelinePhase(PackPipelinePhase.fetch, 1, '补下已完成（复用）');
        if (mounted) setState(() => _unpackDir = root);
        _refreshResources();
      } else {
        final workDir = modpackWorkDir(
          widget.cfg.dataDir,
          info.name.isNotEmpty ? info.name : pack.split(RegExp(r'[\\/]')).last,
        );
        // 「仅补下」是增量语义：本会话已经为这个包解包过，就直接复用工作目录，
        // 只补缺的依赖与 Mod。旧实现不区分 fetchOnly，一律先 deleteSync 整个
        // 工作目录再重解包，会把上一轮已下好的几百个 jar 连同进度一起删掉重下，
        // 与按钮文案「补下」正好相反（也违背了旁边「重跑会跳过已存在文件」的说明）。
        final reuseForFetch = canReuseWorkDirForFetch(
          // 「补充为完整包」同样是增量：已解包就直接补缺，不重新解压。
          fetchOnly: fetchOnly || buildCompleteOnly,
          unpackDir: _unpackDir,
        );
        if (reuseForFetch) {
          root = _unpackDir!;
          _setPipelinePhase(PackPipelinePhase.unpack, 1, '复用已解包目录，跳过重新解包');
          widget.onLog('复用已解包目录 $root，只补缺失文件');
        } else {
          root = workDir;
          // 重复汉化同一包时先清空旧产物，避免上次残留的 jar 混进来。
          // 清不掉就别继续：残留文件会被打进新包，必须让用户知道。
          final cleared = deleteTreeVerified(root);
          if (cleared == DeleteOutcome.blocked) {
            widget.onWarn(
              '上一轮的解包目录删不掉（删除被系统静默拦截）：$root\n'
              '请关闭安全软件的文件保护，或手动删除该目录后重试。',
            );
            if (mounted) {
              setState(() {
                _pipelineFailed = true;
                _pipelinePhase = PackPipelinePhase.unpack;
                _pipelineDetail = '解包目录无法清理';
                _status = '解包目录无法清理，已停止：$root';
              });
            }
            return;
          }
          // 解包放到后台 isolate：1~2 GB 完整包同步解压会卡死主线程，
          // 表现为点击后长时间无响应、按钮来不及禁用被重复点 → 白屏闪退。
          // isolate 无法实时回传逐文件进度，改为阶段式提示，完成后一次性刷新。
          _setPipelinePhase(PackPipelinePhase.unpack, 0.05, '正在后台解包整合包…');
          final (_, msg, stats) = await unpackModpackWithRetry(
            pack,
            root,
            onRetry: (attempt, error) {
              if (mounted) {
                _setPipelinePhase(
                  PackPipelinePhase.unpack,
                  0.05,
                  '解包被占用，第 $attempt 次重试…',
                );
              }
            },
          );
          if (!File('$root${Platform.pathSeparator}mods').existsSync() &&
              !Directory('$root${Platform.pathSeparator}mods').existsSync()) {
            // 允许 mod 散在根目录（部分自制 zip），交由扫描器递归判断；
            // 只有完全解不出文件时才判定失败。
            if (stats.files == 0) {
              widget.onWarn('解包未得到任何文件：$msg');
              if (mounted) setState(() => _status = '解包失败：$msg');
              return;
            }
          }
          if (!mounted) return;
          _setPipelinePhase(
            PackPipelinePhase.unpack,
            1,
            '解包完成，共 ${stats.files} 个文件',
          );
        }
        if (!mounted) return;
        // 先登记解包目录，再重算缺失资源：这样资源判定走已解包的目录，
        // 不会再为「未解包完整包」同步读一遍 1~2 GB 的 zip 中央目录。
        setState(() => _unpackDir = root);
        rootForBundle = root;
        _refreshResources();

        // ② PCL 式自动补下：解包后立即下载必要依赖与缺失 Mod，点击即执行。
        //    两批下载分别登记到「下载管理」会话，本页内嵌逐文件进度条可实时查看。
        _setPipelinePhase(PackPipelinePhase.fetch, 0, '正在检查缺失资源…');
        final report = _resources;
        if (report != null && report.hasAnyMissing) {
          final dep = report.hasMissingDependency
              ? '必要依赖 ${report.missingDependencies.length} 项'
              : '';
          final mod = report.hasMissingMod ? 'Mod ${report.mods.length} 个' : '';
          final parts = [dep, mod].where((s) => s.isNotEmpty).join('、');
          _setPipelinePhase(PackPipelinePhase.fetch, 0.02, '待补下：$parts');
          widget.onLog('一键汉化自动补下：$parts');
        }

        // ②-a 必要依赖（Minecraft + 加载器）：装进玩家选的实例/游戏目录。
        if (_mcDir.trim().isEmpty) {
          // 未设目录时退回当前实例/游戏根，保证一键流程不中断。
          _mcDir = _defaultWorkDir();
          _mcCtl.text = _mcDir;
          _refreshResources();
        }
        _setPipelinePhase(PackPipelinePhase.fetch, 0.05, '检查必要依赖…');
        await _downloadDependencies(
          onPhaseProgress: (ratio, detail) => _setPipelinePhase(
            PackPipelinePhase.fetch,
            ratio.clamp(0.0, 0.5),
            detail,
          ),
        );
        if (!mounted) return;
        if (_cancelRequested) {
          _setPipelinePhase(PackPipelinePhase.fetch, 0, '已取消补下');
          return;
        }
        // 依赖已齐时会早退、没有进度回调，这里显式推进到中点避免阶段条跳变。
        _setPipelinePhase(PackPipelinePhase.fetch, 0.5, '必要依赖就绪');

        // ②-b 缺失 Mod：下载到解包目录，汉化扫描与重打包都会带走。
        _setPipelinePhase(PackPipelinePhase.fetch, 0.5, '检查缺失 Mod…');
        await _downloadMissingMods(
          onPhaseProgress: (ratio, detail) => _setPipelinePhase(
            PackPipelinePhase.fetch,
            ratio.clamp(0.5, 1.0),
            detail,
          ),
        );
        if (!mounted) return;
        _setPipelinePhase(PackPipelinePhase.fetch, 1, '补下完成');
        final after = _resources;
        if (after != null && after.hasAnyMissing) {
          fetchNote = '（部分资源仍缺，下次一键汉化会继续补下）';
        }

        // 「按配置补充成完整包」：补下结束就打包落盘，不翻译、不出汉化包。
        if (buildCompleteOnly) {
          final out = await _saveCompletePack(root, force: true);
          if (!mounted) return;
          final stillMissing = after == null
              ? 0
              : after.missingDependencies.length + after.mods.length;
          setState(() {
            _pipelineFailed = out == null;
            if (out != null) {
              _pipelineProgress = 1;
              // 目录已按配置补齐，可随时接着汉化，复用同一份文件。
              _fetchDoneAwaitingLocalize = true;
            }
            _status = out == null
                ? '完整包保存失败，详见日志'
                : '完整包已保存：$out'
                      '${stillMissing > 0 ? '（仍缺 $stillMissing 项，可再点一次补齐）' : '（含全部 Mod 与配置，可直接导入启动器）'}';
          });
          return;
        }

        // 「仅补下」模式：停在这里，保留工作目录供后续单独汉化复用。
        if (fetchOnly) {
          // 仍有缺口时不能只报「已完成」：否则用户以为补下成功，直接继续汉化
          // 会把缺 Mod 的包打包出去。数字明确写进状态行，失败清单本来也会列。
          final stillMissing = after == null
              ? 0
              : after.missingDependencies.length + after.mods.length;
          setState(() {
            _fetchDoneAwaitingLocalize = true;
            _status =
                '仅补下结束：${after?.localModCount ?? 0} 个 Mod 已就绪'
                '${stillMissing > 0 ? '，仍缺 $stillMissing 项（可重试补下）' : '，资源已齐'}；'
                '点「继续汉化」复用此目录，不会重新下载';
          });
          _setPipelinePhase(PackPipelinePhase.fetch, 1, '仅补下完成，待汉化');
          return;
        }
      }

      // ③ 扫描 + 翻译 + 内置汉化包。
      if (!mounted) return;
      // 补下阶段已结束，收起「资源下载进度」卡片，避免它与下面新出现的
      // 「翻译进度」两条并列条并存，造成「一边汉化一边还在检查 Mod」的误读。
      setState(() {
        _depProgress = null;
        _modProgress = null;
        _resourceDownloading = '';
      });
      _setPipelinePhase(PackPipelinePhase.localize, 0, '正在扫描 Mod 与手册…');
      final result = await runModpackOneClickLocalize(
        cfg: widget.cfg,
        unpackDir: root,
        gameVersion: info.mcVersion,
        onLog: widget.onLog,
        onStage: (stage) {
          if (!mounted) return;
          // 阶段留痕：万一进程被系统杀掉（大包重打包内存峰值高），日志能
          // 直接指出死在哪个阶段，而不是只有一条「上次启动器就绪」。
          widget.onLog('一键汉化阶段：${modpackLocalizeStageLabel(stage)}');
          // 阶段切换时保留已走过的子进度，只推进到该阶段的起点。
          final start = switch (stage) {
            ModpackLocalizeStage.scanning => 0.0,
            ModpackLocalizeStage.translating => 0.1,
            ModpackLocalizeStage.exporting => 0.9,
            ModpackLocalizeStage.done => 1.0,
          };
          _setPipelinePhase(
            PackPipelinePhase.localize,
            start,
            modpackLocalizeStageLabel(stage),
          );
        },
        onManualScan: (summary) {
          if (!mounted) return;
          setState(() {
            _manualBookCount = summary.books;
            _manualFtbFiles = summary.ftbFiles;
            _manualBqFiles = summary.bqFiles;
            _manualShaders = summary.shaders;
            _manualScripts = summary.scripts;
            _manualPlugins = summary.pluginJars;
            _manualTextCount = summary.texts;
            _translateManualProgress = 0;
            _translateManualStage = '待译 ${summary.texts} 条';
          });
          widget.onLog(
            '扫描到手册类：${summary.label} · '
            '待译 ${summary.texts} 条',
          );
        },
        onModBatchProgress: (done, total) {
          if (!mounted) return;
          _modBatchProgressSeen = true;
          final p = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          setState(() {
            // 批次阶段占 Mod 卡片 0~90%，留给后面的逐条结算收口到 100%。
            _translateModProgress = p * 0.9;
            _translateModStage = total > 0
                ? 'Mod 翻译批次 $done/$total'
                : '正在翻译 Mod…';
          });
          _setPipelinePhase(
            PackPipelinePhase.localize,
            0.1 + p * 0.45,
            total > 0 ? 'Mod 翻译 $done/$total' : '正在翻译 Mod…',
          );
        },
        onProgress: (done, total) {
          if (!mounted) return;
          final modP = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          // 有批次进度时接在 90%/55% 之后继续走，避免进度条从 100% 掉回 0%。
          final cardP = _modBatchProgressSeen ? 0.9 + modP * 0.1 : modP;
          final ratio = _modBatchProgressSeen
              ? 0.55 + modP * 0.1
              : 0.1 + modP * 0.55;
          setState(() {
            _translateModProgress = cardP;
            _translateModStage = total > 0 ? '翻译进度 $done/$total' : '正在翻译 Mod…';
          });
          _setPipelinePhase(
            PackPipelinePhase.localize,
            ratio,
            total > 0 ? 'Mod 翻译 $done/$total' : '正在翻译 Mod…',
          );
        },
        onManualProgress: (done, total) {
          if (!mounted) return;
          final p = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          setState(() {
            _translateManualProgress = p;
            _translateManualStage = total > 0
                ? '手册类进度 $done/$total'
                : '正在翻译手册类…';
          });
          _setPipelinePhase(
            PackPipelinePhase.localize,
            0.65 + p * 0.25,
            total > 0 ? '手册类翻译 $done/$total' : '正在翻译手册类…',
          );
        },
        onHardcodedProgress: (done, total, name) {
          if (!mounted) return;
          final p = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          _setPipelinePhase(
            PackPipelinePhase.localize,
            0.9 + p * 0.09,
            total > 0 ? '模组元数据写回 $done/$total' : '正在写回模组元数据…',
          );
        },
      );
      if (!mounted) return;
      if (!result.ok) {
        // 汉化失败不等于下载白做：先把补齐的工作目录留存成完整包，
        // 下次直接选它重跑，无需再下几百个 Mod。
        final failedPhase = _pipelinePhase;
        await _saveCompletePackOnFailure(rootForBundle);
        if (!mounted) return;
        setState(() {
          _pipelineFailed = true;
          // 留存动作会把阶段推到 repack，这里还原成真正失败的阶段。
          _pipelinePhase = failedPhase;
          _pipelineDetail = result.error ?? '汉化失败';
          _status =
              '一键汉化失败：${result.error}'
              '${_completePackPath != null ? '（已留存完整包，下次把它拖进整合包框即可跳过重下）' : ''}';
        });
        widget.onWarn('一键汉化失败：${result.error}');
        return;
      }
      // 未被汉化 / 保留原文 / 签名 jar 跳过写回等提示可能一次出现几十上百条：
      // 成功后只逐条写进运行日志，不再调用 onWarn 逐条弹 Toast 刷屏。
      for (final w in result.warnings) {
        widget.onLog('⚠ $w');
      }
      _setPipelinePhase(
        PackPipelinePhase.localize,
        1,
        '汉化完成：${result.modCount} 个 Mod，新译 ${result.appliedKeys} 条',
      );

      // ④ 自动重打包到默认路径（不弹窗），产物直接供安装使用。
      final out = modpackLocalizedOutputPath(pack, info.kind);
      final cf = info.kind == ModpackKind.curseforge;
      _setPipelinePhase(PackPipelinePhase.repack, 0, '正在重打包…');
      widget.onLog('开始重打包：$root → $out');
      // 空间不够就别开压：走常规失败分支，已补齐的工作目录仍会尝试留存。
      if (!await _checkSpaceForPack(root, out)) {
        final failedPhase = _pipelinePhase;
        await _saveCompletePackOnFailure(rootForBundle);
        if (!mounted) return;
        setState(() {
          _pipelineFailed = true;
          _pipelinePhase = failedPhase;
          _pipelineDetail = '磁盘空间不足，已停止重打包';
          _status =
              '重打包未执行：磁盘空间不足'
              '${_completePackPath != null ? '（已留存完整包，下次把它拖进整合包框即可跳过重下）' : ''}';
        });
        return;
      }
      final (packedPath, msg) = await packModpack(
        root,
        out,
        // CF 包按 CF 规范走 overrides/（第三方启动器只认这个目录）；
        // mrpack 按 Modrinth 规范走 overrides/；其余（自建包 / 完整包）
        // 保持扁平根目录。
        kind: cf
            ? 'curseforge'
            : (info.kind == ModpackKind.mrpack ? 'mrpack' : 'zip'),
        index: info.index,
        // CF 清单裁剪用：projectID:fileID → 真实文件名。
        // 清单里的 files[] 指向 CDN 原版 Mod，而 overrides/mods/ 里是同名
        // 汉化版 jar；不裁剪的话第三方会下载原版覆盖汉化（PCL 尤其如此）。
        cfFileNames: cf
            ? CfLinkCache(
                '${widget.cfg.dataDir}${Platform.pathSeparator}cf_link_cache.json',
              ).knownFileNames()
            : const {},
        progressCb: (done, total, phase) {
          if (phase == '收集文件') {
            widget.onLog('重打包文件数：$total（流式压缩，内存不随包体增长）');
          }
          _setPipelinePhase(
            PackPipelinePhase.repack,
            total > 0 ? done / total : 0.05,
            total > 0 ? '$phase $done/$total 个文件' : phase,
          );
        },
      );
      if (!mounted) return;
      if (packedPath == null) {
        // 重打包失败：工作目录是完整的（含译文），留存完整包同样能省掉重下。
        await _saveCompletePackOnFailure(rootForBundle);
        if (!mounted) return;
        setState(() {
          _pipelineFailed = true;
          _pipelineDetail = msg;
          _status = '重打包失败：$msg';
        });
        widget.onWarn('重打包失败：$msg');
        return;
      }
      _setPipelinePhase(PackPipelinePhase.repack, 1, '重打包完成');
      setState(() {
        _pipelineProgress = 1;
        _repackedPackPath = packedPath;
        final questFiles = result.manualFtbFiles + result.manualBqFiles;
        final shaderNote = result.manualShaders > 0
            ? ' / 光影 ${result.manualShaders} 个'
            : '';
        final scriptNote = result.manualScriptFiles > 0
            ? ' / 脚本 ${result.manualScriptFiles} 个'
            : '';
        final manualNote =
            result.manualBooks > 0 ||
                questFiles > 0 ||
                result.manualShaders > 0 ||
                result.manualScriptFiles > 0
            ? '，手册 ${result.manualBooks} 本 / 任务书 $questFiles 份'
                  '$shaderNote$scriptNote'
            : '';
        final metaNote = result.hardcodedTexts > 0
            ? '，模组元数据 ${result.hardcodedJars} 个包 / ${result.hardcodedTexts} 处'
            : '';
        final skippedNote = result.hardcodedSkipped > 0
            ? '，${result.hardcodedSkipped} 个 jar 带签名已跳过元数据写回'
            : '';
        _status =
            '$fetchNote一键汉化并打包完成：${result.modCount} 个 Mod'
            '$manualNote$metaNote$skippedNote，新译 ${result.appliedKeys} 条 · $packedPath';
      });
      widget.onLog(
        '整合包一键汉化流水线完成：${result.modCount} mods，'
        '手册 ${result.manualBooks} 本 / 任务书 '
        '${result.manualFtbFiles + result.manualBqFiles} 份'
        '（FTB ${result.manualFtbFiles} · BQ ${result.manualBqFiles}）'
        '${result.manualShaders > 0 ? ' / 光影 ${result.manualShaders} 个' : ''}'
        '${result.manualScriptFiles > 0 ? ' / 脚本 ${result.manualScriptFiles} 个' : ''}，'
        '模组元数据 ${result.hardcodedJars} 个包 / ${result.hardcodedTexts} 处'
        '${result.hardcodedSkipped > 0 ? '（另有 ${result.hardcodedSkipped} 个带签名 jar 已跳过）' : ''}，'
        '新译 ${result.appliedKeys}，产物 $packedPath',
      );
      // 成功只留汉化包：把之前失败时自动留存的完整包清掉（用户手动生成的不动）。
      await _dropFailureCompletePack();
    } catch (e) {
      await _saveCompletePackOnFailure(rootForBundle);
      if (!mounted) return;
      setState(() {
        _pipelineFailed = true;
        _pipelineDetail = '$e';
        _status =
            '一键汉化失败：$e'
            '${_completePackPath != null ? '（已留存完整包，下次把它拖进整合包框即可跳过重下）' : ''}';
      });
      widget.onWarn('一键汉化失败：$e');
    } finally {
      if (mounted) setState(() => _pipelineRunning = false);
    }
  }

  /// 把当前游戏实例导出为可分享的 mrpack（含私有清单 + overrides）。
  Future<void> _exportShare() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「分享与增量更新」里设置有效的实例目录');
      return;
    }
    final problem = _workDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出整合包分享文件',
      fileName: 'shared_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty) return;
    setState(() => _sharingBusy = true);
    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _info?.name ?? '共享整合包',
        packVersion: '1.0.0',
        mcVersion: _info?.mcVersion ?? '',
        loader: _info?.loader ?? '',
        mode: ModpackExportMode.share,
        includeConfig: _includeConfig,
      ),
    );
    if (mounted) setState(() => _sharingBusy = false);
    if (res.ok) {
      setState(() => _status = res.message);
      widget.onLog(res.message);
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: 0,
              keys: 0,
              translated: 0,
              glossaryHit: 0,
              durationMs: 0,
              source: 'modpack',
              detail: '导出分享包：${res.path}',
            ),
          );
    } else {
      widget.onWarn(res.message);
    }
  }

  /// 导出 Modrinth 上传包：先用本地 SHA1 反查 Modrinth，把托管 mod 转成
  /// files[].downloads（不进 zip），未托管/汉化过的留 overrides。
  ///
  /// 反查失败或超时不阻断导出——退化成"全部进 overrides"仍是标准可安装包。
  Future<void> _exportUpload() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「分享与增量更新」里设置有效的实例目录');
      return;
    }
    final problem = _workDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出 Modrinth 上传包',
      fileName: 'upload_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack'],
    );
    if (out == null || out.isEmpty) return;
    setState(() {
      _sharingBusy = true;
      _status = '正在反查 Modrinth 托管信息…';
    });

    // 扫描本地 mod 的 SHA1，批量反查 Modrinth（单次 POST）。
    final localSha1 = <String, String>{};
    final modsDir = Directory('$_mcDir${Platform.pathSeparator}mods');
    if (modsDir.existsSync()) {
      for (final e in modsDir.listSync(recursive: true)) {
        if (e is! File) continue;
        if (!e.path.toLowerCase().endsWith('.jar')) continue;
        final rel = e.path
            .substring(modsDir.path.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/'), '');
        try {
          localSha1[rel] = sha1.convert(e.readAsBytesSync()).toString();
        } catch (_) {}
      }
    }
    final identities = await lookupModrinthVersions(
      localSha1.values,
      fetchTitles: false, // 导出只需要下载链接，不必额外拉项目名。
    );
    final hosted = buildHostedMap(localSha1: localSha1, identities: identities);

    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _info?.name ?? '整合包',
        packVersion: '1.0.0',
        mcVersion: _info?.mcVersion ?? '',
        loader: _info?.loader ?? '',
        mode: ModpackExportMode.modrinth,
        includeConfig: _includeConfig,
        hosted: hosted,
        description: '由 MC 汉化启动器导出的 Modrinth 整合包',
      ),
    );
    if (mounted) setState(() => _sharingBusy = false);
    if (res.ok) {
      setState(() => _status = res.message);
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  /// 打开别人分享的包，读取清单并与本地 mods 目录比对。
  Future<void> _compareShare() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择要对比的整合包分享文件',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    final manifest = readShareManifest(path);
    if (manifest == null) {
      widget.onWarn('这个文件不是「MC 汉化启动器」导出的分享包，无法增量对比');
      return;
    }
    final modsDir = '$_mcDir${Platform.pathSeparator}mods';
    final local = buildShareManifest(modsDir);
    setState(() {
      _incomingZipPath = path;
      _incomingManifest = manifest;
      _localManifest = local;
      _shareDiff = diffManifests(local, manifest);
    });
    widget.onLog(
      '对比完成：${manifest.files.length} 个远端 mod，'
      '本地 ${local.files.length} 个，差异 ${diffManifests(local, manifest).totalChanges} 项',
    );
  }

  /// 只把新增/变更的 mod 从分享包装进本地，不动本地独有文件。
  Future<void> _applyIncrement() async {
    final zip = _incomingZipPath;
    final diff = _shareDiff;
    if (zip == null || diff == null || diff.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('应用增量更新'),
        content: Text(
          '将安装 ${diff.added.length} 个新增、${diff.changed.length} 个更新的 mod。\n'
          '本地独有的 ${diff.removed.length} 个 mod 不会被删除（避免误删）。\n\n'
          '确定继续吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() => _sharingBusy = true);
    final modsDir = '$_mcDir${Platform.pathSeparator}mods';
    final res = applyShareIncrement(
      zip,
      modsDir,
      diff,
      includeConfig: _includeConfig,
    );
    if (mounted) setState(() => _sharingBusy = false);
    if (res.ok) {
      setState(() {
        _status = res.message;
        _localManifest = buildShareManifest(modsDir);
        _shareDiff = _incomingManifest == null
            ? null
            : diffManifests(_localManifest!, _incomingManifest!);
      });
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  /// 缺失资源提醒卡：把缺失分成「必要依赖」与「Mod 文件」两类展示。
  /// 选中包但尚未分析时给出中性提示；无缺失时不打扰。
  Widget _missingResourcesCard(
    McColors c,
    ModpackResourceReport? res,
    bool hasPack,
  ) {
    if (!hasPack || res == null) {
      return const SizedBox.shrink();
    }
    final deps = res.dependencies;
    final mods = res.mods;
    final hasAny = res.hasAnyMissing;
    final borderColor = hasAny ? c.gold : c.grass;
    final bg = c.card2;
    final icon = hasAny
        ? Icons.report_problem_outlined
        : Icons.check_circle_outline;

    String depText;
    if (deps.isEmpty) {
      depText = '未声明运行环境';
    } else if (!res.hasMissingDependency) {
      depText = '${deps.map((d) => d.label).join(' · ')}（已安装）';
    } else {
      depText = res.missingDependencies.map((d) => d.label).join(' · ');
    }

    String modText;
    if (!res.hasMissingMod) {
      // 完整包在解包前 localModCount=0，但不能误导成「本地已齐（0）」。
      modText = res.declaredModCount > 0 && res.localModCount == 0
          ? '包内自带（${res.declaredModCount}），无需补下'
          : '本地已齐（${res.localModCount}）';
    } else {
      final extra = res.needResolveCount > 0
          ? '，其中 ${res.needResolveCount} 个需联网解析直链'
          : '';
      modText =
          '缺 ${mods.length} 个（清单声明 ${res.declaredModCount}'
          ' · 本地 ${res.localModCount}）$extra';
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: borderColor),
              const SizedBox(width: 6),
              Text(
                hasAny ? '检测到缺失资源（一键汉化将自动补下）' : '资源检查结果',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 68,
                child: Text(
                  '必要依赖',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
              Expanded(
                child: Text(
                  depText,
                  style: TextStyle(
                    fontSize: 11,
                    color: res.hasMissingDependency ? c.text2 : c.muted,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 68,
                child: Text(
                  'Mod 文件',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
              Expanded(
                child: Text(
                  modText,
                  style: TextStyle(
                    fontSize: 11,
                    color: res.hasMissingMod ? c.text2 : c.muted,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          if (res.optionalMods.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 68,
                    child: Text(
                      '可选 Mod',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => setState(
                        () => _includeOptionalMods = !_includeOptionalMods,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _includeOptionalMods
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            size: 15,
                            color: _includeOptionalMods ? c.grass : c.muted,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              '${res.optionalMods.length} 个'
                              '${_includeOptionalMods ? '（一并补下）' : '（不装，点击勾选）'}',
                              style: TextStyle(
                                fontSize: 11,
                                color: _includeOptionalMods ? c.text2 : c.muted,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (hasAny)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                '一键汉化将按 PCL 逻辑自动补下缺失依赖与 Mod，'
                '并为每项资源单独显示进度。',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ),
          if (_modFetchFailures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: c.red),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '补下失败 ${_modFetchFailures.length} 个（可重试）',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.red,
                      ),
                    ),
                    const SizedBox(height: 3),
                    // 一条一行：带上失败原因（限流 / 404 / 无下载地址）后，
                    // 用顿号串成一整段会难以阅读。
                    for (final f in _modFetchFailures)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '· $f',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: c.text2,
                            height: 1.4,
                          ),
                        ),
                      ),
                    const SizedBox(height: 5),
                    GestureDetector(
                      onTap: _pipelineRunning ? null : _oneClickPipeline,
                      child: Text(
                        '点此重跑一键汉化，自动重试这些 Mod',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: _pipelineRunning ? c.muted : c.gold,
                          decoration: TextDecoration.underline,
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

  /// 一键汉化的三步流程卡：每步一个圆圈序号 + 标题 + 说明 + 独立进度条。
  /// 状态用颜色与图标区分：等待=灰、进行中=草绿+转圈、完成=勾、失败=红叉。
  /// 「补充为完整包」专用进度卡：只有一条总进度，不套四步汉化流程。
  ///
  /// 复用汉化流水线解包 + 补下两段，但不出汉化包，所以步骤卡的「扫描并汉化」
  /// 「重打包」文案会对不上，改为一条简明进度 + 当前动作。
  Widget _bundleProgressCard(McColors c) {
    final pct = ((_pipelineProgress ?? 0) * 100).round();
    final done =
        !_pipelineRunning && !_pipelineFailed && _completePackPath != null;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.inventory_2_outlined, size: 15, color: c.muted),
              const SizedBox(width: 6),
              Text(
                '补充为完整包',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                _pipelineRunning
                    ? '$pct%'
                    : _pipelineFailed
                    ? '失败'
                    : done
                    ? '已保存'
                    : '',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: _pipelineRunning
                  ? (_pipelineProgress ?? 0)
                  : (done ? 1 : 0),
              minHeight: 5,
              color: c.grass,
              backgroundColor: c.line2,
            ),
          ),
          if (_pipelineRunning && _pipelineDetail.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _pipelineDetail,
              style: TextStyle(fontSize: 11, color: c.muted),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _pipelineStepsCard(McColors c) {
    final finished = _repackedPackPath != null && !_pipelineRunning;
    final failedPhase = _pipelineFailed ? _pipelinePhase : null;
    final headline = _pipelineRunning
        ? '${((_pipelineProgress ?? 0) * 100).round()}%'
        : finished
        ? '全部完成'
        : _cancelRequested
        ? '已取消'
        : _pipelineFailed
        ? '失败'
        : '';
    final views = buildPackStepViews(
      current: _pipelinePhase,
      phaseProgress: _phaseProgress,
      detail: _pipelineDetail,
      finished: finished,
      cancelled: _cancelRequested,
      failedPhase: failedPhase,
    );
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.account_tree_outlined, size: 15, color: c.muted),
              const SizedBox(width: 6),
              Text(
                '一键汉化进度',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(headline, style: TextStyle(fontSize: 11, color: c.muted)),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: _pipelineProgress ?? 0,
              minHeight: 5,
              color: c.grass,
              backgroundColor: c.line2,
            ),
          ),
          const SizedBox(height: 10),
          for (final v in views) ...[
            _pipelineStepRow(c, v, index: v.phase.index + 1),
            if (v.phase != PackPipelinePhase.repack) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _pipelineStepRow(McColors c, PackStepView v, {required int index}) {
    final Color iconBg;
    final Color iconFg;
    IconData icon;
    switch (v.state) {
      case PackStepState.done:
        iconBg = c.grassSoft;
        iconFg = c.grass;
        icon = Icons.check;
      case PackStepState.running:
        iconBg = c.grassSoft;
        iconFg = c.grass;
        icon = Icons.play_arrow;
      case PackStepState.failed:
        iconBg = c.red.withValues(alpha: 0.15);
        iconFg = c.red;
        icon = Icons.close;
      case PackStepState.pending:
        iconBg = c.line2;
        iconFg = c.muted;
        icon = Icons.radio_button_unchecked;
    }
    final titleColor = v.state == PackStepState.pending
        ? c.muted
        : v.state == PackStepState.failed
        ? c.red
        : c.text;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
          child: v.state == PackStepState.running
              ? Padding(
                  padding: const EdgeInsets.all(5),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(iconFg),
                  ),
                )
              : Icon(icon, size: 14, color: iconFg),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '$index. ${v.title}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(switch (v.state) {
                    PackStepState.done => '完成',
                    PackStepState.running => '${(v.progress * 100).round()}%',
                    PackStepState.failed => '失败',
                    PackStepState.pending => '等待',
                  }, style: TextStyle(fontSize: 10.5, color: iconFg)),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                v.detail.isNotEmpty ? v.detail : v.hint,
                style: TextStyle(
                  fontSize: 10.5,
                  color: v.detail.isNotEmpty ? c.text2 : c.muted,
                  height: 1.3,
                ),
              ),
              // 每步不再各画一条进度条：卡片顶部已有一条流水线总进度，
              // 步骤行只保留状态圆点 + 百分比文字，避免点一次刷出一片进度条。
            ],
          ),
        ),
      ],
    );
  }

  /// 是否有可展示的细分进度（下载依赖/Mod、翻译 Mod/手册）。
  bool get _hasSubProgressLine =>
      _depProgress != null ||
      _modProgress != null ||
      _translateModProgress != null ||
      _translateManualProgress != null;

  /// 细分进度的一行摘要：不再为每类进度单独画条，页面只保留一条主进度。
  ///
  /// 例：`补下 Mod 62%（下载 Mod 12/30） · 翻译 Mod 22% · 手册 8%（3 本）`。
  Widget _progressSummaryLine(McColors c) {
    String pct(double? v) => v == null ? '' : '${(v * 100).round()}%';
    String withStage(String value, String stage) {
      final s = stage.trim();
      return s.isEmpty ? value : '$value（$s）';
    }

    final parts = <String>[];
    if (_depProgress != null) {
      parts.add(withStage('必要依赖 ${pct(_depProgress)}', _depStage));
    }
    if (_modProgress != null) {
      parts.add(withStage('缺失 Mod ${pct(_modProgress)}', _modStage));
    }
    if (_translateModProgress != null) {
      parts.add(
        withStage('翻译 Mod ${pct(_translateModProgress)}', _translateModStage),
      );
    }
    if (_translateManualProgress != null) {
      final books = _manualBookCount > 0 ? '，$_manualBookCount 本' : '';
      final quests = _manualFtbFiles + _manualBqFiles;
      final ftb = quests > 0
          ? '，$quests 任务文件'
                '（FTB $_manualFtbFiles · BQ $_manualBqFiles）'
          : '';
      final shaders = _manualShaders > 0 ? '，光影 $_manualShaders 个' : '';
      final scripts = _manualScripts > 0 ? '，脚本 $_manualScripts 个' : '';
      final plugins = _manualPlugins > 0 ? '，插件 $_manualPlugins 个' : '';
      final texts = _manualTextCount > 0 ? '，$_manualTextCount 条' : '';
      parts.add(
        withStage(
          '手册 ${pct(_translateManualProgress)}$books$ftb$shaders$scripts$plugins$texts',
          _translateManualStage,
        ),
      );
    }
    final downloading = _resourceDownloading.isNotEmpty;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          downloading ? Icons.downloading : Icons.translate,
          size: 13,
          color: c.muted,
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            parts.join(' · '),
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
        ),
      ],
    );
  }

  /// 放入即一键汉化：解包 → 自动补下依赖与 Mod → 汉化 → 重打包。
  /// 支持任意格式（mrpack / zip / 目录），不再要求先手动解包、手选保存路径。
  Widget _quickPipelinePanel(McColors c) {
    final hasPack = _packPath != null && _info?.ok == true;
    final res = _resources;
    return McPanel(
      title: '一键汉化',
      note: '放入整合包后点一次：解包 → 自动补下依赖与 Mod → 汉化 → 重打包',
      icon: Icons.auto_awesome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '支持 .mrpack / .zip / 已解包目录，无需区分格式。'
            '后台扫描 mods 并翻译，产物自带中文资源包，可直接安装或分享。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
          ),
          const SizedBox(height: 8),
          _missingResourcesCard(c, res, hasPack),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                // 已「仅补下」过就直接复用工作目录：否则再点主按钮会走完整
                // 分支重解包，把刚补好的文件又删一遍，用户会以为补下白做了。
                onPressed: (_busy || !hasPack)
                    ? null
                    : () => _oneClickPipeline(
                        resumeLocalize: _fetchDoneAwaitingLocalize,
                      ),
                icon: _pipelineRunning
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bolt, size: 17),
                label: Text(_repackedPackPath != null ? '再次一键汉化' : '一键汉化并打包'),
              ),
              // 「仅补下」只把文件放进工作目录；这个是额外打成一个可直接导入、
              // 无需再联网下载的完整 zip —— 汉化失败或换机时不必重下几百个 Mod。
              if (!_pipelineRunning && hasPack)
                Tooltip(
                  message:
                      '按整合包清单补齐全 Mod 与 Minecraft / 加载器依赖，'
                      '另存为「原名_完整包.zip」，可直接导入启动器；'
                      '不翻译、不出汉化包。\n'
                      '下次要复用它：把这个 _完整包.zip 拖进整合包框当输入，'
                      '补下会全部跳过、直接进汉化。',
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _oneClickPipeline(buildCompleteOnly: true),
                    icon: const Icon(Icons.inventory_2_outlined, size: 16),
                    label: const Text('补充为完整包'),
                  ),
                ),
              // 解包缓存清理：每个包会在 modpack_work/ 留一份完整解包目录，
              // 长期使用能累积几十 GB，用户完全无感知，给一个显式出口。
              if (!_pipelineRunning)
                Tooltip(
                  message:
                      '删除 modpack_work 下其它整合包的解包目录（当前包保留）。'
                      '只删中间态，已生成的汉化包 / 完整包不受影响。',
                  child: TextButton.icon(
                    onPressed: _busy ? null : _cleanWorkCache,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                    label: const Text('清理解包缓存'),
                  ),
                ),
              // 解耦：先把 Mod 补下到工作目录（慢），停在那里；之后再单独汉化（快）。
              // 下载中断不会丢进度——重跑补下会跳过已存在文件 + 命中直链缓存。
              if (!_pipelineRunning && hasPack)
                Tooltip(
                  // 语义写清楚：它补齐的是「依赖 + Mod」，不是只补 Mod；
                  // 也不会翻译或重打包。已解包过的目录直接复用，不重新解压。
                  message:
                      '解包到工作目录并补齐 Minecraft / 加载器与缺失 Mod；'
                      '不翻译、不重打包。已补下过的目录会直接复用，只下缺的文件。',
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _oneClickPipeline(fetchOnly: true),
                    icon: const Icon(Icons.download_done, size: 16),
                    label: const Text('仅补下（不汉化）'),
                  ),
                ),
              if (_fetchDoneAwaitingLocalize && !_pipelineRunning)
                FilledButton.tonalIcon(
                  onPressed: _busy
                      ? null
                      : () => _oneClickPipeline(resumeLocalize: true),
                  icon: const Icon(Icons.auto_awesome, size: 16),
                  label: const Text('继续汉化（复用已补下目录）'),
                ),
              // 打包完整包不可中断（packModpack 无取消点），不显示无效的取消；
              // 汉化模式进入压缩阶段后同理，直接把「不可中断」写在按钮位置，
              // 免得用户点了没反应以为卡死。
              if (_pipelineRunning && _cancelRequested == false && !_bundleMode)
                _pipelinePhase == PackPipelinePhase.repack
                    ? const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Text('压缩中，无法中断', style: TextStyle(fontSize: 12)),
                      )
                    : TextButton(
                        onPressed: () {
                          // 只取消本流水线自己登记的会话；置 _cancelRequested
                          // 让 installVanilla / installForgeLike / runNetTask
                          // 的 cancel 回调在下一个检查点退出。
                          for (final s in List.of(_pipelineSessions)) {
                            DownloadManager.instance.cancelAll(s);
                          }
                          setState(() => _cancelRequested = true);
                        },
                        child: const Text('取消'),
                      ),
              if (_repackedPackPath != null && !_pipelineRunning) ...[
                Icon(Icons.check_circle, size: 18, color: c.grass),
                // 汉化完成后界面残留的进度卡与产物行可一键手动清除，
                // 不清已选整合包与安装目录，清完可立即再次汉化。
                OutlinedButton.icon(
                  onPressed: _busy ? null : _clearPipelineResult,
                  icon: const Icon(Icons.clear_outlined, size: 15),
                  label: const Text('清除'),
                ),
              ],
            ],
          ),
          if (_bundleMode) ...[
            if (_pipelineRunning ||
                _pipelineFailed ||
                _completePackPath != null) ...[
              const SizedBox(height: 10),
              _bundleProgressCard(c),
            ],
          ] else if (_pipelineRunning ||
              _pipelinePhase != null ||
              _repackedPackPath != null) ...[
            const SizedBox(height: 10),
            _pipelineStepsCard(c),
          ],
          // 细分进度（翻译 Mod/手册、依赖/Mod 下载）不再各占一条进度条，
          // 收敛成一行文字摘要，页面始终只有顶部一条主进度 + 一张会话卡。
          if (_hasSubProgressLine &&
              (_pipelineRunning || _repackedPackPath != null)) ...[
            const SizedBox(height: 6),
            _progressSummaryLine(c),
          ],
          // 会话卡默认折叠逐文件列表：批量补下几十个 Mod 时不会一下刷出
          // 几十条小进度条；需要细节可点「展开」，完整视图仍在「下载管理」页。
          const SizedBox(height: 8),
          DownloadSessionCards(
            labelContains: '整合包',
            limit: 2,
            collapseItems: true,
            title: '下载会话（逐文件详情见「下载管理」）',
          ),
          if (_repackedPackPath != null && !_pipelineRunning) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '产物：${_repackedPackPath!.split(Platform.pathSeparator).last}',
                    style: TextStyle(fontSize: 11, color: c.muted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _goInstallInLauncher,
                  icon: const Icon(Icons.sports_esports_outlined, size: 15),
                  label: const Text('安装整合包'),
                ),
              ],
            ),
          ],
          // 完整包产物单独一行：文件名可能很长，Tooltip 里给全路径。
          if (_completePackPath != null && !_pipelineRunning) ...[
            const SizedBox(height: 8),
            Tooltip(
              message: _completePackPath!,
              child: Row(
                children: [
                  Icon(Icons.inventory_2_outlined, size: 14, color: c.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '完整包：${_completePackPath!.split(Platform.pathSeparator).last}'
                      '${_completePackFromFailure ? '（失败留存，汉化成功后会清掉）' : ''}',
                      style: TextStyle(fontSize: 11, color: c.muted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 效果图 21：整合包任务摘要条（放在对象选择之后，说明产物与自动流程）。
  Widget _buildPackSummary(McColors c, {bool compact = false}) {
    final info = _info;
    final name = info?.name ?? _packPath?.split(RegExp(r'[\\/]')).last ?? '';
    final meta = info == null
        ? '尚未选择整合包 · 支持 .mrpack / manifest.zip / 普通 zip / 已解包目录'
        : '${[info.mcVersion, info.loader].where((e) => e.isNotEmpty).join(' · ')}'
              '${info.modCount > 0 ? ' · ${info.modCount} 个声明 Mod' : ''}';
    Widget step(String n, String text) => Row(
      children: [
        Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: Color(0xFFE3F0FE),
            shape: BoxShape.circle,
          ),
          child: Text(
            n,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF246FBD),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 12, color: Color(0xFF38536B)),
          ),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD7E7FA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Text(
                '整合包汉化',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF246FBD),
                ),
              ),
              SizedBox(width: 8),
              Text(
                '· 产物与交付',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF4B7FB5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            name.isEmpty ? '放入整合包，一条流程完成解包、补齐、汉化与重打包' : name,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Color(0xFF20384E),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            meta,
            style: const TextStyle(fontSize: 11.5, color: Color(0xFF6D8499)),
          ),
          const SizedBox(height: 12),
          if (!compact && MediaQuery.of(context).size.width >= 980)
            Row(
              children: [
                Expanded(child: step('1', '解包到工作目录，复用已有校验结果')),
                const SizedBox(width: 10),
                Expanded(child: step('2', '补齐加载器、依赖与缺失 Mod')),
                const SizedBox(width: 10),
                Expanded(child: step('3', '翻译 Mod、手册、任务书与脚本')),
                const SizedBox(width: 10),
                Expanded(child: step('4', '重打包并内置中文资源包')),
              ],
            )
          else
            Column(
              children: [
                step('1', '解包到工作目录，复用已有校验结果'),
                const SizedBox(height: 6),
                step('2', '补齐加载器、依赖与缺失 Mod'),
                const SizedBox(height: 6),
                step('3', '翻译 Mod、手册、任务书与脚本'),
                const SizedBox(height: 6),
                step('4', '重打包并内置中文资源包'),
              ],
            ),
          if (_repackedPackPath != null) ...[
            const SizedBox(height: 10),
            Text(
              '已生成：${_repackedPackPath!.split(RegExp(r'[\\/]')).last}',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF246FBD),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox.shrink(),
        Expanded(
          child: DropTarget(
            enable: !_busy,
            onDragEntered: (_) => setState(() => _over = true),
            onDragExited: (_) => setState(() => _over = false),
            onDragDone: (details) {
              setState(() => _over = false);
              if (details.files.isNotEmpty) {
                _detectAndShow(details.files.first.path);
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              decoration: BoxDecoration(
                color: _over ? c.grassSoft.withValues(alpha: 0.5) : c.page,
                border: Border.all(
                  color: _over ? c.grass : Colors.transparent,
                  width: 2,
                ),
              ),
              child: LayoutBuilder(
                builder: (context, box) {
                  final wide = box.maxWidth >= 1050;
                  return Stack(
                    children: [
                      SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          20,
                          14,
                          wide ? 352 : 20,
                          24,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            McPanel(
                              title: '选择整合包',
                              note: '文件 / 目录 / 拖入均可',
                              icon: Icons.inventory_2_outlined,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: _busy ? null : _pickPack,
                                        icon: const Icon(
                                          Icons.archive_outlined,
                                          size: 16,
                                        ),
                                        label: const Text('选择文件'),
                                      ),
                                      FilledButton.tonalIcon(
                                        onPressed: _busy
                                            ? null
                                            : _pickDirectory,
                                        icon: const Icon(
                                          Icons.folder_open,
                                          size: 16,
                                        ),
                                        label: const Text('选择目录'),
                                      ),
                                      if (widget.onNavigateDownload != null)
                                        OutlinedButton.icon(
                                          onPressed: widget.onNavigateDownload,
                                          icon: const Icon(
                                            Icons.download_outlined,
                                            size: 16,
                                          ),
                                          label: const Text('从网上下载'),
                                        ),
                                      if (_info != null || _packPath != null)
                                        OutlinedButton.icon(
                                          onPressed: _busy ? null : _clearPack,
                                          icon: const Icon(
                                            Icons.clear_outlined,
                                            size: 16,
                                          ),
                                          label: const Text('清除'),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  if (_info == null)
                                    Text(
                                      '支持 Modrinth .mrpack、CurseForge manifest.zip、'
                                      '普通 zip 与已解包的目录。也可以直接拖到这里。',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: c.muted,
                                      ),
                                    )
                                  else
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: c.card2,
                                        border: Border.all(color: c.line2),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            _info!.name,
                                            style: TextStyle(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: c.text,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          McKvRow('类型', _info!.kindLabel),
                                          if (_info!.mcVersion.isNotEmpty)
                                            McKvRow('MC 版本', _info!.mcVersion),
                                          if (_info!.loader.isNotEmpty)
                                            McKvRow('加载器', _info!.loader),
                                          if (_info!.version.isNotEmpty)
                                            McKvRow('版本', _info!.version),
                                          if (_info!.author.isNotEmpty)
                                            McKvRow('作者', _info!.author),
                                          McKvRow(
                                            '声明文件数',
                                            '${_info!.modCount}',
                                          ),
                                          if (_info!.summary.isNotEmpty)
                                            Padding(
                                              padding: const EdgeInsets.only(
                                                top: 4,
                                              ),
                                              child: Text(
                                                _info!.summary,
                                                style: TextStyle(
                                                  fontSize: 11.5,
                                                  color: c.muted,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            if (!wide) ...[
                              _buildPackSummary(c),
                              const SizedBox(height: 12),
                            ],
                            _quickPipelinePanel(c),
                            // 汉化完成后，上方产物行已有「安装整合包」按钮，且两者
                            // 调用同一个 _goInstallInLauncher；此时收起本面板避免重复。
                            // 未汉化时仍是「直接安装已选原始包」的唯一入口，保留。
                            if (_repackedPackPath == null) ...[
                              const SizedBox(height: 12),
                              McPanel(
                                title: '游戏中心安装',
                                note: '把汉化好的整合包交给游戏中心安装',
                                icon: Icons.sports_esports_outlined,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed:
                                          (_busy ||
                                              _installablePackPath == null)
                                          ? null
                                          : _goInstallInLauncher,
                                      icon: const Icon(
                                        Icons.sports_esports_outlined,
                                        size: 16,
                                      ),
                                      label: const Text('去资源下载页安装整合包'),
                                    ),
                                    if (_installablePackPath != null)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text(
                                          '待安装：${_installablePackPath!.split(Platform.pathSeparator).last}'
                                          '（已选整合包）',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: c.muted,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            McPanel(
                              title: '分享与增量更新',
                              note: '把当前实例打包发给朋友 · 增量同步别人的更新',
                              icon: Icons.cloud_outlined,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    '实例目录用于导出分享包、对比并应用增量更新；'
                                    '安装整合包请走上方「游戏中心安装」。',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: c.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 9),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _mcCtl,
                                          onChanged: (v) => _mcDir = v,
                                          decoration: const InputDecoration(
                                            hintText: '当前实例目录',
                                            isDense: true,
                                          ),
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: c.text,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton(
                                        onPressed: _busy ? null : _pickMcDir,
                                        child: const Text('浏览'),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton(
                                        onPressed: _busy
                                            ? null
                                            : _useDefaultDir,
                                        child: const Text('默认路径'),
                                      ),
                                      const SizedBox(width: 8),
                                      OutlinedButton(
                                        onPressed: _busy
                                            ? null
                                            : _useLauncherDir,
                                        child: const Text('游戏目录'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    '导出会把当前游戏目录的 mods${_includeConfig ? ' 与 config' : ''} '
                                    '打成一个可直接安装的 mrpack；'
                                    '对方拿到后用「游戏中心安装」即可一键装好。',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: c.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 9),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      FilledButton.tonalIcon(
                                        onPressed: _sharingBusy
                                            ? null
                                            : _exportShare,
                                        icon: const Icon(
                                          Icons.ios_share,
                                          size: 16,
                                        ),
                                        label: const Text('导出当前实例'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _sharingBusy
                                            ? null
                                            : _exportUpload,
                                        icon: const Icon(
                                          Icons.upload_file,
                                          size: 16,
                                        ),
                                        label: const Text('导出上传包'),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: _sharingBusy
                                            ? null
                                            : _compareShare,
                                        icon: const Icon(
                                          Icons.compare_arrows,
                                          size: 16,
                                        ),
                                        label: const Text('对比分享包'),
                                      ),
                                      FilterChip(
                                        label: const Text('包含 config'),
                                        selected: _includeConfig,
                                        onSelected: _sharingBusy
                                            ? null
                                            : (v) => setState(
                                                () => _includeConfig = v,
                                              ),
                                      ),
                                    ],
                                  ),
                                  if (_incomingManifest != null &&
                                      _shareDiff != null) ...[
                                    const SizedBox(height: 11),
                                    Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: c.card2,
                                        border: Border.all(color: c.line2),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '${_incomingManifest!.name} · ${_incomingManifest!.packVersion}'
                                            '${_incomingManifest!.mcVersion.isNotEmpty ? ' · MC ${_incomingManifest!.mcVersion}' : ''}',
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                              color: c.text,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          McKvRow(
                                            '新增',
                                            '${_shareDiff!.added.length} 个',
                                          ),
                                          McKvRow(
                                            '有更新',
                                            '${_shareDiff!.changed.length} 个',
                                          ),
                                          McKvRow(
                                            '本地独有（不删除）',
                                            '${_shareDiff!.removed.length} 个',
                                          ),
                                          McKvRow(
                                            '无变化',
                                            '${_shareDiff!.unchanged.length} 个',
                                          ),
                                          if (_shareDiff!.added.isNotEmpty) ...[
                                            const SizedBox(height: 6),
                                            Text(
                                              '新增：${_shareDiff!.added.take(5).map((f) => f.path.split('/').last).join('、')}'
                                              '${_shareDiff!.added.length > 5 ? ' 等' : ''}',
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: c.muted,
                                              ),
                                            ),
                                          ],
                                          const SizedBox(height: 10),
                                          FilledButton.icon(
                                            onPressed:
                                                _sharingBusy ||
                                                    _shareDiff!.isEmpty
                                                ? null
                                                : _applyIncrement,
                                            icon: const Icon(
                                              Icons.system_update_alt,
                                              size: 16,
                                            ),
                                            label: Text(
                                              _shareDiff!.isEmpty
                                                  ? '已是最新'
                                                  : '应用增量（${_shareDiff!.added.length + _shareDiff!.changed.length}）',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (_sharingBusy) ...[
                              const SizedBox(height: 10),
                              const LinearProgressIndicator(),
                            ],
                            const SizedBox(height: 12),
                            Text(
                              _status,
                              style: TextStyle(fontSize: 12, color: c.text2),
                            ),
                            const SizedBox(height: 8),
                            const McNote(
                              '一键汉化会自动解包 → 补下缺失 Mod → 翻译全部 Mod → 内置中文资源包 → 重打包，'
                              '产物安装后自带汉化，可直接分享给朋友。'
                              '安装与补下走 PCL 多源镜像 + SHA1 校验，中断可从 .part 续传；'
                              '全程不改动原整合包与原 JAR（故无需 .disabled 备份，移除内置包即恢复原状）。',
                            ),
                          ],
                        ),
                      ),
                      if (wide)
                        Positioned(
                          right: 20,
                          top: 14,
                          bottom: 0,
                          width: 310,
                          child: SingleChildScrollView(
                            child: _buildPackSummary(c, compact: true),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}
