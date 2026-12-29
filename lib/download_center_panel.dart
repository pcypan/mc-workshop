/// 「下载中心」子页：Mod / 资源包 / 光影 / 整合包的搜索、版本选择与安装。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/data_source.dart';
import 'core/mod_dependencies.dart';
import 'core/mod_names.dart'
    show kResourceNamesFileName, kResourceNamesOnlineFileName;
import 'core/zh_converter.dart' show toSimplifiedChinese;
import 'core/zh_name_store.dart' show ZhNameStore;
import 'core/modpack_probe.dart';
import 'core/stats/stats.dart';
import 'core/web_launcher.dart';
import 'launcher/center_zh_names.dart';
import 'launcher/download_diagnostics.dart';
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/download_registry.dart' show DownloadSession;
import 'launcher/instance.dart' show gameInstanceResourceDir;
import 'launcher/mcmod_center.dart';
import 'launcher/mod_center.dart';
import 'launcher/net_engine.dart';
import 'ui/download_dependencies_panel.dart';
import 'ui/download_mcmod_panel.dart';
import 'ui/modpack_more_dialog.dart' show showModpackMoreDialog;
import 'ui/download_pause_button.dart';
import 'ui/theme.dart';
import 'ui/wheel_scroll.dart';
import 'ui/widgets.dart';


part 'download_center_search.dart';
part 'download_center_downloads.dart';
part 'download_center_actions_ui.dart';
part 'download_center_versions.dart';
part 'download_center_results.dart';
part 'download_center_rows.dart';

class _FailedItem {
  final CenterFile file;
  final String target;
  final DownloadFailure failure;
  _FailedItem(this.file, this.target, this.failure);
}

/// 内存里的热门榜缓存：切分类 / 切入口 / 页面重建时先复用上次结果，
/// 避免每次点击都重新走一遍网络。筛选条件变化会生成新的缓存 key。
class _BrowseCacheEntry {
  _BrowseCacheEntry({
    required this.items,
    required this.page,
    required this.hasMore,
    required this.status,
    required this.savedAt,
  });

  List<CenterItem> items;
  final int page;
  final bool hasMore;
  final String status;
  final DateTime savedAt;

  bool isFresh(Duration ttl) => DateTime.now().difference(savedAt) < ttl;
}

/// 跨面板实例共享：顶部五个下载入口各挂一个面板，热门结果只拉一次。
/// key 由分类/筛选/数据源组合而成；测试注入的 fetcher 用对象身份隔离。
final Map<String, _BrowseCacheEntry> _browseCache =
    <String, _BrowseCacheEntry>{};
const int _browseCacheMaxEntries = 24;
const Duration _browseCacheTtl = Duration(minutes: 20);

/// 仅供测试预置面板状态，用于在无网络环境渲染「有数据」的所有分支。
/// 生产代码不应传入（默认 null，走正常搜索流程）。
@visibleForTesting
/// 整合包下载完成后的确认弹窗。
///
/// [hasModsFolder] 决定提示与目标：
/// - true：包内自带 mod 文件，问「是否前往整合包汉化」，按钮「去汉化」；
/// - false：只有清单（标准 mrpack），提示「本包不包含 mod 文件夹，
///   需要先安装后才能汉化」，按钮「去安装」（跳整合包页顶部安装卡片）。
/// 返回 true 表示用户确认跳转（按类型去汉化或去安装），false/null 表示稍后再说。
Future<bool?> showGoLocalizeAfterDownloadDialog(
  BuildContext context, {
  required String fileName,
  required String path,
  bool hasModsFolder = true,
}) {
  final selfContained = hasModsFolder;
  return showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: const Text('整合包下载完成'),
      content: Text(
        selfContained
            ? '$fileName 已下载到：\n$path\n\n'
                  '本包自带 mod 文件夹，是否前往「整合包汉化」继续翻译并重打包？'
            : '$fileName 已下载到：\n$path\n\n'
                  '本包不包含 mod 文件夹（仅含依赖清单），'
                  '需要先装出对应版本才能汉化。是否现在打开「安装整合包」窗口？',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(d).pop(false),
          child: const Text('稍后再说'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(d).pop(true),
          child: Text(selfContained ? '去汉化' : '去安装'),
        ),
      ],
    ),
  );
}

