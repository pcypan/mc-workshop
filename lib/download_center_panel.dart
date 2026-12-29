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

/// 一条失败记录：保留重试所需的文件信息与目标目录，以及归类后的原因。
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

  /// 切换分类/新结果出来后把结果区滚回顶部，避免沿用上一批结果的滚动位置。
  void _resetResultsScroll() {
    if (!_resultsScroll.hasClients) return;
    _resultsScroll.jumpTo(0);
  }

  /// 切换选中的资源时右侧详情回到顶部，避免沿用上一条的滚动位置。
  void _resetDetailScroll() {
    if (!_detailScroll.hasClients) return;
    _detailScroll.jumpTo(0);
  }

  /// 实际参与搜索的版本：用户手动选的优先，否则跟随当前实例。
  String get _effectiveVersion =>
      (_version == null || _version!.isEmpty) ? widget.gameVersion : _version!;

  /// 实际参与搜索的加载器：用户手动选的优先，否则跟随当前实例；
  /// 资源包/光影/整合包默认不带加载器（这些类别本身不按加载器分发）。
  String get _effectiveLoader {
    if (_loader != null) return _loader!; // 用户显式选了（含空串=不筛选）
    return _kind == CenterKind.mod ? widget.loader : '';
  }

  /// 当前分类对应的标准资源子目录名。
  String get _subFolder => switch (_kind) {
    CenterKind.mod => AppConfig.modFolder,
    CenterKind.resourcepack => AppConfig.resourcePackFolder,
    CenterKind.shader => AppConfig.shaderFolder,
    CenterKind.datapack => AppConfig.dataPackFolder,
    CenterKind.modpack => AppConfig.modFolder,
  };

  /// 整合包下载目录：面板内指定 > 设置页/默认安装路径 > 游戏目录（无配置兜底）。
  String get _effectiveModpackDir {
    final custom = _modpackDownloadDir.trim();
    if (custom.isNotEmpty) return custom;
    final root = widget.cfg?.modpackDownloadRoot() ?? '';
    if (root.isNotEmpty) return root;
    return widget.mcDir;
  }

  /// 非整合包资源的下载目标目录（两套逻辑只在这里分流）。
  ///
  /// 游戏中心：mod / 资源包 / 光影 / 数据包一律落到该实例对应文件夹，
  /// 完全不读 gameCenterDownloadDir（老配置常被误填成 downloads）。
  /// 其他入口：按系统设置的资源下载目录保存。
  String get _effectiveTargetDir {
    final cfg = widget.cfg;
    final scopeIsGame = widget.downloadScope == 'game';
    if (scopeIsGame) {
      return gameInstanceResourceDir(
        mcDir: widget.mcDir,
        instanceDir: widget.gameInstanceDir,
        isolated: widget.gameInstanceIsolated,
        subFolder: _subFolder,
        modsDir: widget.modsDir,
      );
    }
    final custom = (cfg?.resourceDownloadDir ?? '').trim();
    if (custom.isNotEmpty) {
      return '$custom${Platform.pathSeparator}$_subFolder';
    }
    final root = cfg?.resourceDownloadRoot() ?? '';
    if (root.isEmpty) {
      // 无配置（测试/独立入口）时保留旧行为，避免目标目录为空。
      return widget.mcDir.isEmpty
          ? ''
          : '$widget.mcDir${Platform.pathSeparator}$_subFolder';
    }
    return '$root${Platform.pathSeparator}$_subFolder';
  }

  /// 目标目录为空时的场景化提示。
  String get _emptyTargetHint => widget.downloadScope == 'game'
      ? '请先在游戏设置里指定游戏目录'
      : '请先在设置页「下载与默认路径」里指定资源下载目录';

  void _resetFilterValues() {
    _category = '';
    _version = null;
    _loader = null;
    _sort = CenterSort.relevance;
  }

  /// 筛选条件变更：立即应用新值；已有关键词时立即重搜，避免"改了筛选却没反应"。
  /// 筛选是明确操作，不跟输入防抖，保持即时反馈。
  void _onFilterChanged(void Function() apply) {
    _searchDebounce?.cancel();
    setState(apply);
    _persistViewPrefs();
    if (_busy) return;
    // 没有关键词时改筛选也要立刻反映到列表（热门榜同样按类别/版本/排序过滤）。
    if (_query.text.trim().isNotEmpty) {
      _search();
    } else {
      _browse();
    }
  }

  /// 视图偏好写入配置：调用方传了 cfg 才持久化，测试/无配置场景零影响。
  void _persistViewPrefs() {
    final prefs = widget.cfg;
    if (prefs == null) return;
    prefs
      ..centerKind = _kind.name
      ..centerPlatform = _platform.name
      ..centerCategory = _category
      ..centerVersion = _version ?? ''
      ..centerLoader = _loader ?? ''
      ..centerSort = _sort.name
      // 输入框里仍是默认目录时存空串，保持「留空 = 跟随安装目录」。
      ..modpackDownloadDir =
          AppConfig.samePath(
            _modpackDownloadDir.trim(),
            AppConfig.modpackDownloadDefault(),
          )
          ? ''
          : _modpackDownloadDir;
    prefs.saveConfig();
  }

  /// 输入框每次变化：取消上一次调度，停顿 450ms 后再搜。
  /// 空关键词不调度（避免清空输入时弹「先输入关键词」）。
  /// 忙时不打断当前搜索，但记下"有新输入"——当前搜索结束后会自动补搜最新词，
  /// 绝不让用户边搜边打的内容被吞掉。
  void _onQueryChanged(String value) {
    _searchDebounce?.cancel();
    if (value.trim().isEmpty) {
      // 清空关键字 = 回到热门榜（搜索框空了还留着旧结果会让人以为卡住）。
      if (_busy) return;
      _searchDebounce = Timer(_searchDebounceDelay, () {
        if (mounted && !_busy) _browse();
      });
      return;
    }
    if (_busy) {
      _queryChangedWhileBusy = true;
      return;
    }
    _searchDebounce = Timer(_searchDebounceDelay, () {
      if (!mounted || _busy) {
        if (mounted && _busy) _queryChangedWhileBusy = true;
        return;
      }
      _search();
    });
  }

  /// 立即搜索（回车 / 点搜索按钮）：取消待执行的防抖，避免连搜两次。
  /// 忙时不并发发起（会与进行中的搜索竞争 seq），改为标记结束后补搜最新词。
  void _searchNow() {
    _searchDebounce?.cancel();
    if (_busy) {
      _queryChangedWhileBusy = true;
      return;
    }
    _search();
  }

  Future<void> _search() async {
    final seq = ++_searchSeq;
    _queryChangedWhileBusy = false;
    final q = _query.text.trim();
    if (q.isEmpty) {
      widget.onWarn('先输入要搜索的关键词');
      return;
    }
    _currentBrowseCacheKey = null;
    setState(() {
      _busy = true;
      _browsing = false;
      _hasMore = false;
      _status = '搜索 $q…';
      _results = const [];
      _selected = null;
      _files = const [];
      _picked = null;
      _expandedKey = null;
      _hoveredKey = null;
    });
    try {
      late final List<CenterItem> r;
      // 繁体输入先归一为简体（PCL 同样处理），让 MC百科与海外平台都能命中。
      final normalizedQuery = toSimplifiedChinese(q);
      var searchQuery = normalizedQuery;
      var zhNote = '';
      if (_platform == CenterPlatform.mcmod) {
        // MC百科只支持关键词检索；类别/版本/加载器/排序筛选对它不生效。
        r = await searchMcmod(normalizedQuery, kind: _kind, limit: 30);
      } else {
        List<CenterItem> zhItems = const [];
        if (needsChineseResolution(q)) {
          // 中文检索：先用 MC百科把中文名解析成英文资源名，再搜海外平台。
          final resolved = await resolveChineseQuery(
            normalizedQuery,
            kind: _kind,
            limit: 8,
            store: _zhStore,
            cacheStore: _onlineStore,
          );
          zhItems = resolved.items;
          if (resolved.english.isNotEmpty) searchQuery = resolved.english;
          zhNote = resolved.notice.isNotEmpty
              ? '⚠ ${resolved.notice}'
              : resolved.fromLocal
              ? '本地译名库「$q」→ 英文关键词「${resolved.english}」'
              : resolved.english.isEmpty
              ? (zhItems.isEmpty
                    ? '中文检索「$q」解析失败，已用原词搜索'
                    : '中文检索「$q」未找到对应英文名，已列出 MC百科结果')
              : '中文检索「$q」→ 英文关键词「${resolved.english}」';
        }
        final base = await searchCenter(
          searchQuery,
          kind: _kind,
          gameVersion: _effectiveVersion,
          loader: _effectiveLoader,
          platform: _platform,
          category: _category,
          sort: _sort,
        );
        // 可直下结果（Modrinth/CurseForge）永远排前面，MC百科网页资料沉到末尾。
        // 之前把 MC百科结果排首位，用户点开只有网页面板看不到版本列表，
        // 误以为「下载 bug 没修好」——排序修正后第一条就是能展开版本的结果。
        r = assembleSearchResults(
          base,
          _platform == CenterPlatform.both ? zhItems : const <CenterItem>[],
          _platform,
        );
      }
      if (!mounted) return;
      setState(() {
        _results = r;
        _status = r.isEmpty
            ? '没有找到匹配结果，换个关键词或平台试试'
            : _platform == CenterPlatform.mcmod
            ? '找到 ${r.length} 个 MC百科中文结果（点行尾网页查看）'
            : zhNote.isEmpty
            ? '找到 ${r.length} 个结果'
            : '$zhNote · 找到 ${r.length} 个结果';
      });
      // 异步补中文名对照，不阻塞结果展示。
      _enrichZhNames(r, seq);
    } catch (e) {
      if (!mounted) return;
      // 解析失效与「无结果」区分开：给出可操作的切换来源提示，
      // 而不是让用户对着空白列表猜发生了什么。
      final msg = e is DataSourceParseException ? e.uiMessage : '搜索失败：$e';
      setState(() => _status = msg);
      widget.onWarn(msg);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        // 搜索期间用户又输入了新词：立刻安排补搜（短防抖避免高频抖动），
        // 保证"边搜边打"的最终关键词一定会翻到结果。
        if (_queryChangedWhileBusy && _query.text.trim().isNotEmpty) {
          _queryChangedWhileBusy = false;
          _searchDebounce?.cancel();
          _searchDebounce = Timer(_searchDebounceDelay, () {
            if (mounted && !_busy && _query.text.trim().isNotEmpty) {
              _search();
            }
          });
        }
      }
    }
  }

  /// 热门榜缓存 key：同一分类/筛选条件下共享上次结果。
  String _browseCacheKey() {
    final f = widget.browseFetcher;
    return [
      f == null ? 'default' : 'fetcher:${identityHashCode(f)}',
      _kind.name,
      _platform.name,
      _browseSort.name,
      _category,
      _effectiveVersion,
      _effectiveLoader,
    ].join('\u0001');
  }

  void _trimBrowseCache() {
    while (_browseCache.length > _browseCacheMaxEntries) {
      _browseCache.remove(_browseCache.keys.first);
    }
  }

  /// 拉取「热门」列表（空关键词浏览）。[append] 为 true 时追加下一页。
  ///
  /// PCL 的资源下载页打开即列出热门资源，不必先输关键词再搜；本方法就是
  /// 这一行为：空 query + 按下载量排序 + 分页。筛选条件（类别 / 版本 /
  /// 加载器 / 排序）照常生效，切分类时优先复用内存缓存，缓存过期或手动
  /// 刷新才重新请求。
  Future<void> _browse({bool append = false, bool force = false}) async {
    // MC百科只有关键词检索，没有热门榜。
    if (_platform == CenterPlatform.mcmod) {
      if (append || _busy) return;
      _currentBrowseCacheKey = null;
      setState(() {
        _browsing = false;
        _results = const [];
        _hasMore = false;
        _browsePage = 0;
        _status = '';
      });
      return;
    }
    final cacheKey = _browseCacheKey();
    if (!append && !force) {
      final cached = _browseCache[cacheKey];
      if (cached != null && cached.isFresh(_browseCacheTtl)) {
        ++_searchSeq;
        _queryChangedWhileBusy = false;
        _currentBrowseCacheKey = cacheKey;
        setState(() {
          _busy = false;
          _loadingMore = false;
          _browsing = true;
          _browseTried = true;
          _browsePage = cached.page;
          _hasMore = cached.hasMore;
          _results = List<CenterItem>.of(cached.items);
          _selected = null;
          _files = const [];
          _picked = null;
          _expandedKey = null;
          _hoveredKey = null;
          _status = cached.status;
        });
        _resetResultsScroll();
        return;
      }
    }
    final seq = ++_searchSeq;
    final nextPage = append ? _browsePage + 1 : 1;
    if (append) {
      setState(() => _loadingMore = true);
    } else {
      _queryChangedWhileBusy = false;
      _currentBrowseCacheKey = cacheKey;
      setState(() {
        _busy = true;
        _loadingMore = false;
        _browsing = true;
        _browseTried = true;
        _browsePage = 0;
        _hasMore = false;
        _status = '正在加载热门$_kindLabel…';
        _results = const [];
        _selected = null;
        _files = const [];
        _picked = null;
        _expandedKey = null;
        _hoveredKey = null;
      });
    }
    try {
      final r = await _fetchBrowse(nextPage);
      if (!mounted || seq != _searchSeq) return;
      final nextResults = append ? [..._results, ...r] : r;
      final nextHasMore = r.length >= _browseLimit;
      final nextStatus = r.isEmpty
          ? (append ? '没有更多了' : '暂时没取到热门$_kindLabel，可直接搜索关键词，或点下方「重试」')
          : '';
      _currentBrowseCacheKey = cacheKey;
      setState(() {
        _browsePage = nextPage;
        _hasMore = nextHasMore;
        _results = nextResults;
        _status = nextStatus;
      });
      if (!append) _resetResultsScroll();
      // 成功结果（包括追加页）写回内存缓存，切换分类再回来时直接展示。
      _browseCache[cacheKey] = _BrowseCacheEntry(
        items: List<CenterItem>.of(nextResults),
        page: nextPage,
        hasMore: nextHasMore,
        status: nextStatus,
        savedAt: DateTime.now(),
      );
      _trimBrowseCache();
      if (r.isNotEmpty) _enrichZhNames(_results, seq, cacheKey: cacheKey);
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      final msg = e is DataSourceParseException
          ? e.uiMessage
          : '加载热门$_kindLabel失败：$e';
      setState(() {
        _browsing = !append;
        _status = msg;
      });
      if (!append) widget.onWarn(msg);
    } finally {
      if (mounted && seq == _searchSeq) {
        setState(() {
          _busy = false;
          _loadingMore = false;
        });
      }
    }
  }

  /// 浏览数据源：生产走 [searchCenter]（空关键词），测试可注入。
  Future<List<CenterItem>> _fetchBrowse(int page) {
    final f = widget.browseFetcher;
    if (f != null) {
      return f(
        query: '',
        kind: _kind,
        platform: _platform,
        sort: _browseSort,
        category: _category,
        gameVersion: _effectiveVersion,
        loader: _effectiveLoader,
        page: page,
        limit: _browseLimit,
      );
    }
    return searchCenter(
      '',
      kind: _kind,
      gameVersion: _effectiveVersion,
      loader: _effectiveLoader,
      platform: _platform,
      category: _category,
      sort: _browseSort,
      limit: _browseLimit,
      page: page,
    );
  }

  /// 用 MC百科中文检索给英文资源名补中文对照；失败/过期搜索静默跳过。
  Future<void> _enrichZhNames(
    List<CenterItem> items,
    int seq, {
    String? cacheKey,
  }) async {
    if (items.isEmpty || _platform == CenterPlatform.mcmod) return;
    final names = await lookupMcmodZhNames(
      items,
      store: _zhStore,
      cacheStore: _onlineStore,
    );
    if (names.isEmpty) return;
    final resolved = items.map((it) {
      final zh = names['${it.platform}:${it.id}'];
      return zh == null ? it : it.copyWith(zhName: zh);
    }).toList();
    // 先把中文名回写缓存，即使页面已切走，切回来也能直接看到中文名。
    final key = cacheKey ?? (_browsing ? _currentBrowseCacheKey : null);
    final entry = key == null ? null : _browseCache[key];
    if (entry != null) entry.items = List<CenterItem>.of(resolved);
    if (!mounted || seq != _searchSeq) return;
    setState(() {
      _results = resolved;
    });
  }

  /// 用系统默认浏览器打开网页。
  ///
  /// 统一走 core/web_launcher：Windows 上 `explorer <url>` 遇到查询串时
  /// 可能误判为本地路径弹出文件夹，`cmd /c start "" <url>` 才是可靠写法。
  static Future<void> openInBrowser(String url) => openWebUrl(url);

  Future<void> _select(CenterItem item) async {
    setState(() {
      _selected = item;
      _files = const [];
      _picked = null;
    });
    _resetDetailScroll();
    if (item.platform == 'mcmod') {
      // MC百科是资料站，拉不到可直下的版本列表。这里只展开说明面板，
      // 由面板里的「打开 MC百科下载」按钮跳转，避免点下载就意外打开网页。
      setState(() => _status = 'MC百科资源需在网页下载，展开后点下方按钮打开');
      return;
    }
    setState(() {
      _busy = true;
      _status = '获取 ${item.title} 的版本列表…';
      _deps = const ModDependencyResult();
      _depsLoading = item.platform != 'mcmod';
    });
    // 依赖查询与版本列表并行，且不阻塞版本列表：失败只影响依赖区。
    if (item.platform != 'mcmod') {
      fetchModDependencies(item)
          .then((d) {
            if (!mounted || _selected?.id != item.id) return;
            setState(() {
              _deps = d;
              _depsLoading = false;
            });
          })
          .catchError((_) {
            if (!mounted) return;
            setState(() => _depsLoading = false);
          });
    } else {
      _depsLoading = false;
    }
    try {
      final files = await fetchCenterFiles(item);
      if (!mounted) return;
      final picked = pickCenterFile(
        files,
        gameVersion: _effectiveVersion,
        loader: _effectiveLoader,
      );
      setState(() {
        _files = files;
        _picked = picked;
        _status = files.isEmpty
            ? '没有可用版本'
            : '已选 ${picked?.version ?? ''}（${picked?.releaseType ?? ''}）'
                  '${_compatible(picked) ? '' : ' · ⚠ 未匹配当前版本/加载器，请确认兼容性'}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '版本列表获取失败：$e');
      widget.onWarn('版本列表获取失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _itemKey(CenterItem item) => '${item.platform}:${item.id}';

  /// 下载量/关注数格式化：>=1万显示 x.x万，>=1亿显示 x.x亿。
  static String formatCount(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(1)}亿';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }

  /// 结果行的关键信息：游戏类别(科技/魔法/冒险) + MC版本 + 加载器 + 下载量。
  /// 全部来自搜索 API，零额外网络请求。
  static String metaLine(CenterItem item) {
    final parts = <String>[];
    // 游戏类别放最前：用户搜整合包时最关心的「类型」。
    if (item.gameCategories.isNotEmpty) {
      parts.add('【${item.gameCategories.take(3).join('/')}】');
    }
    final vers = item.gameVersions;
    if (vers.isNotEmpty) {
      // 版本按从新到旧截取 3 个展示（API 一般已按时间排，取前几个）。
      final shown = vers.take(3).join('/');
      parts.add('MC $shown${vers.length > 3 ? '…' : ''}');
    }
    if (item.loaders.isNotEmpty) {
      parts.add(
        item.loaders
            .map((l) => l.isEmpty ? '' : l[0].toUpperCase() + l.substring(1))
            .join('/'),
      );
    }
    if (item.downloads > 0) parts.add('${formatCount(item.downloads)}次下载');
    if (item.follows > 0) parts.add('${formatCount(item.follows)}关注');
    return parts.join(' · ');
  }

  /// 整合包：异步探测该版本的 mod 数量（下载 mrpack 解析索引，带缓存）。
  void _probeModCount(CenterFile f) {
    if (_kind != CenterKind.modpack) return;
    final key = '${_selected?.platform}:${f.name}';
    if (_probe.has(key)) return;
    if (_probing.contains(key)) return;
    _probing.add(key);
    _probe.probe(key, f.url).then((_) {
      if (!mounted) return;
      setState(() => _probing.remove(key));
    });
  }

  /// 结果行上的「下载」按钮：再次点击收起，首次点击拉取并展开版本列表。
  Future<void> _toggleExpand(CenterItem item) async {
    final key = _itemKey(item);
    if (_expandedKey == key) {
      setState(() {
        _expandedKey = null;
        _selected = null;
        _files = const [];
        _picked = null;
        _status = '';
      });
      return;
    }
    // 关键：先同步展开面板并标记忙碌，再异步拉版本。
    // 之前是 await 网络请求后才展开，国内访问 Modrinth/CurseForge 卡住时
    // 用户会看到"点下载没反应"；现在面板立即出现并显示加载转圈。
    setState(() {
      _selected = item;
      _expandedKey = key;
      _files = const [];
      _picked = null;
      _status = '获取 ${item.title} 的版本列表…';
      if (item.platform != 'mcmod') _busy = true;
    });
    await _select(item);
  }

  Future<void> _download({bool localize = false}) async {
    final f = _picked;
    if (f == null) return;
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    // 目标目录（尤其 mods/）可能还没创建，自动建好再下载，避免按钮看似失效。
    if (!Directory(target).existsSync()) {
      try {
        Directory(target).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建下载目录：$target · $e');
        return;
      }
    }
    setState(() {
      _busy = true;
      _cancelRequested = false;
      _canCancel = true;
      _status = '下载 ${f.name}…';
    });
    try {
      final out = await downloadCenterFile(
        f,
        target,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        cancel: () => _cancelRequested,
        manager: DownloadManager.instance,
        onSessionReady: (s) {
          if (mounted) setState(() => _activeSession = s);
        },
      );
      if (!mounted) return;
      widget.onLog('已下载：${File(out).lengthSync()} 字节 → $out');
      _recordStats(f.name);
      // 同名文件此前失败过，现在成功就清掉对应失败记录。
      setState(() {
        _status = '已安装：${f.name}';
        _failures.removeWhere(
          (x) => x.file.name == f.name && x.target == target,
        );
      });
      widget.onInstalled();
      // 「下载并汉化」：把落盘的 JAR 交给上层，串起汉化→应用实例→进游戏链路。
      if (localize && widget.onLocalizeAfterDownload != null) {
        widget.onLocalizeAfterDownload!(out);
      }
    } catch (e) {
      if (!mounted) return;
      final failure = classifyDownloadError(e);
      setState(() {
        if (failure.kind == DownloadFailureKind.cancelled) {
          _status = '已取消下载';
        } else {
          _status = '下载失败：${failure.reason}';
          _failures.removeWhere(
            (x) => x.file.name == f.name && x.target == target,
          );
          _failures.add(_FailedItem(f, target, failure));
        }
      });
      if (failure.kind != DownloadFailureKind.cancelled) {
        widget.onWarn('下载失败：${failure.reason} · ${failure.suggestion}');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _canCancel = false;
          _activeSession = null;
          _progress = null;
        });
      }
    }
  }

  /// 切换购物车：勾选加入、再点移除。MC百科网页资料站不可加入。
  void _toggleCart(CenterItem item) {
    if (item.platform == 'mcmod') return;
    final key = _itemKey(item);
    setState(() {
      if (_cart.containsKey(key)) {
        _cart.remove(key);
      } else {
        _cart[key] = item;
      }
    });
  }

  /// 一键批量安装购物车里的所有 Mod。
  /// 逐项：拉版本列表 → 自动选兼容版本 → 下载，复用单文件下载的
  /// 取消/校验/失败归类逻辑；单项失败不中断整批，最后汇总成功/失败数。
  Future<void> _downloadCart() async {
    if (_cart.isEmpty || _busy) return;
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    if (!Directory(target).existsSync()) {
      try {
        Directory(target).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建下载目录：$target · $e');
        return;
      }
    }
    final items = _cart.values.toList(growable: false);
    setState(() {
      _busy = true;
      _cancelRequested = false;
      _canCancel = true;
      _status = '批量安装 ${items.length} 个 Mod…';
    });
    var ok = 0;
    var fail = 0;
    var cancelled = false;
    final succeeded = <CenterItem>[];
    for (var i = 0; i < items.length; i++) {
      if (_cancelRequested) {
        cancelled = true;
        break;
      }
      final item = items[i];
      setState(() {
        _status = '批量安装 ${i + 1}/${items.length}：${item.title}';
      });
      try {
        final files = await fetchCenterFiles(item);
        if (_cancelRequested) {
          cancelled = true;
          break;
        }
        final picked = pickCenterFile(
          files,
          gameVersion: _effectiveVersion,
          loader: _effectiveLoader,
        );
        if (picked == null) throw Exception('没有匹配当前版本的可用文件');
        final out = await downloadCenterFile(
          picked,
          target,
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
          cancel: () => _cancelRequested,
          manager: DownloadManager.instance,
          onSessionReady: (s) {
            if (mounted) setState(() => _activeSession = s);
          },
        );
        if (!mounted) return;
        widget.onLog('批量安装：${File(out).lengthSync()} 字节 → $out');
        _recordStats(picked.name);
        ok++;
        succeeded.add(item);
      } catch (e) {
        if (!mounted) return;
        final failure = classifyDownloadError(e);
        if (failure.kind == DownloadFailureKind.cancelled) {
          cancelled = true;
          break;
        }
        fail++;
        widget.onWarn('${item.title} 安装失败：${failure.reason}');
      }
    }
    if (!mounted) return;
    setState(() {
      _status = cancelled
          ? '批量安装已取消：成功 $ok，失败 $fail'
          : '批量安装完成：成功 $ok，失败 $fail';
      _busy = false;
      _canCancel = false;
      _activeSession = null;
      _progress = null;
      // 成功的项从购物车移除，失败的保留方便重试。
      for (final item in succeeded) {
        _cart.remove(_itemKey(item));
      }
    });
    if (ok > 0) widget.onInstalled();
  }

  /// 整合包独立下载：只把 .mrpack / .zip 落到本地目录，不自动解包安装。
  /// 安装仍由整合包中心负责，避免下载中心与安装流程重复。
  Future<void> _downloadModpack() async {
    final f = _picked;
    if (f == null) return;
    final target = _effectiveModpackDir;
    if (target.isEmpty) {
      widget.onWarn('请先选择整合包下载目录');
      return;
    }
    if (!Directory(target).existsSync()) {
      // 用户指定的目录不存在则尝试创建（游戏目录已存在时不会走到这里）。
      try {
        Directory(target).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建下载目录：$target · $e');
        return;
      }
    }
    setState(() {
      _busy = true;
      _cancelRequested = false;
      _canCancel = true;
      _status = '下载整合包 ${f.name}…';
    });
    try {
      final out = await downloadCenterFile(
        f,
        target,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        cancel: () => _cancelRequested,
        manager: DownloadManager.instance,
        onSessionReady: (s) {
          if (mounted) setState(() => _activeSession = s);
        },
      );
      if (!mounted) return;
      widget.onLog('整合包已下载：${File(out).lengthSync()} 字节 → $out');
      _recordStats(f.name);
      setState(() {
        _status = '已下载整合包：${f.name} → $target';
        _failures.removeWhere(
          (x) => x.file.name == f.name && x.target == target,
        );
      });
      // 判断包内是否真实含 mods 文件夹：清单型 mrpack 只有一份 json，
      // 必须先在游戏中心安装、把 mod 拉下来才能汉化；自带 mod 的包可直接汉化。
      final (hasMods, _) = modpackContentProbe(_readBytesSafe(out));
      if (widget.onModpackDownloaded != null ||
          widget.onModpackInstallRequested != null) {
        final go = await showGoLocalizeAfterDownloadDialog(
          context,
          fileName: f.name,
          path: out,
          hasModsFolder: hasMods,
        );
        if (go != true || !mounted) return;
        if (hasMods) {
          widget.onModpackDownloaded?.call(out);
        } else {
          if (widget.onModpackInstallRequested != null) {
            widget.onModpackInstallRequested!(out);
          } else {
            // 宿主未提供「去安装」回调时退回汉化页（仍会提示先安装）。
            widget.onModpackDownloaded?.call(out);
          }
        }
      } else if (widget.onOpenModpackCenter != null) {
        widget.onWarn('整合包已下载，可到「汉化工具 → 整合包汉化」安装 / 汉化');
      }
    } catch (e) {
      if (!mounted) return;
      final failure = classifyDownloadError(e);
      setState(() {
        if (failure.kind == DownloadFailureKind.cancelled) {
          _status = '已取消下载';
        } else {
          _status = '下载失败：${failure.reason}';
          _failures.removeWhere(
            (x) => x.file.name == f.name && x.target == target,
          );
          _failures.add(_FailedItem(f, target, failure));
        }
      });
      if (failure.kind != DownloadFailureKind.cancelled) {
        widget.onWarn('下载失败：${failure.reason} · ${failure.suggestion}');
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _canCancel = false;
          _activeSession = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _pickModpackDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择整合包下载目录',
    );
    if (dir == null || !mounted) return;
    setState(() => _modpackDownloadDir = dir);
    _persistViewPrefs();
  }

  /// 仅重试失败项：逐条重下，成功的移除记录，失败的更新原因。
  Future<void> _retryFailures() async {
    if (_busy || _failures.isEmpty) return;
    // 只重试「值得重试」的；404 之类重试也没用，直接跳过。
    final pending = _failures
        .where((x) => x.failure.worthRetry)
        .map((x) => _FailedItem(x.file, x.target, x.failure))
        .toList();
    if (pending.isEmpty) {
      widget.onWarn('失败项里没有可重试的（多为资源不存在）');
      return;
    }
    setState(() {
      _busy = true;
      _retrying = true;
      _canCancel = true;
      _cancelRequested = false;
      _status = '重试 ${pending.length} 个失败项…';
    });
    var ok = 0;
    var fail = 0;
    try {
      for (final item in pending) {
        if (_cancelRequested) break;
        if (!mounted) return;
        setState(() => _status = '重试 ${item.file.name}…');
        try {
          await downloadCenterFile(
            item.file,
            item.target,
            cancel: () => _cancelRequested,
            manager: DownloadManager.instance,
            onSessionReady: (s) {
              if (mounted) setState(() => _activeSession = s);
            },
          );
          ok++;
          if (mounted) {
            setState(
              () => _failures.removeWhere(
                (x) => x.file.name == item.file.name && x.target == item.target,
              ),
            );
          }
        } catch (e) {
          fail++;
          final f = classifyDownloadError(e);
          if (mounted) {
            setState(() {
              final idx = _failures.indexWhere(
                (x) => x.file.name == item.file.name && x.target == item.target,
              );
              if (idx >= 0) {
                _failures[idx] = _FailedItem(item.file, item.target, f);
              }
            });
          }
        }
      }
      if (!mounted) return;
      setState(() => _status = '重试完成：成功 $ok，仍失败 $fail');
      if (ok > 0) widget.onInstalled();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _retrying = false;
          _canCancel = false;
          _activeSession = null;
        });
      }
    }
  }

  /// 版本列表里是否找到与当前游戏版本/加载器兼容的文件。
  bool _compatible(CenterFile? f) {
    if (f == null) return false;
    final gv = widget.gameVersion;
    if (gv.isNotEmpty && !f.gameVersions.contains(gv)) return false;
    if (_kind == CenterKind.mod && widget.loader.isNotEmpty) {
      final l = widget.loader.toLowerCase();
      if (!f.loaders.any((x) => x.toLowerCase() == l) &&
          !f.gameVersions.any((x) => x.toLowerCase() == l)) {
        return false;
      }
    }
    return true;
  }

  /// 状态图标：成功 / 失败 / 取消 / 下载中 / 搜索中 / 普通信息。
  IconData get _statusIcon {
    final s = _status;
    if (s.startsWith('已安装') || s.startsWith('重试完成') || s.startsWith('已下载')) {
      return Icons.check_circle_outline;
    }
    if (s.contains('失败') || s.contains('不存在') || s.contains('未匹配')) {
      return Icons.error_outline;
    }
    if (s.contains('取消')) return Icons.cancel_outlined;
    if (s.contains('下载') || s.contains('重试')) return Icons.downloading_outlined;
    if (s.contains('搜索') || s.contains('获取') || s.contains('列表')) {
      return Icons.search;
    }
    return Icons.info_outline;
  }

  Color _statusColor(McColors c) {
    final s = _status;
    if (s.startsWith('已安装') || s.startsWith('重试完成') || s.startsWith('已下载')) {
      return c.grass;
    }
    if (s.contains('失败') || s.contains('不存在') || s.contains('未匹配')) {
      return c.red;
    }
    if (s.contains('正在') || s.contains('加载') || s.contains('搜索')) {
      return c.grass;
    }
    return c.muted;
  }

  /// 分类图标：与顶部 tab 保持一致。
  IconData _kindIcon(CenterKind kind) {
    return switch (kind) {
      CenterKind.mod => Icons.extension_outlined,
      CenterKind.resourcepack => Icons.wallpaper_outlined,
      CenterKind.shader => Icons.brightness_7_outlined,
      CenterKind.datapack => Icons.data_object_outlined,
      CenterKind.modpack => Icons.inventory_2_outlined,
    };
  }

  /// 版本发布类型图标：正式版 / beta / alpha / 快照。
  IconData _releaseIcon(String releaseType) {
    final r = releaseType.toLowerCase();
    if (r == 'release') return Icons.verified_outlined;
    if (r == 'beta') return Icons.science_outlined;
    if (r == 'alpha') return Icons.bug_report_outlined;
    return Icons.hourglass_empty;
  }

  Color _releaseColor(String releaseType, McColors c) {
    final r = releaseType.toLowerCase();
    if (r == 'release') return c.grass;
    if (r == 'beta') return c.diamond;
    if (r == 'alpha') return c.gold;
    return c.muted;
  }

  /// 失败原因图标：让不同类型一眼可辨。
  IconData _failureIcon(DownloadFailureKind kind) {
    return switch (kind) {
      DownloadFailureKind.notFound => Icons.link_off,
      DownloadFailureKind.checksum => Icons.verified_outlined,
      DownloadFailureKind.timeout => Icons.schedule,
      DownloadFailureKind.network => Icons.wifi_off,
      DownloadFailureKind.cancelled => Icons.cancel_outlined,
      DownloadFailureKind.noSource => Icons.cloud_off_outlined,
      DownloadFailureKind.quota => Icons.speed,
      DownloadFailureKind.other => Icons.error_outline,
    };
  }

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

  Widget _cartBar(McColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.grass),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.shopping_cart_outlined, size: 16, color: c.grass),
              const SizedBox(width: 6),
              Text(
                '购物车 · ${_cart.length} 个 Mod',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _busy ? null : () => setState(_cart.clear),
                child: const Text('清空', style: TextStyle(fontSize: 11)),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : _downloadCart,
                icon: const Icon(Icons.file_download_outlined, size: 15),
                label: const Text('一键安装全部', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final item in _cart.values)
                McPill(item.title, tone: McTone.ok),
            ],
          ),
        ],
      ),
    );
  }

  /// 结果区底部说明：只有当前分类确实相关时才显示。
  /// 整合包目录卡仅在整合包分类出现，避免资源包/光影/数据包页残留旧入口。
  Widget _footerPanels(McColors c) {
    if (_kind != CenterKind.modpack && _kind != CenterKind.mod) {
      return const SizedBox.shrink();
    }
    final children = <Widget>[];
    if (_kind == CenterKind.modpack) {
      children.addAll([
        const SizedBox(height: 12),
        McPanel(
          key: const Key('download_modpack_footer'),
          title: '整合包目录',
          note: widget.onOpenModpackCenter == null
              ? 'Modrinth .mrpack / CurseForge .zip → 下载后可直接安装'
              : '识别 / 解包 / 补下 Mod / 安装 / 重打包 已合并',
          icon: Icons.folder_zip_outlined,
          child: widget.onOpenModpackCenter == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '这里只把整合包文件（.mrpack / CurseForge .zip）下载到下方目录，'
                      '下载完成后可在弹出的安装窗里继续安装。可点「更改」自选下载目录。',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(Icons.folder_outlined, size: 15, color: c.text2),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '下载目录：$_effectiveModpackDir',
                            style: TextStyle(fontSize: 11, color: c.text),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : _pickModpackDir,
                          icon: const Icon(
                            Icons.folder_open_outlined,
                            size: 14,
                          ),
                          label: const Text(
                            '更改',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '搜索整合包并选中版本后点「下载整合包」保存到本地；'
                      '再到「汉化工具 → 整合包汉化」安装（解包、翻译、补下缺失 Mod、重打包也在那里）。',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(Icons.folder_outlined, size: 15, color: c.text2),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '下载目录：$_effectiveModpackDir',
                            style: TextStyle(fontSize: 11, color: c.text),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : _pickModpackDir,
                          icon: const Icon(
                            Icons.folder_open_outlined,
                            size: 14,
                          ),
                          label: const Text(
                            '更改',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        onPressed: widget.onOpenModpackCenter,
                        icon: const Icon(Icons.inventory_2_outlined, size: 16),
                        label: const Text('前往整合包汉化'),
                      ),
                    ),
                  ],
                ),
        ),
      ]);
    }
    children.addAll([
      const SizedBox(height: 8),
      McNote(
        _kind == CenterKind.modpack
            ? '整合包走 PCL 的多源镜像 + SHA1 校验；单个文件超过 256 KB 会自动分块并发，'
                  '中断后可从 .part 续传。CurseForge 使用国内镜像，无需 API Key。'
            : 'Mod 走 PCL 的多源镜像 + SHA1 校验；单个文件超过 256 KB 会自动分块并发，'
                  '中断后可从 .part 续传。CurseForge 使用国内镜像，无需 API Key。',
      ),
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  /// 展开面板分流：MC百科没有直下版本，显示网页下载入口；其余显示版本列表。
  Widget _expandedPanel(McColors c, CenterItem item) {
    if (item.platform == 'mcmod') return _mcmodPanel(c, item);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_versionPicker(c), _dependenciesPanel(c, item)],
    );
  }

  /// 依赖预览：展示必需前置，支持一键补齐（复用下载中心链路）。
  Widget _dependenciesPanel(McColors c, CenterItem item) {
    return DependenciesPreviewPanel(
      c: c,
      loading: _depsLoading,
      deps: _deps,
      busy: _busy,
      onInstallDependency: _installDependency,
      onInstallAll: _installAllDependencies,
    );
  }

  Future<void> _installDependency(ModDependency d) async {
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    setState(() {
      _busy = true;
      _status = '安装前置 ${d.title}…';
    });
    try {
      await installDependency(
        d,
        targetDir: target,
        kind: _kind,
        gameVersion: _effectiveVersion,
        loader: _effectiveLoader,
        onLog: widget.onLog,
        manager: DownloadManager.instance,
        onSessionReady: (s) {
          if (mounted) setState(() => _activeSession = s);
        },
      );
      if (!mounted) return;
      _recordStats(d.title);
      setState(() => _status = '前置已安装：${d.title}');
      widget.onInstalled();
    } catch (e) {
      if (!mounted) return;
      widget.onWarn('前置 ${d.title} 安装失败：$e');
      setState(() => _status = '前置安装失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installAllDependencies() async {
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    final required = _deps.required;
    setState(() {
      _busy = true;
      _status = '安装 ${required.length} 个前置…';
    });
    var ok = 0;
    for (final d in required) {
      setState(() => _status = '安装前置：${d.title}');
      try {
        await installDependency(
          d,
          targetDir: target,
          kind: _kind,
          gameVersion: _effectiveVersion,
          loader: _effectiveLoader,
          onLog: widget.onLog,
          manager: DownloadManager.instance,
          onSessionReady: (s) {
            if (mounted) setState(() => _activeSession = s);
          },
        );
        ok++;
      } catch (e) {
        widget.onWarn('前置 ${d.title} 安装失败：$e');
      }
    }
    if (!mounted) return;
    setState(() => _status = '前置安装完成：$ok/${required.length}');
    if (ok > 0) widget.onInstalled();
    _activeSession = null;
    if (mounted) setState(() => _busy = false);
  }

  /// MC百科资源展开面板：只提供网页下载入口，不自动跳转。
  Widget _mcmodPanel(McColors c, CenterItem item) {
    return McmodDownloadPanel(
      c: c,
      item: item,
      onCollapse: () => setState(() {
        _expandedKey = null;
        _selected = null;
      }),
      onOpenBrowser: openInBrowser,
    );
  }

  Widget _versionPicker(McColors c) {
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.history_toggle_off_outlined, size: 14, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '选择版本 · ${_selected?.title ?? ''}（${_files.length}）',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => setState(() {
                  _expandedKey = null;
                  _selected = null;
                  _files = const [];
                  _picked = null;
                }),
                child: const Text('收起', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          SizedBox(
            height: 148,
            child: _busy
                ? Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.grass,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '正在获取版本列表…',
                          style: TextStyle(fontSize: 11, color: c.muted),
                        ),
                      ],
                    ),
                  )
                : _files.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        _status.isNotEmpty ? _status : '没有可用版本，可稍后重试或换个来源',
                        style: TextStyle(
                          fontSize: 11,
                          color: c.muted,
                          height: 1.4,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 3,
                      ),
                    ),
                  )
                : WheelScrollView(
                    axis: Axis.vertical,
                    child: ListView.builder(
                      primary: false,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _files.length,
                      itemBuilder: (context, i) {
                        final f = _files[i];
                        final picked = _picked == f;
                        final probeKey = '${_selected?.platform}:${f.name}';
                        final probing = _probing.contains(probeKey);
                        final modCount = _kind == CenterKind.modpack
                            ? _probe.cached(probeKey)
                            : null;
                        // 版本行副标题：MC版本 / 加载器 / 大小 / 整合包mod数。
                        final sub = <String>[
                          if (f.gameVersions.isNotEmpty)
                            'MC ${f.gameVersions.take(3).join('/')}',
                          if (f.loaders.isNotEmpty)
                            f.loaders
                                .map(
                                  (l) => l.isEmpty
                                      ? ''
                                      : l[0].toUpperCase() + l.substring(1),
                                )
                                .join('/'),
                          f.size > 0
                              ? '${(f.size / 1048576).toStringAsFixed(1)} MB'
                              : '大小未知',
                          if (_kind == CenterKind.modpack)
                            modCount != null
                                ? '$modCount 个模组'
                                : probing
                                ? '模组数解析中…'
                                : '模组数 —',
                        ].join(' · ');
                        return Material(
                          color: Colors.transparent,
                          child: ListTile(
                            dense: true,
                            selected: picked,
                            selectedTileColor: c.grassSoft,
                            leading: Icon(
                              _releaseIcon(f.releaseType),
                              size: 18,
                              color: picked
                                  ? c.grassDeep
                                  : _releaseColor(f.releaseType, c),
                            ),
                            title: Text(
                              '${f.version}  ·  ${f.releaseType}',
                              style: TextStyle(fontSize: 12, color: c.text),
                            ),
                            subtitle: Text(
                              sub,
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: _busy
                                ? null
                                : () {
                                    setState(() => _picked = f);
                                    // 整合包：选中即后台探测 mod 数量（带缓存）。
                                    if (_kind == CenterKind.modpack) {
                                      _probeModCount(f);
                                    }
                                  },
                          ),
                        );
                      },
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Text(
            _picked == null
                ? '未选择版本'
                : _kind == CenterKind.modpack
                ? '下载到：$_effectiveModpackDir/${_picked!.name}'
                : '将装到：$_effectiveTargetDir/${_picked!.name}',
            style: TextStyle(fontSize: 11, color: c.muted),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_kind == CenterKind.modpack)
                FilledButton.icon(
                  onPressed: _busy || _picked == null ? null : _downloadModpack,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('下载整合包'),
                )
              else
                FilledButton.icon(
                  onPressed: _busy || _picked == null
                      ? null
                      : () => _download(),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('下载安装'),
                ),
              // 一键链路入口：仅 Mod 分类、且上层提供回调、且非 MC百科（无直下文件）时出现。
              if (_kind == CenterKind.mod &&
                  widget.onLocalizeAfterDownload != null &&
                  _picked != null &&
                  _selected?.platform != 'mcmod')
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _download(localize: true),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.auto_awesome, size: 16),
                  label: const Text('下载并汉化'),
                ),
              if (_activeSession != null &&
                  DownloadManager.instance.sessionPausable(_activeSession!))
                DownloadPauseButton(
                  session: _activeSession!,
                  manager: DownloadManager.instance,
                  fontSize: 12,
                ),
              if (_canCancel)
                TextButton(
                  onPressed: () {
                    final sess = _activeSession;
                    if (sess != null) {
                      DownloadManager.instance.cancelAll(sess);
                    }
                    setState(() => _cancelRequested = true);
                  },
                  child: const Text('取消'),
                ),
            ],
          ),
          if (_selected != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () =>
                    openInBrowser(mcmodSearchUrl(_selected!.title)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(
                  Icons.travel_explore_outlined,
                  size: 14,
                  color: c.diamond,
                ),
                label: const Text('在 MC百科查看 ↗', style: TextStyle(fontSize: 11)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _kindTab(
    McColors c,
    String label,
    IconData icon,
    bool selected,
    VoidCallback? onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.card : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          border: selected ? Border.all(color: c.line2) : null,
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 6,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: selected ? c.grassDeep : c.text2),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.grassDeep : c.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultArea(McColors c) {
    if (_busy && _results.isEmpty) {
      return _statusScroll(c, _loadingPanel(c));
    }
    if (_results.isEmpty) {
      return _statusScroll(c, _emptyPanel(c));
    }
    final selected = _selected;
    final open = selected != null && _expandedKey == _itemKey(selected);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        if (!wide) {
          return WheelScrollView(
            axis: Axis.vertical,
            controller: _resultsScroll,
            scrollKey: const ValueKey('download_results_scroll_narrow'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _resultsPanel(c),
                if (open) ...[
                  const SizedBox(height: 12),
                  _detailPane(c, selected, scrollable: false),
                ],
                _footerPanels(c),
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 3,
              child: _resultsCard(
                c,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _resultsHeader(c),
                    Divider(height: 1, color: c.line2),
                    // 仅左侧结果区接管滚轮；页头和右侧详情不跟着移动。
                    Expanded(
                      child: WheelScrollView(
                        axis: Axis.vertical,
                        controller: _resultsScroll,
                        scrollKey: const ValueKey('download_results_scroll'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [_resultsBody(c), _footerPanels(c)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              flex: 2,
              child: open
                  ? _detailPane(c, selected, scrollable: true)
                  : _detailPlaceholder(c),
            ),
          ],
        );
      },
    );
  }

  /// 无结果/加载/空态整页滚动容器：仍限制在结果区内，不带动外层页头。
  Widget _statusScroll(McColors c, Widget panel) {
    return WheelScrollView(
      axis: Axis.vertical,
      controller: _resultsScroll,
      scrollKey: const ValueKey('download_status_scroll'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [panel, _footerPanels(c)],
      ),
    );
  }

  Widget _loadingPanel(McColors c) {
    final msg = _status.isNotEmpty
        ? _status
        : (_browsing ? '正在加载热门$_kindLabel…' : '正在搜索$_kindLabel…');
    final listCard = _skeletonListCard(c, msg);
    final detailCard = _skeletonDetailCard(c);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: 390, child: listCard),
              const SizedBox(height: 12),
              SizedBox(height: 350, child: detailCard),
            ],
          );
        }
        return SizedBox(
          height: 470,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 3, child: listCard),
              const SizedBox(width: 14),
              Expanded(flex: 2, child: detailCard),
            ],
          ),
        );
      },
    );
  }

  /// 骨架屏色块：中性底 + 强调色高光，亮暗主题与自定义强调色自适应。
  Widget _skeletonBar(
    McColors c, {
    double? width,
    double height = 12,
    double radius = 6,
    bool accent = false,
  }) {
    final base = accent
        ? c.grass.withValues(alpha: 0.16)
        : Color.lerp(c.card, c.text, 0.09)!;
    final highlight = accent
        ? c.grass.withValues(alpha: 0.32)
        : Color.lerp(c.card, c.text, 0.17)!;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [base, highlight, base],
          stops: const [0.1, 0.5, 0.9],
        ),
      ),
    );
  }

  Widget _skeletonListCard(McColors c, String msg) {
    final rows = [
      for (var i = 0; i < 6; i++)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            children: [
              _skeletonBar(c, width: 38, height: 38, radius: 10, accent: true),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _skeletonBar(c, width: 150 + (i % 3) * 46, height: 13),
                    const SizedBox(height: 8),
                    _skeletonBar(c, width: 220 + (i % 2) * 60, height: 9),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _skeletonBar(c, width: 54, height: 22, radius: 11),
            ],
          ),
        ),
    ];
    return TweenAnimationBuilder<double>(
      key: const Key('download_loading_skeleton'),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: 0.55 + 0.45 * t,
        child: Transform.translate(offset: Offset(0, 4 * (1 - t)), child: child),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.line2),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部细进度条：强调色随主题/自定义强调色变化。
            LinearProgressIndicator(
              minHeight: 3,
              color: c.grass,
              backgroundColor: c.grass.withValues(alpha: 0.14),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 11, 16, 10),
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 13,
                    decoration: BoxDecoration(
                      color: c.grass,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Text(
                    _listTitle,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: c.text,
                    ),
                  ),
                  const Spacer(),
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.grass,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      msg,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.grassDeep,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.line2),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: rows,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _skeletonDetailCard(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _skeletonBar(c, width: 52, height: 52, radius: 13, accent: true),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _skeletonBar(c, width: 170, height: 16),
                    const SizedBox(height: 9),
                    _skeletonBar(c, width: 108, height: 10),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              for (final w in const [58.0, 72.0, 48.0]) ...[
                _skeletonBar(c, width: w, height: 22, radius: 11, accent: true),
                const SizedBox(width: 7),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 16),
          for (final f in const [1.0, 0.92, 0.78, 0.86, 0.55]) ...[
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: f,
              child: _skeletonBar(c, height: 10),
            ),
            const SizedBox(height: 11),
          ],
          const Spacer(),
          Container(
            height: 42,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  c.grass.withValues(alpha: 0.22),
                  c.grass.withValues(alpha: 0.12),
                ],
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.grass.withValues(alpha: 0.30)),
            ),
            alignment: Alignment.center,
            child: _skeletonBar(c, width: 96, height: 12, accent: true),
          ),
        ],
      ),
    );
  }

  Widget _emptyPanel(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                _listTitle,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                'Modrinth · CurseForge · MC百科',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Icon(Icons.search_off_outlined, size: 30, color: c.muted),
          const SizedBox(height: 10),
          Text(
            _query.text.trim().isEmpty
                ? !_browseTried
                      ? '输入名称或中文名开始搜索，例如「jei」「物品管理器」'
                      : _platform == CenterPlatform.mcmod
                      ? 'MC百科只支持关键词检索，输入名称后搜索'
                      : '暂时没取到热门$_kindLabel，可点「重试」或直接搜索关键词'
                : '没有找到匹配结果，试试换个关键词或放宽筛选条件',
            style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.5),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              if (_browseTried &&
                  _query.text.trim().isEmpty &&
                  _platform != CenterPlatform.mcmod)
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _browse(),
                  icon: const Icon(Icons.refresh, size: 14),
                  label: const Text('重试', style: TextStyle(fontSize: 11)),
                ),
              OutlinedButton.icon(
                onPressed: () => _onFilterChanged(_resetFilterValues),
                icon: const Icon(Icons.restart_alt, size: 14),
                label: const Text('重置筛选', style: TextStyle(fontSize: 11)),
              ),
              FilledButton.tonalIcon(
                onPressed: () =>
                    _onFilterChanged(() => _platform = CenterPlatform.both),
                icon: const Icon(Icons.public, size: 14),
                label: const Text('切换到双平台', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _resultsCard(McColors c, {required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _resultsHeader(McColors c) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Row(
        children: [
          Text(
            _listTitle,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const Spacer(),
          Text(
            'Modrinth · CurseForge · MC百科',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _resultsBody(McColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      // 结果区轻微淡入上移：搜索出新结果时有明确的「刷新了」反馈。
      // Tween 动画不依赖窗口焦点，未激活也不会卡成空白。
      child: TweenAnimationBuilder<double>(
        key: ValueKey('results_${_results.length}_${_results.first.id}'),
        tween: Tween<double>(begin: 0, end: 1),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        builder: (context, t, child) => Opacity(
          opacity: 0.5 + 0.5 * t,
          child: Transform.translate(
            offset: Offset(0, 6 * (1 - t)),
            child: child,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in _results) _resultRow(c, item),
            // 热门榜分页：PCL 的下载页也是「加载更多」而不是一次拉完。
            if (_hasMore) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: _loadingMore || _busy
                      ? null
                      : () => _browse(append: true),
                  icon: _loadingMore
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.expand_more, size: 15),
                  label: Text(
                    _loadingMore ? '加载中…' : '加载更多',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }

  /// 窄屏（< 920）使用的自然高度结果卡片，整块交给外层结果区滚动。
  Widget _resultsPanel(McColors c) {
    return _resultsCard(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _resultsHeader(c),
          Divider(height: 1, color: c.line2),
          _resultsBody(c),
        ],
      ),
    );
  }

  Widget _detailPlaceholder(McColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.touch_app_outlined, size: 30, color: c.muted),
            const SizedBox(height: 10),
            Text('选择左侧资源查看详情', style: TextStyle(fontSize: 12, color: c.muted)),
          ],
        ),
      ),
    );
  }

  Widget _tagPill(McColors c, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: c.grassSoft,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: c.grassDeep,
        ),
      ),
    );
  }

  Widget _detailPane(McColors c, CenterItem item, {required bool scrollable}) {
    final support = item.gameVersions.take(3).join(' / ');
    final tags = <String>[
      ...item.gameCategories.take(3),
      ...item.loaders.map(
        (l) => l.isEmpty ? '' : l[0].toUpperCase() + l.substring(1),
      ),
    ].where((t) => t.isNotEmpty).toList();
    final summary = item.description.trim();
    final metaParts = <String>[
      if (item.author.trim().isNotEmpty) item.author.trim(),
      if (support.isNotEmpty) '支持 $support',
    ];
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: c.line2),
                ),
                clipBehavior: Clip.antiAlias,
                child: item.iconUrl != null
                    ? Image.network(
                        item.iconUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Center(
                          child: Icon(
                            _kindIcon(_kind),
                            size: 24,
                            color: c.diamond,
                          ),
                        ),
                      )
                    : Center(
                        child: Icon(
                          _kindIcon(_kind),
                          size: 24,
                          color: c.diamond,
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                        height: 1.2,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      metaParts.isEmpty
                          ? item.platformLabel
                          : metaParts.join(' · '),
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (tags.isNotEmpty || item.platformLabel.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in tags) _tagPill(c, t),
                McPill(
                  item.platformLabel,
                  tone: item.platform == 'curseforge' ? McTone.warn : McTone.ok,
                ),
              ],
            ),
          ],
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              summary,
              style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 12),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 10),
          _expandedPanel(c, item),
        ],
      ),
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 420),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: scrollable
          ? WheelScrollView(
              axis: Axis.vertical,
              controller: _detailScroll,
              scrollKey: const ValueKey('download_detail_scroll'),
              child: content,
            )
          : content,
    );
  }

  Widget _resultRow(McColors c, CenterItem item) {
    final key = _itemKey(item);
    final sel =
        _selected?.id == item.id && _selected?.platform == item.platform;
    final expanded = sel && _expandedKey == key;
    final showAction = sel || _hoveredKey == key;
    final displayName = (item.zhName != null && item.zhName!.isNotEmpty)
        ? item.zhName!
        : item.title;
    final hasZh = item.zhName != null && item.zhName!.isNotEmpty;
    return MouseRegion(
      onEnter: (_) {
        if (_hoveredKey != key) setState(() => _hoveredKey = key);
      },
      onExit: (_) {
        if (_hoveredKey == key) setState(() => _hoveredKey = null);
      },
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: sel ? c.grassSoft.withValues(alpha: 0.55) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border(
            left: BorderSide(
              color: sel ? c.grass : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        // 背景交给 Material 承担，ListTile 的点击水波纹才不会被 DecoratedBox 盖住。
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
            leading: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.line2),
              ),
              clipBehavior: Clip.antiAlias,
              child: item.iconUrl != null
                  ? Image.network(
                      item.iconUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Center(
                        child: Icon(
                          _kindIcon(_kind),
                          size: 20,
                          color: c.diamond,
                        ),
                      ),
                    )
                  : Center(
                      child: Icon(_kindIcon(_kind), size: 20, color: c.diamond),
                    ),
            ),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        displayName,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.text,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (item.platform == 'mcmod') ...[
                      const SizedBox(width: 6),
                      McPill(item.platformLabel, tone: McTone.ok),
                    ],
                    if (item.author.trim().isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          item.author.trim(),
                          style: TextStyle(fontSize: 10.5, color: c.muted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
                // 中文命中时中文做主标题，英文名退到第二行小字；
                // 没有中文时保持原样（MC百科条目标题本身就是中文）。
                if (hasZh)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '原名：${item.title}',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                // 关键信息行：MC版本 / 加载器 / 下载量 / 关注数。
                // 来自搜索 API，零额外请求；用户不必展开就能判断兼容性。
                if (metaLine(item).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      metaLine(item),
                      style: TextStyle(
                        fontSize: 10,
                        color: c.grassDeep,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            // 按钮始终可见：不依赖 hover（Windows 桌面鼠标已停在行上时
            // onEnter 不会重新触发，导致按钮"消失"看起来像失效）。
            // MC百科是网页资料站（无直下版本列表），按钮明确标「网页」，
            // 避免用户误点「下载」后发现没有版本信息、以为下载功能坏了。
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item.downloads > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Text(
                      '月下载 ${formatCount(item.downloads)}',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                  ),
                // 购物车勾选：MC百科是网页资料站，没有可直下版本，不提供勾选。
                if (item.platform != 'mcmod')
                  Tooltip(
                    message: _cart.containsKey(key) ? '移出购物车' : '加入购物车',
                    child: Checkbox(
                      value: _cart.containsKey(key),
                      onChanged: _busy ? null : (_) => _toggleCart(item),
                      activeColor: c.grass,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                TextButton.icon(
                  onPressed: _busy ? null : () => _toggleExpand(item),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    item.platform == 'mcmod'
                        ? (expanded
                              ? Icons.expand_less
                              : Icons.travel_explore_outlined)
                        : (expanded ? Icons.expand_less : Icons.download),
                    size: 15,
                    color: c.grassDeep,
                  ),
                  label: Text(
                    item.platform == 'mcmod' ? '网页' : '下载',
                    style: TextStyle(
                      fontSize: 11,
                      color: showAction ? c.grassDeep : c.text2,
                    ),
                  ),
                ),
              ],
            ),
            onTap: _busy ? null : () => _toggleExpand(item),
          ),
        ),
      ),
    );
  }
}
