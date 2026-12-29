/// 「游戏启动」页签：实例列表 + 启动面板 + 设置 / 模组 / 日志 / 崩溃 / 联机。
///
/// 装游戏版本与下载资源分别迁到「原版游戏」「资源下载」两个独立页签。
///
/// 设计原则与汉化器一致：所有状态常驻、切换子页不丢；只在真正耗时
/// （探测 Java、读 jar 元数据、启动游戏）时给明确进度，不做假动画。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'core/app_config.dart';
import 'core/backend_factory.dart';
import 'core/localizer.dart' show localizeSingleJar;
import 'core/mod_identity_service.dart'
    show captureModIdentitiesBeforeTranslation;
import 'core/openai_translate.dart' show TranslateCache;
import 'core/safe_fs.dart';
import 'core/java_root.dart'
    show
        JavaRootCandidate,
        javaRootCandidates,
        readJavaRootHint,
        writeJavaRootHint;
import 'core/easytier_port_forward.dart';
import 'core/lan_announcer.dart'
    show
        LanWorldAnnouncer,
        parseHostPort,
        detectReachableLanBroadcast,
        collectLanInterfaceIpv4s,
        kLanAnnouncerMotd;
import 'core/servers_dat.dart' show upsertServerEntryFile;
import 'core/lan_session_notice.dart';
import 'core/game_instance_pack.dart'
    show
        InstancePackOptions,
        exportFullInstancePack,
        exportGameInstancePack,
        kInstancePackAutoDirs;
import 'core/mod_names.dart'
    show
        ModNameRecord,
        kModNameSourceMcmod,
        kResourceNamesFileName,
        kModsNameFileName;
import 'core/mod_update_checker.dart'
    show ModUpdateInfo, ModUpdateStatus, ModView, checkModUpdates;
import 'core/zh_name_store.dart' show ZhNameStore;
import 'launcher/center_zh_names.dart';
import 'launcher/byte_token_bucket.dart' show DownloadLimiter;
import 'launcher/crash_analyzer.dart';
import 'core/mod_health.dart';
import 'mod_health_tab.dart' show scanModHealthInIsolate;
import 'launcher/custom_version_import.dart'
    show importCustomVersion, inspectVersionJson;
import 'launcher/downloader.dart';
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/download_registry.dart' show DownloadItemStatus;
import 'launcher/game_process.dart';
import 'launcher/game_scanner.dart';
import 'launcher/game_dir_audit.dart';
import 'launcher/legacy_versions_migration.dart';
import 'launcher/game_session_registry.dart';
import 'launcher/instance.dart';
import 'launcher/selfcontained_modpack.dart' show readPackRequirementFile;
import 'launcher/java_installer.dart';
import 'launcher/java_env_dialog.dart';
import 'launcher/java_runtime.dart';
import 'launcher/authlib_asset.dart';
import 'launcher/csl_skin_service.dart';
import 'launcher/launch_plan.dart';
import 'launcher/launcher_store.dart';
import 'launcher/memory_recommend.dart';
import 'launcher/skin_service.dart';
import 'launcher/msa_auth.dart';
import 'launcher/player_identity.dart';
import 'launcher/msa_token_store.dart';
import 'launcher/loader_missing_check.dart';
import 'launcher/loader_version_resolver.dart';
import 'launcher/mod_center.dart' show downloadCenterFile, isFileCompatible;
import 'launcher/mod_manager.dart';
import 'launcher/jpms_scanner.dart'
    show
        JpmsProvider,
        modulePathJarsFromJvmArgs,
        scanJpmsProvidersFromArgsInIsolate,
        scanJpmsProvidersInIsolate;
import 'launcher/mod_trash.dart';
import 'launcher/modpack_registry.dart';
import 'launcher/multiplayer.dart';
import 'launcher/pcl_import.dart';
import 'launcher_panels.dart';
import 'multiplayer_panel.dart';
import 'ui/lazy_pages.dart';
import 'ui/download_pause_button.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

part 'launcher_tab_game_library.dart';
part 'launcher_tab_mod_scan.dart';
part 'launcher_tab_game_ops.dart';
part 'launcher_tab_game_pack.dart';
part 'launcher_tab_game_repair.dart';
part 'launcher_tab_game_import.dart';
part 'launcher_tab_launching.dart';
part 'launcher_tab_mods.dart';
part 'launcher_tab_crash.dart';
part 'launcher_tab_ui.dart';
part 'launcher_tab_ui_library.dart';
part 'launcher_tab_ui_home.dart';
part 'launcher_tab_ui_panels.dart';
part 'launcher_tab_workspace.dart';
part 'launcher_tab_diagnostics.dart';

