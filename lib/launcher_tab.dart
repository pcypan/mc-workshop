/// 「游戏启动」页签：实例列表 + 启动面板 + 设置 / 模组 / 日志 / 安装 / 下载中心 / 崩溃 / 联机。
///
/// 设计原则与汉化器一致：所有状态常驻、切换子页不丢；只在真正耗时
/// （探测 Java、读 jar 元数据、启动游戏）时给明确进度，不做假动画。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'core/app_config.dart';
import 'core/mod_names.dart'
    show ModNameRecord, kModNameSourceMcmod, kResourceNamesFileName,
        kModsNameFileName;
import 'core/zh_name_store.dart' show ZhNameStore;
import 'download_center_panel.dart';
import 'launcher/center_zh_names.dart';
import 'launcher/crash_analyzer.dart';
import 'launcher/downloader.dart';
import 'launcher/game_process.dart';
import 'launcher/game_scanner.dart';
import 'launcher/instance.dart';
import 'launcher/java_installer.dart';
import 'launcher/java_env_dialog.dart';
import 'launcher/java_runtime.dart';
import 'launcher/launch_plan.dart';
import 'launcher/launcher_store.dart';
import 'launcher/loader_missing_check.dart';
import 'launcher/loader_version_resolver.dart';
import 'launcher/mod_manager.dart';
import 'launcher/modpack_registry.dart';
import 'launcher/multiplayer.dart';
import 'launcher/pcl_import.dart';
import 'launcher_panels.dart';
import 'multiplayer_panel.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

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
String versionFolderName(GameScanEntry e) {
  // 自包含整合包：显示安装时的文件夹名（如 the ultimate fps engine），
  // 但 id 保持 MC 版本号用于 versions/<id>/ 启动定位。
  final folder = e.displayFolder.trim();
  if (folder.isNotEmpty) return folder;
  final id = e.id.trim();
  return id.isNotEmpty ? id : e.displayName;
}

class LauncherTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 启动页现在是主界面：快捷入口通过它跳到汉化器的其它模块。
  final void Function(int tab)? onNavigate;

  /// 从「整合包汉化 → 去游戏中心安装」带入的路径，变化时切到安装子页。
  /// 走参数而不是外部调用 State 方法，保证首次懒加载时也能收到。
  final String? pendingModpackPath;

  /// 崩溃诊断里点「去下载：modId」时带关键词跳资源下载页。
  final void Function(String query)? onSearchMod;

  const LauncherTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.onNavigate,
    this.pendingModpackPath,
    this.onSearchMod,
  });

  @override
  LauncherTabState createState() => LauncherTabState();
}

class LauncherTabState extends State<LauncherTab> {
  late LauncherStore _store;
  late MpServerStore _mpStore;
  final GameRunner _runner = GameRunner();
  final ScrollController _subTabCtrl = ScrollController();
  StreamSubscription<String>? _outSub;
  StreamSubscription<GamePhase>? _phaseSub;

  List<InstanceInfo> _instances = const [];
  List<JavaInfo> _javas = const [];

  /// 工作台仪表盘展示用：已探测到的 Java 运行环境数量。
  /// 游戏中心页首次访问前为 0，由调用方决定显示「待检测」还是具体数字。
  int get javaRuntimeCount => _javas.length;

  List<ModEntry> _mods = const [];
  List<String> _logLines = [];
  bool _probingJava = false;
  bool _loadingMods = false;
  bool _preparing = false;
  String _prepMsg = '';
  String? _selectedId;
  String _modsDir = '';
  int _sub = 0; // 0 设置 1 模组 2 日志 3 安装 4 下载中心 5 崩溃 6 联机 7 版本管理
  GamePhase _phase = GamePhase.idle;

  /// 版本管理：扫描状态与消息（扫描放 isolate，主线程只更新进度文案）。
  bool _scanningGames = false;
  String _scanMessage = '';
  CrashDiagnosis? _diag;
  String? _lastCrashReport;

  /// 从「整合包汉化 → 去游戏中心安装」带入的重打包产物路径。
  String? _pendingModpackPath;

  bool get _running =>
      _phase == GamePhase.running ||
      _phase == GamePhase.starting ||
      _phase == GamePhase.preparing;

  InstanceInfo? get _instance {
    for (final i in _instances) {
      if (i.id == _selectedId) return i;
    }
    return _instances.isEmpty ? null : _instances.first;
  }

  /// 供资源获取栏的 Mod 下载自动匹配当前实例版本 / 加载器。
  InstanceInfo? get currentInstance => _instance;

  int get _requiredJava {
    final inst = _instance;
    if (inst == null) return 21;
    if (inst.javaMajor > 0) return inst.javaMajor;
    return recommendedJavaMajor(inst.mcVersion);
  }