class DownloadCenterSeed {
  const DownloadCenterSeed({
    this.results = const [],
    this.files = const [],
    this.selectedIndex,
    this.pickedIndex,
    this.failures = const [],
    this.status = '',
    this.kind,
  });

  final List<CenterItem> results;
  final List<CenterFile> files;
  final int? selectedIndex;
  final int? pickedIndex;
  final List<(CenterFile, String, DownloadFailure)> failures;
  final String status;

  /// 指定初始分类（如 CenterKind.modpack），用于渲染整合包下载按钮。
  final CenterKind? kind;
}

/// 「点进去就有内容」所用的浏览数据源签名。
///
/// 生产走 [searchCenter]（空关键词 = 平台热门榜）；测试可注入固定列表，
/// 避免 widget 测试发真实网络请求。
typedef CenterBrowseFetcher = Future<List<CenterItem>> Function({
  required String query,
  required CenterKind kind,
  required CenterPlatform platform,
  required CenterSort sort,
  required String category,
  required String gameVersion,
  required String loader,
  required int page,
  required int limit,
});

class DownloadCenterPanel extends StatefulWidget {
  const DownloadCenterPanel({
    super.key,
    required this.c,
    required this.mcDir,
    required this.modsDir,
    required this.gameVersion,
    required this.loader,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    this.dataDir,
    this.cfg,
    this.downloadScope = 'resource',
    this.instanceId = '',
    this.gameInstanceDir = '',
    this.gameInstanceIsolated = false,
    this.onOpenModpackCenter,
    this.onModpackDownloaded,
    this.onModpackInstallRequested,
    this.onLocalizeAfterDownload,
    this.seed,
    this.initialKind,
    this.searchHint,
    this.browseOnStart = true,
    this.browseFetcher,
  });

  final McColors c;
  final String mcDir;

  /// 模组页实际扫描的 mods 目录。游戏中心下载 Mod 时必须落到这里，
  /// 否则下载面板显示「已安装」后模组页看不到（见 gameInstanceResourceDir）。
  final String modsDir;
  final String gameVersion;
  final String loader;

  final void Function(String) onLog;
  final void Function(String) onWarn;
  final VoidCallback onInstalled;

  /// 提供时把下载 / 安装记入统计（与旧下载页行为一致）。
  final String? dataDir;

  /// 提供时持久化分类/平台/版本/加载器/排序等视图偏好，重启后保持。
  final AppConfig? cfg;

  /// 下载场景：'game' = 游戏中心（除整合包外，所有资源都装到该实例对应文件夹）；
  /// 'resource' = 其他入口（按系统设置里的资源下载目录保存）。
  final String downloadScope;

  /// 游戏中心当前选中的实例 id，仅用于搜索版本/加载器筛选，不参与目录决策。
  final String instanceId;

  /// 实例的 `versions/<id>` 目录，仅 downloadScope == 'game' 时参与目录决策。
  final String gameInstanceDir;

  /// 该实例当前是否启用版本隔离，决定资源落在版本目录还是游戏根目录。
  final bool gameInstanceIsolated;

  /// 有值时「整合包导入」收成跳转入口，安装统一在整合包中心完成。
  final VoidCallback? onOpenModpackCenter;

  /// 有值时整合包下载完成后弹窗询问是否前往「整合包汉化」（包内自带 mod 时），
  /// 确认后把刚下载的 .mrpack / .zip 路径交给上层预填到汉化页。
  final void Function(String packPath)? onModpackDownloaded;

  /// 包内不含 mods 文件夹（标准清单 mrpack）时，下载完成弹窗询问是否
  /// 就地安装；确认后把包路径交给上层弹出安装窗。
  final void Function(String packPath)? onModpackInstallRequested;

  /// 有值时 Mod 分类的版本面板多出一个「下载并汉化」按钮：
  /// 下载完成后把本地 JAR 路径交给上层，串起「汉化→应用实例→进游戏」链路。
  /// 传 null（默认）时界面不出现该按钮，行为与原来完全一致。
  final void Function(String jarPath)? onLocalizeAfterDownload;

  /// 仅供测试预置状态；生产为 null。
  @visibleForTesting
  final DownloadCenterSeed? seed;

  /// 生产用初始分类：独立入口（资源包/光影/数据包）传入后打开即定位到该类。
  /// null 时默认模组。测试 seed.kind 优先级更高。
  final CenterKind? initialKind;

