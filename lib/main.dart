import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:win32/win32.dart' as win32;

import 'batch_tab.dart';
import 'core/api_key_store.dart';
import 'core/app_config.dart';
import 'core/crash_logger.dart';
import 'core/instance_guard.dart';
import 'core/glossary.dart' show kBuiltinEffectiveGlossaryCount;
import 'core/one_click_flow.dart';
import 'core/snapshot_manager.dart';
import 'core/task_registry.dart';
import 'core/translate_diagnostics.dart';
import 'core/usage_stats.dart';
import 'download_center_panel.dart';
import 'failure_queue_tab.dart';
import 'glossary_tab.dart';
import 'launcher/launcher_store.dart';
import 'launcher/mod_center.dart';
import 'ftb_quests_tab.dart';
import 'patchouli_tab.dart';
import 'shader_tab.dart';
import 'hardcoded_tab.dart';
import 'launcher_tab.dart';
import 'log_tab.dart';
import 'mod_health_tab.dart';
import 'modpack_tab.dart';
import 'saves_tab.dart';
import 'settings_tab.dart';
import 'single_file_tab.dart';
import 'stats_tab.dart';
import 'task_center_panel.dart';
import 'ui/lazy_pages.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'vanilla_download_tab.dart';
import 'welcome_dialog.dart';
import 'workshop_tab.dart';

export 'core/app_config.dart' show AppConfig, kAppVersionShort;

/// 全局中文本地化：让文本框右键菜单（剪切/复制/粘贴/全选）、
/// 内置 Material 组件、日期/时间选择器等不再显示英文。
const List<LocalizationsDelegate<dynamic>> kLocDelegates = [
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];
const List<Locale> kSupportedLocales = [Locale('zh', 'CN')];

/// 全局快捷键：Ctrl+1~9 依次切到导航前 9 个主入口。
/// 数组顺序按抽屉分组从上到下排列；值是内部 tab 索引，因此并不连续。
const List<int> kShortcutTabs = [9, 11, 3, 10, 15, 16, 17, 7, 8];

/// 抽屉导航的分组定义：迷你栏一个小图标对应一组，点开后抽屉列出该组入口。
/// tabs 覆盖该组所有可能落点（含同组的二级页），用于迷你栏高亮当前所在分组。
class NavGroup {
  final String label;
  final IconData icon;
  final Set<int> tabs;
  const NavGroup({
    required this.label,
    required this.icon,
    required this.tabs,
  });
}

const List<NavGroup> kNavGroups = [
  NavGroup(
    label: '开始',
    icon: Icons.grid_view_outlined,
    tabs: {9, 11, 3, 4, 12, 13, 14},
  ),
  NavGroup(
    label: '汉化',
    icon: Icons.translate_outlined,
    tabs: {10, 15, 18, 19, 20, 2, 0, 1, 6},
  ),
  NavGroup(
    label: '游戏工具',
    icon: Icons.construction_outlined,
    tabs: {16, 17},
  ),
  NavGroup(
    label: '系统',
    icon: Icons.tune_outlined,
    tabs: {7, 5, 8, 21},
  ),
];
const List<LogicalKeyboardKey> kDigitKeys = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
  LogicalKeyboardKey.digit5,
  LogicalKeyboardKey.digit6,
  LogicalKeyboardKey.digit7,
  LogicalKeyboardKey.digit8,
  LogicalKeyboardKey.digit9,
];

void main() async {
  // 单实例判定放在最前面：不初始化 Flutter 引擎、不创建 AppMutex，
  // 被拒绝的实例尽早退出，缩短第二实例 runner 窗口的残留时间。
  // 实现见 core/instance_guard.dart（异常分级降级放行，检测失败不会
  // 演变成「软件完全打不开」）。
  if (!acquireInstanceLock()) {
    // 已有实例在运行：尽力把它的窗口置前，提示后退出，
    // 避免两个窗口同时写同一套 config/词库。
    bringRunningWindowToFront();
    showAlreadyRunningDialog();
    exit(0);
  }
  WidgetsFlutterBinding.ensureInitialized();
  // 生产环境切换到系统凭据库存储；测试不跑 main()，保持内存实现零副作用。
  ApiKeyStore.instance = SecureApiKeyStore();
  // 崩溃日志尽早接入：捕获后续初始化与运行期的未捕获异常。
  // 内部全程 try-catch + 静默降级，不会因日志目录不可写而影响启动。
  initCrashLogger();
  // P0-2：只有真正运行的实例才持有 AppMutex。被拒绝的第二实例不创建它，
  // 否则阻塞弹框期间会让 Inno Setup 误判「程序仍在运行」。
  ensureAppMutex();
  // 强制系统文件对话框（导入/导出/词库文件）使用中文界面。
  // Flutter Windows 应用的系统文件对话框默认可能回退为英文，这里在启动时
  // 设置线程 UI 语言：仅当当前线程语言不是中文语系时才强制简体中文(0x804)，
  // 避免 Import/Export/词库文件 弹框显示英文。
  try {
    final cur = win32.GetThreadUILanguage();
    if ((cur & 0x3FF) != 0x04) {
      // 0x04 = 中文语系主语言 ID；0x804 = 简体中文(zh-CN)
      win32.SetThreadUILanguage(0x804);
    }
  } catch (_) {}
  // 窗口管理：隐藏系统标题栏，改用自绘单栏统一承载
  // 软件名 / 版本 / 窗口控制，避免与系统栏重复。
  await windowManager.ensureInitialized();
  // 恢复上次窗口位置/尺寸：只读一次 config.json，失败则回退默认居中。
  // 配置解析全部在 AppConfig.loadFrom 内 try-catch，这里再包一层防启动中断。
  AppConfig? winCfg;
  try {
    final fixed = AppConfig.resolveDataDir();
    if (fixed.isNotEmpty) winCfg = AppConfig.loadFrom(fixed);
  } catch (_) {}
  final savedW = winCfg?.windowWidth ?? 0;
  final savedH = winCfg?.windowHeight ?? 0;
  final savedX = winCfg?.windowX ?? 0;
  final savedY = winCfg?.windowY ?? 0;
  final savedMax = winCfg?.windowMaximized ?? false;
  const windowOptions = WindowOptions(
    size: Size(1280, 820),
    minimumSize: Size(960, 640),
    center: true,
    backgroundColor: Colors.transparent,
    title: 'MC 模组工坊',
    titleBarStyle: TitleBarStyle.hidden,
  );
  await windowManager.waitUntilReadyToShow(windowOptions, () async {
    if (savedW >= 960 && savedH >= 640) {
      try {
        await windowManager.setBounds(
          Offset(savedX, savedY) & Size(savedW, savedH),
        );
        if (savedMax) await windowManager.maximize();
      } catch (_) {}
    }
    await windowManager.show();
    await windowManager.focus();
  });
  runApp(const McLocalizerApp());
}

