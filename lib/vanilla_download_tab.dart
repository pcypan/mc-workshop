/// 「原版游戏」下载模块：PCL 下载栏风格的版本清单与一键安装。
///
/// 底层复用 [fetchVersionManifest] + [installVanilla]（BMCLAPI 镜像优先），
/// 本模块只负责版本分组展示、目标目录选择、进度与取消。
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'launcher/downloader.dart';
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/download_registry.dart' show DownloadSession;
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/loader_missing_check.dart';
import 'launcher/loader_version_resolver.dart';
import 'launcher/vanilla_versions.dart';
import 'ui/download_pause_button.dart';
import 'ui/theme.dart';


part 'vanilla_download_data.dart';
part 'vanilla_download_install.dart';
part 'vanilla_download_ui_groups.dart';
part 'vanilla_download_ui_versions.dart';
part 'vanilla_download_ui_install_card.dart';
part 'vanilla_download_actions.dart';
part 'vanilla_download_dialog.dart';
part 'vanilla_download_loader_dialog.dart';

class VanillaDownloadTab extends StatefulWidget {
  const VanillaDownloadTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    this.onLoaderInstalled,
    this.onVersionInstalled,
    this.autoLoad = true,
    this.versionFetcher,
    this.loaderVersionsFetcher,
    this.probeLoaders = true,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 安装完成后通知启动器刷新实例列表。
  final VoidCallback onInstalled;

  /// 加载器安装成功后回调新版本 id；宿主切到该版本，
  /// 避免实例仍停原版、启动反复提示缺加载器。
  final ValueChanged<String>? onLoaderInstalled;

  /// 装好一个版本（原版 / 加载器 / OptiFine）后回调（安装目录, 版本 id）：
  /// 宿主把它登记进版本管理，装完就能在左侧列表直接看到并启动。
  /// OptiFine 的版本名由安装器决定，id 传空由宿主按最新目录兜底。
  final void Function(String dir, String versionId)? onVersionInstalled;

  /// 进入页面就自动拉版本清单（PCL 式：点进去就有可装版本可选）。
  /// 离线渲染的 widget 测试传 false，避免发网络请求。
  final bool autoLoad;

  /// 版本清单取数入口，测试可注入；为空走真实 Mojang / BMCLAPI。
  @visibleForTesting
  final Future<List<RemoteVersion>> Function(DownloadSource source)?
  versionFetcher;

  /// 加载器候选版本取数入口，测试可注入；为空走真实 Fabric/Forge/NeoForge 元数据。
  @visibleForTesting
  final Future<List<String>> Function(ModLoaderKind kind, String mcVersion)?
  loaderVersionsFetcher;

  /// 进入加载器页时是否自动解析 Forge/NeoForge 推荐版本。
  /// 离线 widget 测试传 false，免得跑联网。
  final bool probeLoaders;

  @override
  State<VanillaDownloadTab> createState() => _VanillaDownloadTabState();
}

class _VanillaDownloadTabState extends State<VanillaDownloadTab> {
  late LauncherStore _store;
  bool _useMirror = true;
  bool _loading = false;
  bool _busy = false;
  DownloadSession? _activeSession;
  bool _cancelRequested = false;
  String _status = '';

  /// 自动取清单失败的原因；空态据此显示错误与「重试」。
  String _loadError = '';
  List<RemoteVersion> _versions = const [];
  DownloadTaskProgress? _progress;

  bool _loaderBusy = false;

  /// 阶段 B：非空表示正在给这个版本挑加载器（PCL 的「安装加载器」页）。
  RemoteVersion? _picked;

  /// 阶段 B 里选中的加载器与版本（版本空 = 自动选最新）。
  ModLoaderKind? _loaderKind;
  String _loaderVersion = '';

  /// 单页安装卡里选中的 OptiFine（与 _loaderKind 互斥）。
  bool _optifineSelected = false;

  /// 已经发起过推荐版本探测的 MC 版本，避免重复联网。
  String _probedId = '';

  /// Forge/NeoForge 推荐版本解析结果：null = 还没解析，'…' = 解析中，
  /// 空串 = 没查到，其它 = 推荐版本号（直接显示在行尾，PCL 同款）。
  final Map<ModLoaderKind, String> _loaderHints = {};

  @override
  void dispose() {
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _store = LauncherStore.load(widget.cfg.dataDir);
    _useMirror = _store.downloadMirror != 'official';
    // 先吃上次缓存的清单：列表、最新版本、四个分组立刻就是完整的，
    // 不用每次进来都先看一遍「正在获取」。之后再静默刷新一次。
    _versions = _readManifestCache();
    if (_versions.isNotEmpty) {
      _status = '已加载 ${_versions.length} 个版本（本地缓存）';
      _picked = latestReleaseAndSnapshot(_versions).$1 ?? _versions.first;
      if (widget.probeLoaders) {
        _probedId = _picked!.id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _probeLoaderHints(_picked!);
        });
      }
    }
    // PCL 式体验：点进「原版游戏」就能看到版本列表，不用先点按钮。
    if (widget.autoLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_loading) _loadVersions(silent: true);
      });
    }
  }

  /// 原版安装位置（游戏根）：本页选过的目录优先；否则用软件安装目录。
  /// 安装目录取不到才退回数据目录。
  /// 原版安装目标 = PCL 式游戏根 `<安装目录>/.minecraft`，版本落在其下
  /// `versions/`。整合包也装在这个 `.minecraft/versions` 里，共用同一个
  /// 游戏根，按 PCL 的 `versions/<实例名>` 口径隔离。
  String get _mcDir {
    final saved = _store.vanillaInstallDir.trim();
    if (saved.isNotEmpty) return saved;
    final root = AppConfig.defaultMinecraftRoot();
    if (root.isNotEmpty) return root;
    return '${widget.cfg.dataDir}${Platform.pathSeparator}.minecraft';
  }

  DownloadSource get _source => DownloadSource(useMirror: _useMirror);

  /// 版本清单磁盘缓存：进页面先把上次的列表铺出来（PCL 同款「固定 UI」），
  /// 网络刷新在后台进行，不再让用户对着空白等十几秒。
  String get _manifestCachePath =>
      '${widget.cfg.dataDir}'
      '${Platform.pathSeparator}vanilla_manifest_cache.json';
  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final picked = _picked;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _pageHeader(c),
          if (_progress != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _progress!.ratio,
                  minHeight: 4,
                ),
              ),
            ),
          const SizedBox(height: 14),
          if (_versions.isEmpty && _loadError.isNotEmpty)
            _errorPanel(c)
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 1040;
                if (!wide) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _versionGroups(c, crossAxisCount: 1),
                      const SizedBox(height: 12),
                      _installCard(c, picked),
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 7,
                      child: _versionGroups(c, crossAxisCount: 2),
                    ),
                    const SizedBox(width: 14),
                    Expanded(flex: 5, child: _installCard(c, picked)),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

}