/// 加载器缺失弹窗的选择。
enum _LoaderMissingChoice { cancel, launchAnyway, goInstall, install }

/// 文件体检缺失弹窗的选择。
/// 保留 PCL 的「不在启动前硬拦」哲学：永远给用户 launchAnyway 的出路，
/// 避免「补全失败 → 无法启动」的死循环。
enum _FilesMissingChoice { cancel, download, launchAnyway }

/// 弹窗结果：选「一键安装」时带上推断出的加载器类型。
class _LoaderMissingResult {
  final _LoaderMissingChoice choice;
  final LoaderSuggestion? suggestion;

  const _LoaderMissingResult(this.choice, [this.suggestion]);
}

/// 加载器名中文化显示（不改底层数据，仅用于界面文案）。
String zhLoader(String loader) {
  final l = loader.trim().toLowerCase();
  if (l.isEmpty || l == 'vanilla' || l == '原版') return '原版';
  if (l == 'neoforge') return '新Forge';
  if (l == 'forge') return 'Forge';
  if (l == 'fabric') return 'Fabric';
  if (l == 'quilt') return 'Quilt';
  if (l == 'optifine') return '优化Mod';
  return loader;
}

/// 版本主标题直接用所在版本文件夹名，即 `<.minecraft>/versions/<id>` 的
/// `<id>`——那才是用户认识的整合包名（如「All the Mods 10 - ATM10」、
/// 「等价无尽机械 - ProjectE Avaritia Create」），比拼装的加载器/MC 版本
/// 更有辨识度，也和 PCL 的版本列表口径一致。
/// 极少数老数据 id 为空时回退到 displayName，避免显示空白。
///
/// 口径已收敛到 [GameScanEntry.title]，这里保留旧函数名给既有调用点。
String versionFolderName(GameScanEntry e) => e.title;

class LauncherTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 启动页现在是主界面：快捷入口通过它跳到汉化器的其它模块。
  final void Function(int tab)? onNavigate;

  /// 游戏中心里点了「安装整合包」时交给宿主弹安装窗；[packPath] 非空表示
  /// 已有待装包（汉化产物 / 资源下载里选中的 mrpack），空串表示现场选包。
  final void Function(String packPath)? onModpackInstall;

  /// 崩溃诊断里点「去下载：modId」时带关键词跳资源下载页。
  final void Function(String query)? onSearchMod;

  /// launcher.json 被本页改写后通知宿主重新加载自己的那份 store。
  /// 宿主持有独立副本（资源下载、存档、体检等页读它），不回读就会一直用
  /// 迁移前的游戏目录，出现「启动页在新根、存档页在旧根」的错位。
  final VoidCallback? onStoreChanged;

  /// 账户与角色页（效果图 10）顶部页签直达皮肤编辑 / 皮肤工坊。
  final VoidCallback? onOpenSkinEdit;
  final VoidCallback? onOpenSkinCraft;

  const LauncherTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.onNavigate,
    this.onModpackInstall,
    this.onSearchMod,
    this.onStoreChanged,
    this.onOpenSkinEdit,
    this.onOpenSkinCraft,
  });

  @override
  LauncherTabState createState() => LauncherTabState();
}

class LauncherTabState extends State<LauncherTab> {
  late LauncherStore _store;
  late MpServerStore _mpStore;
  final GameRunner _runner = GameRunner();

  /// 离线皮肤：启动期间持有本地 Yggdrasil 服务，游戏退出后关闭。
  LocalYggdrasilServer? _skinServer;

  /// LAN 联机：房客端伪造广播 + 本机 TCP 代理，游戏退出后关闭。
  LanWorldAnnouncer? _lanAnnouncer;

  /// 多开会话注册表：管理主 runner 之外的额外游戏实例。
  final GameSessionRegistry _sessions = GameSessionRegistry();
  List<GameSessionView> _sessionViews = const [];
  final ScrollController _subTabCtrl = ScrollController();
  StreamSubscription<String>? _outSub;
  StreamSubscription<GamePhase>? _phaseSub;