  @override
  void initState() {
    super.initState();
    _store = LauncherStore.load(widget.cfg.dataDir);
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
    // 首次懒加载时若已带入整合包，等首帧后再切到安装子页。
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _maybeAcceptPendingModpack());
  }

  @override
  void didUpdateWidget(covariant LauncherTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pendingModpackPath != oldWidget.pendingModpackPath) {
      _maybeAcceptPendingModpack();
    }
  }

  void _maybeAcceptPendingModpack() {
    final p = widget.pendingModpackPath;
    if (p != null && p.isNotEmpty) acceptModpackForInstall(p);
  }

  @override
  void dispose() {
    _outSub?.cancel();
    _phaseSub?.cancel();
    _subTabCtrl.dispose();
    _runner.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (_store.minecraftDir.isEmpty ||
        !Directory(_store.minecraftDir).existsSync()) {
      final found = discoverMinecraftDirs(preferred: _store.minecraftDir);
      if (found.isNotEmpty) {
        _store.minecraftDir = found.first.path;
        _store.save();
      }
    }
    // 当前目录可能是「空壳」：有 libraries/mods、却没有版本 json
    // （典型：整合包下载残留目录、或 PCL 换了游戏目录后留下的旧路径）。
    // 此时体检/补全都会落在错误目录，导致「补了还缺」。若 PCL 自己记录了
    // 正在使用的游戏目录且有实例，自动切过去，避免用户卡在空壳里。
    final here = _store.minecraftDir;
    if (here.isNotEmpty && Directory(here).existsSync()) {
      final hereInstances = scanInstances(here);
      if (hereInstances.isEmpty) {
        final pclRoots = discoverPclGameRoots(preferred: here);
        // 只认「PCL 当前使用」且确实有实例的目录，避免误切到别的空壳。
        for (final r in pclRoots) {
          if (r.label != 'PCL 当前使用' || r.instanceCount == 0) {
            continue;
          }
          if (r.path.replaceAll('\\', '/').toLowerCase() ==
              here.replaceAll('\\', '/').toLowerCase()) {
            continue;
          }
          _store.minecraftDir = r.path;
          _store.save();
          widget.onLog(
            '检测到当前游戏目录没有实例，已自动切换到 PCL 正在使用的目录：${r.path}',
          );
          break;
        }
      }
    }
    await _refreshAll();
    if (mounted) {
      widget.onLog(
        '启动器就绪：${_instances.length} 个实例，${_javas.length} 个 Java 运行时',
      );
    }
  }

  /// 供外部模块（如原版游戏下载）安装完版本后刷新实例列表。
  /// 重新读取 launcher.json，避免两个页面各自持有 Store 副本导致目录不同步。
  Future<void> refreshInstances() async {
    _store = _store.reload();
    await _refreshAll();
  }

  /// 整合包安装成功后由各安装入口调用：把目标目录登记进版本管理，
  /// 并立即刷新左侧列表，用户无需再手动点「扫描」。
  Future<void> registerInstalledModpack(
    String dir,
    String name,
    String mcVersion,
  ) async {
    final added = registerInstalledModpackInLibrary(
      dataDir: widget.cfg.dataDir,
      targetDir: dir,
      packName: name,
      mcVersion: mcVersion,
    );
    if (added > 0) {
      widget.onLog('整合包 $name 已加入版本管理（新增 $added 项）');
      if (mounted) {
        _store = _store.reload();
        setState(() {});
      }
    }
  }

  Future<void> _refreshAll() async {
    if (_store.minecraftDir.isEmpty) {
      if (mounted) setState(() => _instances = const []);
      // 即使没设置游戏目录，Java 探测也要照常跑：Java 是全局运行环境，
      // 不该依赖 .minecraft 目录是否存在，否则首页永远显示"缺"。
      await _probeJava();
      return;
    }
    // 实例盘点放后台 isolate：避免点选版本时同步读 json / 列目录卡住 UI。
    final list = await scanInstancesInIsolate(_store.minecraftDir);
    if (!mounted) return;
    setState(() {
      _instances = list;
      if (list.isNotEmpty) {
        final keep = list.any((e) => e.id == _store.selectedVersion);
        _selectedId = keep
            ? _store.selectedVersion
            : (list.any((e) => e.id == _selectedId)
                  ? _selectedId
                  : list.first.id);
        _store.selectedVersion = _selectedId ?? '';
      }
    });
    _store.save();
    await Future.wait([_probeJava(), _loadMods()]);
  }

  Future<void> _probeJava() async {
    if (!mounted) return;
    setState(() => _probingJava = true);
    try {
      // Java 探测要逐个跑 `java -version`（同步 Process.runSync）+ 翻注册表，
      // 实测几百毫秒。放进后台 isolate，避免启动/刷新时占住 UI 线程造成卡顿。
      // 注意闭包只捕获 String/List<String> 纯数据，不能带 this。
      final mcDir = _store.minecraftDir;
      final extraRoots = <String>[
        '${widget.cfg.dataDir}${Platform.pathSeparator}java',
      ];
      final javas = await findJavaRuntimesInIsolate(
        minecraftDir: mcDir,
        extraRoots: extraRoots,
      );
      if (!mounted) return;
      setState(() => _javas = javas);
    } catch (e) {
      widget.onWarn('探测 Java 失败：$e');
    } finally {
      if (mounted) setState(() => _probingJava = false);
    }
  }

  /// Java 扫把按钮入口：后台重新探测一次，然后弹出完整清单。
  /// 清单里可选用某 Java 为默认、恢复自动选择、打开其安装目录。
  Future<void> _scanJavaAndShow() async {
    widget.onLog('正在扫描本机 Java 环境…');
    await _probeJava();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => JavaEnvDialog(
        javas: _javas,
        currentPath: _store.javaPath,
        requiredMajor: _requiredJava,
        scanning: _probingJava,
        onPick: (path) {
          _store.javaPath = path;
          _store.save();
          widget.onLog(
            path.isEmpty
                ? '已恢复 Java 自动选择'
                : '已设默认 Java：${_javas.where((j) => j.path == path).map((j) => j.label).join()}',
          );
          if (mounted) setState(() {});
        },
        onOpenFolder: (home) {
          if (home.isNotEmpty) _openPath(home);
        },
      ),
    );
  }

  Future<void> _loadMods() async {
    final inst = _instance;
    if (inst == null || _store.minecraftDir.isEmpty) {
      if (mounted) {
        setState(() {
          _mods = const [];
          _modsDir = '';
        });
      }
      return;
    }
    final dir = modsDirFor(_store.minecraftDir, inst);
    final dirToScan = Directory(dir).existsSync() ? dir : '';
    if (mounted) {
      setState(() {
        _loadingMods = true;
        _modsDir = dirToScan;
      });
    }
    try {
      final mods = dirToScan.isEmpty
          ? const <ModEntry>[]
          : await loadModsInIsolate(dirToScan);
      if (!mounted) return;
      setState(() => _mods = mods);
      // 异步补中文名（联网查 MC百科 + 会话缓存），查到后局部更新，
      // 绝不阻塞模组列表首次渲染；失败静默保持英文名。
      _enrichModsZhNames(mods);
    } catch (e) {
      widget.onWarn('读取 mods 失败：$e');
      if (mounted) setState(() => _mods = const []);
    } finally {
      if (mounted) setState(() => _loadingMods = false);
    }
  }

  /// 给刚加载的模组列表补中文名（版本管理实例页展示用）。
  ///
  /// 优先级：本地映射表（翻译前锁定的身份 / 上次联网结果）> MC百科在线查询。
  /// 命中本地表立即填充、不发任何网络请求；未命中才联网，查到后回写映射表，
  /// 下次（尤其是汉化后文件名不变时）直接命中，不再依赖已经失效的哈希。
  /// 查询带会话缓存 + 限量，查不到就保持英文名，不写日志打扰用户。
  Future<void> _enrichModsZhNames(List<ModEntry> mods) async {
    final dataDir = widget.cfg.dataDir;
    // 动态表：翻译前哈希锁定 / MOD 管理在线回写，运行期可写。
    final modsStore = ZhNameStore(
      '$dataDir${Platform.pathSeparator}$kModsNameFileName',
      seedBuiltin: false,
    );
    // 静态表：内置 WikiEntries + 离线爬虫数据，只读兜底。
    // 首次打开本页时若静态表还没生成，会补一次内置导入写盘，之后不再变。
    final staticStore = ZhNameStore(
      '$dataDir${Platform.pathSeparator}$kResourceNamesFileName',
      readOnly: true,
    );
    staticStore.save(); // 仅首次补内置对照落盘；之后内容固定不再写
    final modsTable = modsStore.table;
    final staticTable = staticStore.table;

    // ① 先查动态表（翻译锁定的身份 / 上次回写），未命中再查静态表（内置对照）。
    // 以 fileName 为关联键，记录命中表的中文名；两表都没有的进入待联网队列。
    final cachedZh = <String, String>{}; // fileName -> 中文名（来自表）
    final pendingQueries = <String, String>{}; // fileName -> 清理后的查询词
    for (final m in mods) {
      if (m.zhName.isNotEmpty) continue;
      final dynamicRec = modsTable.lookupByFileNameOrSlug(m.fileName, m.modId);
      final rec = (dynamicRec != null && dynamicRec.chinese.isNotEmpty)
          ? dynamicRec
          : staticTable.lookupByFileNameOrSlug(m.fileName, m.modId);
      if (rec != null && rec.chinese.isNotEmpty) {
        cachedZh[m.fileName] = rec.chinese;
      } else {
        final q = cleanModQuery(m.modName.isNotEmpty ? m.modName : m.fileName);
        if (q.isNotEmpty) pendingQueries[m.fileName] = q;
      }
    }

    // 先把缓存命中的立即写回列表（不发网络请求）。
    if (cachedZh.isNotEmpty && mounted) {
      setState(() {
        _mods = [
          for (final m in _mods)
            m.copyWithZhName(cachedZh[m.fileName] ?? m.zhName),
        ];
      });
    }
    if (pendingQueries.isEmpty) return;

    // ② 未命中才联网查 MC百科。
    final zhMap = await lookupModZhNames(pendingQueries.values);
    if (zhMap.isEmpty || !mounted) return;

    // ③ 回写动态表（按文件名，保留翻译前锁定的身份字段），下次直接命中。
    // 静态表固定不变，绝不在这里写入。
    final now = DateTime.now().millisecondsSinceEpoch;
    final onlineZh = <String, String>{}; // fileName -> 中文名（来自网络）
    for (final entry in pendingQueries.entries) {
      final zh = zhMap[entry.value] ?? '';
      if (zh.isEmpty) continue;
      onlineZh[entry.key] = zh;
      final m = mods.firstWhere(
        (x) => x.fileName == entry.key,
        orElse: () => const ModEntry(
          fileName: '', path: '', enabled: true, sizeBytes: 0,
          modId: '', modName: '', modVersion: '', loaderKind: '未知',
          hasZhCn: false,
        ),
      );
      final existing = modsTable.lookupByFileName(entry.key);
      modsStore.putRecord(
        entry.key,
        ModNameRecord(
          english: m.modName.isNotEmpty
              ? m.modName
              : (existing?.english ?? entry.value),
          chinese: zh,
          modId: m.modId.isNotEmpty ? m.modId : (existing?.modId ?? ''),
          projectId: existing?.projectId ?? '',
          originalSha1: existing?.originalSha1 ?? '',
          source: kModNameSourceMcmod,
          updatedAt: now,
        ),
      );
    }
    modsStore.save();

    // ④ 把联网查到的中文名写回列表（仍以 fileName 关联，不依赖 modName 清理）。
    if (onlineZh.isNotEmpty && mounted) {
      setState(() {
        _mods = [
          for (final m in _mods)
            m.copyWithZhName(onlineZh[m.fileName] ?? m.zhName),
        ];
      });
    }
  }

  /// 警告通道本身偶尔也会因页面刚销毁而抛错；这里兜住，避免「提示失败」
  /// 反过来把原本已捕获的扫描/选目录异常变成未捕获异常（表现为红屏崩溃）。
  void _safeWarn(String msg) {
    try {
      widget.onWarn(msg);
    } catch (_) {
      // 静默降级：原始异常已在调用处走日志，这里不再向上抛。
    }
  }

  Future<void> _pickMinecraftDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择 .minecraft 目录（含 versions 文件夹）',
      );
      if (dir == null) return;
      if (!Directory(dir).existsSync()) return;
      _store.minecraftDir = dir;
      _store.save();
      _store.selectedVersion = '';
      widget.onLog('游戏目录切换到：$dir');
      await _refreshAll();
    } catch (e) {
      _safeWarn('选择游戏目录失败：$e');
    }
  }

  /// 顶部「选择扫描目录」：选一个文件夹（或盘符）后立即递归扫描其中的
  /// Minecraft 游戏，结果直接进左侧版本管理栏。与「选择目录」的区别是——
  /// 后者只切换 .minecraft 根，这里会主动把扫到的所有版本列出来供选择。
  Future<void> _pickScanDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择要扫描的文件夹或磁盘（会自动查找其中的游戏）',
      );
      if (dir == null || dir.trim().isEmpty) return;
      if (!Directory(dir).existsSync()) {
        _safeWarn('扫描目录不存在：$dir');
        return;
      }
      await _runGameScan(dir, '正在扫描 $dir');
    } catch (e) {
      // file_picker 在部分 Windows 环境弹框/取路径时会抛平台异常：
      // 这是 async void 回调，异常逃逸会直接触发全局错误处理（红屏）。
      _safeWarn('选择扫描目录失败：$e');
    }
  }

  // ==================== 版本管理（扫描本机游戏） ====================

  /// 选一个文件夹递归扫描。扫描放 isolate，主线程只更新进度文案。
  Future<void> _scanGamesFromFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择要扫描的文件夹（会在其中递归查找游戏）',
      );
      if (dir == null || dir.trim().isEmpty) return;
      if (!Directory(dir).existsSync()) {
        _safeWarn('扫描目录不存在：$dir');
        return;
      }
      await _runGameScan(dir, '正在扫描 $dir');
    } catch (e) {
      _safeWarn('选择扫描文件夹失败：$e');
    }
  }

  /// 扫描整盘：先列出本机固定盘符让用户选，再递归扫描。
  Future<void> _scanGamesFromDrive() async {
    final drives =
        <String>[
          for (var c = 'A'.codeUnitAt(0); c <= 'Z'.codeUnitAt(0); c++)
            '${String.fromCharCode(c)}:${Platform.pathSeparator}',
        ].where((d) {
          try {
            return Directory(d).existsSync();
          } catch (_) {
            return false;
          }
        }).toList();
    if (drives.isEmpty) {
      _safeWarn('没有检测到可扫描的磁盘分区');
      return;
    }
    if (!mounted) return;
    String? picked;
    try {
      picked = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('选择要扫描的磁盘'),
          children: [
            for (final d in drives)
              SimpleDialogOption(
                onPressed: () => Navigator.of(ctx).pop(d),
                child: Text(d, style: const TextStyle(fontSize: 13)),
              ),
          ],
        ),
      );
    } catch (e) {
      _safeWarn('打开磁盘选择框失败：$e');
      return;
    }
    if (picked == null) return;
    await _runGameScan(picked, '正在扫描磁盘 $picked（可能较慢，可继续用其它功能）');
  }

  Future<void> _runGameScan(String path, String message) async {
    if (_scanningGames) return;
    if (mounted) {
      setState(() {
        _scanningGames = true;
        _scanMessage = message;
      });
    }
    try {
      final normalized = path.replaceAll('\\', '/').toLowerCase();
      // 借鉴 PCL2：先算轻量目录指纹（只列目录名+mtime），同一起点且指纹
      // 未变就复用上次结果，跳过耗时的逐版本 json 解析。指纹在 isolate 算。
      final signature = await gameScanSignatureInIsolate(path);
      final canReuse = normalized == _store.lastScanPath.toLowerCase() &&
          signature.isNotEmpty &&
          signature == _store.lastScanSignature &&
          _store.lastScanEntries.isNotEmpty;
      final List<GameScanEntry> found;
      if (canReuse) {
        found = _store.lastScanEntries;
        widget.onLog('版本目录未变化，复用上次扫描结果（${found.length} 个）');
      } else {
        found = await scanGameVersionsInIsolate(path);
        _store.lastScanPath = path;
        _store.lastScanSignature = signature;
        _store.lastScanEntries = List<GameScanEntry>.from(found);
      }
      if (!mounted) return;
      final before = _store.gameLibrary.length;
      // 增量合并：已有条目（含用户移除过的）按 key 去重，不重复添加。
      final keys = _store.gameLibrary.map((e) => e.key).toSet();
      for (final e in found) {
        if (keys.add(e.key)) _store.gameLibrary.add(e);
      }
      _store.save();
      final added = _store.gameLibrary.length - before;
      widget.onLog('游戏扫描完成：$path，找到 ${found.length} 个版本，新增 $added 个');
      if (mounted) setState(() {});
    } catch (e) {
      _safeWarn('扫描游戏失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _scanningGames = false;
          _scanMessage = '';
        });
      }
    }
  }

  /// 选择一个扫描到的游戏：切换游戏根与当前版本，刷新实例/Java/mods。
  Future<void> _selectGame(GameScanEntry e) async {
    if (e.root.isEmpty || !Directory(e.root).existsSync()) {
      widget.onWarn('游戏目录已不存在：${e.root}');
      return;
    }
    _store.minecraftDir = e.root;
    _store.selectedVersion = e.id;
    _store.save();
    widget.onLog('已选择游戏：${e.displayName}（${e.root}）');
    await _refreshAll();
  }

  /// 从游戏库移除一行：只改列表，不删除磁盘上的任何文件。
  void _removeGame(GameScanEntry e) {
    setState(() {
      _store.gameLibrary.removeWhere((x) => x.key == e.key);
    });
    _store.save();
    widget.onLog('已从版本管理列表移除：${e.displayName}（磁盘文件未改动）');
  }

  /// 收藏/取消收藏：置顶到「收藏夹」分组，写入 launcher.json。
  void _toggleGameStar(GameScanEntry e) {
    setState(() {
      final i = _store.gameLibrary.indexWhere((x) => x.key == e.key);
      if (i >= 0) _store.gameLibrary[i] = e.copyWith(isStar: !e.isStar);
    });
    _store.save();
    widget.onLog(e.isStar
        ? '已收藏游戏：${e.displayName}'
        : '已取消收藏：${e.displayName}');
  }

  /// 在资源管理器中打开该版本的版本目录（不碰文件）。
  void _openGameFolder(GameScanEntry e) {
    _openPath(versionDirOf(e));
  }

  /// 真删磁盘：先弹二次确认警告，确认后把该版本目录移到回收站（可恢复）。
  /// 与「移除」严格区分——这个动作不可通过重新扫描找回。
  Future<void> _deleteGame(GameScanEntry e) async {
    final dir = versionDirOf(e);
    if (!Directory(dir).existsSync()) {
      widget.onWarn('版本目录已不存在：$dir');
      if (mounted) {
        setState(() => _store.gameLibrary.removeWhere((x) => x.key == e.key));
        _store.save();
      }
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.red, size: 20),
            SizedBox(width: 8),
            Text('确认删除版本？'),
          ],
        ),
        content: Text(
          '将把版本「${e.displayName}」的目录移到回收站：\n$dir\n\n'
          '· 该版本的模组、存档、配置可能被一并删除\n'
          '· 操作后需从回收站手动恢复，重新扫描也能找回\n'
          '· 如果只想从列表去掉、保留文件，请点「移除」',
          style: const TextStyle(fontSize: 12.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('移到回收站'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      // PowerShell 调 VisualBasic 的 FileSystem，等价 PCL2 的 SendToRecycleBin：
      // 移到回收站而非永久删除，误删可恢复。路径里的单引号需双写转义。
      final psPath = dir.replaceAll("'", "''");
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "Add-Type -AssemblyName Microsoft.VisualBasic; "
            "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory('$psPath',"
            "'OnlyErrorDialogs','SendToRecycleBin')",
      ]);
      if (result.exitCode != 0) {
        throw Exception('${result.stderr}'.trim().isEmpty
            ? '退出码 ${result.exitCode}'
            : '${result.stderr}'.trim());
      }
      if (!mounted) return;
      setState(() => _store.gameLibrary.removeWhere((x) => x.key == e.key));
      // 目录已删，扫描缓存失效，清空以免下次复用已删结果。
      _store.lastScanSignature = '';
      _store.lastScanEntries = [];
      _store.save();
      widget.onLog('已删除版本到回收站：${e.displayName}（$dir）');
    } catch (err) {
      widget.onWarn('删除版本失败：$err');
    }
  }

  void _clearGameLibrary() {
    final n = _store.gameLibrary.length;
    setState(() => _store.gameLibrary = []);
    // 清空后作废指纹缓存，保证再次扫描会真正重扫而不是立刻把条目加回来。
    _store.lastScanPath = '';
    _store.lastScanSignature = '';
    _store.lastScanEntries = [];
    _store.save();
    widget.onLog('已清空版本管理列表（$n 条，磁盘文件未改动）');
  }

  /// 一键迁移：扫描 PCL2 / PCL / 官方默认位置的游戏根，选一个直接切换。
  /// 复用现有 minecraftDir + scanInstances，不改 PCL 的任何文件。
  Future<void> _importFromPcl() async {
    final c = McColors.of(context);
    final roots = discoverPclGameRoots(preferred: _store.minecraftDir);
    if (!mounted) return;
    if (roots.isEmpty) {
      widget.onWarn(
        '没有找到可迁移的 PCL 游戏目录\n'
        '可点「选择目录」手动指定含 versions 文件夹的 .minecraft',
      );
      return;
    }
    if (roots.length == 1) {
      await _applyPclRoot(roots.first);
      return;
    }
    final picked = await showDialog<PclGameRoot>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择要迁移的游戏目录'),
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              '检测到 ${roots.length} 个游戏目录，选中后直接载入其全部版本与模组。',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ),
          const SizedBox(height: 4),
          ...roots.map(
            (r) => SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(r),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Icon(Icons.folder_copy_outlined, size: 18, color: c.grass),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.label,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${r.path} · ${r.instanceCount} 个版本'
                            '${r.hasMods ? ' · 含 mods' : ''}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (picked != null && mounted) await _applyPclRoot(picked);
  }

  Future<void> _applyPclRoot(PclGameRoot root) async {
    _store.minecraftDir = root.path;
    _store.save();
    _store.selectedVersion = '';
    widget.onLog(
      '已从 ${root.label} 迁移游戏目录：${root.path}'
      '（${root.instanceCount} 个版本）',
    );
    await _refreshAll();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已载入 ${root.instanceCount} 个版本 · ${root.label}'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<JavaInfo?> _resolveJava(InstanceInfo inst) async {
    final override = _store.peekOverride(inst.id);
    final manual = override?.javaPath ?? '';
    if (manual.isNotEmpty && File(manual).existsSync()) {
      final info = _javas.where((j) => j.path == manual).toList();
      if (info.isNotEmpty) return info.first;
      return JavaInfo(
        path: manual,
        version: '?',
        major: _requiredJava,
        arch: 'x86_64',
        vendor: '',
        home: File(manual).parent.parent.path,
        source: '手动指定',
      );
    }
    if (_store.javaPath.isNotEmpty) {
      final m = _javas.where((j) => j.path == _store.javaPath).toList();
      if (m.isNotEmpty && m.first.major >= _requiredJava) return m.first;
    }
    return pickJava(_javas, _requiredJava);
  }

  /// 顶栏「启动」与页内大按钮共用入口。
  Future<void> quickLaunch() async {
    if (_running) {
      await _stopGame();
      return;
    }
    await _launch();
  }

  /// 联机页「一键加入」：把地址注入一次性启动参数，再走正常启动流程。
  Future<void> joinServer(String address) async {
    if (_running) {
      widget.onWarn('游戏正在运行，先停止再加入服务器');
      return;
    }
    _store.pendingJoinAddress = address;
    try {
      await _launch();
    } finally {
      // 一次性参数：无论启动成功与否都清空，避免下次普通启动误联机。
      _store.pendingJoinAddress = '';
    }
  }

  /// 从「整合包汉化 → 去游戏中心安装」跳来：切到「安装」子页并带上产物路径。
  void acceptModpackForInstall(String path) {
    if (path.trim().isEmpty || !File(path).existsSync()) {
      widget.onWarn('整合包文件不存在：$path');
      return;
    }
    if (!mounted) return;
    setState(() {
      _pendingModpackPath = path;
      _sub = 3;
    });
    widget.onLog('已带入待安装整合包：${path.split(Platform.pathSeparator).last}');
  }

  Future<void> _launch() async {
    final inst = _instance;
    if (inst == null) {
      widget.onWarn('还没有可启动的实例，先在「安装」里装一个版本');
      setState(() => _sub = 3);
      return;
    }
    if (_preparing) return;
    var restartLaunch = false;
    setState(() {
      _preparing = true;
      _diag = null;
      _prepMsg = '检查 Java 与依赖…';
    });
    try {
      var java = await _resolveJava(inst);
      if (java == null) {
        final ok = await _confirm(
          '缺少 Java $_requiredJava',
          '这个实例需要 Java $_requiredJava，本机没有找到合适的运行时。\n\n'
              '是否现在自动下载 Temurin JDK $_requiredJava（约 180–300 MB）？',
        );
        if (!ok) return;
        setState(() => _prepMsg = '下载 Java $_requiredJava…');
        final r = await downloadJava(
          _requiredJava,
          '${widget.cfg.dataDir}${Platform.pathSeparator}java',
          onProgress: (p) =>
              setState(() => _prepMsg = '${p.stage}：${p.message}'),
        );
        await _probeJava();
        final found = _javas.where((j) => j.path == r.javaExe).toList();
        if (found.isEmpty) {
          widget.onWarn('Java 下载完成但没探测到，请手动选择：${r.javaExe}');
          return;
        }
        java = found.first;
      }

      // 启动前体检：有 mod 但版本是原版/OptiFine → mod 不会生效，先问用户。
      final missing = detectLoaderMissing(inst);
      if (missing != null) {
        setState(() => _prepMsg = '分析 mod 所需的加载器…');
        final hints = await _loaderHintsFor(inst);
        final suggestions = suggestLoaders(hints);
        final result = await _confirmLoaderMissing(missing, suggestions);
        if (result.choice == _LoaderMissingChoice.cancel) return;
        if (result.choice == _LoaderMissingChoice.goInstall) {
          widget.onLog('已取消启动，请为 Minecraft ${inst.mcVersion} 安装加载器后再启动');
          if (mounted) setState(() => _sub = 3);
          return;
        }
        if (result.choice == _LoaderMissingChoice.install &&
            result.suggestion != null) {
          final ok = await _installSuggestedLoader(inst, java, result.suggestion!);
          if (!ok) return;
          // 装完已自动切换到新版本；等 finally 清掉 _preparing 后重新走启动。
          restartLaunch = true;
          return;
        }
        widget.onWarn('已忽略加载器缺失提示，本次启动 mod 可能不生效');
      }

      setState(() => _prepMsg = '构建启动命令…');
      // 启动前体检：缺文件时弹窗提示，可尝试补全；补不全也允许启动
      // （保留 PCL 的「不硬拦」哲学，真缺文件交给 JVM 报错 + 崩溃分析）。
      // 注意：根因「游戏目录选错导致补到空壳目录」已在 _bootstrap 修复，
      // 正常不会误报；这里只是兜底提示。
      var plan = buildLaunchPlan(_store.toSettings(inst.id, java.path));
      if (plan.missingFiles.isNotEmpty) {
        final choice = await _confirmFilesMissing(
          plan.missingFiles,
          _store.minecraftDir,
        );
        if (choice == _FilesMissingChoice.cancel) return;
        if (choice == _FilesMissingChoice.download) {
          setState(() => _prepMsg = '补全缺失文件…');
          final (fixed, errors) = await repairInstance(
            _store.minecraftDir,
            inst.id,
            DownloadSource(useMirror: _store.downloadMirror == 'bmclapi'),
            onProgress: (p) =>
                setState(() => _prepMsg = '${p.stage}：${p.message}'),
          );
          plan = buildLaunchPlan(_store.toSettings(inst.id, java.path));
          if (plan.missingFiles.isNotEmpty) {
            // 补不全也照常启动，只把真实原因作为警告记录，绝不阻断。
            final names = plan.missingFiles
                .take(5)
                .map((p) => '· ${p.split(Platform.pathSeparator).last}')
                .join('\n');
            final more = plan.missingFiles.length > 5 ? '\n· …' : '';
            final reasons = errors.isEmpty
                ? ''
                : '\n补全失败：${errors.take(3).join('；')}';
            widget.onWarn(
              '补全 $fixed 个后仍提示缺 ${plan.missingFiles.length} 个文件'
              '（已尝试启动，若真的缺文件游戏会报错）：\n'
              '$names$more$reasons',
            );
          }
        }
      }

      setState(() {
        _prepMsg = '';
        _sub = 2;
        _logLines = [];
      });
      if (_store.minimizeOnLaunch) {
        try {
          await windowManager.minimize();
        } catch (_) {}
      }
      widget.onLog(
        '启动 ${inst.id}（Java ${java.major}，${_store.maxMemoryMb} MB）',
      );
      final result = await _runner.launch(plan);
      _lastCrashReport = result.crashReportPath;
      final diag = analyzeCrash(
        reportPath: result.crashReportPath,
        logTail: result.tail,
        exitCode: result.exitCode,
        userStopped: result.stoppedByUser,
      );
      if (!mounted) return;
      setState(() {
        _diag = diag;
        if (diag.crashed) _sub = 5;
        _instances = scanInstances(_store.minecraftDir);
      });
      if (diag.crashed) {
        widget.onWarn('游戏异常退出：${diag.headline}');
      } else {
        widget.onLog('游戏正常退出（${result.duration.inSeconds} 秒）');
      }
    } catch (e) {
      widget.onWarn('启动失败：$e');
    } finally {
      if (mounted) setState(() => _preparing = false);
      if (restartLaunch) unawaited(_launch());
    }
  }

  /// 扫描当前实例的 mods 目录，收集每个已启用 mod 的加载器线索。
  Future<List<ModLoaderHint>> _loaderHintsFor(InstanceInfo inst) async {
    final dir = modsDirFor(_store.minecraftDir, inst);
    if (!Directory(dir).existsSync()) return const [];
    try {
      final mods = await loadModsInIsolate(dir);
      return [
        for (final m in mods)
          if (m.enabled) ModLoaderHint(m.loaderKind, m.displayName),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 按推断出的加载器类型直接下载安装，并切换到新版本。
  Future<bool> _installSuggestedLoader(
    InstanceInfo inst,
    JavaInfo java,
    LoaderSuggestion suggestion,
  ) async {
    try {
      final source = DownloadSource(
        useMirror: _store.downloadMirror == 'bmclapi',
      );
      void progress(DownloadTaskProgress p) {
        if (mounted) setState(() => _prepMsg = '${p.stage}：${p.message}');
      }

      setState(() => _prepMsg = '下载 ${suggestion.label} 加载器…');
      late final String newId;
      if (suggestion.kind == ModLoaderKind.fabric ||
          suggestion.kind == ModLoaderKind.quilt) {
        newId = await installFabricLike(
          _store.minecraftDir,
          mcVersion: inst.mcVersion,
          quilt: suggestion.kind == ModLoaderKind.quilt,
          source: source,
          onProgress: progress,
        );
      } else {
        final version = await resolveLoaderVersion(
          suggestion.kind,
          inst.mcVersion,
        );
        if (version == null) {
          widget.onWarn(
            '没能自动找到适配 Minecraft ${inst.mcVersion} 的 ${suggestion.label} 版本，'
            '请在安装页手动选择',
          );
          if (mounted) setState(() => _sub = 3);
          return false;
        }
        newId = await installForgeLike(
          _store.minecraftDir,
          mcVersion: inst.mcVersion,
          loaderVersion: version,
          javaPath: java.path,
          neoForge: suggestion.kind == ModLoaderKind.neoForge,
          source: source,
          onProgress: progress,
        );
      }

      _store.selectedVersion = newId;
      await _refreshAll();
      widget.onLog('已安装 ${suggestion.label} 加载器：$newId，并切换到该版本');
      final oldModsDir = modsDirFor(_store.minecraftDir, inst);
      final newInst = _instances.where((e) => e.id == newId).firstOrNull;
      final newModsDir = newInst == null
          ? ''
          : modsDirFor(_store.minecraftDir, newInst);
      if (newModsDir.isNotEmpty && newModsDir != oldModsDir) {
        widget.onWarn(
          'mod 原来放在版本专用目录（$oldModsDir），新加载器版本不会读取。'
          '请把 mods 移到 .minecraft/mods 后再启动。',
        );
      }
      return true;
    } catch (e) {
      widget.onWarn('安装 ${suggestion.label} 失败：$e');
      return false;
    }
  }

  Future<void> _stopGame() async {
    final ok = await _confirm('结束游戏', '确定要结束正在运行的 Minecraft 吗？未保存的进度会丢失。');
    if (!ok) return;
    await _runner.stop();
    widget.onLog('已请求结束游戏进程');
  }

  /// 加载器缺失弹窗：按 mod 类型给出一键安装入口，仍可取消/忽略/手动安装。
  Future<_LoaderMissingResult> _confirmLoaderMissing(
    LoaderMissingIssue issue,
    List<LoaderSuggestion> suggestions,
  ) async {
    final r = await showDialog<_LoaderMissingResult>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('启动前体检：mod 不会生效',
            style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${issue.reason}\n\n${issue.advice}',
                  style: const TextStyle(fontSize: 12.5, height: 1.7),
                ),
                if (suggestions.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text(
                    '检测到 mod 需要的加载器：',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  for (final s in suggestions.take(3)) ...[
                    Text(
                      '${s.label} × ${s.count}${s.examples.isEmpty ? '' : "（${s.examples.join('、')}）"}',
                      style: const TextStyle(fontSize: 11.5, height: 1.5),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () => Navigator.pop(
                          ctx,
                          _LoaderMissingResult(
                            _LoaderMissingChoice.install,
                            s,
                          ),
                        ),
                        icon: const Icon(Icons.download_outlined, size: 15),
                        label: Text('一键安装 ${s.label}'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
                const Text(
                  '安装后会自动切换到新版本并继续启动；也可取消后手动选择。',
                  style: TextStyle(fontSize: 11, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, const _LoaderMissingResult(_LoaderMissingChoice.cancel)),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              ctx,
              const _LoaderMissingResult(_LoaderMissingChoice.launchAnyway),
            ),
            child: const Text('仍然启动'),
          ),
          if (suggestions.isEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                const _LoaderMissingResult(_LoaderMissingChoice.goInstall),
              ),
              child: const Text('去装加载器'),
            ),
        ],
      ),
    );
    return r ?? const _LoaderMissingResult(_LoaderMissingChoice.cancel);
  }

  /// 文件体检缺失对话框：显示真实检查目录，永远给「仍然启动」出路。
  Future<_FilesMissingChoice> _confirmFilesMissing(
    List<String> missing,
    String minecraftDir,
  ) async {
    final r = await showDialog<_FilesMissingChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('启动前体检：部分文件未找到',
            style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '体检提示下列文件不在预期位置（可能只是精简包/改名，未必真的缺）：',
                  style: TextStyle(fontSize: 12.5, height: 1.7),
                ),
                const SizedBox(height: 8),
                for (final p in missing.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '· ${p.split(Platform.pathSeparator).last}',
                      style: const TextStyle(fontSize: 11.5, height: 1.4),
                    ),
                  ),
                if (missing.length > 8)
                  Text('· …另有 ${missing.length - 8} 个',
                      style: const TextStyle(fontSize: 11.5)),
                const SizedBox(height: 12),
                Text(
                  '检查目录：$minecraftDir',
                  style: const TextStyle(fontSize: 11, height: 1.5),
                ),
                const SizedBox(height: 6),
                const Text(
                  '如果这不是你平时用的游戏目录，请到「设置 → 游戏目录」改正后再启动。'
                  '也可以直接启动，真缺文件时游戏会给出具体报错。',
                  style: TextStyle(fontSize: 11, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, _FilesMissingChoice.cancel),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, _FilesMissingChoice.launchAnyway),
            child: const Text('仍然启动'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, _FilesMissingChoice.download),
            child: const Text('尝试补全'),
          ),
        ],
      ),
    );
    return r ?? _FilesMissingChoice.cancel;
  }

  Future<bool> _confirm(String title, String content) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Text(
          content,
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  /// 与 listMods 一致的排序：启用的在前，再按展示名排序。
  /// 局部更新后手动重排，避免整表 _loadMods 重建导致滚动位置跳回顶部。
  List<ModEntry> _sortedMods(List<ModEntry> mods) {
    final out = List<ModEntry>.from(mods);
    out.sort((a, b) {
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return out;
  }

  /// 同步单条或一批条目的「文件改名」结果到内存列表。
  /// [renamed] 里是「原条目 path → 新 path」；新 path 与原来不同表示文件名变了。
  void _applyModRenames(Map<String, String> renamed) {
    if (renamed.isEmpty || !mounted) return;
    setState(() {
      _mods = _sortedMods(_mods.map((m) {
        final newPath = renamed[m.path];
        if (newPath == null || newPath == m.path) return m;
        return m.copyWith(
          fileName: newPath.split(Platform.pathSeparator).last,
          path: newPath,
          enabled: !m.enabled,
        );
      }).toList());
    });
  }

  Future<void> _toggleMod(ModEntry m) async {
    try {
      final newPath = setModEnabled(m, !m.enabled);
      widget.onLog('${m.enabled ? '禁用' : '启用'}模组：${m.fileName}');
      _applyModRenames({m.path: newPath});
    } catch (e) {
      widget.onWarn('操作失败：$e');
    }
  }

  /// 批量启用/禁用：[enable] 为 true 时把选中的禁用项启用，反之禁用启用项。
  /// 逐条处理，单条失败不影响其它；最后一次性局部刷新（不跳页头）。
  Future<void> _batchSetModsEnabled(List<ModEntry> mods, bool enable) async {
    final renamed = <String, String>{};
    var changed = 0;
    for (final m in mods) {
      if (m.enabled == enable) continue; // 已是目标状态，跳过
      try {
        renamed[m.path] = setModEnabled(m, enable);
        changed++;
      } catch (e) {
        widget.onWarn('${m.fileName} 操作失败：$e');
      }
    }
    _applyModRenames(renamed);
    if (changed > 0) {
      widget.onLog('批量${enable ? '启用' : '禁用'} $changed 个模组');
    }
  }

  /// 批量移除：确认后逐条移到 .trash/，一次性从内存列表移除（不跳页头）。
  Future<void> _batchTrashMods(List<ModEntry> mods) async {
    if (mods.isEmpty) return;
    final ok = await _confirm(
      '批量移除模组',
      '把选中的 ${mods.length} 个模组移到 mods/.trash/？\n（不直接删除，可手动找回）',
    );
    if (!ok) return;
    final moved = <String>{};
    var changed = 0;
    for (final m in mods) {
      try {
        trashMod(m);
        moved.add(m.path);
        changed++;
      } catch (e) {
        widget.onWarn('${m.fileName} 移除失败：$e');
      }
    }
    if (moved.isNotEmpty && mounted) {
      setState(() => _mods = _mods.where((m) => !moved.contains(m.path)).toList());
    }
    if (changed > 0) widget.onLog('批量移除 $changed 个模组');
  }

  Future<void> _trashMod(ModEntry m) async {
    final ok = await _confirm(
      '移除模组',
      '把 ${m.fileName} 移到 mods/.trash/？\n（不直接删除，可手动找回）',
    );
    if (!ok) return;
    try {
      final dst = trashMod(m);
      widget.onLog('已移到回收目录：$dst');
      if (mounted) {
        setState(() => _mods = _mods.where((x) => x.path != m.path).toList());
      }
    } catch (e) {
      widget.onWarn('移除失败：$e');
    }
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
  Future<void> _copyDiagnostic() async {
    final d = _diag;
    if (d == null) return;
    final inst = _instance;
    // 优先取用户在设置里指定的 Java，否则取能满足版本要求的第一个。
    JavaInfo? java;
    if (_store.javaPath.isNotEmpty) {
      for (final j in _javas) {
        if (j.path == _store.javaPath) {
          java = j;
          break;
        }
      }
    }
    java ??= _javas.isEmpty ? null : _javas.first;

    final text = buildDiagnosticReport(
      d,
      appVersion: kAppVersionShort,
      timestamp: DateTime.now().toLocal().toString().split('.').first,
      mcVersion: inst?.mcVersion ?? '',
      loader: inst?.loader ?? '',
      javaVersion: java?.version ?? '',
      javaMajor: java?.major ?? 0,
      maxMemoryMb: _store.maxMemoryMb,
      recentLog: _logLines.length > 40
          ? _logLines.sublist(_logLines.length - 40)
          : List<String>.from(_logLines),
    );
    try {
      await Clipboard.setData(ClipboardData(text: text));
      widget.onLog('诊断信息已复制到剪贴板（${text.length} 字符）');
    } catch (e) {
      widget.onWarn('复制失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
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
                    // 「安装」从下方子页签提到顶部，与扫描/刷新/导入 PCL 并排，
                    // 安装原版、加载器与汉化整合包都能一键直达。
                    _headBtn(
                      context,
                      icon: Icons.install_desktop,
                      label: '安装',
                      onTap: () => setState(() => _sub = 3),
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

  Widget _headBtn(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool primary = false,
  }) {
    return smallBtn(
      context,
      label: label,
      icon: icon,
      onTap: onTap,
      primary: primary,
    );
  }

  /// 左侧「版本管理」栏：版本管理的唯一入口。
  /// 扫描 / 清空在顶部工具行，条目的选择/收藏/打开/移除/删除走右键菜单。
  Widget _gameLibrarySidebar(McColors c) {
    final lib = _store.gameLibrary;
    final selectedKey = gameKey(_store.minecraftDir, _store.selectedVersion);
    return Container(
      width: 232,
      color: c.card2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 10, 8),
            child: Row(
              children: [
                Icon(Icons.library_books_outlined, size: 14, color: c.grass),
                const SizedBox(width: 6),
                Text(
                  '版本管理',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 1.2,
                    color: c.muted,
                  ),
                ),
                const Spacer(),
                Text('${lib.length} 个', style: TextStyle(fontSize: 11, color: c.muted)),
              ],
            ),
          ),
          // 扫描 / 清空工具行：原来在底部「版本管理」页签，现并入此处。
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Row(
              children: [
                _libTool(c, '扫描文件夹', Icons.folder_open_outlined,
                    _scanningGames ? null : _scanGamesFromFolder),
                const SizedBox(width: 4),
                _libTool(c, '扫描整盘', Icons.storage_outlined,
                    _scanningGames ? null : _scanGamesFromDrive),
                const SizedBox(width: 4),
                _libTool(c, '清空列表', Icons.delete_sweep_outlined,
                    _scanningGames || lib.isEmpty ? null : _clearGameLibrary),
              ],
            ),
          ),
          if (_scanningGames)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 10, 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.6, color: c.grass),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _scanMessage.isEmpty ? '正在扫描…' : _scanMessage,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _scanningGames && lib.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                    child: Text(
                      _scanMessage.isEmpty ? '正在扫描…' : _scanMessage,
                      style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                    ),
                  )
                : lib.isEmpty
                    ? McEmpty(
                        '还没有扫描到游戏\n点上方「选择扫描目录」，\n选中文件夹或盘符即自动扫描',
                        icon: Icons.library_books_outlined,
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 8),
                        itemCount: lib.length,
                        itemBuilder: (ctx, i) =>
                            _gameLibraryTile(c, lib[i], lib[i].key == selectedKey),
                      ),
          ),
          Divider(height: 1, color: c.line2),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  lib.isEmpty
                      ? '扫描结果自动保存在本机'
                      : '点选启动 · 右键管理 · ${_javas.length} 个 Java',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 4),
                InkWell(
                  onTap: _pickMinecraftDir,
                  borderRadius: BorderRadius.circular(4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.folder_open_outlined, size: 12, color: c.text2),
                      const SizedBox(width: 5),
                      Text(
                        '指定游戏目录',
                        style: TextStyle(fontSize: 10.5, color: c.text2),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _gameLibraryTile(McColors c, GameScanEntry e, bool on) {
    return InkWell(
      hoverColor: c.grassSoft.withValues(alpha: 0.5),
      onTap: () => _selectGame(e),
      onSecondaryTapDown: (d) => _showVersionMenu(e, d.globalPosition),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
        decoration: BoxDecoration(
          color: on ? c.grassSoft : Colors.transparent,
          // 四边同色，避免异色边框 + borderRadius 触发 Flutter 断言；
          // 选中靠左边框加宽 + 背景色表达。
          border: on
              ? Border(
                  left: BorderSide(color: c.grassDeep, width: 3),
                  top: BorderSide(color: c.grassDeep, width: 1),
                  right: BorderSide(color: c.grassDeep, width: 1),
                  bottom: BorderSide(color: c.grassDeep, width: 1),
                )
              : Border.all(color: Colors.transparent),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  e.isStar
                      ? Icons.star_rounded
                      : (e.launchable
                          ? Icons.sports_esports_outlined
                          : Icons.build_outlined),
                  size: 14,
                  color: on
                      ? c.grass
                      : (e.isStar ? c.gold : (e.launchable ? c.muted : c.red)),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _zhVersionName(e),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: on ? c.text : c.text2,
                      fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Wrap(
              spacing: 5,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (e.loader.isNotEmpty && e.loader != 'vanilla')
                  _miniTag(c, zhLoader(e.loader), c.gold),
                if (e.mcVersion.isNotEmpty) _miniTag(c, '${e.mcVersion} 版', c.diamond),
                if (!e.launchable) _miniTag(c, '待补全', c.red),
                if (e.modsCount > 0)
                  Text(
                    '${e.modsCount} 个模组',
                    style: TextStyle(fontSize: 9.5, color: c.muted),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _zhVersionName(GameScanEntry e) => versionFolderName(e);

  Widget _miniTag(McColors c, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(text, style: TextStyle(fontSize: 9.5, color: color)),
    );
  }

  /// 版本栏顶部的紧凑工具按钮（扫描 / 清空）。
  Widget _libTool(McColors c, String tooltip, IconData icon, VoidCallback? onTap) {
    return Expanded(
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(5),
          child: Container(
            height: 27,
            decoration: BoxDecoration(
              color: c.card,
              border: Border.all(color: c.line2),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 12, color: onTap == null ? c.muted : c.text2),
                const SizedBox(width: 4),
                Text(
                  tooltip,
                  style: TextStyle(fontSize: 10, color: onTap == null ? c.muted : c.text2),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 版本行右键菜单：选择 / 打开文件夹 / 收藏 / 移除 / 删除（红字）。
  /// 平时行上不显示这些按钮，保持版本栏简洁。
  void _showVersionMenu(GameScanEntry e, Offset pos) {
    final c = McColors.of(context);
    final selected = e.key == gameKey(_store.minecraftDir, _store.selectedVersion);
    showMenu<String>(
      context: context,
      // 以右键位置弹出。
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
        PopupMenuItem<String>(
          value: 'select',
          enabled: !selected,
          child: _menuRow(Icons.play_arrow_rounded, selected ? '当前版本' : '选择启动', c.grass),
        ),
        PopupMenuItem<String>(
          value: 'open',
          child: _menuRow(Icons.folder_open_outlined, '打开版本文件夹', c.text2),
        ),
        PopupMenuItem<String>(
          value: 'star',
          child: _menuRow(
            e.isStar ? Icons.star_rounded : Icons.star_border_rounded,
            e.isStar ? '取消收藏' : '收藏',
            c.gold,
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'remove',
          child: _menuRow(Icons.close_outlined, '移除（仅列表）', c.text2),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: _menuRow(Icons.delete_forever_outlined, '删除（含磁盘文件）', c.red),
        ),
      ],
    ).then((v) {
      if (v == null || !mounted) return;
      switch (v) {
        case 'select':
          _selectGame(e);
        case 'open':
          _openGameFolder(e);
        case 'star':
          _toggleGameStar(e);
        case 'remove':
          _removeGame(e);
        case 'delete':
          _deleteGame(e);
      }
    });
  }

  Widget _menuRow(IconData icon, String label, Color color) {
    return Row(
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(fontSize: 12.5, color: color)),
      ],
    );
  }

  /// 当前实例大卡：全 App 唯一的启动入口就在这里。
  /// 草绿左边条强调主角地位，状态/标签/信息分层排布。
  Widget _launchCard(McColors c, InstanceInfo? inst) {
    final javaOk = _javas.any((j) => j.major >= _requiredJava);
    final ready = inst != null && javaOk && inst.hasClientJar && !_preparing;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Stack(
          children: [
            // 草绿左边条：用 Stack 叠放并撑满高度，避免 stretch 在无界约束下崩溃。
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 3, color: c.grass),
            ),
            Row(
              children: [
                const SizedBox(width: 17),
                // 信息列：当前实例 / 状态 / 名称 / 标签 / 概要
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '当前实例',
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                            const SizedBox(width: 8),
                            if (_preparing)
                              SizedBox(
                                width: 11,
                                height: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  color: c.diamond,
                                ),
                              )
                            else if (_running)
                              _statusPill(c, '运行中', c.diamond)
                            else if (ready)
                              _statusPill(c, '已就绪', c.grass)
                            else
                              _statusPill(c, '待配置', c.gold),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _preparing ? _prepMsg : inst?.id ?? '未选择实例',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                        if (inst != null) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            children: [
                              if (inst.loader != 'vanilla')
                                _miniTag(c, inst.loader, c.gold),
                              _miniTag(c, inst.mcVersion, c.diamond),
                              _miniTag(
                                c,
                                'Java ${inst.javaMajor > 0 ? inst.javaMajor : '?'}',
                                c.muted,
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 9),
                        Text(
                          inst == null
                              ? '先在左侧选一个实例'
                              : '${inst.modsEnabled} 个模组 · 分配 ${_store.maxMemoryMb} MB · '
                                    '${_store.minecraftDir.isEmpty ? '未设置目录' : _store.minecraftDir}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // 唯一的大启动按钮
                Center(child: _bigLaunchBtn(c, inst)),
                const SizedBox(width: 16),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusPill(McColors c, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 10.5, color: color)),
        ],
      ),
    );
  }

  /// 三张指标卡：模组数 / 内存 / Java，关键状态一眼可读。
  Widget _metricCards(McColors c, InstanceInfo? inst) {
    final javaOk = _javas.any((j) => j.major >= _requiredJava);
    // 区分"本机一个 Java 都没有"和"有 Java 但都低于当前实例要求"，
    // 避免用户明明装了 Java 却看到"缺/未安装"，误以为扫描失败。
    final javaValue = javaOk
        ? '$_requiredJava'
        : (_javas.isEmpty ? '未找到' : _javas.first.major.toString());
    final javaNote = javaOk
        ? '可用'
        : (_javas.isEmpty ? '未安装' : '偏低需 $_requiredJava');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: _metricCard(
              c,
              label: '已装模组',
              value: '${inst?.modsEnabled ?? 0}',
              note: '个已启用',
              valueColor: c.grass,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _metricCard(
              c,
              label: '内存分配',
              value: '${_store.maxMemoryMb}',
              note: 'MB',
              valueColor: c.diamond,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _metricCard(
              c,
              label: 'Java 版本',
              value: javaValue,
              note: javaNote,
              // Java 可用时用中性主文本色，避免三张卡全绿导致重点模糊。
              valueColor: javaOk ? c.text : c.gold,
              // 扫把按钮紧贴 Java 版本：一键重新扫描并查看本机所有 Java 清单。
              trailing: InkWell(
                onTap: _scanJavaAndShow,
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: _probingJava
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: c.grass,
                          ),
                        )
                      : Icon(
                          Icons.cleaning_services_outlined,
                          size: 15,
                          color: c.grass,
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricCard(
    McColors c, {
    required String label,
    required String value,
    required String note,
    Color? valueColor,
    bool warn = false,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(mcCardRadius),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: valueColor ?? (warn ? c.gold : c.grass),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(note, style: TextStyle(fontSize: 11, color: c.muted)),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 4),
                trailing,
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _bigLaunchBtn(McColors c, InstanceInfo? inst) {
    return _PrimaryActionButton(
      c: c,
      // 游戏运行中即使暂时读不到实例，也必须能点「结束游戏」，否则会卡死。
      disabled: (inst == null || _preparing) && !_running,
      busy: _preparing && !_running,
      isStop: _running,
      onTap: () => _running ? _stopGame() : quickLaunch(),
    );
  }

  /// 下划线式页签：视觉更轻，7 个页签内容全部保留（index 与 _subBody 对应）。
  /// 版本管理已并入左侧版本栏，这里不再单独占一个页签。
  Widget _subTabs(McColors c) {
    const labels = ['设置', '模组', '日志', '安装', '下载中心', '崩溃', '联机'];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      // 窄窗下 7 个子页签可横向滚动，避免把整页撑破或挤成两行。
      child: SingleChildScrollView(
        controller: _subTabCtrl,
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              InkWell(
                onTap: () => setState(() => _sub = i),
                child: Container(
                  padding: const EdgeInsets.only(bottom: 9),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: _sub == i ? c.grass : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        labels[i],
                        style: TextStyle(
                          fontSize: 12.5,
                          color: _sub == i ? c.grassDeep : c.text2,
                          fontWeight: _sub == i
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      if (i == 1 && _mods.isNotEmpty) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: c.grassSoft,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '${_mods.length}',
                            style: TextStyle(fontSize: 10, color: c.grassDeep),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (i != labels.length - 1) const SizedBox(width: 18),
            ],
            const SizedBox(width: 12),
            if (_diag?.crashed == true && _sub != 5)
              McPill('上次异常退出', tone: McTone.err),
          ],
        ),
      ),
    );
  }

  /// 子页同样常驻（IndexedStack）：安装进度、模组滚动位置、日志滚动位置
  /// 在切来切去时都不会丢。IndexedStack 会把 5 个面板都构建一次，
  /// 但只有可见的那个参与布局与绘制，开销可以接受。
  Widget _subBody(McColors c) {
    return IndexedStack(
      index: _sub,
      children: [
        _settingsPanel(c),
        ModsPanel(
          c: c,
          mods: _mods,
          loading: _loadingMods,
          modsDir: _modsDir,
          onToggle: _toggleMod,
          onTrash: _trashMod,
          onBatchToggle: _batchSetModsEnabled,
          onBatchTrash: _batchTrashMods,
          onRefresh: _loadMods,
          onOpenDir: () => _openPath(_modsDir),
        ),
        LaunchLogPanel(
          c: c,
          phase: _phase,
          lines: _logLines,
          running: _running,
          onStop: _stopGame,
          onOpenLog: () =>
              _openPath('${_store.minecraftDir}${Platform.pathSeparator}logs'),
          onClear: () => setState(() => _logLines = []),
        ),
        InstallPanel(
          c: c,
          store: _store,
          dataDir: widget.cfg.dataDir,
          cfg: widget.cfg,
          instance: _instance,
          javas: _javas,
          pendingModpackPath: _pendingModpackPath,
          onLog: widget.onLog,
          onWarn: widget.onWarn,
          onInstalled: _refreshAll,
          onJavaInstalled: _probeJava,
          // 整合包安装成功后登记进版本管理并即时刷新侧栏。
          onModpackInstalled: (dir, name) =>
              registerInstalledModpack(dir, name, _instance?.mcVersion ?? ''),
        ),
        DownloadCenterPanel(
          c: c,
          mcDir: _store.minecraftDir,
          modsDir: _modsDir,
          // 游戏中心：默认下载到当前游戏版本目录（版本隔离优先）。
          downloadScope: 'game',
          instanceId: _instance?.id ?? '',
          gameVersion: _instance?.mcVersion ?? '',
          loader: _instance?.loader ?? '',
          onLog: widget.onLog,
          onWarn: widget.onWarn,
          onInstalled: _refreshAll,
          // 游戏中心内就地安装整合包后直接登记并刷新版本管理。
          onModpackInstalled: registerInstalledModpack,
          dataDir: widget.cfg.dataDir,
          cfg: widget.cfg,
          // 安装 / 解包汉化入口统一到「汉化工具 → 整合包汉化」。
          onOpenModpackCenter: () => widget.onNavigate?.call(15),
          // 下载完成弹窗：自带 mod 的包去汉化页；清单型包直接在本地切到安装子页。
          onModpackDownloaded: (_) => widget.onNavigate?.call(15),
          onModpackInstallRequested: acceptModpackForInstall,
        ),
        CrashPanel(
          c: c,
          diag: _diag,
          onOpenReport: () => _openPath(_lastCrashReport ?? ''),
          onRerun: quickLaunch,
          onCopyDiagnostic: _copyDiagnostic,
          onOpenUrl: _openUrl,
          onSearchMod: widget.onSearchMod,
        ),
        MultiplayerPanel(
          c: c,
          store: _mpStore,
          instance: _instance,
          modsDir: _modsDir,
          gameVersion: _instance?.mcVersion ?? '',
          offlineNickname: _store.username,
          hasInstance: _instance != null,
          onJoin: joinServer,
          onLog: widget.onLog,
          onWarn: widget.onWarn,
        ),
      ],
    );
  }

  Widget _settingsPanel(McColors c) {
    return LaunchSettingsPanel(
      c: c,
      store: _store,
      javas: _javas,
      instance: _instance,
      requiredJava: _requiredJava,
      probingJava: _probingJava,
      onChanged: () => setState(() {}),
      onProbeJava: _probeJava,
      onJavaPicked: (_) => setState(() {}),
      onDownloadJava: () async {
        final ok = await _confirm(
          '下载 Java $_requiredJava',
          '将下载 Temurin JDK $_requiredJava 到数据目录下的 java/ 文件夹，约 180–300 MB。',
        );
        if (!ok) return;
        try {
          setState(() => _prepMsg = '下载 Java $_requiredJava…');
          final r = await downloadJava(
            _requiredJava,
            '${widget.cfg.dataDir}${Platform.pathSeparator}java',
            onProgress: (p) =>
                setState(() => _prepMsg = '${p.stage}：${p.message}'),
          );
          widget.onLog('Java 已安装：${r.javaExe}');
          await _probeJava();
        } catch (e) {
          widget.onWarn('下载 Java 失败：$e');
        } finally {
          if (mounted) setState(() => _prepMsg = '');
        }
      },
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
