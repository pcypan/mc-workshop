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

part 'home_startup.dart';
part 'home_navigation.dart';
part 'home_actions.dart';
part 'home_chrome.dart';
part 'home_nav_bars.dart';
part 'home_pages.dart';
part 'home_sidebar.dart';
part 'home_topbar_widgets.dart';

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
  runApp(McLocalizerApp(initialConfig: winCfg));
}

class McLocalizerApp extends StatefulWidget {
  const McLocalizerApp({super.key, this.initialConfig});

  /// 启动阶段已经同步读到的配置，用来让加载页首帧就使用用户主题，
  /// 避免「无主题默认 ThemeData → 用户主题」动画首帧回退到旧版绿色。
  final AppConfig? initialConfig;

  @override
  State<McLocalizerApp> createState() => _McLocalizerAppState();
}

class _McLocalizerAppState extends State<McLocalizerApp> {
  AppConfig? _cfg;

  /// 配置加载完成前用于加载页和 MaterialApp 的主题来源。
  late final AppConfig _bootstrapCfg =
      widget.initialConfig ?? AppConfig(dataDir: '');

  ThemeMode _themeModeOf(AppConfig cfg) => switch (cfg.themeMode) {
    'light' => ThemeMode.light,
    'dark' => ThemeMode.dark,
    _ => ThemeMode.system,
  };

  ThemeData _themeOf(AppConfig cfg, Brightness brightness) => buildMcTheme(
    brightness,
    accent: mcAccentFromString(cfg.accentColor),
    surface: mcSurfaceToneFromString(cfg.surfaceColor),
    textTone: mcTextToneFromString(cfg.textColor),
    customSurfaceHex: cfg.surfaceCustomHex,
    customAccentHex: cfg.accentCustomHex,
    cardRadius: cfg.uiCardRadius,
  );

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
    // 首屏绘制后再做不阻塞界面的启动整理：词库预热（后台 isolate）、旧空目录
    // 清理、历史备份回收和匿名统计。放首帧之后可避免同步文件扫描/isolate 启动
    // 抢占首帧，缩短从加载页进入主页的时间。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _runPostStartupTasks(dir, cfg, launcher);
    });
  }

  void _runPostStartupTasks(
    String dir,
    AppConfig cfg,
    LauncherStore launcher,
  ) {
    // 生效词库（内置 46 万 + 用户词）在后台 isolate 里预先合并：首次扫描/翻译
    // 直接命中缓存，避免到用时才在主线程合并、冻结窗口一秒多。
    cfg.prewarmEffectiveGlossary();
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
    try {
      final cleaned = cleanEmptyLegacyDirs(legacyCandidates, referenced);
      for (final log in cleaned.logs) {
        debugPrint(log);
      }
    } catch (_) {}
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
      // 配置加载完成前也先套用启动配置里的主题，避免加载页先白屏或
      // 主题切换首帧回退到无扩展的默认 ThemeData（旧版绿色顶栏）。
      final boot = _bootstrapCfg;
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        locale: const Locale('zh', 'CN'),
        localizationsDelegates: kLocDelegates,
        supportedLocales: kSupportedLocales,
        theme: _themeOf(boot, Brightness.light),
        darkTheme: _themeOf(boot, Brightness.dark),
        themeMode: _themeModeOf(boot),
        home: const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    return MaterialApp(
      title: 'MC 汉化启动器',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      localizationsDelegates: kLocDelegates,
      supportedLocales: kSupportedLocales,
      theme: _themeOf(cfg, Brightness.light),
      darkTheme: _themeOf(cfg, Brightness.dark),
      themeMode: _themeModeOf(cfg),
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

  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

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

  String _lastSnack = '';
  DateTime _lastSnackAt = DateTime.fromMillisecondsSinceEpoch(0);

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

}
