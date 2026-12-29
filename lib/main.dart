import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:win32/win32.dart' as win32;

import 'batch_tab.dart';
import 'bq_quest_tab.dart';
import 'script_tab.dart';
import 'core/api_key_store.dart';
import 'core/app_config.dart';
import 'core/diagnostics/crash_logger.dart';
import 'core/fs_probe.dart' show isWritableDir;
import 'core/instance_guard.dart';
import 'core/install_integrity.dart';
import 'core/localized_marker.dart' show LocalizedLedger;
import 'core/easytier_service.dart' show EasyTierController;
import 'core/modpack_resources.dart' show configureCurseForgeApiKey;
import 'core/update_checker.dart' show checkForUpdateWithFallback;
import 'core/update_prompt.dart' show decideStartupUpdatePrompt;
import 'update_dialog.dart' show showUpdateDialog;
import 'core/one_click_flow.dart';
import 'core/backup/snapshot_manager.dart';
import 'core/task_registry.dart';
import 'core/diagnostics/translate_diagnostics.dart';
import 'core/stats/usage_stats.dart';
import 'download_center_panel.dart';
import 'modpack_install_card.dart';
import 'failure_queue_tab.dart';
import 'glossary_tab.dart';
import 'download_manager_panel.dart';
import 'help_center.dart' show HelpCenter;
import 'launcher/instance.dart' show gameDirectoryFor, kIsolationAuto;
import 'launcher/legacy_versions_migration.dart'
    show migrateLegacyVersionsOnStartup;
import 'launcher/launcher_store.dart';
import 'launcher/mod_center.dart';
import 'ftb_quests_tab.dart';
import 'patchouli_tab.dart';
import 'shader_tab.dart';
import 'server_plugin_tab.dart';
import 'hardcoded_tab.dart';
import 'instance_localize_tab.dart';
import 'launcher_tab.dart';
import 'log_tab.dart';
import 'mod_health_tab.dart';
import 'modpack_tab.dart';
import 'pack_share_tab.dart';
import 'saves_tab.dart';
import 'settings_tab.dart';
import 'skin_tab.dart' show SkinTab;
import 'single_file_tab.dart';
import 'stats_tab.dart';
import 'task_center_panel.dart';
import 'ui/cockpit_sidebar.dart';
import 'ui/launch_home.dart';
import 'ui/lazy_pages.dart';
import 'ui/localize_advanced_hub.dart';
import 'ui/skin_craft_page.dart' show SkinCraftPage, SkinCraftStartMode;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/window_maximize.dart' show toggleWindowMaximize;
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

/// 全局快捷键：Ctrl+1~9 切到 9 个常用页面（固定精选，不是抽屉里的前 9 项）。
/// 数组顺序与抽屉分组不完全一致；值是内部 tab 索引，因此并不连续。
const List<int> kShortcutTabs = [9, 11, 3, 10, 15, 16, 17, 7, 8];

/// 抽屉导航的分组定义：迷你栏一个小图标对应一组，点开后抽屉列出该组入口。
/// tabs 覆盖该组所有可能落点（含同组的二级页），用于迷你栏高亮当前所在分组。
class NavGroup {
  final String label;
  final IconData icon;
  final Set<int> tabs;
  const NavGroup({required this.label, required this.icon, required this.tabs});
}