  List<InstanceInfo> _instances = const [];
  List<JavaInfo> _javas = const [];

  /// 工作台仪表盘展示用：已探测到的 Java 运行环境数量。
  /// 游戏中心页首次访问前为 0，由调用方决定显示「待检测」还是具体数字。
  int get javaRuntimeCount => _javas.length;

  /// 本机探测到的 Java 运行时（只读快照），供资源下载页的整合包安装复用。
  List<JavaInfo> get availableJavas => _javas;

  /// 新启动首页只读取这些状态并调用原有启动/停止链路，不复制任何启动逻辑。
  bool get homeRunning => _running && !_preparing;
  bool get homePreparing => _preparing;
  String get homePreparationMessage => _prepMsg;

  /// 当前实例的展示名：优先用版本管理里的条目名（自包含整合包显示包名，
  /// 如「亡者之路 DeceasedCraft」），拿不到再回退实例扫描里的 displayName。
  String get selectedInstanceTitle {
    for (final e in _store.gameLibrary) {
      if (_isEntrySelected(e)) return versionFolderName(e).trim();
    }
    return _instance?.displayName.trim() ?? '';
  }

  String get selectedInstanceMeta {
    final inst = _instance;
    if (inst == null) return '尚未选择游戏实例';
    return '${inst.mcVersion} · ${zhLoader(inst.loader)} · ${inst.modsEnabled} 个 Mod';
  }
  Future<void> launchFromHome() => quickLaunch();
  Future<void> stopFromHome() => _stopGame();

  bool _accountPage = false;

  /// 首页「账户与角色」进入独立的账户页（效果图 10）。
  void showAccountPage() {
    if (!mounted) return;
    setState(() {
      _accountPage = true;
      _instanceWorkspace = false;
      _standaloneMultiplayer = false;
    });
  }

  void _hideAccountPage() {
    setState(() => _accountPage = false);
    // 22 是定稿的启动首页；账户页的「返回启动页」回到那里。
    widget.onNavigate?.call(22);
  }

  /// 首页“版本选择 / 实例设置 / 账户与角色”回到既有游戏中心，并定位到设置分区。
  void showLaunchSettingsFromHome() {
    showInstanceWorkspace(tab: 2);
  }

  List<ModEntry> _mods = const [];
  List<String> _logLines = [];
  bool _probingJava = false;
  bool _loadingMods = false;

  /// Mod 在线更新检查结果（按 mod 路径索引）；检查中标记避免重复点击。
  Map<String, ModUpdateInfo> _modUpdateInfos = const {};
  bool _checkingModUpdates = false;
  bool _preparing = false;
  String _prepMsg = '';
  String? _selectedId;
  String _modsDir = '';

  /// 本次启动实际使用的 JVM 参数。崩溃定位 JPMS 冲突时读它，
  /// 能直接指出 `-p` 上挂了哪几个 jar，比扫目录准（目录里可能躺着
  /// 别的整合包遗留的旧版客户端 jar，没进 `-p` 就不会冲突）。
  List<String> _lastJvmArgs = const [];

  /// 当前子页：0 设置 1 模组 2 日志 3 崩溃 4 联机。
  /// 「安装」与「下载中心」已分别下放到「原版游戏」和「资源下载」，
  /// 游戏中心只留实例相关的设置 / 模组 / 日志 / 崩溃 / 联机。
  int _subRaw = 0;

  /// 顶栏“联机”直接进入同一个 LauncherTabState 的独立联机视图，复用
  /// 同一套实例、账号、GameRunner 与多人服务器库，不另建第二个启动器。
  bool _standaloneMultiplayer = false;
  bool get standaloneMultiplayerUi => _standaloneMultiplayer;

  /// 从启动首页进入的实例工作台（对齐效果图 02-09）：顶部是
  /// 「实例名 · 模组/诊断/实例设置」与当前实例胶囊，页签在模组 /
  /// 诊断 / 实例设置间切换。旧的完整游戏中心仍保留给直接进入
  /// 启动页的路径与既有测试，二者共用同一份状态与启动链路。
  bool _instanceWorkspace = false;
  int _workspaceTab = 0; // 0 模组 1 诊断 2 实例设置
  int _workspaceDiagTab = 0; // 0 Mod 体检 1 游戏日志 2 崩溃分析
  int _workspaceSettingsTab = 0; // 0 Java与内存 1 性能与窗口 2 隔离与启动 3 实例覆盖 4 版本组件