  /// 外部（如 Mod 健康诊断「去下载」）请求预填的搜索词。
  /// 变化时自动填入搜索框并发起检索；传 null 时不介入。
  final String? searchHint;

  /// 打开面板时自动拉取「热门」列表（PCL 式：点进去就有资源，不必先搜索）。
  /// 离线渲染测试传 false 关掉网络请求。
  final bool browseOnStart;

  /// 仅供测试替换浏览数据源；生产为 null，走 [searchCenter]。
  @visibleForTesting
  final CenterBrowseFetcher? browseFetcher;

  @override
  State<DownloadCenterPanel> createState() => _DownloadCenterPanelState();
}

class _DownloadCenterPanelState extends State<DownloadCenterPanel> {
  final _query = TextEditingController();
  CenterKind _kind = CenterKind.mod;
  CenterPlatform _platform = CenterPlatform.both;

  /// 检索筛选：空串表示跟随当前实例/不筛选。
  String _category = '';
  String? _version;
  String? _loader;
  CenterSort _sort = CenterSort.relevance;

  /// 整合包下载的本地目录（空串表示游戏目录）。
  String _modpackDownloadDir = '';

  bool _busy = false;

  /// 当前列表是否来自「热门浏览」（空关键词）：决定标题、提示文案与「加载更多」。
  bool _browsing = false;

  /// 已加载的热门页码（1-based，0 = 还没拉过）。
  int _browsePage = 0;

  /// 上一页返回满页 → 可能还有下一页，显示「加载更多」。
  bool _hasMore = false;

  /// 「加载更多」进行中（与首屏 _busy 分开，避免整块列表变成加载中）。
  bool _loadingMore = false;

  /// 是否尝试过拉热门榜：决定空态给「重试」还是给「输入关键词」原始引导。
  bool _browseTried = false;

  static const int _browseLimit = 20;

  /// 搜索进行中用户又改了输入：记下来，等这次搜索结束后自动补搜最新词，
  /// 避免"边搜边打"的新关键词被吞掉（用户感知为「打断输入」）。
  bool _queryChangedWhileBusy = false;

  String _status = '';
  List<CenterItem> _results = const [];
  CenterItem? _selected;
  List<CenterFile> _files = const [];
  CenterFile? _picked;

  /// 鼠标悬停的结果行 key，行尾的「下载」按钮只在悬停/选中时显示。
  String? _hoveredKey;

  /// 当前就地展开版本列表的结果行 key。
  String? _expandedKey;

  /// 整合包 mod 数量探测器（带缓存，按版本 id 去重下载）。
  final ModpackProbe _probe = ModpackProbe();

  /// 正在探测 mod 数量的版本 key（用于显示「解析中…」）。
  final Set<String> _probing = {};

  /// 购物车：key = platform:id → 待批量安装的条目。
  /// MC百科是网页资料站（无直下版本），不允许加入购物车。
  final Map<String, CenterItem> _cart = {};

  /// 当前展开项的依赖清单与加载状态（安装前预览前置）。
  ModDependencyResult _deps = const ModDependencyResult();
  bool _depsLoading = false;

  /// 搜索代次：异步补中文名回来时，丢弃已被新搜索替代的旧结果。
  int _searchSeq = 0;

  /// 左侧结果列表的独立滚动控制器（只滚列表，不带动右侧详情与页头）。
  final ScrollController _resultsScroll = ScrollController();

  /// 右侧详情的独立滚动控制器。
  final ScrollController _detailScroll = ScrollController();

  /// 当前显示的列表对应的热门缓存 key，用于中文名回填后回写缓存。
  String? _currentBrowseCacheKey;

  /// 资源项中文名的静态对照表（userdata/resource_names.json，运行期只读）。
  /// 测试传入 seed 时通常无 dataDir，此时为 null，行为与原来一致。
  ZhNameStore? _zhStore;

  /// 资源获取页联网查到的中文名缓存表（userdata/resource_names_online.json）。
  /// 可写：在线结果落盘后下次搜索零请求命中，且不污染静态表。
  ZhNameStore? _onlineStore;