class McLocalizerApp extends StatefulWidget {
  const McLocalizerApp({super.key});

  @override
  State<McLocalizerApp> createState() => _McLocalizerAppState();
}

class _McLocalizerAppState extends State<McLocalizerApp> {
  AppConfig? _cfg;
  /// 启动期 API Key 等需要弹给用户的告警（由 HomePage 首帧后显示）。
  final List<String> _startupWarnings = [];

  Future<void> _load() async {
    // 数据目录固定为历史路径，与 exe 的 VersionInfo 解耦：
    // 直接用 getApplicationSupportDirectory() 会随 Runner.rc 的
    // CompanyName/ProductName 变化而换目录，导致老用户词库被静默清空。
    final fixed = AppConfig.resolveDataDir();
    final dir = fixed.isNotEmpty
        ? fixed
        : (await getApplicationSupportDirectory()).path;
    if (fixed.isNotEmpty) AppConfig.ensureDataDir(fixed);
    final cfg = AppConfig.loadFrom(dir);
    // 首次启动时把四项默认路径写进配置，让设置页输入框直接显示默认目录，
    // 而不是一片空白。游戏中心填游戏根目录（其下仍按版本隔离），其余填安装
    // 路径下的固定子目录。只填空值，玩家改过的路径不动；失败也不影响启动。
    final launcher = LauncherStore.load(dir);
    final gameRoot = launcher.minecraftDir.isNotEmpty
        ? launcher.minecraftDir
        : '$dir${Platform.pathSeparator}.minecraft';
    if (cfg.materializeEmptyDownloadPaths(null, gameRoot) > 0) {
      cfg.saveConfig();
    }
    // 安装/首次启动时把默认下载目录建好：安装路径/downloads/<类型>、modpacks、
    // installed。幂等且失败不影响启动；游戏中心的版本目录不在这里创建。
    cfg.ensureDefaultDownloadDirs();
    // API Key 安全存储：先把老配置里残留的明文 Key 迁移进系统凭据库，
    // 再从凭据库注入内存。迁移未确认成功时**绝不**重写 config.json，
    // 否则明文被占位符覆盖、凭据库又没存上，Key 会两头丢失。
    final pendingWarnings = <String>[];
    try {
      final migrated = await ApiKeyStore.instance.migrateLegacy(cfg);
      if (migrated) {
        cfg.saveConfig(); // 三个槽位已回读确认，才覆写 config.json 清掉明文
      } else if (cfg.apiKeys.isNotEmpty) {
        // 仍有明文且迁移失败：保留 config.json 原样，并在 UI 明确告警。
        pendingWarnings.add(
          'API Key 未能写入系统凭据库，已保留配置中的明文以免丢失。'
          '请检查凭据服务后重试，或暂时继续使用明文配置。',
        );
      }
      await ApiKeyStore.instance.load(cfg);
    } catch (e) {
      // 任何异常同样不清空明文，避免异常路径下丢 Key。
      if (cfg.apiKeys.isNotEmpty) {
        pendingWarnings.add('API Key 迁移异常（$e），已保留配置中的明文。');
      }
    }
    _startupWarnings.addAll(pendingWarnings);
    if (mounted) setState(() => _cfg = cfg);
    // 启动时静默回收超额的历史备份（滚动快照/修复备份/配置备份）。
    // 幂等且失败不影响启动；用户也可在设置页手动预览/清理。
    try {
      final plan = planSnapshotCleanup(dir);
      if (!plan.isEmpty) applySnapshotCleanup(plan);
    } catch (_) {}
    // 匿名使用统计：只在用户未关闭时上报一次随机设备 ID（服务端去重计数）。
    // 不读任何身份信息，失败完全静默，绝不影响启动。
    if (cfg.usageStatsEnabled) {
      try {
        final devId = getOrCreateDeviceId(dir);
        unawaited(reportDevice(devId).catchError((_) => 0));
      } catch (_) {}
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 主题相关配置（themeMode / 壁纸）变更后重建 MaterialApp。
  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final cfg = _cfg;
    if (cfg == null) {
      // 配置加载完成前先显示 loading；加载完成才挂 HomePage。
      // 这样配置只有一份（App 层），标题栏/设置页改的就是
      // MaterialApp.themeMode 读的那一份，主题切换实时生效。
      return const MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: Locale('zh', 'CN'),
        localizationsDelegates: kLocDelegates,
        supportedLocales: kSupportedLocales,
        home: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    final themeMode = switch (cfg.themeMode) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    return MaterialApp(
      title: 'MC 模组工坊',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: kLocDelegates,
      supportedLocales: kSupportedLocales,
      theme: buildMcTheme(
        Brightness.light,
        accent: mcAccentFromString(cfg.accentColor),
      ),
      darkTheme: buildMcTheme(
        Brightness.dark,
        accent: mcAccentFromString(cfg.accentColor),
      ),
      themeMode: themeMode,
      home: HomePage(
        cfg: cfg,
        onThemeChanged: _refresh,
        startupWarnings: _startupWarnings,
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  final AppConfig? cfg; // App 层已加载时传入；否则本页自行加载
  final VoidCallback? onThemeChanged;
  /// 启动期告警（如 API Key 迁移失败保留明文），首帧后统一弹出。
  final List<String> startupWarnings;
  const HomePage({
    super.key,
    this.cfg,
    this.onThemeChanged,
    this.startupWarnings = const [],
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with WindowListener, SingleTickerProviderStateMixin {
  late AppConfig _cfg;
  bool _loaded = false;

  /// 侧栏底部展示的内置词条总数（含 CFPA）。用编译期常量，启动不再为
  /// 显示一个数字而实例化 10 万级 Map（此前会拖慢首屏并常驻内存）。
  static const int _builtinTermCount = kBuiltinEffectiveGlossaryCount;

  /// 启动界面即主界面：打开软件先看到游戏，而不是先看到汉化工具。
  int _tab = 9;

  /// 已访问过的页签集合。IndexedStack 只对这些页挂载真实 widget，
  /// 其余用等尺寸空白占位——借鉴 PCL2「页面首次打开才创建」：
  /// 启动不再一次性构建 20 个页面（各页 initState/build 里藏着目录扫描、
  /// 词库合并、网络探测等重活），首屏时间大幅缩短；访问过的页继续保持
  /// State 常驻，切回来数据不丢。默认页 9（游戏中心）启动时即构建。
  final Set<int> _builtTabs = {9};

  /// 切页过渡动画：切 tab 时重播一次「淡入 + 轻微位移」，
  /// 让瞬切的 IndexedStack 有可见的切换反馈。与子页 State 常驻互不冲突。
  late final AnimationController _pageCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  int _batchCount = 0;
  String _log = '';
  final List<String> _issues = [];
  late final FailureQueue _failureQueue = FailureQueue(
    '${widget.cfg!.dataDir}${Platform.pathSeparator}failed_translations.json',
  );
  late final TranslationLogSink _translateLog = TranslationLogSink(
    '${widget.cfg!.dataDir}${Platform.pathSeparator}translate_log.jsonl',
  );
  late final TaskProgressStore _progressStore = TaskProgressStore(
    '${widget.cfg!.dataDir}${Platform.pathSeparator}task_progress.json',
  );
  int _failureCount = 0;
  bool _isMax = false;

  /// 启动器页签的句柄：供整合包汉化等模块刷新实例列表用。
  final GlobalKey<LauncherTabState> _launcherKey =
      GlobalKey<LauncherTabState>();

  /// 侧栏「单文件 / 批量」分组是否展开。
  bool _localizeExpanded = false;

  /// 抽屉导航：当前展开的分组索引（-1 表示收起）。
  /// 迷你栏常驻，点分组图标展开/收起抽屉；选中入口或点遮罩自动收起。
  int _drawerGroup = -1;

  /// 汉化工坊句柄：整合包汉化解包后可把目录直接带过去翻译。
  final GlobalKey<WorkshopTabState> _workshopKey =
      GlobalKey<WorkshopTabState>();

  /// 「资源获取 → 整合包下载」完成后带入汉化页的包路径。
  String? _pendingModpackPackPath;

  /// 「去游戏中心安装整合包」带入的路径，交给启动器页切到安装子页。
  /// 走参数而不是直接调 GlobalKey，保证目标页首次懒加载时也能收到。
  String? _pendingLauncherModpackPath;

  /// 资源获取栏（Mod/整合包/数据包/资源包/光影）复用的下载中心面板所需启动器设置。
  late LauncherStore _resourceStore;

  /// Mod 健康诊断「去下载」时，带给 Mod 下载面板的预填搜索词。
  String? _downloadSearchHint;

  /// 当前游戏根目录，供存档管理 / Mod 诊断使用（与下载中心同一来源）。
  String get _minecraftDir => _resourceStore.minecraftDir.isNotEmpty
      ? _resourceStore.minecraftDir
      : '${_cfg.dataDir}${Platform.pathSeparator}.minecraft';

  @override
  void initState() {
    super.initState();
    // 配置由 App 层统一加载后才构造 HomePage，这里只取那一份。
    _cfg = widget.cfg!;
    _loaded = true;
    _failureCount = _failureQueue.unresolvedCount;
    // 任务进度落盘到 userdata；测试不跑 main，默认仍为纯内存。
    TaskRegistry.instance.configureProgressPersistence(_progressStore);
    // 任务看门狗：只提示陈旧任务，不自动替页面取消（同步死循环时自动取消也跑不起来）。
    TaskRegistry.instance.configureWatchdog(
      stallAfter: const Duration(minutes: 5),
      onStalled: (e) => _warnMsg(
        '任务「${e.label}」已超过 5 分钟未更新进度，可能卡住；'
        '可在标题栏任务中心尝试取消。',
      ),
    );
    _watchdogTimer = Timer.periodic(
      TaskRegistry.instance.watchdogInterval,
      (_) => TaskRegistry.instance.checkStalled(),
    );
    _resourceStore = LauncherStore.load(_cfg.dataDir);
    // 首帧直接处于终态，避免初始页面从透明淡入；后续切页才重播动画。
    _pageCtrl.value = 1;
    // 监听窗口最大/还原，刷新标题栏右上角图标。
    windowManager.addListener(this);
    windowManager.isMaximized().then((v) {
      if (mounted && v != _isMax) setState(() => _isMax = v);
    });
    // 首次启动引导与启动期告警：等首帧渲染完再弹，避免遮住 loading。
    // 标记落盘由 showWelcomeIfNeeded 负责，任意退出方式都只弹一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final w in widget.startupWarnings) {
        _warnMsg(w);
      }
      _maybeShowWelcome();
    });
  }

  Future<void> _maybeShowWelcome() async {
    if (!mounted || _cfg.hasSeenWelcome) return;
    final action = await showWelcomeIfNeeded(context, _cfg);
    if (!mounted) return;
    switch (action) {
      case WelcomeAction.gameCenter:
        _goTab(9);
      case WelcomeAction.download:
        _goTab(3);
      case WelcomeAction.workshop:
        _goTab(10);
      case WelcomeAction.settings:
        _goTab(7);
      case WelcomeAction.none:
        break;
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _watchdogTimer?.cancel();
    // 退出前把待落盘的窗口状态写入，避免最后一次拖拽丢失。
    _windowSaveTimer?.cancel();
    try {
      final bounds = windowManager.getBounds();
      unawaited(
        bounds
            .then((b) async {
              _cfg
                ..windowX = b.left
                ..windowY = b.top
                ..windowWidth = b.width
                ..windowHeight = b.height
                ..windowMaximized = await windowManager.isMaximized();
              _cfg.saveConfig();
            })
            .catchError((_) {}),
      );
    } catch (_) {}
    _pageCtrl.dispose();
    super.dispose();
  }

  /// 统一切页入口：切 tab 时重播淡入动画，给出可见的切换反馈。
  /// 首次访问的目标页在这里登记，下一次 build 才真正创建它的 widget。
  void _goTab(int index) {
    // 抽屉里点任意入口：即使点到当前页，也要收起抽屉给出反馈。
    if (index == _tab && _drawerGroup < 0) return;
    setState(() {
      _builtTabs.add(index);
      _tab = index;
      _drawerGroup = -1;
    });
    _pageCtrl.forward(from: 0);
  }

  /// 迷你栏分组图标：点已展开的分组则收起，否则切到该分组并展开抽屉。
  void _toggleDrawer(int group) {
    setState(() => _drawerGroup = _drawerGroup == group ? -1 : group);
  }

  @override
  void onWindowMaximize() {
    if (mounted) setState(() => _isMax = true);
    _scheduleWindowSave();
  }

  @override
  void onWindowUnmaximize() {
    if (mounted) setState(() => _isMax = false);
    _scheduleWindowSave();
  }

  @override
  void onWindowMoved() => _scheduleWindowSave();

  @override
  void onWindowResized() => _scheduleWindowSave();

  Timer? _windowSaveTimer;
  Timer? _watchdogTimer;

  /// 窗口拖拽/缩放会高频触发，防抖 600ms 后再写入配置。
  void _scheduleWindowSave() {
    _windowSaveTimer?.cancel();
    _windowSaveTimer = Timer(const Duration(milliseconds: 600), () async {
      try {
        final bounds = await windowManager.getBounds();
        _cfg
          ..windowX = bounds.left
          ..windowY = bounds.top
          ..windowWidth = bounds.width
          ..windowHeight = bounds.height
          ..windowMaximized = await windowManager.isMaximized();
        _cfg.saveConfig();
      } catch (_) {}
    });
  }

  /// App 层配置加载完成 / 主题变化重建后，同步到本 State。
  /// 否则标题栏切换只改本 State 的副本，MaterialApp 读 App 层那
  /// 份（不同对象），themeMode 永不生效。
  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.cfg, _cfg)) {
      _cfg = widget.cfg!;
      _resourceStore = LauncherStore.load(_cfg.dataDir);
    }
  }

  String _stamp() {
    final n = DateTime.now();
    String two(int v) => '$v'.padLeft(2, '0');
    return '[${two(n.hour)}:${two(n.minute)}:${two(n.second)}]';
  }

  void _logMsg(String s) {
    _translateLog.append('info', s);
    if (mounted) {
      setState(() => _log = '${_stamp()} $s\n$_log');
    }
  }

  /// 失败队列条数变化时更新侧栏徽标；只在数字真变了才 setState。
  void _refreshFailureCount() {
    if (!mounted) return;
    final n = _failureQueue.unresolvedCount;
    if (n != _failureCount) setState(() => _failureCount = n);
  }

  String _lastSnack = '';
  DateTime _lastSnackAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 统一的分级提示条：图标 + 语义配色 + 圆角阴影，比纯文字更醒目。
  /// [kind]：success=成功 / warn=警告错误 / info=普通信息。
  void _showToast(
    String s, {
    required IconData icon,
    required Color color,
    required Color fg,
    required Duration duration,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        messenger.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurface,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: color,
            behavior: SnackBarBehavior.floating,
            duration: duration,
            elevation: 4,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: fg.withValues(alpha: 0.5)),
            ),
            margin: const EdgeInsets.fromLTRB(20, 0, 20, 22),
          ),
        );
      } catch (_) {
        // 提示失败不影响主流程，错误仍已记入日志页。
      }
    });
  }

  void _warnMsg(String s) {
    // 所有警告同时写结构化日志与 crash log：前者供 UI 检索，后者供诊断包。
    _translateLog.append('warn', s);
    logDiagnostic(s);
    if (mounted) {
      setState(() {
        _issues.insert(0, s);
        _log = '${_stamp()} ⚠ $s\n$_log';
      });
      // 失败/警告同时出现在当前界面，不再只藏进「日志」页。
      // 相同文案 2 秒内不重复弹，避免批量失败时刷屏。
      final now = DateTime.now();
      if (s != _lastSnack ||
          now.difference(_lastSnackAt).inMilliseconds > 2000) {
        _lastSnack = s;
        _lastSnackAt = now;
        // 延到帧后再弹：子页可能在 initState 里就 onWarn，此时 Scaffold 尚未挂载。
        final c = McColors.of(context);
        _showToast(
          s,
          icon: Icons.error_outline,
          color: c.card2,
          fg: c.red,
          duration: const Duration(seconds: 6),
        );
      }
    }
  }

  /// 成功类提示：绿色图标 + 边框，不写入「问题」列表（与 _warnMsg 区分语义）。
  void _noticeMsg(String s) {
    if (!mounted) return;
    _logMsg(s);
    final c = McColors.of(context);
    _showToast(
      s,
      icon: Icons.check_circle_outline,
      color: c.card2,
      fg: c.grass,
      duration: const Duration(seconds: 4),
    );
  }

  /// 一键链路协调器：下载中心把落盘的 Mod JAR 交回来后，
  /// 用当前实例的目录 / 版本，串起「汉化→导出资源包→装进实例」，
  /// 完成后跳回「游戏启动」页，让用户直接开玩。
  Future<void> _localizeAndInstall(String jarPath) async {
    final instanceDir = _resourceStore.minecraftDir;
    if (instanceDir.isEmpty || !Directory(instanceDir).existsSync()) {
      _warnMsg('还没有设置有效的 Minecraft 游戏目录，无法应用汉化包。请先在「游戏启动」里选择目录。');
      return;
    }
    final instance = _launcherKey.currentState?.currentInstance;
    final gameVersion = (instance?.mcVersion ?? '').isEmpty
        ? _cfg.workshopMcVersion
        : instance!.mcVersion;
    final modsDir = '$instanceDir${Platform.pathSeparator}mods';
    _noticeMsg('已开始一键汉化：${jarPath.split(Platform.pathSeparator).last}，请稍候…');
    try {
      final result = await runOneClickLocalize(
        cfg: _cfg,
        modsDir: modsDir,
        instanceDir: instanceDir,
        gameVersion: gameVersion,
        onStage: (stage) => _logMsg('一键汉化：${oneClickStageLabel(stage)}'),
      );
      if (!mounted) return;
      if (!result.ok) {
        _warnMsg('一键汉化未完成：${result.error}');
        return;
      }
      _goTab(9); // 回到游戏启动页
      _noticeMsg(
        '一键完成：汉化 ${result.modCount} 个 Mod（新译 ${result.appliedKeys} 条），'
        '中文资源包已装进游戏并可启动。',
      );
      for (final w in result.warnings) {
        _logMsg('⚠ $w');
      }
      _launcherKey.currentState?.refreshInstances();
    } catch (e) {
      _warnMsg('一键汉化失败：$e');
    }
  }

  void _toggleTheme() {
    final next = Theme.of(context).brightness == Brightness.dark
        ? 'light'
        : 'dark';
    _cfg.themeMode = next;
    _cfg.saveConfig();
    widget.onThemeChanged?.call();
    _logMsg('主题已切换为：${next == 'dark' ? '深色' : '浅色'}');
  }

  void _openDataDir() {
    try {
      Process.start('explorer', [_cfg.dataDir]);
    } catch (_) {}
  }

  void _minimize() => windowManager.minimize();

  void _toggleMaximize() {
    // 乐观更新图标，再下发窗口指令；WindowListener 也会二次校正。
    setState(() => _isMax = !_isMax);
    if (_isMax) {
      windowManager.unmaximize();
    } else {
      windowManager.maximize();
    }
  }

  void _close() => windowManager.close();

  bool get _focusInTextField {
    final focus = FocusManager.instance.primaryFocus;
    return focus != null && focus.context?.widget is EditableText;
  }

  void _goShortcutTab(int index) {
    if (index < 0 || index >= kShortcutTabs.length) return;
    _goTab(kShortcutTabs[index]);
  }

  /// Esc：先收起输入焦点；若当前有正在运行的任务，再触发全局取消。
  /// 各任务页通过自己的取消回调走完异常路径并写回任务中心状态，这里只触发入口。
  void _onEscape() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (TaskRegistry.instance.hasActive) {
      final n = TaskRegistry.instance.cancelAll();
      if (n > 0) _logMsg('已取消 $n 个正在运行的任务');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final c = McColors.of(context);
    final hasWallpaper =
        _cfg.wallpaperPath.isNotEmpty && File(_cfg.wallpaperPath).existsSync();
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        for (var i = 0; i < kShortcutTabs.length; i++)
          SingleActivator(kDigitKeys[i], control: true): () =>
              _goShortcutTab(i),
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          if (_focusInTextField) return;
          _goTab(3); // 资源下载页
        },
        const SingleActivator(LogicalKeyboardKey.f1): () {
          if (_focusInTextField) return;
          _goTab(7); // 设置页内可展开「使用教程」
        },
        const SingleActivator(LogicalKeyboardKey.escape): _onEscape,
      },
      child: Scaffold(
        body: Stack(
          children: [
            if (hasWallpaper)
              Positioned.fill(
                child: Image.file(File(_cfg.wallpaperPath), fit: BoxFit.cover),
              ),
            Positioned.fill(
              child: ColoredBox(
                // 壁纸透明度可调：opacity=0 完全遮住（纯色），=1 完全显示。
                // 默认 0.18 对应历史固定遮罩 0.82，老用户外观不变。
                color: hasWallpaper
                    ? c.shell.withValues(
                        alpha: (1 - _cfg.wallpaperOpacity).clamp(0.0, 1.0),
                      )
                    : c.shell,
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _titleBar(c),
                Expanded(
                  child: Stack(
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _miniRail(c),
                          Container(width: 1, color: c.line),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [Expanded(child: _pageFor(_tab))],
                            ),
                          ),
                        ],
                      ),
                      // 抽屉展开时的遮罩：点空白处收起。
                      if (_drawerGroup >= 0)
                        Positioned.fill(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => setState(() => _drawerGroup = -1),
                            child: Container(color: Colors.black54),
                          ),
                        ),
                      // 抽屉本体：从迷你栏右侧滑出，浮在内容区上。
                      if (_drawerGroup >= 0)
                        Positioned(
                          left: 56,
                          top: 0,
                          bottom: 0,
                          child: _drawer(c),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _titleBar(McColors c) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 46,
      padding: const EdgeInsets.only(left: 14, right: 8),
      decoration: BoxDecoration(
        color: c.bar,
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          // 标题栏主体：可拖拽移动 + 双击最大化/还原。
          // 这部分独占左侧空间，窗口控制按钮不在拖拽区内。
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
              child: Row(
                children: [
                  const McBrandMark(),
                  const SizedBox(width: 9),
                  Text(
                    'MC 模组工坊',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: c.grassSoft,
                      border: Border.all(color: c.grass.withValues(alpha: 0.4)),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'v$kAppVersionShort',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: c.grass,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(height: 22, width: 1, color: c.line2),
                  const SizedBox(width: 12),
                  Text(
                    _titleFor(_tab),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.text2,
                    ),
                  ),
                  const Spacer(),
                ],
              ),
            ),
          ),
          _titleButton(
            c,
            icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            tooltip: isDark ? '切换到浅色主题' : '切换到深色主题',
            onPressed: _toggleTheme,
          ),
          const SizedBox(width: 2),
          _titleButton(
            c,
            icon: Icons.folder_open_outlined,
            tooltip: '打开数据目录',
            onPressed: _openDataDir,
          ),
          const SizedBox(width: 4),
          TaskCenterButton(registry: TaskRegistry.instance),
          const SizedBox(width: 4),
          // 标准窗口控制：最小化 / 最大化·还原 / 关闭。
          _WinCtrlBtn(
            c: c,
            icon: Icons.remove,
            tooltip: '最小化',
            onPressed: _minimize,
          ),
          _WinCtrlBtn(
            c: c,
            icon: _isMax ? Icons.filter_none : Icons.crop_square,
            tooltip: _isMax ? '向下还原' : '最大化',
            onPressed: _toggleMaximize,
          ),
          _WinCtrlBtn(
            c: c,
            icon: Icons.close,
            tooltip: '关闭',
            onPressed: _close,
            isClose: true,
          ),
        ],
      ),
    );
  }

  Widget _titleButton(
    McColors c, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        hoverColor: c.grassSoft.withValues(alpha: 0.45),
        onTap: onPressed,
        child: Container(
          width: 30,
          height: 28,
          alignment: Alignment.center,
          child: Icon(icon, size: 16, color: c.text2),
        ),
      ),
    );
  }

  /// 可展开的导航分组：点击整行展开/收起子项；子项各自跳转对应页签。
  /// 当前页在分组内时整行高亮，避免收起后看不出所在位置。
  Widget _groupNavItem(
    McColors c, {
    required String label,
    required IconData icon,
    required bool expanded,
    required Set<int> activeTabs,
    required VoidCallback onToggle,
    required List<Widget> children,
    int? badge,
  }) {
    final on = activeTabs.contains(_tab);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(6),
          hoverColor: c.grassSoft.withValues(alpha: 0.45),
          onTap: onToggle,
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: on ? c.grassSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Stack(
              children: [
                if (on)
                  Positioned(
                    left: 0,
                    top: 6,
                    bottom: 6,
                    child: Container(width: 2, color: c.grass),
                  ),
                Row(
                  children: [
                    Icon(
                      icon,
                      size: 17,
                      color: on ? c.grass : c.text2.withValues(alpha: 0.72),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: on ? c.text : c.text2,
                          fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (badge != null && badge > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          '$badge',
                          style: TextStyle(fontSize: 10.5, color: c.muted),
                        ),
                      ),
                    Icon(
                      expanded
                          ? Icons.expand_less
                          : Icons.keyboard_arrow_down_outlined,
                      size: 15,
                      color: c.muted,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        if (expanded) ...children,
      ],
    );
  }

  /// 可展开分组内的二级入口：缩进显示，选中态更轻。
  Widget _subNavItem(
    McColors c,
    int index,
    String label,
    IconData icon, {
    int? badge,
  }) {
    final on = _tab == index;
    return InkWell(
      borderRadius: BorderRadius.circular(7),
      hoverColor: c.grassSoft.withValues(alpha: 0.45),
      onTap: () => _goTab(index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        height: 34,
        padding: const EdgeInsets.only(left: 32, right: 10),
        decoration: BoxDecoration(
          color: on ? c.grassSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 14.5,
              color: on ? c.grass : c.text2.withValues(alpha: 0.72),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: on ? c.text : c.text2,
                  fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
            if (badge != null && badge > 0)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Text(
                  '$badge',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 常驻迷你栏：56px，每个导航分组一个小图标 + 底部主题切换。
  /// 当前页所在分组高亮；点图标展开/收起对应抽屉。
  Widget _miniRail(McColors c) {
    return Container(
      width: 56,
      decoration: BoxDecoration(
        color: c.rail,
        border: Border(right: BorderSide(color: c.line)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          for (var i = 0; i < kNavGroups.length; i++) ...[
            _miniRailButton(c, i),
            const SizedBox(height: 6),
          ],
          const Spacer(),
          // 底部：主题切换（沿用标题栏同一回调）。
          Tooltip(
            message: Theme.of(context).brightness == Brightness.dark
                ? '切换到浅色主题'
                : '切换到深色主题',
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              hoverColor: c.grassSoft.withValues(alpha: 0.45),
              onTap: _toggleTheme,
              child: Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                child: Icon(
                  Theme.of(context).brightness == Brightness.dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                  size: 18,
                  color: c.text2,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _miniRailButton(McColors c, int group) {
    final g = kNavGroups[group];
    final on = g.tabs.contains(_tab);
    final expanded = _drawerGroup == group;
    return Tooltip(
      message: g.label,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        hoverColor: c.grassSoft.withValues(alpha: 0.45),
        onTap: () => _toggleDrawer(group),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: on || expanded ? c.grassSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (on || expanded)
                Positioned(
                  left: -8,
                  top: 9,
                  bottom: 9,
                  child: Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: c.grass,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Center(
                child: Icon(
                  g.icon,
                  size: 19,
                  color: on || expanded ? c.grass : c.text2.withValues(alpha: 0.72),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 抽屉：212px，列出当前展开分组的全部入口，沿用原侧栏的导航项组件。
  Widget _drawer(McColors c) {
    final g = kNavGroups[_drawerGroup];
    return Container(
      width: 212,
      decoration: BoxDecoration(
        color: c.rail,
        border: Border(right: BorderSide(color: c.line)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.28),
            blurRadius: 16,
            offset: const Offset(6, 0),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 抽屉标题 + 收起按钮。
          Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.line2)),
            ),
            child: Row(
              children: [
                Text(
                  g.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                    color: c.text2,
                  ),
                ),
                const Spacer(),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  hoverColor: c.grassSoft.withValues(alpha: 0.45),
                  onTap: () => setState(() => _drawerGroup = -1),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 15, color: c.muted),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
              children: _drawerItems(c, _drawerGroup),
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(18, 10, 12, 10),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: c.line2)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _footLine(
                  c,
                  '词库',
                  '$_builtinTermCount 条内置 · ${_cfg.glossary.length} 条我的',
                ),
                _footLine(c, '输出位置', '原 jar 同目录'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 按分组给出抽屉里的入口列表。
  List<Widget> _drawerItems(McColors c, int group) {
    switch (group) {
      case 0: // 开始
        return [
          _navItem(c, 9, '游戏中心', Icons.sports_esports_outlined),
          _navItem(c, 11, '原版游戏', Icons.terrain_outlined),
          _navItem(
            c,
            3,
            '资源下载',
            Icons.download_outlined,
            activeTabs: const {3, 4, 12, 13, 14},
          ),
        ];
      case 1: // 汉化
        return [
          _navItem(c, 10, '汉化工坊', Icons.construction_outlined),
          _navItem(c, 15, '整合包汉化', Icons.translate_outlined),
          _navItem(c, 18, 'FTB 任务翻译', Icons.quiz_outlined),
          _navItem(c, 19, 'Patchouli 手册', Icons.menu_book_outlined),
          _navItem(c, 20, '光影包汉化', Icons.auto_awesome_outlined),
          _navItem(c, 2, '术语表', Icons.language_outlined),
          _groupNavItem(
            c,
            label: '单文件与批量',
            icon: Icons.auto_stories_outlined,
            expanded: _localizeExpanded,
            activeTabs: const {0, 1, 6},
            badge: _batchCount,
            onToggle: () =>
                setState(() => _localizeExpanded = !_localizeExpanded),
            children: [
              _subNavItem(c, 0, '单文件', Icons.description_outlined),
              _subNavItem(
                c,
                1,
                '批量',
                Icons.playlist_play,
                badge: _batchCount,
              ),
              _subNavItem(c, 6, '硬编码', Icons.find_in_page_outlined),
            ],
          ),
        ];
      case 2: // 游戏工具
        return [
          _navItem(c, 16, '存档管理', Icons.save_outlined),
          _navItem(c, 17, 'Mod 体检', Icons.health_and_safety_outlined),
        ];
      default: // 系统
        return [
          _navItem(c, 7, '设置', Icons.settings_outlined),
          _navItem(c, 5, '统计', Icons.insights_outlined),
          _navItem(c, 8, '日志', Icons.terminal, badge: _issues.length),
          _navItem(
            c,
            21,
            '失败与诊断',
            Icons.bug_report_outlined,
            badge: _failureCount,
          ),
        ];
    }
  }

  Widget _footLine(McColors c, String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        children: [
          Text('$k ', style: TextStyle(fontSize: 11, color: c.muted)),
          Expanded(
            child: Text(
              v,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.text2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _navItem(
    McColors c,
    int index,
    String label,
    IconData icon, {
    int? badge,
    Set<int>? activeTabs,
  }) {
    final on = activeTabs != null ? activeTabs.contains(_tab) : _tab == index;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      hoverColor: c.grassSoft.withValues(alpha: 0.45),
      onTap: () => _goTab(index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        height: 40,
        padding: const EdgeInsets.only(left: 9, right: 8),
        decoration: BoxDecoration(
          color: on ? c.grassSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Stack(
          children: [
            // 选中指示条常驻、用宽度动画过渡，切页时平滑滑入而非闪现。
            // 加宽到 3px 并做圆角，模拟 PCL2 左侧导航的竖条语汇。
            Positioned(
              left: 0,
              top: 5,
              bottom: 5,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                width: on ? 3 : 0,
                decoration: BoxDecoration(
                  color: c.grass,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                // 选中项图标带强调色底块，未选中保持线性图标。
                AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    color: on
                        ? c.grass.withValues(alpha: 0.16)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(
                    icon,
                    size: 16,
                    color: on ? c.grass : c.text2.withValues(alpha: 0.72),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: on ? c.text : c.text2,
                      fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                    ),
                  ),
                ),
                if (badge != null && badge > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Text(
                      '$badge',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 所有模块常驻（IndexedStack）：切换只是显隐，不销毁 State。
  /// 这样「批量里加入的 mod 列表」「下载队列」「整合包进度」等
  /// 切到其他模块再切回来都不会被清空（修复此前切模块丢数据的 bug）。
  /// 日志页是 Stateless，每次重建都会读取最新的 _log / _issues，实时性不受影响。
  Widget _pageFor(int tab) {
    // 切页过渡：整个 IndexedStack 淡入 + 轻微右滑进场（借鉴 PCL2 原生切页）。
    // 子页仍是同一棵 IndexedStack 树（ValueKey 固定），State 常驻不被销毁。
    // opacity 下限恒为 0.88：即便窗口未激活导致 Ticker 停摆、动画卡在起点，
    // 页面也不会全透明白屏，最多少了淡入效果，内容始终可见可读。
    return FadeTransition(
      opacity: _pageCtrl.drive(
        Tween<double>(
          begin: 0.88,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
      ),
      child: SlideTransition(
        position: _pageCtrl.drive(
          Tween<Offset>(
            begin: const Offset(0.014, 0),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)),
        ),
        child: IndexedStack(
          index: tab,
          // 懒加载：仅挂载已访问过的页，其余等尺寸占位（PCL 式首开才建）。
          children: lazyBuildPages([
            SingleFileTab(
              key: const ValueKey('single'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              log: _log,
              failureQueue: _failureQueue,
              onFailuresChanged: _refreshFailureCount,
              onOpenDiagnostics: () => _goTab(21),
            ),
            BatchTab(
              key: const ValueKey('batch'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              failureQueue: _failureQueue,
              onFailuresChanged: _refreshFailureCount,
              onOpenDiagnostics: () => _goTab(21),
              onCountChanged: (n) {
                if (mounted && _batchCount != n) {
                  setState(() => _batchCount = n);
                }
              },
            ),
            GlossaryTab(
              key: const ValueKey('glossary'),
              cfg: _cfg,
              onLog: _logMsg,
            ),
            // 索引 3/4：与数据包/资源包/光影包一致，复用下载中心面板，只换初始分类。
            _resourceCenterPanel(CenterKind.mod),
            _resourceCenterPanel(CenterKind.modpack),
            StatsTab(key: const ValueKey('stats'), cfg: _cfg),
            HardcodedTab(
              key: const ValueKey('hardcoded'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            SettingsTab(
              key: const ValueKey('settings'),
              cfg: _cfg,
              onLog: _logMsg,
              onThemeChanged: widget.onThemeChanged,
              // 打包诊断包时实时取主界面最近日志（_log 最新在前）。
              recentLogProvider: () => _log
                  .split('\n')
                  .where((s) => s.trim().isNotEmpty)
                  .take(300)
                  .toList(),
            ),
            LogTab(key: const ValueKey('log'), log: _log, issues: _issues),
            LauncherTab(
              key: _launcherKey,
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onNavigate: (tab) => _goTab(tab),
              pendingModpackPath: _pendingLauncherModpackPath,
            ),
            WorkshopTab(
              key: _workshopKey,
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 11-14：资源获取栏的原版游戏 / 资源包 / 光影 / 数据包入口。
            VanillaDownloadTab(
              key: const ValueKey('vanilla'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onInstalled: () => _launcherKey.currentState?.refreshInstances(),
            ),
            _resourceCenterPanel(CenterKind.resourcepack),
            _resourceCenterPanel(CenterKind.shader),
            _resourceCenterPanel(CenterKind.datapack),
            // 索引 15：整合包汉化工作流（从「资源获取」迁到「汉化工具」）。
            ModpackTab(
              key: const ValueKey('modpack_localize'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onNavigateDownload: () => _goTab(4),
              onOpenWorkshop: (dir) => _openWorkshopWithDir(dir),
              pendingPackPath: _pendingModpackPackPath,
              onInstallInLauncher: (packPath) {
                setState(() => _pendingLauncherModpackPath = packPath);
                _goTab(9);
              },
              // 整合包安装成功后登记进版本管理并即时刷新。
              onModpackInstalled: (dir, name) =>
                  _launcherKey.currentState?.registerInstalledModpack(dir, name, ''),
            ),
            // 索引 16：存档管理（备份 / 还原 / 移除）。
            SavesTab(
              key: const ValueKey('saves'),
              minecraftDir: _minecraftDir,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 17：Mod 健康诊断（缺前置 / 版本 / 加载器 / 重复）。
            ModHealthTab(
              key: const ValueKey('mod_health'),
              minecraftDir: _minecraftDir,
              instance: _launcherKey.currentState?.currentInstance,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onSearchMod: _searchModFromHealth,
            ),
            // 索引 18：FTB Quests 任务文本翻译（实例 config/ftbquests/*.snbt）。
            FtbQuestsTab(
              key: const ValueKey('ftb_quests'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 19：Patchouli 手册翻译（jar 内 patchouli_books 的 en_us JSON → zh_cn）。
            PatchouliTab(
              key: const ValueKey('patchouli'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 20：光影包汉化（只翻译 shaders/lang/en_US.lang，不动 GLSL）。
            ShaderTab(
              key: const ValueKey('shader'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 21：失败队列 / 任务进度快照 / 结构化诊断日志。
            FailureQueueTab(
              key: const ValueKey('failure_diagnostics'),
              cfg: _cfg,
              failureQueue: _failureQueue,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onFailuresChanged: _refreshFailureCount,
            ),
          ], _builtTabs),
        ),
      ),
    );
  }

  /// 资源获取栏各独立入口：统一复用下载中心面板，只是初始分类不同。
  Widget _resourceCenterPanel(CenterKind kind) {
    final s = _resourceStore;
    final mcDir = s.minecraftDir.isNotEmpty
        ? s.minecraftDir
        : '${_cfg.dataDir}${Platform.pathSeparator}.minecraft';
    final modsDir = '$mcDir${Platform.pathSeparator}mods';
    final instance = _launcherKey.currentState?.currentInstance;
    return DownloadCenterPanel(
      key: ValueKey('center_${kind.name}'),
      c: McColors.of(context),
      mcDir: mcDir,
      modsDir: modsDir,
      // 资源获取页：默认下载到 MC 模组工坊安装路径下对应子目录。
      downloadScope: 'resource',
      // Mod 下载跟随当前实例的版本/加载器，其余分类留空不筛选。
      gameVersion: kind == CenterKind.mod ? (instance?.mcVersion ?? '') : '',
      loader: kind == CenterKind.mod ? (instance?.loader ?? '') : '',
      onLog: _logMsg,
      onWarn: _warnMsg,
      onInstalled: _logInstalled,
      // 整合包就地安装成功后登记进游戏中心版本管理并即时刷新。
      onModpackInstalled: (dir, name, ver) =>
          _launcherKey.currentState?.registerInstalledModpack(dir, name, ver),
      // 仅 Mod 分类启用「下载并汉化」一键链路。
      onLocalizeAfterDownload: kind == CenterKind.mod
          ? _localizeAndInstall
          : null,
      // 整合包下载完成后弹窗询问：自带 mod 的包带路径到「整合包汉化」预填。
      // 不再按入口分类限制——面板内可切换分类，回调必须无条件传入才不会丢。
      onModpackDownloaded: (path) {
        setState(() => _pendingModpackPackPath = path);
        _goTab(15);
      },
      // 清单型 mrpack（不含 mods 文件夹）：确认后带包路径到游戏中心安装页。
      onModpackInstallRequested: (path) {
        setState(() => _pendingLauncherModpackPath = path);
        _goTab(9);
      },
      dataDir: _cfg.dataDir,
      cfg: _cfg,
      initialKind: kind,
      // 只给 Mod 下载入口传搜索词（健康诊断「去下载」）。
      searchHint: kind == CenterKind.mod ? _downloadSearchHint : null,
    );
  }

  /// 从 Mod 健康诊断跳到 Mod 下载并预填关键词。
  void _searchModFromHealth(String query) {
    final q = query.trim();
    if (q.isEmpty) return;
    // 先清空再设值，保证同一个词重复点击也能触发 didUpdateWidget 重新搜索。
    setState(() => _downloadSearchHint = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _downloadSearchHint = q);
      _goTab(3);
    });
  }

  /// 从整合包汉化跳到汉化工坊，并把解包目录设为待翻译目录。
  /// 懒加载后 workshop 可能还没挂载，先切页，下一帧再写目录。
  void _openWorkshopWithDir(String dir) {
    _goTab(10);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _workshopKey.currentState?.useInputDir(dir);
    });
  }

  void _logInstalled() => _logMsg('资源已下载到游戏目录');

  static const List<String> _titles = [
    '单文件汉化',
    '批量汉化',
    '术语表',
    'Mod 下载',
    '整合包下载',
    '统计',
    '硬编码扫描',
    '设置',
    '日志',
    '游戏启动',
    '汉化工坊',
    '原版游戏下载',
    '资源包下载',
    '光影包下载',
    '数据包下载',
    '整合包汉化',
    '存档管理',
    'Mod 健康诊断',
    'FTB 任务翻译',
    'Patchouli 手册翻译',
    '光影包汉化',
    // 索引 21：失败与诊断。此前漏项导致点「查看失败项」跳 tab 21 时
    // 标题栏 _titles[21] 越界，release 构建直接灰屏。
    '失败与诊断',
  ];

  /// 标题栏兜底：以后新增页签即使忘了同步 [_titles]，也不会越界灰屏。
  String _titleFor(int index) =>
      index >= 0 && index < _titles.length ? _titles[index] : '工具';
}

/// 标题栏右侧的窗口控制按钮（最小化 / 最大化·还原 / 关闭）。
/// 关闭按钮 hover 时红底白字，贴近 Windows 原生观感。
class _WinCtrlBtn extends StatefulWidget {
  final McColors c;
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool isClose;
  const _WinCtrlBtn({
    required this.c,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.isClose = false,
  });

  @override
  State<_WinCtrlBtn> createState() => _WinCtrlBtnState();
}

class _WinCtrlBtnState extends State<_WinCtrlBtn> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        onTap: widget.onPressed,
        hoverColor: widget.isClose ? Colors.redAccent : c.line2,
        child: Container(
          width: 42,
          height: 46,
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: 15,
            color: widget.isClose && _hover ? Colors.white : c.text2,
          ),
        ),
      ),
    );
  }
}