  /// 工作台「诊断 → Mod 体检」的懒扫描结果（效果图 08），与独立体检页共用扫描实现。
  ModHealthReport? _wsHealthReport;
  ModDependencyGraph? _wsHealthGraph;
  bool _wsHealthScanning = false;
  String _wsHealthKey = '';
  int _wsHealthElapsedMs = 0;
  final Set<int> _builtWorkspaceTabs = {};

  /// 顶栏「联机」入口：进入同一个 LauncherTabState 的独立联机视图，
  /// 同步关闭账户页与实例工作台，避免被更高优先级视图覆盖。
  void enterStandaloneMultiplayerFromHome() {
    if (!mounted) return;
    setState(() {
      _accountPage = false;
      _instanceWorkspace = false;
      _standaloneMultiplayer = true;
    });
  }

  /// 首页进入游戏中心（版本选择/实例设置/账户）时恢复带启动卡的完整页。
  void showGameCenterFromHome() {
    if (!_standaloneMultiplayer) return;
    setState(() => _standaloneMultiplayer = false);
  }

  /// 进入实例工作台（0 模组 / 1 联机 / 2 诊断 / 3 实例设置）。
  void showInstanceWorkspace({int tab = 0}) => _showInstanceWorkspaceImpl(tab: tab);

  /// 效果图 02 的右侧「版本与实例」抽屉。
  Future<void> showInstanceDrawer() => _showInstanceDrawerImpl();

  int get _sub => _subRaw;

  /// 切子页时顺手登记：配合 [lazyBuildPages]，首次点进去才真正构建子页。
  /// 否则一进游戏中心就会同时发出「安装页版本清单」「下载中心热门」等请求。
  set _sub(int v) {
    _subRaw = v;
    _builtSubs.add(v);
  }

  /// 已构建过的子页索引（State 会常驻，切回来数据不丢）。
  final Set<int> _builtSubs = {0};

  /// 版本管理分组筛选：-1 = 全部（隐藏项除外），其余对应 VersionCategory。
  int _libGroup = -1;

  GamePhase _phase = GamePhase.idle;

  /// 版本管理：扫描状态与消息（扫描放 isolate，主线程只更新进度文案）。
  bool _scanningGames = false;
  String _scanMessage = '';

  /// 版本库体检结果（key → 三态）：纯读、不写盘，异步填充。
  /// 只用于列表标灰 + 顶部提示条；missing/orphan 记录绝不自动删除。
  Map<String, EntryHealth> _entryHealth = const {};
  bool _checkingHealth = false;

  /// 有失效版本的「实例」数（按侧栏折叠后的可见行口径）。
  ///
  /// 一个自包含整合包在侧栏只占一行，数据层却有 N 条版本记录。按记录数报
  /// 「有 1 条失效」时，玩家看到的那一行往往是好的代表版本，会以为提示条
  /// 出错。这里按包根聚合：同一包内无论坏几条，都只算这一个实例有问题。
  Set<String> get _deadKeys => _entryHealth.entries
      .where(
        (h) => h.value == EntryHealth.missing || h.value == EntryHealth.orphan,
      )
      .map((h) => h.key)
      .toSet();

  int get _deadEntryCount => countAffectedInstances(
        _store.gameLibrary,
        _deadKeys,
      );

  /// 失效记录里属于整合包内部、侧栏折叠后根本看不到的条数。
  /// 提示条用它解释「为什么列表看着正常却还报异常」。
  int get _deadInsidePacks => countDeadInsidePacks(
        _store.gameLibrary,
        _deadKeys,
      );

  CrashDiagnosis? _diag;
  String? _lastCrashReport;

  bool get _running =>
      _phase == GamePhase.running ||
      _phase == GamePhase.starting ||
      _phase == GamePhase.preparing;

  InstanceInfo? get _instance {
    final id = _selectedId;
    if (id == null) return _instances.isEmpty ? null : _instances.first;
    // 先按 (游戏根, id) 精确匹配：不同整合包根里可能有同名版本。
    final root = _store.selectedRoot.trim();
    if (root.isNotEmpty) {
      for (final i in _instances) {
        if (i.id == id && sameGameRoot(i.gameRoot, root)) return i;
      }
    }
    for (final i in _instances) {
      if (i.id == id) return i;
    }
    return _instances.isEmpty ? null : _instances.first;
  }

