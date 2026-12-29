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

part 'modpack_selection.dart';
part 'modpack_deps.dart';
part 'modpack_pipeline.dart';
part 'modpack_share.dart';
part 'modpack_cards.dart';
part 'modpack_panels.dart';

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

  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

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