  /// 输入防抖定时器：打字停顿 450ms 后自动搜索，避免每敲一个字都打 API
  /// （借鉴 PCL2-Enhanced 的 450ms 防抖）。回车/按钮搜索会取消它立即执行。
  Timer? _searchDebounce;
  static const _searchDebounceDelay = Duration(milliseconds: 450);
  NetProgress? _progress;
  bool _cancelRequested = false;
  bool _canCancel = false;
  DownloadSession? _activeSession;
  final List<_FailedItem> _failures = [];

  /// 当前是否处于「批量重试失败项」流程（避免与主下载状态混淆）。
  bool _retrying = false;

  static const _kinds = <(String, IconData, CenterKind)>[
    ('模组', Icons.extension_outlined, CenterKind.mod),
    ('资源包', Icons.wallpaper_outlined, CenterKind.resourcepack),
    ('光影', Icons.brightness_7_outlined, CenterKind.shader),
    ('数据包', Icons.data_object_outlined, CenterKind.datapack),
    ('整合包', Icons.inventory_2_outlined, CenterKind.modpack),
  ];

  /// 读取本地包字节用于内容探测；读不到时返回空字节（按「非自带 mod」处理）。
  List<int> _readBytesSafe(String path) {
    try {
      return File(path).readAsBytesSync();
    } catch (_) {
      return const <int>[];
    }
  }

  /// 记一笔下载统计，与旧独立下载页的行为保持一致。
  void _recordStats(String detail, {int mods = 1}) {
    final dir = widget.dataDir;
    if (dir == null || dir.isEmpty) return;
    StatsStore('$dir${Platform.pathSeparator}stats.json').record(
      StatsEntry(
        time: DateTime.now(),
        mods: mods,
        keys: 0,
        translated: 0,
        glossaryHit: 0,
        durationMs: 0,
        source: 'download',
        detail: detail,
      ),
    );
  }

  /// 独立入口按分类显示页面标题，和资源获取栏其他模块保持一致。
  String get _pageTitle => switch (_kind) {
    CenterKind.mod => 'Mod 下载',
    CenterKind.modpack => '整合包下载',
    CenterKind.resourcepack => '资源包下载',
    CenterKind.shader => '光影包下载',
    CenterKind.datapack => '数据包下载',
  };

  /// 结果区标题里的类别名（「热门整合包」而不是「热门 Mod 下载」）。
  String get _kindLabel => switch (_kind) {
    CenterKind.mod => 'Mod',
    CenterKind.modpack => '整合包',
    CenterKind.resourcepack => '资源包',
    CenterKind.shader => '光影包',
    CenterKind.datapack => '数据包',
  };

  /// 结果区标题：热门浏览 vs 关键词搜索。
  String get _listTitle => _browsing ? '热门$_kindLabel' : '搜索结果';

  /// 空关键词浏览时的排序：相关度对空查询没有意义，按下载量给热门榜。
  CenterSort get _browseSort =>
      _sort == CenterSort.relevance ? CenterSort.downloads : _sort;