  /// 版本管理里的 [e] 是否就是当前选中项。
  ///
  /// 不能只比 `e.key == gameKey(_store.minecraftDir, selectedVersion)`：
  /// 自包含整合包条目的 root 是包根（`<.minecraft>/versions/<包名>`），
  /// 而 minecraftDir 会被 [_selectGame] 还原成外层 `.minecraft`，按外层根
  /// 算出的 key 永远对不上——点选后强调色只在悬停/按下时可见，鼠标一移开
  /// 就没了。这里以选中实例的真实 gameRoot 为准。
  bool _isEntrySelected(GameScanEntry e) {
    final sel = _store.selectedVersion;
    if (sel.isEmpty || e.id != sel) return false;
    final cur = _instance;
    final root = cur != null && cur.id == sel
        ? cur.gameRoot
        : _store.selectedRoot;
    if (root.trim().isNotEmpty && sameGameRoot(e.root, root)) return true;
    return e.key == gameKey(_store.minecraftDir, sel);
  }

  /// 供资源获取栏的 Mod 下载自动匹配当前实例版本 / 加载器。
  InstanceInfo? get currentInstance => _instance;

  /// 当前生效的版本隔离档位（PCL 五档）。供模组体检等外部页按同一口径
  /// 解析 mods 目录，避免它们用默认档算出与实际启动不一致的路径。
  int get versionIsolationForUi =>
      _store.isolationFor(_instance?.id ?? '', root: _instance?.gameRoot ?? '');

  int get _requiredJava {
    final inst = _instance;
    if (inst == null) return 21;
    if (inst.javaMajor > 0) return inst.javaMajor;
    // 接入精细推荐：老 Forge / OptiFine / Intersect 有版本特例，不能只看 MC 版本。
    final rec = recommendJava(inst.mcVersion, loader: inst.loader);
    return rec.preferred ?? rec.min;
  }

  /// 当前实例指定的 Java 版本范围（PCL「自动选择指定版本的 Java」）。
  JavaVersionRange get _javaRange {
    final inst = _instance;
    if (inst == null) return const JavaVersionRange();
    return parseJavaVersionRange(
      _store.peekOverride(inst.id, root: inst.gameRoot)?.javaVersionRange ?? '',
    );
  }

  /// 全局 Java 优先级列表；自动选择时按此顺序挑第一个兼容项。
  List<String> get _javaPriority => _store.javaPriority;

  /// 账号在前台被改过（顶栏账号弹窗登录 / 切换 / 退出）：
  /// 重载 launcher.json，避免启动时仍用旧身份组装参数。
  @override
  void initState() {
    super.initState();
    _store = LauncherStore.load(widget.cfg.dataDir);
    // 同步全局下载限速到令牌桶。
    DownloadLimiter.instance.setLimitKbps(_store.downloadSpeedLimitKbps);
    _mpStore = MpServerStore.load(widget.cfg.dataDir);
    _outSub = _runner.output.listen((line) {
      if (!mounted) return;
      setState(() {
        _logLines.add(line);
        if (_logLines.length > 4000) {
          _logLines = _logLines.sublist(_logLines.length - 4000);
        }
      });
    });
    _phaseSub = _runner.phases.listen((p) {
      if (mounted) setState(() => _phase = p);
    });
    _bootstrap();
  }

  @override
  void dispose() {
    _outSub?.cancel();
    _phaseSub?.cancel();
    _subTabCtrl.dispose();
    _runner.dispose();
    _sessions.dispose();
    super.dispose();
  }

  /// 重新读取 launcher.json，避免两个页面各自持有 Store 副本导致目录不同步。
  Future<void> refreshInstances() async {
    _store = _store.reload();
    await _refreshAll();
  }