const List<NavGroup> kNavGroups = [
  NavGroup(
    label: '开始',
    icon: Icons.grid_view_outlined,
    tabs: {9, 11, 3, 4, 12, 13, 14, 23, 25},
  ),
  NavGroup(
    label: '汉化',
    icon: Icons.translate_outlined,
    tabs: {10, 15, 18, 19, 20, 2, 0, 1, 6, 32},
  ),
  NavGroup(label: '游戏工具', icon: Icons.construction_outlined, tabs: {16, 17}),
  NavGroup(label: '系统', icon: Icons.tune_outlined, tabs: {7, 5, 8, 21}),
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
  // 安装完整性自检放在最前面：覆盖安装留下的「半套文件」（新 exe 配旧
  // data，或反之）一跑就在引擎层访问违例闪退（Windows 日志里表现为
  // flutter_windows.dll 0xc0000005 / 0xc000041d，Dart 侧拿不到栈）。
  //
  // 判定分三层（见 core/install_integrity.dart 的详细说明）：
  //   1) 文件体积不合格 → 直接拦（这才是真正会闪退的状态）
  //   2) 跨大版本混用 → 拦
  //   3) 同一大版本内的标记差异 → 只记诊断，不阻断启动
  // 第 3 层是这次改的重点：此前「版本字符串不等就拦」误伤了大量无害情形
  // （改了版本号没走完整打包流程、手动换 exe 等），用户只看到「版本不一致」
  // 却不知道哪儿坏了。
  final installBroken = checkInstallIntegrity(
    appVersion: kAppVersionShort,
    warn: (detail) => kInstallWarnings.add(detail),
  );
  if (installBroken != null) {
    showInstallBrokenDialog(installBroken);
    exit(64);
  }
  // app.so 与 flutter_assets 是否来自同一次构建（版本字符串查不出的真损坏）。
  final incoherent = checkBuildCoherence();
  if (incoherent != null) {
    showInstallBrokenDialog(incoherent);
    exit(64);
  }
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
  const windowOptions = WindowOptions(
    size: Size(1280, 820),
    minimumSize: Size(960, 640),
    center: true,
    backgroundColor: Colors.transparent,
    title: 'MC 汉化启动器',
    titleBarStyle: TitleBarStyle.hidden,
  );
  await windowManager.waitUntilReadyToShow(windowOptions, () async {
    // 位置/尺寸先做范围校验：配置文件被写坏（NaN 化整、负得离谱、
    // 或来自多屏拔插后的坐标）时直接 setBounds 会把非法尺寸交给引擎，
    // 在窗口消息里访问越界。超出合理范围就保持默认居中。
    final boundsOk =
        savedW >= 960 &&
        savedH >= 640 &&
        savedW <= 10000 &&
        savedH <= 10000 &&
        savedX.abs() < 32000 &&
        savedY.abs() < 32000;
    if (boundsOk) {
      try {
        await windowManager.setBounds(
          Offset(savedX, savedY) & Size(savedW, savedH),
        );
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
    // 生效词库（内置 46 万 + 用户词）在后台 isolate 里预先合并：首次扫描/翻译
    // 直接命中缓存，避免到用时才在主线程合并、冻结窗口一秒多。
    cfg.prewarmEffectiveGlossary();
    // 汉化台账：让下载校验能 O(1) 认出「这个 jar 已被汉化」，
    // 不再拿原版清单的哈希去判它。
    try {
      LocalizedLedger.init(dir);
    } catch (_) {
      // 台账只是加速与兜底，初始化失败不影响启动。
    }
    // 默认路径不再物化成绝对路径：字段留空，取值时按当前安装目录现算，
    // 换目录（含便携包换盘、换机）自动跟随；设置页输入框用默认值提示显示。
    final launcher = LauncherStore.load(dir);
    final gameRoot = launcher.minecraftDir.isNotEmpty
        ? launcher.minecraftDir
        : '$dir${Platform.pathSeparator}.minecraft';
    // 老版本把整合包安装目录物化成了 <安装目录>/installed 或
    // <安装目录>/.minecraft/installed，先迁到统一游戏根的 versions（只迁移旧默认值）。
    final migrated = cfg.migrateLegacyModpackInstallDir(null);
    // 路径归一化：先搬旧安装根的绝对路径，再清空物化默认值（有顺序依赖）。
    // 收成一个调用点，旧的两个方法仍保留为薄包装供测试使用。
    final normalized = cfg.normalizeInstallPaths(gameDir: gameRoot);
    if (migrated || normalized.changed) {
      cfg.saveConfig();
    }
    // 安装/首次启动时把默认下载目录建好：安装路径/downloads/<类型>、modpacks、
    // 整合包的 .minecraft/versions。幂等且失败不影响启动；游戏中心的版本
    // 目录不在这里创建。
    cfg.ensureDefaultDownloadDirs();
    // 旧空目录清理：老版本把整合包安装根物化到 <安装根>/installed，
    // 迁移后常留下空壳。只删「白名单里、递归 0 文件、且无任何配置引用」的目录，
    // 避免误删外接盘挂载点或玩家自建的同名目录。
    final installBase = AppConfig.appInstallDir(null);
    final legacyCandidates = <String>[
      '$installBase${Platform.pathSeparator}installed',
      '$installBase${Platform.pathSeparator}.minecraft${Platform.pathSeparator}installed',
    ];
    final referenced = <String>{
      launcher.minecraftDir,
      cfg.gameCenterDownloadDir,
      cfg.resourceDownloadDir,
      cfg.modpackDownloadDir,
      cfg.modpackInstallDir,
      for (final e in launcher.gameLibrary) e.root,
    };
    final cleaned = cleanEmptyLegacyDirs(legacyCandidates, referenced);
    for (final log in cleaned.logs) {
      debugPrint(log);
    }
    // API Key 安全存储：先把老配置里残留的明文 Key 迁移进系统凭据库，
    // 再从凭据库注入内存。迁移未确认成功时**绝不**重写 config.json，
    // 否则明文被占位符覆盖、凭据库又没存上，Key 会两头丢失。
    final pendingWarnings = <String>[];
    // 数据目录不可写是「不报错但处处坏」的状态：配置保存被静默吞掉（下次启动
    // 设置全丢）、词库与缓存写不进、下载 Java 直接 errno = 5。这里提前探一次，
    // 明确告诉用户是被谁拦了，而不是等他在某个功能里撞上裸异常。
    if (!isWritableDir(dir)) {
      pendingWarnings.add(
        '应用数据目录无法写入：$dir。'
        '设置、词库与缓存都将无法保存（通常是安全软件的「文件/文件夹保护」'
        '或目录权限被改过）。请把本程序加入白名单后重启，'
        '或改用便携版并把程序放在可写目录。',
      );
    }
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
    // 启动时若换供应商把皮肤模型清空过，不能静默：写进启动告警列表（主界面
    // 首帧后会把它作为警告弹一次并进日志/问题列表）。设置页里的切换另有
    // SnackBar，这里补的是「打开软件设置就不见了」的那条路。
    final skinReset = cfg.takePendingSkinModelReset();
    if (!skinReset.isEmpty) pendingWarnings.add(skinReset.message);
    _startupWarnings.addAll(pendingWarnings);
    // CF Key 独立于翻译凭据库，配置后即可在镜像未同步时回退官方 API。
    configureCurseForgeApiKey(cfg.curseforgeApiKey);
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
      title: 'MC 汉化启动器',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: kLocDelegates,
      supportedLocales: kSupportedLocales,
      theme: buildMcTheme(
        Brightness.light,
        accent: mcAccentFromString(cfg.accentColor),
        surface: mcSurfaceToneFromString(cfg.surfaceColor),
        textTone: mcTextToneFromString(cfg.textColor),
        customSurfaceHex: cfg.surfaceCustomHex,
        customAccentHex: cfg.accentCustomHex,
        cardRadius: cfg.uiCardRadius,
      ),
      darkTheme: buildMcTheme(
        Brightness.dark,
        accent: mcAccentFromString(cfg.accentColor),
        surface: mcSurfaceToneFromString(cfg.surfaceColor),
        textTone: mcTextToneFromString(cfg.textColor),
        customSurfaceHex: cfg.surfaceCustomHex,
        customAccentHex: cfg.accentCustomHex,
        cardRadius: cfg.uiCardRadius,
      ),
      themeMode: themeMode,
      // 字号缩放用 MediaQuery 覆盖所有硬编码 fontSize 的控件；
      // 缩放为 1 时原样透传，不影响现有布局。
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        if (cfg.uiTextScale == 1.0) return child ?? const SizedBox.shrink();
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.linear(cfg.uiTextScale)),
          child: child ?? const SizedBox.shrink(),
        );
      },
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

  /// 定稿导航：默认落在 PCL 风格启动首页。旧工作台仍保留为可选页面，
  /// 但不再承担静态快捷入口；真正的高频动作直接出现在首页。
  int _tab = 22;

  /// 已访问过的页签集合。IndexedStack 只对这些页挂载真实 widget，
  /// 其余用等尺寸空白占位——借鉴 PCL2「页面首次打开才创建」：
  /// 启动不再一次性构建 20 个页面（各页 initState/build 里藏着目录扫描、
  /// 词库合并、网络探测等重活），首屏时间大幅缩短；访问过的页继续保持
  /// State 常驻，切回来数据不丢。默认页 22（工作台）启动时即构建。
  /// 首页需要从既有启动器状态读取当前实例并触发真实启动，所以隐藏常驻
  /// 游戏中心（9）；其余页面仍按首次访问懒加载。
  final Set<int> _builtTabs = {22, 9};

  /// 切页过渡动画：切 tab 时重播一次「淡入 + 轻微位移」，
  /// 让瞬切的 IndexedStack 有可见的切换反馈。与子页 State 常驻互不冲突。
  late final AnimationController _pageCtrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
  );
  int _batchCount = 0;
  String _log = '';

  /// 还没并进 [_log] 的日志行（最新在前）。
  ///
  /// 流水线一秒能打十几条日志，旧实现每条都 `setState` 一次，整页重建 +
  /// 一个新字符串拼接整份历史；日志涨到几万行后，单次拼接就是几百 KB 的
  /// 分配，GC 频繁触发，界面就一顿一顿。现在先进缓冲，120 ms 合并提交一次。
  String _logPending = '';
  Timer? _logFlushTimer;

  /// [_log] 只保留最近这么多字符（约 2000 行），防止字符串无限变长。
  static const int _maxLogChars = 400000;

  /// 「运行提示」最多留这么多条，超出丢最旧的。
  static const int _maxIssues = 400;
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

  final GlobalKey<LaunchHomeState> _homeKey = GlobalKey<LaunchHomeState>();

  /// 驾驶舱侧栏：false=212px 展开（默认），true=56px 折叠。
  bool _sidebarCollapsed = false;

  /// 侧栏四个分组的展开状态（默认全展开，点分组标题可单独收起）。
  Set<int> _expandedGroups = {0, 1, 2, 3};

  /// 汉化工坊句柄：整合包汉化解包后可把目录直接带过去翻译。
  final GlobalKey<BatchTabState> _batchKey = GlobalKey<BatchTabState>();

  /// 「资源获取 → 整合包下载」完成后带入汉化页的包路径。
  String? _pendingModpackPackPath;

  /// 资源获取栏（Mod/整合包/数据包/资源包/光影）复用的下载中心面板所需启动器设置。
  late LauncherStore _resourceStore;

  /// Mod 健康诊断「去下载」时，带给 Mod 下载面板的预填搜索词。
  String? _downloadSearchHint;

  /// 当前游戏根目录，供存档管理 / Mod 诊断使用（与下载中心同一来源）。
  String get _minecraftDir => _resourceStore.minecraftDir.isNotEmpty
      ? _resourceStore.minecraftDir
      : '${_cfg.dataDir}${Platform.pathSeparator}.minecraft';

  /// 启动时整理旧布局：`<安装目录>\versions` → `<安装目录>\.minecraft\versions`。
  ///
  /// 只动「安装目录下那个老 versions」：同卷 rename、同名不覆盖、失败保留原文件。
  /// 迁移后重新加载 store 副本，避免各页仍拿旧目录。
  void _migrateLegacyVersionsOnStartup() {
    try {
      final r = migrateLegacyVersionsOnStartup(dataDir: _cfg.dataDir);
      if (r.moved == 0 && r.skipped == 0 && r.failed == 0) return;
      _resourceStore = LauncherStore.load(_cfg.dataDir);
      final parts = <String>[
        if (r.moved > 0) '已迁入 ${r.moved} 个版本',
        if (r.skipped > 0) '${r.skipped} 个同名版本保留在原处',
        if (r.failed > 0) '${r.failed} 个移动失败（${r.error}）',
      ];
      _logMsg(
        '旧版目录整理：${parts.join('，')}'
        ' → ${AppConfig.defaultMinecraftRoot()}',
      );
    } catch (e) {
      // 迁移失败不能让启动挂掉：版本仍在原处，只是目录没统一。
      _warnMsg('旧版目录整理失败：$e');
    }
  }

  /// 存档页要看的目录：隔离生效时是版本目录（存档/资源都落在这里），
  /// 否则是游戏根。取不到实例就退回游戏根。
  String _effectiveGameDirForSaves() {
    final st = _launcherKey.currentState;
    final inst = st?.currentInstance;
    if (st == null || inst == null) return _minecraftDir;
    return gameDirectoryFor(_minecraftDir, inst, st.versionIsolationForUi);
  }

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
    // 旧布局整理：把 `<安装目录>\versions` 并入 `<安装目录>\.minecraft\versions`。
    // 必须在首帧前做——启动页/原版页都可能直接读游戏目录，晚做会出现
    // 「版本还在旧位置、界面按新根找」的空窗。同卷 rename，几十个版本也很快。
    _migrateLegacyVersionsOnStartup();
    // 首帧直接处于终态，避免初始页面从透明淡入；后续切页才重播动画。
    _pageCtrl.value = 1;
    // 监听窗口最大/还原，刷新标题栏右上角图标。
    windowManager.addListener(this);
    windowManager.isMaximized().then((v) {
      if (mounted && v != _isMax) setState(() => _isMax = v);
    });
    // 启动时恢复上次最大化状态：等首帧事件循环跑起来再发 SC_MAXIMIZE，
    // 在 waitUntilReadyToShow 阶段窗口未进入消息循环，最大化消息会被丢弃。
    if (_cfg.windowMaximized) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await Future<void>.delayed(const Duration(milliseconds: 80));
        if (!mounted) return;
        try {
          if (!await windowManager.isMaximized()) {
            await windowManager.maximize();
          }
        } catch (_) {}
      });
    }
    // 首次启动引导与启动期告警：等首帧渲染完再弹，避免遮住 loading。
    // 标记落盘由 showWelcomeIfNeeded 负责，任意退出方式都只弹一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final w in widget.startupWarnings) {
        _warnMsg(w);
      }
      _maybeShowWelcome();
      _scheduleStartupUpdateCheck();
    });
  }

  /// 启动后延迟检查更新：不阻塞首屏，网络失败静默（只记运行日志）。
  ///
  /// 与首次启动引导错开 3 秒，避免两个弹窗叠在一起。
  void _scheduleStartupUpdateCheck() {
    if (!_cfg.autoCheckUpdate) return;
    _updateCheckTimer?.cancel();
    _updateCheckTimer = Timer(const Duration(seconds: 3), _checkStartupUpdate);
  }

  Future<void> _checkStartupUpdate() async {
    if (!mounted) return;
    try {
      final info = await checkForUpdateWithFallback(
        _cfg.updateUrl,
        kAppVersionShort,
      );
      if (!mounted) return;
      final decision = decideStartupUpdatePrompt(
        autoCheckEnabled: _cfg.autoCheckUpdate,
        currentVersion: kAppVersionShort,
        ignoredVersion: _cfg.ignoredUpdateVersion,
        info: info,
      );
      if (!decision.shouldPrompt || info == null) {
        _logMsg('启动更新检查：${decision.reason}');
        return;
      }
      // 首次启动引导还没关时不要叠弹窗；下次启动还会再检查。
      if (Navigator.of(context).canPop()) {
        _logMsg('启动更新检查：跳过（已有引导弹窗未关闭）');
        return;
      }
      await showUpdateDialog(
        context: context,
        info: info,
        currentVersion: kAppVersionShort,
        dataDir: _cfg.dataDir,
        onLog: _logMsg,
        onIgnoreVersion: (version) async {
          _cfg
            ..ignoredUpdateVersion = version
            ..saveConfig();
          _logMsg('已忽略更新提醒：v$version');
        },
      );
    } catch (e) {
      // 启动期网络失败很常见（离线、公司防火墙、CDN 抖动），静默处理，
      // 只在运行日志留痕，不弹窗打扰。用户仍可在设置页手动检查。
      _logMsg('启动更新检查跳过：${e.toString()}');
    }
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
        _goTab(1);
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
    _updateCheckTimer?.cancel();
    // 退出前把待落盘的窗口状态写入，避免最后一次拖拽丢失。
    _windowSaveTimer?.cancel();
    unawaited(_saveWindowState());
    _logFlushTimer?.cancel();
    // 退出时清理提权的 EasyTier core：它是独立进程，父进程退出后不会自动
    // 结束，残留会占住 RPC 端口与 TUN，下次建房连到上一个房间的僵尸网络。
    unawaited(EasyTierController.stopAllOnExit());
    _pageCtrl.dispose();
    super.dispose();
  }

  /// 统一切页入口：切 tab 时重播淡入动画，给出可见的切换反馈。
  /// 首次访问的目标页在这里登记，下一次 build 才真正创建它的 widget。
  void _goTab(int index) {
    if (index == 22) {
      // 从皮肤库或创作页回到首页时重新读取当前皮肤；不重建 WebView。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _homeKey.currentState?.refreshSkin();
      });
    }
    if (index == _tab) return;
    setState(() {
      _builtTabs.add(index);
      _tab = index;
    });
    _pageCtrl.forward(from: 0);
  }

  /// 定稿四区主导航的归属。一个旧页面只属于一个一级区，二级入口再负责
  /// 直达；全局设置与帮助由顶栏固定图标进入，不与业务模块争抢层级。
  String? _areaForTab(int tab) {
    // 9 是启动器宿主页：独立联机视图高亮「联机」，其余（首页/工作台）归「启动」。
    if (tab == 9) {
      return (_launcherKey.currentState?.standaloneMultiplayerUi ?? false)
          ? 'multiplayer'
          : 'launch';
    }
    if (const {22, 25}.contains(tab)) return 'launch';
    if (const {3, 4, 12, 13, 14, 11}.contains(tab)) return 'download';
    if (const {
      0,
      1,
      15,
      18,
      19,
      20,
      26,
      27,
      28,
      2,
      6,
      30,
      31,
      32,
    }.contains(tab)) {
      return 'localize';
    }
    if (const {23, 16, 17, 5, 8, 21, 29}.contains(tab)) return 'tools';
    return null;
  }

  void _goArea(String area) {
    switch (area) {
      case 'launch':
        _goTab(22);
      case 'download':
        _goTab(3);
      case 'multiplayer':
        final launcher = _launcherKey.currentState;
        if (launcher == null) {
          _goTab(9);
          return;
        }
        final wasOnLauncher = _tab == 9;
        launcher.enterStandaloneMultiplayerFromHome();
        if (wasOnLauncher) {
          // 已在启动器宿主页（工作台/账户页）时 _goTab 会提前返回，
          // 手动重建外壳让顶栏高亮立即切到「联机」。
          setState(() {});
          _pageCtrl.forward(from: 0);
        } else {
          _goTab(9);
        }
      case 'localize':
        _goTab(1);
      case 'tools':
        _goTab(23);
    }
  }

  /// 首页「编辑外观 / 皮肤工坊」直接打开既有创作页的对应路径，不复制
  /// 任何生成、换色或手绘逻辑。返回首页后刷新真实 3D 舞台。
  Future<void> _openSkinCraft(SkinCraftStartMode mode) async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => SkinCraftPage(
          cfg: _cfg,
          onLog: _logMsg,
          onWarn: _warnMsg,
          onSaved: () => _homeKey.currentState?.refreshSkin(),
          startMode: mode,
          autoOpenEditor: mode == SkinCraftStartMode.edit,
          onOpenAccount: () {
            _launcherKey.currentState?.showAccountPage();
            _goTab(9);
          },
        ),
      ),
    );
    if (!mounted) return;
    if (result == 'library') {
      _openSkinLibrary();
    }
    await _homeKey.currentState?.refreshSkin();
  }

  void _openSkinLibrary() => _goTab(25);

  LaunchHomeSnapshot _homeSnapshot() {
    final state = _launcherKey.currentState;
    final inst = state?.currentInstance;
    final username = _resourceStore.username.trim();
    if (inst == null) {
      return LaunchHomeSnapshot(
        username: username,
        instanceName: '',
        instanceMeta: '尚未选择游戏实例',
        ready: false,
        running: state?.homeRunning ?? false,
        preparing: state?.homePreparing ?? false,
        preparationMessage: state?.homePreparationMessage ?? '',
      );
    }
    return LaunchHomeSnapshot(
      username: username,
      instanceName: state?.selectedInstanceTitle ?? inst.displayName,
      instanceMeta: state?.selectedInstanceMeta ?? '',
      ready: inst.launchable,
      running: state?.homeRunning ?? false,
      preparing: state?.homePreparing ?? false,
      preparationMessage: state?.homePreparationMessage ?? '',
    );
  }

  /// 驾驶舱侧栏：212px ↔ 56px。
  void _toggleSidebar() =>
      setState(() => _sidebarCollapsed = !_sidebarCollapsed);

  /// 侧栏分组：点标题单独展开/收起，互不影响。
  // ignore: unused_element
  void _toggleGroup(int group) {
    setState(() {
      _expandedGroups = _expandedGroups.contains(group)
          ? _expandedGroups.difference({group})
          : {..._expandedGroups, group};
    });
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
  Timer? _updateCheckTimer;

  /// 窗口拖拽/缩放会高频触发，防抖 600ms 后再写入配置。
  ///
  /// 最大化时不要把全屏后的窗口尺寸当成普通尺寸写回配置，否则下次启动
  /// 记录的「还原尺寸」就等于全屏，点还原按钮会看起来完全没反应。
  void _scheduleWindowSave() {
    _windowSaveTimer?.cancel();
    _windowSaveTimer = Timer(const Duration(milliseconds: 600), () {
      unawaited(_saveWindowState());
    });
  }

  Future<void> _saveWindowState() async {
    try {
      final isMax = await windowManager.isMaximized();
      if (!isMax) {
        final bounds = await windowManager.getBounds();
        _cfg
          ..windowX = bounds.left
          ..windowY = bounds.top
          ..windowWidth = bounds.width
          ..windowHeight = bounds.height;
      }
      _cfg.windowMaximized = isMax;
      _cfg.saveConfig();
    } catch (_) {}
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
    _appendLogLine(s);
  }

  /// 日志先进缓冲，120 ms 合并提交一次 [_log]。
  ///
  /// 直接 `setState(() => _log = '<新行>\n$_log')` 有两个坑：一是每条日志
  /// 都重建整页；二是字符串不可变，每次拼接都要把整份历史复制一遍，日志越
  /// 长单次分配越大，几万行后每次都是几百 KB 的短命对象，GC 被迫频繁跑
  /// major collection，界面就一顿一顿——这跟系统还剩多少物理内存无关。
  void _appendLogLine(String line) {
    if (!mounted) return;
    _logPending = '${_stamp()} $line\n$_logPending';
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 120), () {
      _logFlushTimer = null;
      if (!mounted) return;
      setState(() {
        _log = _trimLog('$_logPending$_log');
        _logPending = '';
      });
    });
  }

  /// 只保留最近 [_maxLogChars] 个字符（按行对齐），防止字符串无限变长。
  static String _trimLog(String s) {
    if (s.length <= _maxLogChars) return s;
    final cut = s.indexOf('\n', s.length - _maxLogChars);
    return cut > 0 ? s.substring(0, cut) : s.substring(s.length - _maxLogChars);
  }

  /// 立即把缓冲并进 [_log]：导出诊断包、复制日志时用，别丢最后几条。
  String _flushLogNow() {
    if (_logPending.isEmpty) return _log;
    _log = _trimLog('$_logPending$_log');
    _logPending = '';
    _logFlushTimer?.cancel();
    _logFlushTimer = null;
    return _log;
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
        // 提示列表同样封顶：批量失败时几百条全留在内存里，日志页每次
        // build 还要重新过滤一遍，越用越卡。
        if (_issues.length > _maxIssues) {
          _issues.removeRange(_maxIssues, _issues.length);
        }
      });
      _appendLogLine('⚠ $s');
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

  Future<void> _toggleMaximize() async {
    // 以真实窗口状态为准；还原后 WindowListener 也会二次校正。
    await toggleWindowMaximize();
    final isMax = await windowManager.isMaximized();
    if (mounted && isMax != _isMax) setState(() => _isMax = isMax);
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

  /// 壁纸层：直接铺图，不做高斯模糊（毛玻璃已移除）。
  /// 文字对比度由上层遮罩的透明度控制，壁纸不再被模糊成色块。
  Widget _wallpaperLayer() => Image.file(
    File(_cfg.wallpaperPath),
    fit: BoxFit.cover,
    gaplessPlayback: true,
  );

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
          _goTab(24); // 帮助中心（分类 / 搜索 / FAQ）
        },
        const SingleActivator(LogicalKeyboardKey.escape): _onEscape,
      },
      child: Scaffold(
        body: Stack(
          children: [
            if (hasWallpaper) Positioned.fill(child: _wallpaperLayer()),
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
                _modernTitleBar(c),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_areaNeedsSecondaryNav(_tab)) _areaNavigation(c),
                      Expanded(child: _pageFor(_tab)),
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

  bool _areaNeedsSecondaryNav(int tab) {
    final area = _areaForTab(tab);
    return area == 'download' || area == 'localize' || area == 'tools';
  }

  /// 定稿主外壳：蓝色顶栏只保留启动、下载、汉化、工具四区，设置与帮助
  /// 固定在右侧。旧侧栏不再常驻，也不再出现两个折叠按钮或两个主题按钮。
  Widget _modernTitleBar(McColors c) {
    final area = _areaForTab(_tab);
    Widget areaButton(String id, IconData icon, String label) {
      final active = area == id;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: TextButton.icon(
          key: Key('top_area_$id'),
          onPressed: () => _goArea(id),
          icon: Icon(icon, size: 21),
          label: Text(label),
          style: TextButton.styleFrom(
            foregroundColor: active ? c.topBarEnd : c.onTopBar,
            backgroundColor: active ? c.onTopBar : Colors.transparent,
            minimumSize: const Size(0, 42),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }

    return Container(
      height: 64,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [c.topBarStart, c.topBarEnd],
        ),
      ),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => windowManager.startDragging(),
            onDoubleTap: _toggleMaximize,
            child: Padding(
              padding: const EdgeInsets.only(left: 24, right: 20),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.asset(
                      'assets/brand.png',
                      width: 37,
                      height: 37,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Text(
                    'MC 汉化启动器',
                    style: TextStyle(
                      color: c.onTopBar,
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: .2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 38),
          areaButton('launch', Icons.play_arrow_rounded, '启动'),
          areaButton('multiplayer', Icons.groups_rounded, '联机'),
          areaButton('download', Icons.download_rounded, '下载'),
          areaButton('localize', Icons.translate_rounded, '汉化'),
          areaButton('tools', Icons.tune_rounded, '工具'),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
              child: const SizedBox.expand(),
            ),
          ),
          Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: c.onTopBar.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Center(
              child: TaskCenterButton(
                registry: TaskRegistry.instance,
                compact: true,
                foregroundColor: c.onTopBar,
                badgeBackgroundColor: c.onTopBar,
                badgeForegroundColor: c.topBarEnd,
              ),
            ),
          ),
          const SizedBox(width: 4),
          _TopBarIconButton(
            key: const Key('top_settings'),
            icon: Icons.settings_outlined,
            tooltip: '应用设置',
            active: _tab == 7,
            onTap: () => _goTab(7),
          ),
          _TopBarIconButton(
            key: const Key('top_help'),
            icon: Icons.help_outline_rounded,
            tooltip: '帮助中心（F1）',
            active: _tab == 24,
            onTap: () => _goTab(24),
          ),
          const SizedBox(width: 3),
          _WinCtrlBtn(icon: Icons.remove, tooltip: '最小化', onPressed: _minimize),
          _WinCtrlBtn(
            icon: _isMax ? Icons.filter_none : Icons.crop_square,
            tooltip: _isMax ? '向下还原' : '最大化',
            onPressed: _toggleMaximize,
          ),
          _WinCtrlBtn(
            icon: Icons.close,
            tooltip: '关闭',
            onPressed: _close,
            isClose: true,
          ),
        ],
      ),
    );
  }

  /// 汉化区页头：效果图 19–24 共用的标题区 + 任务 / 高级内容 / 术语与规则 /
  /// 翻译服务四页签；旧任务入口（当前实例 / 单文件 / 批量 / 整合包）收进「任务」
  /// 下的对象切换条，原有 key 与页面跳转全部保留。
  Widget _localizeAreaNav(McColors c) {
    const taskTabs = {32, 0, 1, 15};
    final taskActive = taskTabs.contains(_tab);
    Widget tab(
      String label, {
      required bool active,
      Key? key,
      VoidCallback? onTap,
    }) {
      return InkWell(
        key: key,
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? c.grass : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? c.grassDeep : c.text2,
            ),
          ),
        ),
      );
    }

    Widget taskChip(String label, int tab, String key, IconData icon) {
      final active = _tab == tab;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: InkWell(
          key: Key(key),
          borderRadius: BorderRadius.circular(15),
          onTap: () => _goTab(tab),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: active ? c.grassSoft : c.card,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: active
                    ? c.grass.withValues(alpha: 0.45)
                    : c.line2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: active ? c.grassDeep : c.text2,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? c.grassDeep : c.text2,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    const advancedTabs = {18, 19, 20, 26, 27, 28, 6};
    return Container(
      decoration: BoxDecoration(
        color: c.card.withValues(alpha: 0.55),
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '汉化',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '选好对象后直接开始。扫描、预检、质检和手动导出都可以按需展开。',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: c.line2),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 7, color: c.grass),
                    const SizedBox(width: 6),
                    Text(
                      '上次任务已保存，可继续',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.text2,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              tab('任务', active: taskActive, onTap: () => _goTab(1)),
              const SizedBox(width: 22),
              tab(
                '高级内容',
                active: _tab == 30 || advancedTabs.contains(_tab),
                key: const Key('subnav_localize_advanced'),
                onTap: () => _goTab(30),
              ),
              const SizedBox(width: 22),
              tab(
                '术语与规则',
                active: _tab == 2,
                key: const Key('subnav_localize_glossary'),
                onTap: () => _goTab(2),
              ),
              const SizedBox(width: 22),
              tab(
                '翻译服务',
                active: _tab == 31,
                key: const Key('subnav_localize_settings'),
                onTap: () => _goTab(31),
              ),
            ],
          ),
          if (taskActive) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                taskChip(
                  '实例',
                  32,
                  'subnav_localize_instance',
                  Icons.sports_esports_outlined,
                ),
                taskChip(
                  'JAR 文件',
                  0,
                  'subnav_localize_single',
                  Icons.description_outlined,
                ),
                taskChip(
                  '批量 JAR',
                  1,
                  'subnav_localize_batch',
                  Icons.folder_copy_outlined,
                ),
                taskChip(
                  '整合包',
                  15,
                  'subnav_localize_modpack',
                  Icons.inventory_2_outlined,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 四区下的轻量二级导航。高级汉化工具收在一个菜单里，避免再次把 12 个
  /// 专业格式平铺回主导航；每个旧页面仍保留唯一的可达入口。
  Widget _areaNavigation(McColors c) {
    final area = _areaForTab(_tab);
    if (area == 'localize') return _localizeAreaNav(c);
    final items = <Widget>[];
    Widget link(String label, int tab, {String? key}) {
      return _AreaNavButton(
        key: key == null ? null : Key(key),
        label: label,
        active: _tab == tab,
        onTap: () => _goTab(tab),
      );
    }

    if (area == 'download') {
      items.add(link('资源中心', 3, key: 'subnav_resources'));
      items.add(link('安装游戏', 11, key: 'subnav_install_game'));
    } else if (area == 'tools') {
      items.add(link('活动与下载', 23, key: 'subnav_activity'));
      items.add(link('存档与备份', 16, key: 'subnav_saves'));
      items.add(link('打包与分发', 29, key: 'subnav_pack_share'));
      items.add(link('运行与诊断', 21, key: 'subnav_diagnostics'));
      items.add(link('统计', 5, key: 'subnav_stats'));
    } else if (area == 'localize') {
      items.add(link('单文件', 0, key: 'subnav_localize_single'));
      items.add(link('批量', 1, key: 'subnav_localize_batch'));
      items.add(link('整合包', 15, key: 'subnav_localize_modpack'));
      const advancedTabs = {18, 19, 20, 26, 27, 28, 6};
      final advancedActive = advancedTabs.contains(_tab);
      items.add(
        PopupMenuButton<int>(
          key: const Key('subnav_localize_advanced'),
          tooltip: '高级内容',
          onSelected: _goTab,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 18, child: Text('FTB Quests 任务')),
            PopupMenuItem(value: 19, child: Text('Patchouli 手册')),
            PopupMenuItem(value: 20, child: Text('光影语言文件')),
            PopupMenuItem(value: 26, child: Text('服务器插件')),
            PopupMenuItem(value: 27, child: Text('BetterQuesting / HQM 任务书')),
            PopupMenuItem(value: 28, child: Text('KubeJS / CraftTweaker 脚本')),
            PopupMenuItem(value: 6, child: Text('硬编码与元数据')),
          ],
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: advancedActive ? c.grassSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  advancedActive ? '高级内容 · ${_titleFor(_tab)}' : '高级内容',
                  style: TextStyle(
                    color: advancedActive ? c.grassDeep : c.text2,
                    fontSize: 12.5,
                    fontWeight: advancedActive
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 3),
                const Icon(Icons.arrow_drop_down_rounded, size: 18),
              ],
            ),
          ),
        ),
      );
      items.add(const SizedBox(width: 6));
      items.add(link('术语与规则', 2, key: 'subnav_localize_glossary'));
      items.add(link('全局设置', 7, key: 'subnav_localize_settings'));
    }

    return Container(
      height: 43,
      decoration: BoxDecoration(
        color: c.card.withValues(alpha: 0.55),
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(mainAxisSize: MainAxisSize.min, children: items),
        ),
      ),
    );
  }

  // ignore: unused_element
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
          // 左上角抽屉按钮：切换侧栏展开/收起（与侧栏顶部的汉堡按钮同一动作）。
          // 放在拖拽区之外，避免点击被窗口拖动吞掉。
          Tooltip(
            message: _sidebarCollapsed ? '展开侧栏' : '收起侧栏',
            child: InkWell(
              key: const Key('cockpit_drawer_toggle'),
              borderRadius: BorderRadius.circular(6),
              hoverColor: c.grassSoft.withValues(alpha: 0.45),
              onTap: _toggleSidebar,
              child: Container(
                width: 30,
                height: 28,
                alignment: Alignment.center,
                child: Icon(Icons.menu, size: 18, color: c.text2),
              ),
            ),
          ),
          const SizedBox(width: 8),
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
                    'MC 汉化启动器',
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
          _WinCtrlBtn(icon: Icons.remove, tooltip: '最小化', onPressed: _minimize),
          _WinCtrlBtn(
            icon: _isMax ? Icons.filter_none : Icons.crop_square,
            tooltip: _isMax ? '向下还原' : '最大化',
            onPressed: _toggleMaximize,
          ),
          _WinCtrlBtn(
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
              key: _batchKey,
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
              initialSection: SettingsSection.appearance,
              cfg: _cfg,
              onLog: _logMsg,
              onThemeChanged: widget.onThemeChanged,
              onOpenHelp: () => _goTab(24),
              // 打包诊断包时实时取主界面最近日志（_log 最新在前）。
              // 先 flush 缓冲，否则最近 120 ms 内打的日志会漏进诊断包。
              recentLogProvider: () => _flushLogNow()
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
              onModpackInstall: (packPath) =>
                  _openModpackInstallDialog(packPath: packPath),
              onSearchMod: _searchModFromHealth,
              onOpenSkinEdit: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.edit)),
              onOpenSkinCraft: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.ai)),
              // 启动页改写过 launcher.json（迁移游戏根 / 切目录）后回读副本，
              // 否则存档、体检、资源下载仍用迁移前的目录。
              onStoreChanged: () {
                if (!mounted) return;
                setState(
                  () => _resourceStore = LauncherStore.load(_cfg.dataDir),
                );
              },
            ),
            WorkshopTab(
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onOpenJar: () => _goTab(0),
              onOpenModpack: () => _goTab(15),
            ),
            // 索引 11-14：资源获取栏的原版游戏 / 资源包 / 光影 / 数据包入口。
            VanillaDownloadTab(
              key: const ValueKey('vanilla'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onInstalled: () => _launcherKey.currentState?.refreshInstances(),
              // 装完直接登记进版本管理并选中：和整合包安装一样，回列表就能启动。
              onVersionInstalled: (dir, id) => _launcherKey.currentState
                  ?.registerInstalledVersion(dir, versionId: id),
              // 获取加载器后切到新版本，当前实例立即生效。
              onLoaderInstalled: (id) =>
                  _launcherKey.currentState?.selectVersion(id),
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
              onInstallInLauncher: (packPath) =>
                  _openModpackInstallDialog(packPath: packPath),
            ),
            // 索引 16：存档管理（备份 / 还原 / 移除）。
            SavesTab(
              key: const ValueKey('saves'),
              // 隔离版本的存档在 versions/<id>/saves，不在游戏根：这里传
              // 「该实例实际使用的游戏目录」，否则备份页会显示「没有存档」。
              minecraftDir: _effectiveGameDirForSaves(),
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 17：Mod 健康诊断（缺前置 / 版本 / 加载器 / 重复）。
            ModHealthTab(
              key: const ValueKey('mod_health'),
              minecraftDir: _minecraftDir,
              instance: _launcherKey.currentState?.currentInstance,
              isolation:
                  _launcherKey.currentState?.versionIsolationForUi ??
                  kIsolationAuto,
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
              logText: _log,
            ),
            // 索引 22：定稿的 PCL 风格启动首页。左侧启动与实例仍调用原
            // LauncherTabState，右侧是真实 WebView2 3D 皮肤舞台。
            LaunchHomePage(
              key: _homeKey,
              cfg: _cfg,
              snapshotProvider: _homeSnapshot,
              onLaunch: () async {
                final state = _launcherKey.currentState;
                if (state == null) {
                  _warnMsg('启动器尚未初始化，请从“版本选择”重新打开游戏中心。');
                  return;
                }
                await state.launchFromHome();
              },
              onStop: () async {
                await _launcherKey.currentState?.stopFromHome();
              },
              onVersionSelect: () =>
                  unawaited(_launcherKey.currentState?.showInstanceDrawer()),
              onInstanceSettings: () {
                _launcherKey.currentState?.showInstanceWorkspace(tab: 2);
                _goTab(9);
              },
              onAccount: () {
                _launcherKey.currentState?.showAccountPage();
                _goTab(9);
              },
              onOpenSkinLibrary: _openSkinLibrary,
              onOpenSkinEdit: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.edit)),
              onOpenSkinCraft: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.ai)),
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 23：独立下载管理页，与任务中心互补（下载专用视图）。
            DownloadManagerPanel(
              key: const ValueKey('download_manager'),
              onLog: _logMsg,
              onNavigate: (tab) => _goTab(tab),
            ),
            // 索引 24：帮助中心，F1 与设置页共用同一份教程数据。
            HelpCenter(
              key: const ValueKey('help_center'),
              onNavigate: (tab) => _goTab(tab),
              recentLogProvider: _flushLogNow,
            ),
            // 索引 25：全局皮肤管理（开始栏入口）。
            SkinTab(
              key: const ValueKey('skin'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onBack: () => _goTab(22),
              onOpenAccount: () {
                _launcherKey.currentState?.showAccountPage();
                _goTab(9);
              },
              onOpenEdit: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.edit)),
              onOpenCraft: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.ai)),
            ),
            // 索引 26：服务器插件汉化（plugin.yml / config / messages 里的文案）。
            ServerPluginTab(
              key: const ValueKey('server_plugin'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 27：任务书汉化（BetterQuesting / HQM 的 JSON 任务文案）。
            BqQuestTab(
              key: const ValueKey('bq_quest'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 28：脚本汉化（KubeJS .js / CraftTweaker .zs 的显示文本）。
            ScriptTab(
              key: const ValueKey('script'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 29：工具 · 打包与分发（标准 mrpack / 完整包 / 分享与增量更新）。
            PackShareTab(
              key: const ValueKey('pack_share'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 30：汉化 · 高级内容总览（效果图 22），点击卡片进入原工具页。
            LocalizeAdvancedHubPage(
              key: const ValueKey('localize_advanced_hub'),
              onOpenTab: _goTab,
            ),
            // 索引 31：汉化 · 翻译服务（效果图 24），复用设置页翻译分类。
            SettingsTab(
              key: const ValueKey('localize_translation'),
              initialSection: SettingsSection.translation,
              embeddedInLocalize: true,
              cfg: _cfg,
              onLog: _logMsg,
              onThemeChanged: widget.onThemeChanged,
              onOpenHelp: () => _goTab(24),
            ),
            // 索引 32：汉化 · 实例（从启动器实例列表选择，勾选 Mod/任务书/手册）。
            InstanceLocalizeTab(
              key: const ValueKey('instance_localize'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
          ], _builtTabs),
        ),
      ),
    );
  }

  /// 整合包安装弹窗：游戏中心点「安装整合包」就地弹出，不再切到
  /// 「资源下载 → 整合包」先等那一页的搜索/热门列表加载。
  ///
  /// [packPath] 非空时预填为待安装包（汉化产物、资源下载里选中的 mrpack）。
  Future<void> _openModpackInstallDialog({String packPath = ''}) async {
    final store = LauncherStore.load(_cfg.dataDir);
    final javas = _launcherKey.currentState?.availableJavas;
    // 允许点背景 / ESC 关闭：安装本身在卡片内部管理进度（有「取消」按钮）。
    // 但安装 / 补下进行中由 onBusyChanged 通知，PopScope 会拦截关闭并禁用
    // 关闭按钮 —— 否则弹框关掉后安装仍在后台继续写目录，重开再点安装可能
    // 对同一目录并发安装。要中止请点卡片里的「取消」，结束或取消后可关闭。
    final installing = ValueNotifier<bool>(false);
    var dialogClosed = false;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) {
          return ValueListenableBuilder<bool>(
            valueListenable: installing,
            builder: (ctx, busy, _) {
              final c = McColors.of(ctx);
              return PopScope(
                canPop: !busy,
                child: Dialog(
                  backgroundColor: c.card,
                  insetPadding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 28,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: c.line),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 860,
                      maxHeight: 780,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
                          child: Row(
                            children: [
                              Icon(
                                Icons.inventory_2_outlined,
                                size: 18,
                                color: c.grass,
                              ),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  '安装整合包',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: busy ? '安装进行中，请先取消或等待完成' : '关闭',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: busy
                                    ? null
                                    : () => Navigator.of(ctx).pop(),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.line),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                            child: ModpackInstallCard(
                              c: c,
                              store: store,
                              cfg: _cfg,
                              dataDir: _cfg.dataDir,
                              javas: javas ?? const [],
                              onLog: _logMsg,
                              onWarn: _warnMsg,
                              onInstalled: () {
                                _logInstalled();
                                // 安装完成后再刷一次实例缓存：登记走 gameLibrary、
                                // 与当前游戏根缓存是两条链路，补刷一次避免列表滞后。
                                _launcherKey.currentState?.refreshInstances();
                              },
                              onModpackInstalled: (dir, name) => _launcherKey
                                  .currentState
                                  ?.registerInstalledModpack(
                                    dir,
                                    name,
                                    _launcherKey
                                            .currentState
                                            ?.currentInstance
                                            ?.mcVersion ??
                                        '',
                                  ),
                              pendingModpackPath: packPath.isEmpty
                                  ? null
                                  : packPath,
                              onOpenModpackCenter: () {
                                Navigator.of(ctx).pop();
                                _goTab(15);
                              },
                              onBusyChanged: (v) {
                                if (!dialogClosed) installing.value = v;
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
    } finally {
      dialogClosed = true;
      installing.dispose();
    }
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
      // 资源获取页：默认下载到 MC 汉化启动器安装路径下对应子目录。
      downloadScope: 'resource',
      // Mod 下载跟随当前实例的版本/加载器，其余分类留空不筛选。
      gameVersion: kind == CenterKind.mod ? (instance?.mcVersion ?? '') : '',
      loader: kind == CenterKind.mod ? (instance?.loader ?? '') : '',
      onLog: _logMsg,
      onWarn: _warnMsg,
      onInstalled: _logInstalled,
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
      // 清单型 mrpack（不含 mods 文件夹）：确认后直接弹安装窗，就地选目录
      // 安装，不再把用户甩到另一个页面。
      onModpackInstallRequested: (path) =>
          _openModpackInstallDialog(packPath: path),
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
    _goTab(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _batchKey.currentState?.addInputDir(dir);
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
    // 索引 22：驾驶舱工作台首页（默认页）。
    '工作台',
    // 索引 23：独立下载管理（总进度 / 速度 / 分块 / 暂停恢复）。
    '下载管理',
    // 索引 24：帮助中心（教程 / FAQ / 搜索）。
    '帮助中心',
    // 索引 25：全局皮肤管理（导入/下载/安装/卸载/删除）。
    '皮肤管理',
    // 索引 26-29：高级汉化工具与打包分发。
    '服务器插件汉化',
    '任务书汉化',
    '脚本汉化',
    '打包与分发',
    // 索引 30-31：高级内容总览 / 翻译服务。
    '高级内容',
    '翻译服务',
    // 索引 32：实例汉化（从启动器实例列表选择）。
    '实例汉化',
  ];

  /// 驾驶舱侧栏分组：覆盖全部 23 个页签（工作台 + 原 22 个功能页）。
  /// 同一入口的同类页面共用一个高亮集合（如资源下载 3/4/12/13/14）。
  // ignore: unused_element
  List<CockpitNavGroup> _cockpitGroups() => [
    CockpitNavGroup(
      label: '开始',
      icon: Icons.grid_view_outlined,
      items: [
        CockpitNavItem(
          label: '工作台',
          tab: 22,
          icon: Icons.dashboard_outlined,
          keywords: ['dashboard', 'home', '首页'],
        ),
        CockpitNavItem(
          label: '游戏中心',
          tab: 9,
          icon: Icons.sports_esports_outlined,
          keywords: ['game', 'instance', '实例'],
        ),
        CockpitNavItem(
          label: '原版游戏',
          tab: 11,
          icon: Icons.terrain_outlined,
          keywords: ['vanilla', 'install', '安装', '版本'],
        ),
        CockpitNavItem(
          label: '资源下载',
          tab: 3,
          icon: Icons.download_outlined,
          activeTabs: const {3, 4, 12, 13, 14},
          keywords: ['download', 'mod', 'resource', '下载'],
        ),
        CockpitNavItem(
          label: '下载管理',
          tab: 23,
          icon: Icons.cloud_download_outlined,
          keywords: ['download', 'task'],
        ),
        CockpitNavItem(
          label: '皮肤管理',
          tab: 25,
          icon: Icons.checkroom_outlined,
          keywords: ['skin'],
        ),
      ],
    ),
    CockpitNavGroup(
      label: '汉化',
      icon: Icons.translate_outlined,
      items: [
        CockpitNavItem(
          label: '汉化工坊',
          tab: 10,
          icon: Icons.construction_outlined,
          keywords: ['workshop', '工坊'],
        ),
        CockpitNavItem(
          label: '单文件',
          tab: 0,
          icon: Icons.description_outlined,
          keywords: ['single', 'jar'],
        ),
        CockpitNavItem(
          label: '批量',
          tab: 1,
          icon: Icons.playlist_play,
          badge: _batchCount,
          keywords: ['batch', 'jars'],
        ),
        CockpitNavItem(
          label: '整合包汉化',
          tab: 15,
          icon: Icons.translate_outlined,
          keywords: ['modpack', 'pack', '整合包'],
        ),
        CockpitNavItem(
          label: 'FTB 任务',
          tab: 18,
          icon: Icons.quiz_outlined,
          keywords: ['ftb', 'quest'],
        ),
        CockpitNavItem(
          label: 'Patchouli 手册',
          tab: 19,
          icon: Icons.menu_book_outlined,
          keywords: ['patchouli', 'book', '手册'],
        ),
        CockpitNavItem(
          label: '光影包汉化',
          tab: 20,
          icon: Icons.auto_awesome_outlined,
          keywords: ['shader', 'iris', 'optifine'],
        ),
        CockpitNavItem(
          label: '服务器插件',
          tab: 26,
          icon: Icons.extension_outlined,
          keywords: ['server', 'plugin', 'bukkit'],
        ),
        CockpitNavItem(
          label: '任务书',
          tab: 27,
          icon: Icons.menu_book_outlined,
          keywords: ['quest', 'hqm', 'bq'],
        ),
        CockpitNavItem(
          label: '脚本',
          tab: 28,
          icon: Icons.code_outlined,
          keywords: ['script', 'kubejs', 'crafttweaker', 'zs'],
        ),
        CockpitNavItem(
          label: '术语表',
          tab: 2,
          icon: Icons.language_outlined,
          keywords: ['glossary', 'term', '词库'],
        ),
        CockpitNavItem(
          label: '硬编码',
          tab: 6,
          icon: Icons.find_in_page_outlined,
          keywords: ['hardcoded', 'hardcode'],
        ),
      ],
    ),
    CockpitNavGroup(
      label: '游戏工具',
      icon: Icons.construction_outlined,
      items: [
        CockpitNavItem(
          label: '存档管理',
          tab: 16,
          icon: Icons.save_outlined,
          keywords: ['save', 'backup', '备份'],
        ),
        CockpitNavItem(
          label: 'Mod 体检',
          tab: 17,
          icon: Icons.health_and_safety_outlined,
          keywords: ['mod', 'check', 'health', '冲突'],
        ),
      ],
    ),
    CockpitNavGroup(
      label: '系统',
      icon: Icons.tune_outlined,
      items: [
        CockpitNavItem(
          label: '设置',
          tab: 7,
          icon: Icons.settings_outlined,
          keywords: ['setting', 'config'],
        ),
        CockpitNavItem(
          label: '统计',
          tab: 5,
          icon: Icons.insights_outlined,
          keywords: ['stats', 'statistics'],
        ),
        CockpitNavItem(
          label: '日志',
          tab: 8,
          icon: Icons.terminal,
          badge: _issues.length,
          keywords: ['log', 'console'],
        ),
        CockpitNavItem(
          label: '失败与诊断',
          tab: 21,
          icon: Icons.bug_report_outlined,
          badge: _failureCount,
          keywords: ['diagnostic', 'error', 'fail', '诊断'],
        ),
        CockpitNavItem(
          label: '帮助中心',
          tab: 24,
          icon: Icons.help_outline,
          keywords: ['help', 'faq', '文档'],
        ),
      ],
    ),
  ];

  /// 标题栏兜底：以后新增页签即使忘了同步 [_titles]，也不会越界灰屏。
  String _titleFor(int index) =>
      index >= 0 && index < _titles.length ? _titles[index] : '工具';
}

class _TopBarIconButton extends StatefulWidget {
  const _TopBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  State<_TopBarIconButton> createState() => _TopBarIconButtonState();
}

class _TopBarIconButtonState extends State<_TopBarIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 40,
            height: 38,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: widget.active || _hover
                  ? c.onTopBar.withValues(alpha: widget.active ? 0.96 : 0.14)
                  : Colors.transparent,
              shape: BoxShape.circle,
            ),
            child: Icon(
              widget.icon,
              size: 20,
              color: widget.active ? c.topBarEnd : c.onTopBar,
            ),
          ),
        ),
      ),
    );
  }
}

class _AreaNavButton extends StatefulWidget {
  const _AreaNavButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_AreaNavButton> createState() => _AreaNavButtonState();
}

class _AreaNavButtonState extends State<_AreaNavButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final active = widget.active;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 34,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? c.grassSoft
                : _hover
                ? c.grassSoft.withValues(alpha: 0.45)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: active ? c.grassDeep : c.text2,
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// 标题栏右侧的窗口控制按钮（最小化 / 最大化·还原 / 关闭）。
/// 关闭按钮 hover 时红底白字，贴近 Windows 原生观感。
class _WinCtrlBtn extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool isClose;
  const _WinCtrlBtn({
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
    final c = McColors.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        onTap: widget.onPressed,
        hoverColor: widget.isClose
            ? Colors.redAccent
            : c.onTopBar.withValues(alpha: 0.14),
        child: Container(
          width: 42,
          height: 64,
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: 15,
            color: c.onTopBar.withValues(
              alpha: _hover && !widget.isClose ? 1 : 0.92,
            ),
          ),
        ),
      ),
    );
  }
}