  @override
  void initState() {
    super.initState();
    final dataDir = widget.cfg?.dataDir ?? widget.dataDir;
    if (dataDir != null && dataDir.isNotEmpty) {
      // 静态表只读：内置 WikiEntries + 离线爬虫数据，运行期不改写。
      _zhStore = ZhNameStore(
        '$dataDir${Platform.pathSeparator}$kResourceNamesFileName',
        readOnly: true,
      );
      // 在线缓存表可写：联网查到的中文名落盘，下次零请求命中。
      _onlineStore = ZhNameStore(
        '$dataDir${Platform.pathSeparator}$kResourceNamesOnlineFileName',
        seedBuiltin: false,
      );
    }
    // 恢复上次的视图偏好（枚举名做合法性校验，防止手改 config.json 崩溃）。
    final prefs = widget.cfg;
    if (prefs != null) {
      if (CenterKind.values.any((k) => k.name == prefs.centerKind)) {
        _kind = CenterKind.values.firstWhere((k) => k.name == prefs.centerKind);
      }
      if (CenterPlatform.values.any((p) => p.name == prefs.centerPlatform)) {
        _platform = CenterPlatform.values.firstWhere(
          (p) => p.name == prefs.centerPlatform,
        );
      }
      if (CenterSort.values.any((s) => s.name == prefs.centerSort)) {
        _sort = CenterSort.values.firstWhere((s) => s.name == prefs.centerSort);
      }
      _category = prefs.centerCategory;
      _version = prefs.centerVersion.isEmpty ? null : prefs.centerVersion;
      _loader = prefs.centerLoader.isEmpty ? null : prefs.centerLoader;
      _modpackDownloadDir = prefs.modpackDownloadRoot();
    }
    // 生产入口：没有 seed 时应用初始分类（显式入口优先于持久化偏好）。
    if (widget.seed == null && widget.initialKind != null) {
      _kind = widget.initialKind!;
      _category = '';
    }
    final s = widget.seed;
    if (s != null) {
      if (s.kind != null) {
        _kind = s.kind!;
        _category = '';
      }
      _results = s.results;
      _files = s.files;
      _status = s.status;
      if (s.selectedIndex != null &&
          s.selectedIndex! >= 0 &&
          s.selectedIndex! < s.results.length) {
        _selected = s.results[s.selectedIndex!];
        _expandedKey = _itemKey(_selected!);
      }
      if (s.pickedIndex != null &&
          s.pickedIndex! >= 0 &&
          s.pickedIndex! < s.files.length) {
        _picked = s.files[s.pickedIndex!];
      }
      _failures.addAll(s.failures.map((x) => _FailedItem(x.$1, x.$2, x.$3)));
      return; // 测试预置状态不再自动拉热门，保持渲染确定性。
    }
    // 生产路径：进页面就有内容（PCL 式）。
    // 外部带搜索词（如健康诊断「去下载」）优先按该词检索，否则拉热门榜。
    final hint = widget.searchHint;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (hint != null && hint.trim().isNotEmpty) {
        if (_query.text != hint) _query.text = hint;
        _search();
        return;
      }
      if (widget.browseOnStart) _browse();
    });
  }

  @override
  void didUpdateWidget(covariant DownloadCenterPanel old) {
    super.didUpdateWidget(old);
    final hint = widget.searchHint;
    if (hint != null && hint.isNotEmpty && hint != old.searchHint) {
      _kind = CenterKind.mod;
      _query.text = hint;
      _searchDebounce?.cancel();
      // 延到帧后搜索，避开 build 期间 setState。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _search();
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _query.dispose();
    _resultsScroll.dispose();
    _detailScroll.dispose();
    super.dispose();
  }

  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final statusLabel = _progress != null
        ? '正在下载 1 项'
        : _busy
        ? '正在获取内容…'
        : '下载中心';
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 页头：标题 / 副标题 + 右侧状态胶囊（效果图 15–17）
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 标题左侧强调色竖条：与 McPageHead / 面板保持统一视觉语汇。
              Container(
                width: 4,
                height: 36,
                margin: const EdgeInsets.only(right: 12, top: 1),
                decoration: BoxDecoration(
                  color: c.grass,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _pageTitle,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      widget.gameVersion.isEmpty
                          ? '查找模组、整合包与游戏内容。挑好版本后即可安装，或直接交给汉化工作区。'
                          : '查找模组、整合包与游戏内容。当前实例 ${widget.gameVersion} ${widget.loader}，挑好版本后即可安装。',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  ],
                ),
              ),
              if (!(_busy && _results.isEmpty)) ...[
                const SizedBox(width: 12),
                Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: c.line2),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    McBusyIcon(
                      busy: _busy || _progress != null,
                      icon: Icons.circle,
                      size: 8,
                      color: _busy || _progress != null ? c.grass : c.muted,
                      strokeWidth: 1.6,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: c.text2,
                      ),
                    ),
                  ],
                ),
              ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          // 分类分段页签
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line2),
            ),
            child: Wrap(
              spacing: 2,
              runSpacing: 2,
              children: [
                for (final (label, icon, kind) in _kinds)
                  _kindTab(
                    c,
                    label,
                    icon,
                    _kind == kind,
                    _busy
                        ? null
                        : () {
                            if (_kind == kind) return;
                            _searchDebounce?.cancel();
                            setState(() {
                              _kind = kind;
                              _category = ''; // 类别 key 随 kind 变化，切换时重置
                              _results = const [];
                              _selected = null;
                              _files = const [];
                              _picked = null;
                              _expandedKey = null;
                              _hoveredKey = null;
                              _browsing = false;
                              _browseTried = false;
                              _browsePage = 0;
                              _hasMore = false;
                              _currentBrowseCacheKey = null;
                              _status = '';
                            });
                            _persistViewPrefs();
                            _resetResultsScroll();
                            if (_query.text.trim().isNotEmpty) {
                              _search();
                            } else {
                              _browse();
                            }
                          },
                  ),
                // 「更多」：爬取的公开整合包链接 + 网盘分享，点击跳浏览器。
                _kindTab(
                  c,
                  '更多',
                  Icons.more_horiz,
                  false,
                  () => showModpackMoreDialog(context),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          // 搜索框 + 来源筛选
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _query,
                  // 搜索进行中也要能继续输入：禁用输入框会丢焦点、吞掉用户
                  // 边搜边打的内容。忙时的新输入由 _queryChangedWhileBusy
                  // 记录并在搜索结束后自动补搜。
                  onChanged: _onQueryChanged,
                  onSubmitted: (_) => _searchNow(),
                  decoration: InputDecoration(
                    hintText: switch (_kind) {
                      CenterKind.mod => '搜 Mod 名称 / 中文名，如 jei、物品管理器（留空看热门）',
                      CenterKind.modpack => '搜整合包名称 / 中文名，如 FTB（留空看热门）',
                      CenterKind.resourcepack => '搜资源包名称 / 中文名（留空看热门）',
                      CenterKind.shader => '搜光影名称 / 中文名（留空看热门）',
                      CenterKind.datapack => '搜数据包名称 / 中文名（留空看热门）',
                    },
                    filled: true,
                    fillColor: c.card,
                    prefixIcon: Icon(Icons.search, size: 18, color: c.muted),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    // 按钮始终占位，忙碌时只把图标切成转圈，避免输入框宽度跳变。
                    suffixIcon: IconButton(
                      icon: McBusyIcon(
                        busy: _busy,
                        icon: Icons.search,
                        size: 18,
                        color: c.text2,
                      ),
                      tooltip: '搜索（输入后停 0.45 秒自动搜）',
                      onPressed: _busy ? null : _searchNow,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: c.line2),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: c.line2),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 180,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.line2),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButtonFormField<CenterPlatform>(
                    initialValue: _platform,
                    isDense: true,
                    isExpanded: true,
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      filled: false,
                      prefixIcon: Icon(
                        Icons.filter_alt_outlined,
                        size: 15,
                        color: c.text2,
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 24,
                        minHeight: 24,
                      ),
                      contentPadding: const EdgeInsets.symmetric(vertical: 11),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: CenterPlatform.both,
                        child: Text('双平台', style: TextStyle(fontSize: 12)),
                      ),
                      DropdownMenuItem(
                        value: CenterPlatform.modrinth,
                        child: Text('Modrinth', style: TextStyle(fontSize: 12)),
                      ),
                      DropdownMenuItem(
                        value: CenterPlatform.curseforge,
                        child: Text(
                          'CurseForge',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      DropdownMenuItem(
                        value: CenterPlatform.mcmod,
                        child: Text('MC百科(中文)', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                    onChanged: _busy
                        ? null
                        : (v) => _onFilterChanged(
                            () => _platform = v ?? CenterPlatform.both,
                          ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              '目标：${_effectiveVersion.isEmpty ? '不限版本' : _effectiveVersion} $_effectiveLoader',
              style: TextStyle(fontSize: 10.5, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(height: 6),
          if (_platform == CenterPlatform.mcmod)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 14, color: c.text2),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'MC百科仅支持关键词检索，类别/版本/加载器/排序不适用；下载需通过网页验证码。',
                      style: TextStyle(fontSize: 11, color: c.text2),
                    ),
                  ),
                ],
              ),
            ),
          // 检索分类筛选：资源类别 / 游戏版本 / 加载器 / 排序。
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 128,
                child: DropdownButtonFormField<String>(
                  initialValue: _category,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '类别',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('全部类别', style: TextStyle(fontSize: 12)),
                    ),
                    for (final cat in centerCategories(_kind))
                      DropdownMenuItem(
                        value: cat.key,
                        child: Text(
                          cat.label,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => _onFilterChanged(() => _category = v ?? ''),
                ),
              ),
              SizedBox(
                width: 120,
                child: DropdownButtonFormField<String>(
                  initialValue: _version,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '版本',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: null,
                      child: Text(
                        '跟随实例 ${widget.gameVersion}',
                        style: const TextStyle(fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    for (final v in kCenterVersions)
                      DropdownMenuItem(
                        value: v,
                        child: Text(v, style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => _onFilterChanged(() => _version = v),
                ),
              ),
              SizedBox(
                width: 116,
                child: DropdownButtonFormField<String>(
                  initialValue: _loader,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '加载器',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: null,
                      child: Text(
                        widget.loader.isEmpty ? '跟随实例' : '跟随 ${widget.loader}',
                        style: const TextStyle(fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const DropdownMenuItem(
                      value: '',
                      child: Text('不限', style: TextStyle(fontSize: 12)),
                    ),
                    for (final l in kCenterLoaders)
                      DropdownMenuItem(
                        value: l,
                        child: Text(
                          l[0].toUpperCase() + l.substring(1),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => _onFilterChanged(() => _loader = v),
                ),
              ),
              SizedBox(
                width: 116,
                child: DropdownButtonFormField<CenterSort>(
                  initialValue: _sort,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: '排序',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: CenterSort.relevance,
                      child: Text('相关度', style: TextStyle(fontSize: 12)),
                    ),
                    DropdownMenuItem(
                      value: CenterSort.downloads,
                      child: Text('下载量', style: TextStyle(fontSize: 12)),
                    ),
                    DropdownMenuItem(
                      value: CenterSort.updated,
                      child: Text('最近更新', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => _onFilterChanged(
                          () => _sort = v ?? CenterSort.relevance,
                        ),
                ),
              ),
              if (_category.isNotEmpty ||
                  _version != null ||
                  _loader != null ||
                  _sort != CenterSort.relevance)
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _onFilterChanged(_resetFilterValues),
                  icon: const Icon(Icons.restart_alt, size: 14),
                  label: const Text('重置筛选', style: TextStyle(fontSize: 11)),
                ),
            ],
          ),
          // 首屏加载时由下方骨架屏展示进度，不再叠加旧式状态条。
          if (_status.isNotEmpty && !(_busy && _results.isEmpty)) ...[
            const SizedBox(height: 10),
            // 状态反馈带语义底色，贴近 PCL2 的提示块视觉（而非裸文字）。
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: _statusColor(c).withValues(alpha: 0.09),
                border: Border.all(
                  color: _statusColor(c).withValues(alpha: 0.35),
                ),
                borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(_statusIcon, size: 15, color: _statusColor(c)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _status,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _statusColor(c),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_progress != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(Icons.downloading_outlined, size: 14, color: c.grass),
                const SizedBox(width: 6),
                Expanded(
                  child: LinearProgressIndicator(
                    value: _progress!.ratio,
                    color: c.grass,
                    backgroundColor: c.line,
                  ),
                ),
              ],
            ),
          ],
          if (_failures.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
                border: Border.all(color: c.red.withValues(alpha: 0.4)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.error_outline, size: 15, color: c.red),
                      const SizedBox(width: 6),
                      Text(
                        _retrying
                            ? '失败项 ${_failures.length} · 重试中…'
                            : '失败项 ${_failures.length}',
                        style: TextStyle(fontSize: 12, color: c.red),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _busy ? null : _retryFailures,
                        icon: const Icon(Icons.replay_outlined, size: 15),
                        label: const Text('仅重试失败项'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  // 失败项很多时自身滚动，避免把固定页头撑出窗口。
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 150),
                    child: SingleChildScrollView(
                      primary: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final f in _failures) ...[
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  _failureIcon(f.failure.kind),
                                  size: 14,
                                  color: c.red,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    f.file.name,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: c.text,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '原因：${f.failure.reason}',
                              style: TextStyle(fontSize: 10.5, color: c.red),
                            ),
                            Text(
                              '建议：${f.failure.suggestion}',
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                            ),
                            if (f.failure.raw.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                '原始：${f.failure.raw}',
                                style: TextStyle(fontSize: 10, color: c.muted),
                              ),
                            ],
                            const SizedBox(height: 8),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          // 结果区占满剩余高度：左侧列表单独带滚轮，页头/筛选与右侧详情保持不动。
          Expanded(child: _resultArea(c)),
          // 购物车固定贴底，避免被列表滚动带走。
          if (_cart.isNotEmpty) ...[const SizedBox(height: 12), _cartBar(c)],
        ],
      ),
    );
  }
}