  /// 整合包安装成功后由各安装入口调用：把目标目录登记进版本管理，
  /// 并立即刷新左侧列表，用户无需再手动点「扫描」。
  ///
  /// 安装函数返回时，目标目录里内层的 `versions/<id>/<id>.json` 可能还没
  /// 落盘（Forge 安装器刚写完、Windows 文件句柄尚未释放），此时
  /// [registerInstalledModpackInLibrary] 会扫空并静默返回 0 —— 表现就是
  /// 「安装显示完成，版本管理里却没有」。这里做短暂重试消化这个写入竞态；
  /// 重试用尽仍未登记成功时明确提示，不再让用户对着「完成」摸不着头脑。
  Future<void> registerInstalledModpack(
    String dir,
    String name,
    String mcVersion,
  ) async {
    var added = 0;
    var alreadyRegistered = false;
    for (var attempt = 0; attempt < 5; attempt++) {
      added = registerInstalledModpackInLibrary(
        dataDir: widget.cfg.dataDir,
        targetDir: dir,
        packName: name,
        mcVersion: mcVersion,
      );
      if (added > 0) break;
      // register 返回的是新增条数：重复安装/升级时 key 已存在也会返回 0，
      // 但列表里本来就有这条，不能当失败继续重试并误报。
      final latest = LauncherStore.load(widget.cfg.dataDir);
      if (latest.gameLibrary.any((e) => sameGameRoot(e.root, dir))) {
        alreadyRegistered = true;
        break;
      }
      // 目标目录本身都不在：交给下面的「未登记」分支提示，不必白等。
      if (!Directory(dir).existsSync()) break;
      await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
    }
    if (added > 0) {
      widget.onLog('整合包 $name 已加入版本管理（新增 $added 项）');
      if (mounted) {
        _store = _store.reload();
        setState(() {});
      }
      return;
    }
    if (alreadyRegistered) {
      widget.onLog('整合包 $name 已在版本管理列表中');
      if (mounted) {
        _store = _store.reload();
        setState(() {});
      }
      return;
    }
    // 登记失败：磁盘上装好了、版本 json 也应在，只是这次没写进列表 ——
    // 给一条可操作的提示，用户重开软件或手动扫描即可看到。
    widget.onWarn(
      '整合包 $name 已安装，但暂未登记进版本管理列表；'
      '若列表中看不到，请重开软件或在「游戏启动」页点一次「扫描」即可。',
    );
  }

  /// 原版 / 加载器安装成功后调用：把新版本登记进版本管理并选中。
  ///
  /// 整合包是靠 [registerInstalledModpack] 主动写 `gameLibrary` 才出现在
  /// 左侧列表的；原版下载以前只刷新实例缓存，用户装完还得手动「扫描」。
  /// 这里补齐同样的登记，安装结果直接进版本管理。
  Future<void> registerInstalledVersion(
    String root, {
    String versionId = '',
  }) async {
    final dir = root.trim();
    if (dir.isEmpty) return;
    final id = registerInstalledVersionInLibrary(
      dataDir: widget.cfg.dataDir,
      root: dir,
      versionId: versionId,
    );
    if (id.isEmpty) return;

    _store = _store.reload();
    // 游戏中心可能指向别的实例（例如 PCL 的整合包目录），不能静默换掉：
    // 只在「还没设目录」或「本来就是同一个根」时切过去并选中，
    // 否则只把条目放进列表，用户点它时再切。
    final current = _store.minecraftDir.trim();
    final sameRoot =
        current.isEmpty ||
        current.replaceAll('\\', '/').toLowerCase() ==
            dir.replaceAll('\\', '/').toLowerCase();
    if (current.isEmpty) _store.minecraftDir = dir;
    if (sameRoot) {
      _store.selectedVersion = id;
      _store.selectedRoot = dir;
    }
    _store.save();
    widget.onLog(sameRoot ? '版本 $id 已加入版本管理并选中' : '版本 $id 已加入版本管理（在列表里点选即可启动）');
    if (!mounted) return;
    if (sameRoot) {
      await _refreshAll();
    } else {
      setState(() {});
    }
  }

  /// 不切换的话启动仍走原版，会反复弹「需要下载加载器」。
  Future<void> selectVersion(String id) async {
    if (id.isEmpty || id == _store.selectedVersion) return;
    _store.selectedVersion = id;
    // 只给了版本 id：所属根交给刷新时按扫描结果回填。
    _store.selectedRoot = '';
    _store.save();
    await _refreshAll();
  }

  static void _openPath(String path) {
    if (path.isEmpty) return;
    try {
      Process.start('explorer', [path]);
    } catch (_) {}
  }

  /// 用系统默认浏览器打开前置组件下载页。
  static void _openUrl(String url) {
    if (!url.startsWith('http://') && !url.startsWith('https://')) return;
    try {
      Process.start('explorer', [url]);
    } catch (_) {}
  }

  /// 组装崩溃诊断信息并复制到剪贴板（一键反馈用）。
  /// 崩溃页「一键修复」：只做导航 / 打开目录 / 触发补全，不擅自改游戏文件。

  @override
  Widget build(BuildContext context) {
    if (_accountPage) {
      return _buildAccountPage(context);
    }
    if (_standaloneMultiplayer) {
      return _buildStandaloneMultiplayer(context);
    }
    if (_instanceWorkspace) {
      return _buildInstanceWorkspace(context);
    }
    final c = McColors.of(context);
    final inst = _instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McPageHead(
          title: '游戏中心',
          desc: '选好实例，一键进游戏。汉化完直接在这里验证效果。',
          // 顶部快捷区：窄窗下整组可横向滚动，避免撑破标题栏。
          // 「选择扫描目录」选完即自动扫描，结果直接显示到左侧版本管理栏。
          actions: [
            SizedBox(
              width: MediaQuery.sizeOf(context).width > 900 ? 560 : 300,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _headBtn(
                      context,
                      icon: Icons.folder_open,
                      label: '选择扫描目录',
                      primary: true,
                      onTap: _pickScanDir,
                    ),
                    _headBtn(
                      context,
                      icon: Icons.refresh,
                      label: '刷新',
                      onTap: _refreshAll,
                    ),
                    _headBtn(
                      context,
                      icon: Icons.input,
                      label: '导入 PCL',
                      onTap: _importFromPcl,
                    ),
                    // 安装入口统一收到「原版游戏」页：装原版 + 装加载器都在那边，
                    // 这里只做一次跳转，免得同一件事有两个入口。
                    _headBtn(
                      context,
                      icon: Icons.install_desktop,
                      label: '安装游戏',
                      onTap: () => widget.onNavigate?.call(11),
                    ),
                    // 整合包安装改成弹窗：点这里就地把安装窗弹出来，不再切到
                    // 「资源下载 → 整合包」等那一页的搜索/热门列表加载完。
                    _headBtn(
                      context,
                      icon: Icons.inventory_2_outlined,
                      label: '安装整合包',
                      onTap: () => widget.onModpackInstall?.call(''),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _gameLibrarySidebar(c),
              Container(width: 1, color: c.line),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _launchCard(c, inst),
                    _metricCards(c, inst),
                    _subTabs(c),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: _subBody(c),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 首屏主操作按钮：给 hover / 按下 / 禁用三种状态明确视觉反馈。
/// 不直接套 FilledButton，是为了保留原有圆角风格与 McBusyIcon 的忙碌语义。
class _PrimaryActionButton extends StatefulWidget {
  const _PrimaryActionButton({
    required this.c,
    required this.disabled,
    required this.busy,
    required this.isStop,
    required this.onTap,
  });

  final McColors c;
  final bool disabled;
  final bool busy;
  final bool isStop;
  final VoidCallback onTap;

  @override
  State<_PrimaryActionButton> createState() => _PrimaryActionButtonState();
}

class _PrimaryActionButtonState extends State<_PrimaryActionButton> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final enabled = !widget.disabled || widget.isStop;
    final base = widget.isStop ? c.red : c.grass;
    final fg = widget.isStop ? Colors.white : c.onGrass;
    final color = !enabled
        ? base.withValues(alpha: 0.35)
        : _down
        ? (widget.isStop ? c.red.withValues(alpha: 0.82) : c.grassDeep)
        : _hover
        ? base.withValues(alpha: 0.86)
        : base;
    return MouseRegion(
      onEnter: enabled ? (_) => setState(() => _hover = true) : null,
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: enabled ? widget.onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(7),
            boxShadow: enabled && !_down
                ? [
                    BoxShadow(
                      color: base.withValues(alpha: 0.22),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : const [],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              McBusyIcon(
                // 「无实例」是静态禁用，不该转圈；否则测试和用户都会被误导。
                busy: widget.busy,
                icon: widget.isStop
                    ? Icons.stop_circle_outlined
                    : Icons.play_arrow_rounded,
                size: 18,
                color: fg,
              ),
              const SizedBox(width: 7),
              Text(
                widget.isStop ? '结束游戏' : '启动游戏',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
