/// 整合包汉化：识别 / 解包 / 汉化工坊翻译 / 补下缺失 Mod / 重打包 / 安装。
///
/// 从「资源获取」迁到「汉化工具」分组；在线下载交给资源获取栏的
/// 「整合包下载」入口。本地处理沿用 core/modpack.dart，
/// 下载安装统一走自包含安装：在目标目录建同名子目录并备齐游戏版本。
library;

import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/modpack.dart';
import 'core/modpack_share.dart';
import 'core/one_click_flow.dart';
import 'core/stats/stats.dart';
import 'launcher/launcher_store.dart';
import 'launcher/net_engine.dart';
import 'launcher/selfcontained_modpack.dart';
import 'main.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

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

  /// 整合包安装成功后回调 (安装目录, 包名)，由宿主登记进版本管理。
  final void Function(String dir, String name)? onModpackInstalled;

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
    this.onModpackInstalled,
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
  bool _working = false;
  bool _installing = false;
  bool _installFailed = false; // 安装失败就地提示（带重试/复制诊断）
  bool _downloading = false;
  bool _cancelRequested = false;
  bool _over = false;
  NetProgress? _progress;
  int _missingWithLink = 0;
  int _missingNoLink = 0;

  // 一键汉化状态
  bool _localizing = false;
  String _localizeStage = '';
  double? _localizeProgress; // 0~1 实时进度（补下/翻译共用）
  bool _localized = false;
  String? _localizedPackPath;

  // 重打包状态
  bool _repacking = false;
  String _repackStage = '';
  double? _repackProgress; // 0~1 实时进度（收集文件）
  String? _repackedPackPath; // 最近一次重打包产物，供「去游戏中心安装」使用

  // 放入即一键汉化流水线状态（解包 → 补下 → 汉化 → 重打包，全自动）
  bool _pipelineRunning = false;
  String _pipelineStage = '';
  double? _pipelineProgress; // 0~1 流水线总进度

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
    // 整合包默认安装到 MC 模组工坊安装路径下；玩家可自行改成任意目录。
    _mcDir = widget.cfg.modpackInstallRoot();
    _mcCtl.text = _mcDir;
    // 首次懒加载时若已带入路径，等首帧后再识别，避免 initState 里 setState。
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _maybeAcceptPendingPack());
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

  bool get _busy => _working ||
      _installing ||
      _downloading ||
      _localizing ||
      _repacking ||
      _pipelineRunning;

  /// 识别一个路径（文件或目录）并刷新界面。
  void _detectAndShow(String p) {
    final info = detectModpack(p);
    setState(() {
      _packPath = p;
      _info = info;
      _unpackDir = null;
      _missingWithLink = 0;
      _missingNoLink = 0;
      _progress = null;
      // 换了整合包，之前的汉化与重打包结果作废。
      _localized = false;
      _localizedPackPath = null;
      _repackedPackPath = null;
      _pipelineProgress = null;
      _pipelineStage = '';
      _status = info.ok
          ? '识别成功：${info.kindLabel} · ${info.modCount} Mods'
          : '识别失败：${info.error}';
    });
    widget.onLog(
      '整合包识别：${info.kindLabel} '
      '${info.name} ${info.mcVersion} ${info.loader} ${info.modCount} mods',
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
  }

  Future<bool> _confirm(String title, String content) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Text(content, style: const TextStyle(fontSize: 12.5, height: 1.7)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定安装'),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  /// 恢复为默认安装路径（MC 模组工坊安装路径/installed，可在设置页改）。
  void _useDefaultDir() {
    setState(() {
      _mcDir = widget.cfg.modpackInstallRoot();
      _mcCtl.text = _mcDir;
    });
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
  }

  /// 安装到游戏实例：Modrinth 与 CurseForge 都走同一个入口。
  Future<void> _install() async {
    // 汉化流水线有产物时优先装它（自带中文资源包），否则装原始选中的包。
    final path = _installablePackPath;
    if (path == null) {
      widget.onWarn('请先选择整合包文件或完成一键汉化');
      return;
    }
    if (Directory(path).existsSync()) {
      widget.onWarn('当前选中的是目录，请先一键汉化打包或重打包为 .mrpack 再安装');
      return;
    }
    final mc = _mcDir.trim();
    if (mc.isEmpty || !Directory(mc).existsSync()) {
      widget.onWarn('请先选择有效的整合包安装目录');
      return;
    }
    final ok = await _confirm(
      '确认安装整合包',
      '将把整合包内容安装到：\n$mc\n\n'
      '其中的 mods / overrides 会覆盖同名文件。请确认目标实例无误。',
    );
    if (!ok || !mounted) return;
    final stopwatch = Stopwatch()..start();
    setState(() {
      _installing = true;
      _installFailed = false;
      _cancelRequested = false;
      _progress = null;
      _status = '安装 ${_info?.name ?? '整合包'}…';
    });
    try {
      final store = LauncherStore.load(widget.cfg.dataDir);
      final roots = <String>{
        store.minecraftDir,
        for (final e in store.gameLibrary) e.root,
      }..removeWhere((r) => r.trim().isEmpty);
      final result = await installSelfContainedModpack(
        path,
        mc,
        searchRoots: roots.toList(),
        javaPath: store.javaPath,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        cancel: () => _cancelRequested,
        onFailures: (n) =>
            widget.onWarn('$n 个整合包文件下载失败，内容可能不完整'),
        onMissing: (missing) {
          if (missing.isEmpty) return;
          final names = missing.take(8).map((m) => m.path).join('、');
          widget.onWarn(
            '整合包有 ${missing.length} 个文件缺失，重新点安装可补下：$names'
            '${missing.length > 8 ? '…' : ''}',
          );
        },
      );
      if (!mounted) return;
      final seconds = (stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1);
      final srcLabel = switch (result.source) {
        GameRootSource.bundled => '整合包自带版本',
        GameRootSource.copied => '复制本地同版本',
        GameRootSource.reused => '复用目标目录版本',
        GameRootSource.downloaded => '已下载原版+加载器',
      };
      setState(() => _status =
          '已安装 ${result.name}：${result.fileCount} 个文件（$srcLabel）· 耗时 $seconds 秒');
      widget.onLog(
        '整合包 ${result.name} 已安装 ${result.fileCount} 个文件 → ${result.targetDir}（$srcLabel），耗时 $seconds 秒',
      );
      // 登记到版本管理：用带版本的同名子目录，条目才可直接启动。
      widget.onModpackInstalled?.call(result.targetDir, result.name);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      final seconds = (stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1);
      setState(() {
        _installFailed = !msg.contains('取消');
        _status = msg.contains('取消')
            ? '已取消（耗时 $seconds 秒）'
            : '安装失败：$msg（耗时 $seconds 秒）';
      });
      if (!msg.contains('取消')) widget.onWarn('整合包安装失败：$msg');
    } finally {
      if (mounted) {
        setState(() {
          _installing = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _unpack() async {
    if (_packPath == null) return;
    final out = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择解包输出目录',
    );
    if (out == null) return;
    setState(() {
      _working = true;
      _status = '解包中…';
    });
    try {
      final (_, msg, stats) = unpackModpack(_packPath!, out);
      // 解包目录留下来，随后可以直接补下缺失 Mod。
      final miss = modpackMissingFiles(out, _info?.index);
      final withLink = miss.where((m) => m.urls.isNotEmpty).length;
      if (mounted) {
        setState(() {
          _unpackDir = out;
          _missingWithLink = withLink;
          _missingNoLink = miss.length - withLink;
          _status = msg +
              (miss.isEmpty
                  ? ''
                  : '，缺失 ${miss.length} 个文件'
                      '（可直接下载 $withLink 个）');
        });
        widget.onLog('解包完成：$msg');
        if (stats.errors > 0) widget.onWarn('解包有 ${stats.errors} 个文件失败');
      }
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: stats.files,
              keys: 0,
              translated: 0,
              glossaryHit: 0,
              durationMs: 0,
              source: 'modpack',
              detail: '解包：${_info?.name ?? msg}',
            ),
          );
    } catch (e) {
      widget.onWarn('解包失败：$e');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  /// 补下有直链的缺失 Mod 的底层实现，供「补下缺失」按钮与一键汉化共用。
  /// 返回 [NetTask] 结果；[onProgress] 用于把下载进度接到一键汉化的总进度条上。
  /// 调用方负责设置 [_downloading]/状态文字；本函数只刷新缺失计数。
  Future<NetTask> _fetchMissingMods({
    void Function(NetProgress)? onProgress,
  }) async {
    final root = _unpackDir!;
    final miss = modpackMissingFiles(root, _info?.index)
        .where((m) => m.urls.isNotEmpty)
        .toList();
    final tasks = <NetFile>[];
    for (final m in miss) {
      final out = safeModpackTarget(root, m.path);
      if (out == null) continue;
      tasks.add(
        NetFile(
          m.urls,
          out,
          checker: FileChecker(actualSize: m.size, hash: m.sha1),
        ),
      );
    }
    final task = NetTask(tasks);
    await task.run(
      onProgress: (p) {
        onProgress?.call(p);
      },
      cancel: () => _cancelRequested,
    );
    if (mounted) {
      final left = modpackMissingFiles(root, _info?.index);
      setState(() {
        _missingWithLink = left.where((m) => m.urls.isNotEmpty).length;
        _missingNoLink = left.length - _missingWithLink;
      });
    }
    return task;
  }

  /// 一键汉化：补下缺失 Mod → 扫描目录 → 翻译全部 Mod →
  /// 把中文资源包内置进解包目录。全程在本页完成，不跳汉化工坊。
  /// 补下放在最前，保证刚下下来的 Mod 也进入汉化范围。
  Future<void> _oneClickLocalize() async {
    final root = _unpackDir;
    if (root == null) {
      widget.onWarn('请先「一键解析」解包整合包，再汉化');
      return;
    }
    if (!Directory(root).existsSync()) {
      widget.onWarn('解包目录已不存在：$root，请重新解析');
      return;
    }
    // 一键汉化期间允许取消（补下阶段与翻译阶段共用同一标志）。
    setState(() {
      _localizing = true;
      _localized = false;
      _localizedPackPath = null;
      _localizeProgress = 0;
      _cancelRequested = false;
      _localizeStage = '正在检查缺失 Mod…';
      _status = _localizeStage;
    });
    try {
      // —— 阶段 0：补下有直链的缺失 Mod ——
      final missNow = modpackMissingFiles(root, _info?.index)
          .where((m) => m.urls.isNotEmpty)
          .toList();
      var fetchNote = '';
      if (missNow.isNotEmpty) {
        if (!mounted) return;
        setState(() {
          _localizeStage = '正在补下 ${missNow.length} 个缺失 Mod…';
          _status = _localizeStage;
        });
        final task = await _fetchMissingMods(
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              // 补下占整个流程的前 30%，翻译占后 70%。
              _localizeStage = '正在补下缺失 Mod（${p.done}/${p.total}）…';
              _localizeProgress = p.ratio * 0.3;
            });
          },
        );
        if (!mounted) return;
        if (task.isCancelled) {
          setState(() => _status = '已取消（补下阶段）');
          return;
        }
        fetchNote = '补下 ${missNow.length - task.failed}/${missNow.length} 个 Mod；';
        if (task.failed > 0) widget.onWarn('有 ${task.failed} 个缺失 Mod 下载失败，将汉化已有 Mod');
      }

      // —— 阶段 1~3：扫描 / 翻译 / 内置 ——
      if (!mounted) return;
      setState(() {
        _localizeStage = modpackLocalizeStageLabel(ModpackLocalizeStage.scanning);
        _localizeProgress = 0.3;
        _status = _localizeStage;
      });
      final result = await runModpackOneClickLocalize(
        cfg: widget.cfg,
        unpackDir: root,
        gameVersion: _info?.mcVersion ?? '',
        onStage: (stage) {
          if (!mounted) return;
          setState(() {
            _localizeStage = modpackLocalizeStageLabel(stage);
            _status = _localizeStage;
            if (stage == ModpackLocalizeStage.exporting) {
              _localizeProgress = 0.95;
            } else if (stage == ModpackLocalizeStage.done) {
              _localizeProgress = 1;
            }
          });
        },
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            // 翻译阶段：30% ~ 95%。
            _localizeProgress = total <= 0
                ? 0.3
                : 0.3 + (done / total).clamp(0.0, 1.0) * 0.65;
          });
        },
      );
      if (!mounted) return;
      if (!result.ok) {
        setState(() => _status = '一键汉化失败：${result.error}');
        widget.onWarn('一键汉化失败：${result.error}');
        return;
      }
      setState(() {
        _localizeProgress = 1;
        _localized = true;
        _localizedPackPath = result.packPath;
        _status = '$fetchNote一键汉化完成：${result.modCount} 个 Mod，新译 ${result.appliedKeys} 条'
            '（内置汉化包已放入 resourcepacks/，可一键重打包）';
      });
      widget.onLog(
        '整合包一键汉化完成：${result.modCount} mods，'
        '新译 ${result.appliedKeys}，拦截 ${result.rejectedKeys}，'
        '内置包 ${result.packPath}',
      );
      for (final w in result.warnings) {
        widget.onWarn(w);
      }
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: result.modCount,
              keys: result.appliedKeys + result.rejectedKeys,
              translated: result.appliedKeys,
              glossaryHit: 0,
              durationMs: 0,
              source: 'modpack',
              detail: '一键汉化：${_info?.name ?? ''}',
            ),
          );
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '一键汉化失败：$e');
      widget.onWarn('一键汉化失败：$e');
    } finally {
      if (mounted) setState(() => _localizing = false);
    }
  }

  /// 放入整合包后点一次，全自动走完 解包 → 补下 → 汉化 → 重打包。
  ///
  /// 与手动三步的区别：解包输出目录、重打包保存路径都不再弹窗，分别用
  /// [modpackWorkDir] / [modpackLocalizedOutputPath] 自动确定；最终产物直接
  /// 落到「安装整合包」要用的位置。任一步失败都会停在本步并给出明确提示。
  Future<void> _oneClickPipeline() async {
    final pack = _packPath;
    final info = _info;
    if (pack == null || info == null || !info.ok) {
      widget.onWarn('请先选择有效的整合包文件（.mrpack / .zip / 目录）');
      return;
    }
    setState(() {
      _pipelineRunning = true;
      _pipelineProgress = 0;
      _pipelineStage = '准备解包…';
      _localized = false;
      _localizedPackPath = null;
      _repackedPackPath = null;
      _cancelRequested = false;
      _status = '一键汉化中…';
    });
    try {
      // ① 自动解包到数据目录下的工作目录（不弹窗）。目录来源直接就地使用。
      final isDir = Directory(pack).existsSync();
      String root;
      if (isDir) {
        root = pack;
        if (mounted) {
          setState(() {
            _pipelineStage = '已选目录，直接汉化…';
            _pipelineProgress = 0.05;
          });
        }
      } else {
        root = modpackWorkDir(widget.cfg.dataDir, info.name.isNotEmpty
            ? info.name
            : pack.split(RegExp(r'[\\/]')).last);
        // 重复汉化同一包时先清空旧产物，避免上次残留的 jar 混进来。
        try {
          final d = Directory(root);
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
        if (mounted) {
          setState(() {
            _pipelineStage = '正在解包整合包…';
            _pipelineProgress = 0.05;
          });
        }
        final (_, msg, stats) = unpackModpack(
          pack,
          root,
          progressCb: (done, total, phase) {
            if (!mounted) return;
            setState(() {
              _pipelineStage = '正在解包（$done/$total）…';
              _pipelineProgress = total > 0 ? (done / total) * 0.15 : 0.1;
            });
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
      }
      if (!mounted) return;
      setState(() {
        _unpackDir = root;
        final miss = modpackMissingFiles(root, info.index);
        _missingWithLink = miss.where((m) => m.urls.isNotEmpty).length;
        _missingNoLink = miss.length - _missingWithLink;
      });

      // ② 补下有直链的缺失 Mod（沿用与手动流程相同的底层逻辑）。
      final missNow = modpackMissingFiles(root, info.index)
          .where((m) => m.urls.isNotEmpty)
          .toList();
      var fetchNote = '';
      if (missNow.isNotEmpty) {
        if (mounted) {
          setState(() {
            _pipelineStage = '正在补下 ${missNow.length} 个缺失 Mod…';
            _pipelineProgress = 0.15;
          });
        }
        final task = await _fetchMissingMods(
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              _pipelineStage = '正在补下缺失 Mod（${p.done}/${p.total}）…';
              _pipelineProgress = 0.15 + p.ratio * 0.15;
            });
          },
        );
        if (!mounted) return;
        if (task.isCancelled) {
          setState(() => _status = '已取消（补下阶段）');
          return;
        }
        fetchNote = '补下 ${missNow.length - task.failed}/${missNow.length} 个 Mod；';
        if (task.failed > 0) {
          widget.onWarn('有 ${task.failed} 个缺失 Mod 下载失败，将汉化已有 Mod');
        }
      }

      // ③ 扫描 + 翻译 + 内置汉化包。
      if (!mounted) return;
      setState(() {
        _pipelineStage = '正在扫描并汉化 Mod…';
        _pipelineProgress = 0.3;
      });
      final result = await runModpackOneClickLocalize(
        cfg: widget.cfg,
        unpackDir: root,
        gameVersion: info.mcVersion,
        onStage: (stage) {
          if (!mounted) return;
          setState(() {
            _pipelineStage = modpackLocalizeStageLabel(stage);
            if (stage == ModpackLocalizeStage.exporting) {
              _pipelineProgress = 0.85;
            } else if (stage == ModpackLocalizeStage.done) {
              _pipelineProgress = 0.88;
            }
          });
        },
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _pipelineProgress = total <= 0
                ? 0.3
                : 0.3 + (done / total).clamp(0.0, 1.0) * 0.55;
          });
        },
      );
      if (!mounted) return;
      if (!result.ok) {
        setState(() => _status = '一键汉化失败：${result.error}');
        widget.onWarn('一键汉化失败：${result.error}');
        return;
      }
      setState(() {
        _localized = true;
        _localizedPackPath = result.packPath;
      });
      for (final w in result.warnings) {
        widget.onWarn(w);
      }

      // ④ 自动重打包到默认路径（不弹窗），产物直接供安装使用。
      final out = modpackLocalizedOutputPath(pack, info.kind);
      final cf = info.kind == ModpackKind.curseforge;
      if (mounted) {
        setState(() {
          _pipelineStage = '正在重打包…';
          _pipelineProgress = 0.9;
        });
      }
      final (packedPath, msg) = await packModpack(
        root,
        out,
        kind: cf ? 'zip' : (info.kind == ModpackKind.mrpack ? 'mrpack' : 'zip'),
        index: info.index,
        progressCb: (done, total, phase) {
          if (!mounted) return;
          setState(() {
            _pipelineStage = total > 0
                ? '$phase $done/$total 个文件'
                : phase;
            _pipelineProgress = total > 0
                ? 0.9 + (done / total).clamp(0.0, 1.0) * 0.1
                : 0.95;
          });
        },
      );
      if (!mounted) return;
      if (packedPath == null) {
        setState(() => _status = '重打包失败：$msg');
        widget.onWarn('重打包失败：$msg');
        return;
      }
      setState(() {
        _pipelineProgress = 1;
        _pipelineStage = '完成';
        _repackedPackPath = packedPath;
        _status = '$fetchNote一键汉化并打包完成：${result.modCount} 个 Mod，'
            '新译 ${result.appliedKeys} 条 · $packedPath';
      });
      widget.onLog(
        '整合包一键汉化流水线完成：${result.modCount} mods，'
        '新译 ${result.appliedKeys}，产物 $packedPath',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '一键汉化失败：$e');
      widget.onWarn('一键汉化失败：$e');
    } finally {
      if (mounted) setState(() => _pipelineRunning = false);
    }
  }

  /// 把解包后仍缺失、且索引带直链的 Mod 用 PCL 引擎补下来。
  Future<void> _downloadMissing() async {
    final root = _unpackDir;
    if (root == null) return;
    final miss = modpackMissingFiles(root, _info?.index)
        .where((m) => m.urls.isNotEmpty)
        .toList();
    if (miss.isEmpty) {
      widget.onWarn('没有可直接下载的缺失 Mod');
      return;
    }
    setState(() {
      _downloading = true;
      _cancelRequested = false;
      _progress = null;
      _status = '补下载 ${miss.length} 个 Mod…';
    });
    try {
      final task = await _fetchMissingMods(
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      if (task.isCancelled) {
        setState(() => _status = '已取消补下载');
        return;
      }
      setState(() {
        _status = '补下载完成：${miss.length - task.failed}/${miss.length}'
            '${task.failed > 0 ? '（${task.failed} 个失败）' : ''}';
      });
      if (task.failed > 0) widget.onWarn('有 ${task.failed} 个 Mod 下载失败');
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      setState(() => _status = msg.contains('取消') ? '已取消' : '补下载失败：$msg');
      if (!msg.contains('取消')) widget.onWarn('补下载失败：$msg');
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _repack() async {
    // 重打包必须用「解包目录」（含汉化后的内容），而不是原始包路径。
    // 原包是 zip 时 Directory(_packPath) 不存在，旧代码会把「一键重打包」
    // 按钮直接禁用——这是用户反馈"重打包点了没反应"的根因。
    final src = _unpackDir ?? _packPath;
    if (src == null || !Directory(src).existsSync()) {
      widget.onWarn('请先「一键解析」把整合包解包成目录，再重打包');
      return;
    }
    final cf = _info?.kind == ModpackKind.curseforge;
    final suggested = _localized
        ? '${_info?.name ?? 'modpack'}_汉化.${cf ? 'zip' : 'mrpack'}'
        : (cf ? 'modpack.zip' : 'modpack.mrpack');
    final out = await FilePicker.platform.saveFile(
      dialogTitle: _localized
          ? '保存汉化后的整合包（已内置中文资源包）'
          : '保存重打包后的整合包',
      fileName: suggested,
      type: FileType.custom,
      allowedExtensions: cf ? ['zip'] : ['mrpack'],
    );
    if (out == null) return;
    setState(() {
      _repacking = true;
      _repackProgress = 0;
      _repackStage = '准备索引…';
      _status = '重打包中…';
    });
    try {
      final (path, msg) = await packModpack(
        src,
        out,
        kind: cf ? 'zip' : 'mrpack',
        index: _info?.index,
        progressCb: (done, total, phase) {
          if (!mounted) return;
          setState(() {
            _repackStage = total > 0
                ? '$phase $done/$total 个文件'
                : phase;
            // 压缩归档阶段无法细分，固定显示 100% 前的收尾态。
            _repackProgress = total > 0
                ? (done / total).clamp(0.0, 1.0)
                : null;
          });
        },
      );
      if (mounted) {
        setState(() {
          _status = msg;
          _repackedPackPath = out;
        });
        widget.onLog('重打包完成：$msg');
      }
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
              detail: '重打包：${_info?.name ?? msg}',
            ),
          );
    } catch (e) {
      widget.onWarn('重打包失败：$e');
    } finally {
      if (mounted) setState(() => _repacking = false);
    }
  }

  /// 把当前游戏实例导出为可分享的 mrpack（含私有清单 + overrides）。
  Future<void> _exportShare() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「安装到游戏实例」里设置有效的游戏目录');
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
    final res = exportSharePack(
      _mcDir,
      out,
      name: _info?.name ?? '共享整合包',
      mcVersion: _info?.mcVersion ?? '',
      loader: _info?.loader ?? '',
      includeConfig: _includeConfig,
    );
    if (mounted) setState(() => _sharingBusy = false);
    if (res.ok) {
      setState(() => _status = res.message);
      widget.onLog(res.message);
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json').record(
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
      widget.onWarn('这个文件不是「MC 模组工坊」导出的分享包，无法增量对比');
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
    widget.onLog('对比完成：${manifest.files.length} 个远端 mod，'
        '本地 ${local.files.length} 个，差异 ${diffManifests(local, manifest).totalChanges} 项');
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
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('应用')),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() => _sharingBusy = true);
    final modsDir = '$_mcDir${Platform.pathSeparator}mods';
    final res = applyShareIncrement(zip, modsDir, diff, includeConfig: _includeConfig);
    if (mounted) setState(() => _sharingBusy = false);
    if (res.ok) {
      setState(() {
        _status = res.message;
        _localManifest = buildShareManifest(modsDir);
        _shareDiff = _incomingManifest == null ? null : diffManifests(_localManifest!, _incomingManifest!);
      });
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  /// 放入即一键汉化：单按钮走完 解包 → 补下 → 汉化 → 重打包。
  /// 支持任意格式（mrpack / zip / 目录），不再要求先手动解包、手选保存路径。
  Widget _quickPipelinePanel(McColors c) {
    final hasPack = _packPath != null && _info?.ok == true;
    return McPanel(
      title: '一键汉化',
      note: '放入整合包后点一次：自动解包 → 汉化 → 重打包',
      icon: Icons.auto_awesome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '支持 .mrpack / .zip / 已解包目录，无需区分格式。'
            '后台自动扫描 mods 并翻译，产物自带中文资源包，可直接安装或分享。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: (_busy || !hasPack) ? null : _oneClickPipeline,
                icon: _pipelineRunning
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bolt, size: 17),
                label: Text(_repackedPackPath != null
                    ? '再次一键汉化'
                    : '一键汉化并打包'),
              ),
              if (_pipelineRunning && _cancelRequested == false)
                TextButton(
                  onPressed: () => setState(() => _cancelRequested = true),
                  child: const Text('取消'),
                ),
              if (_repackedPackPath != null && !_pipelineRunning)
                Icon(Icons.check_circle, size: 18, color: c.grass),
            ],
          ),
          if (_pipelineRunning || (_pipelineProgress != null && _repackedPackPath != null)) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: _pipelineProgress,
                minHeight: 6,
                color: c.grass,
                backgroundColor: c.line2,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              _pipelineRunning
                  ? (_pipelineProgress == null
                      ? _pipelineStage
                      : '$_pipelineStage · ${(_pipelineProgress! * 100).round()}%')
                  : '流水线完成',
              style: TextStyle(fontSize: 11, color: c.text2),
            ),
          ],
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
        ],
      ),
    );
  }

  /// 三步流程的紧凑进度指示（解析 → 汉化 → 重打包）。
  Widget _flowStepRow(McColors c) {
    final parsed = _unpackDir != null;
    final done = <bool>[parsed, _localized, false];
    final labels = ['解析目录', '一键汉化', '一键重打包'];
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0)
            Expanded(
              child: Container(
                height: 2,
                margin: const EdgeInsets.symmetric(horizontal: 6),
                color: done[i - 1] ? c.grass : c.line2,
              ),
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 20,
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: done[i] ? c.grass : c.card2,
                  border: Border.all(color: done[i] ? c.grass : c.line2),
                ),
                child: done[i]
                    ? Icon(Icons.check, size: 12, color: c.page)
                    : Text('${i + 1}',
                        style: TextStyle(fontSize: 11, color: c.text2)),
              ),
              const SizedBox(width: 4),
              Text(
                labels[i],
                style: TextStyle(
                  fontSize: 11,
                  color: done[i] ? c.grassDeep : c.text2,
                  fontWeight: done[i] ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// 单个步骤块：左侧序号 + 标题说明，右侧操作按钮。
  Widget _flowStep(
    McColors c, {
    required int index,
    required String title,
    required String desc,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 20,
                height: 20,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.grassSoft,
                  border: Border.all(color: c.grass),
                ),
                child: Text('$index',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: c.grassDeep)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: c.text)),
                    const SizedBox(height: 3),
                    Text(desc,
                        style: TextStyle(fontSize: 11, color: c.muted, height: 1.5)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          child,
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
        McPageHead(
          title: '整合包汉化',
          desc: '放入整合包一键汉化并打包 · 内置汉化包 · 安装与分享',
        ),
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
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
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
                                icon: const Icon(Icons.archive_outlined, size: 16),
                                label: const Text('选择文件'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _busy ? null : _pickDirectory,
                                icon: const Icon(Icons.folder_open, size: 16),
                                label: const Text('选择目录'),
                              ),
                              if (widget.onNavigateDownload != null)
                                OutlinedButton.icon(
                                  onPressed: widget.onNavigateDownload,
                                  icon: const Icon(Icons.download_outlined, size: 16),
                                  label: const Text('从网上下载'),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (_info == null)
                            Text(
                              '支持 Modrinth .mrpack、CurseForge manifest.zip、'
                              '普通 zip 与已解包的目录。也可以直接拖到这里。',
                              style: TextStyle(fontSize: 11.5, color: c.muted),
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
                                crossAxisAlignment: CrossAxisAlignment.start,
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
                                  McKvRow('声明文件数', '${_info!.modCount}'),
                                  if (_info!.summary.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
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
                    McPanel(
                      title: '安装到游戏实例',
                      note: 'PCL 引擎 · 多源 + 校验 + 续传',
                      icon: Icons.sports_esports_outlined,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '会把整合包声明的全部文件安装到下方目录，并覆盖 '
                            'overrides / client-overrides。默认在 MC 模组工坊安装路径下，可自行修改。',
                            style: TextStyle(fontSize: 11.5, color: c.muted),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _mcCtl,
                                  onChanged: (v) => _mcDir = v,
                                  decoration: const InputDecoration(
                                    hintText: '整合包安装目录',
                                    isDense: true,
                                  ),
                                  style: TextStyle(fontSize: 11.5, color: c.text),
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: _busy ? null : _pickMcDir,
                                child: const Text('浏览'),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: _busy ? null : _useDefaultDir,
                                child: const Text('默认路径'),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: _busy ? null : _useLauncherDir,
                                child: const Text('游戏目录'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              FilledButton.icon(
                                onPressed:
                                    (_busy || _packPath == null || _info?.ok != true)
                                        ? null
                                        : _install,
                                icon: const Icon(Icons.install_desktop, size: 16),
                                label: const Text('安装整合包'),
                              ),
                              if (_installing) ...[
                                const SizedBox(width: 8),
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _cancelRequested = true),
                                  child: const Text('取消'),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _quickPipelinePanel(c),
                    const SizedBox(height: 12),
                    McPanel(
                      title: '一键汉化工作流',
                      note: '进阶：解析目录 → 一键汉化 → 一键重打包，可手动分步',
                      icon: Icons.bolt,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 三步进度指示：解析 / 汉化 / 重打包。
                          _flowStepRow(c),
                          const SizedBox(height: 12),
                          // 步骤 1：解析目录（选择包后点这里解包）。
                          _flowStep(
                            c,
                            index: 1,
                            title: '解析目录',
                            desc: '把整合包解包到目录，自动提升 overrides，'
                                '中文资源包会内置进这里。',
                            child: Row(
                              children: [
                                FilledButton.icon(
                                  onPressed:
                                      (_busy ||
                                              _packPath == null ||
                                              _info?.ok != true)
                                          ? null
                                          : _unpack,
                                  icon: const Icon(Icons.folder_open, size: 16),
                                  label: Text(_unpackDir == null
                                      ? '一键解析 / 解包'
                                      : '重新解析 / 解包'),
                                ),
                                if (_unpackDir != null && _missingWithLink > 0) ...[
                                  const SizedBox(width: 8),
                                  OutlinedButton.icon(
                                    onPressed: _busy ? null : _downloadMissing,
                                    icon: const Icon(Icons.download_outlined, size: 16),
                                    label: Text('补下缺失 ($_missingWithLink)'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          // 步骤 2：一键汉化（页内全自动）。
                          _flowStep(
                            c,
                            index: 2,
                            title: '一键汉化',
                            desc: '自动补下缺失 Mod → 翻译全部 Mod → 中文资源包'
                                '内置到 resourcepacks/，无需切换页面。',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    FilledButton.icon(
                                      onPressed:
                                          (_busy || _unpackDir == null)
                                              ? null
                                              : _oneClickLocalize,
                                      icon: _localizing
                                          ? const SizedBox(
                                              width: 15,
                                              height: 15,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 2,
                                              ),
                                            )
                                          : const Icon(Icons.translate, size: 17),
                                      label: Text(_localized
                                          ? '再次一键汉化'
                                          : '一键汉化（${
                                              _info?.modCount ?? 0
                                            } Mods）'),
                                    ),
                                    if (_localized)
                                      Icon(Icons.check_circle,
                                          size: 18, color: c.grass),
                                    if (widget.onOpenWorkshop != null &&
                                        _unpackDir != null)
                                      TextButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : () => widget.onOpenWorkshop!(
                                                _unpackDir!),
                                        icon: const Icon(Icons.tune, size: 14),
                                        label: const Text('去汉化工坊精细设置'),
                                      ),
                                  ],
                                ),
                                // 就地实时进度：补下 / 扫描 / 翻译 / 内置阶段 + 百分比。
                                if (_localizing) ...[
                                  const SizedBox(height: 10),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(3),
                                    child: LinearProgressIndicator(
                                      value: _localizeProgress,
                                      minHeight: 6,
                                      color: c.grass,
                                      backgroundColor: c.line2,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    children: [
                                      Icon(Icons.sync,
                                          size: 12, color: c.grassDeep),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          _localizeProgress == null
                                              ? _localizeStage
                                              : '$_localizeStage · '
                                                  '${(_localizeProgress! * 100).round()}%',
                                          style: TextStyle(
                                              fontSize: 11, color: c.text2),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          // 步骤 3：一键重打包（内置汉化包）。
                          _flowStep(
                            c,
                            index: 3,
                            title: '一键重打包',
                            desc: _localized
                                ? '汉化已完成：打出的整合包安装后自带汉化，'
                                    '朋友无需单独装汉化包。'
                                : '把当前目录重新打成可安装的整合包'
                                    '（建议先完成一键汉化）。',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                FilledButton.icon(
                                  onPressed:
                                      (_busy || _unpackDir == null)
                                          ? null
                                          : _repack,
                                  icon: const Icon(Icons.inventory_2, size: 17),
                                  label: Text(
                                    _localized ? '一键重打包（内置汉化包）' : '一键重打包'),
                                ),
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: (_busy || _installablePackPath == null)
                                      ? null
                                      : _goInstallInLauncher,
                                  icon: const Icon(
                                      Icons.sports_esports_outlined, size: 16),
                                  label: const Text('去游戏中心安装整合包'),
                                ),
                                if (_installablePackPath != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text(
                                      '待安装：${_installablePackPath!.split(Platform.pathSeparator).last}'
                                      '${_repackedPackPath != null ? '（重打包产物）' : '（已选整合包）'}',
                                      style: TextStyle(
                                          fontSize: 11, color: c.muted),
                                    ),
                                  ),
                                // 就地实时进度：收集文件 / 压缩归档阶段 + 百分比。
                                if (_repacking) ...[
                                  const SizedBox(height: 10),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(3),
                                    child: LinearProgressIndicator(
                                      value: _repackProgress,
                                      minHeight: 6,
                                      color: c.grass,
                                      backgroundColor: c.line2,
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Row(
                                    children: [
                                      Icon(Icons.inventory_2,
                                          size: 12, color: c.grassDeep),
                                      const SizedBox(width: 5),
                                      Expanded(
                                        child: Text(
                                          _repackProgress == null
                                              ? _repackStage
                                              : '$_repackStage · '
                                                  '${(_repackProgress! * 100).round()}%',
                                          style: TextStyle(
                                              fontSize: 11, color: c.text2),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (_unpackDir != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              '解包目录：$_unpackDir'
                              '${_missingNoLink > 0 ? ' · $_missingNoLink 个文件无直链，需手动下载' : ''}'
                              '${_localizedPackPath != null ? '\n内置汉化包：$_localizedPackPath' : ''}',
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    McPanel(
                      title: '分享与增量更新',
                      note: '把当前实例打包发给朋友 · 增量同步别人的更新',
                      icon: Icons.cloud_outlined,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '导出会把当前游戏目录的 mods${_includeConfig ? ' 与 config' : ''} '
                            '打成一个可直接安装的 mrpack；'
                            '对方拿到后用「安装整合包」即可一键装好。',
                            style: TextStyle(fontSize: 11.5, color: c.muted),
                          ),
                          const SizedBox(height: 9),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              FilledButton.tonalIcon(
                                onPressed: _sharingBusy ? null : _exportShare,
                                icon: const Icon(Icons.ios_share, size: 16),
                                label: const Text('导出当前实例'),
                              ),
                              OutlinedButton.icon(
                                onPressed: _sharingBusy ? null : _compareShare,
                                icon: const Icon(Icons.compare_arrows, size: 16),
                                label: const Text('对比分享包'),
                              ),
                              FilterChip(
                                label: const Text('包含 config'),
                                selected: _includeConfig,
                                onSelected: _sharingBusy
                                    ? null
                                    : (v) => setState(() => _includeConfig = v),
                              ),
                            ],
                          ),
                          if (_incomingManifest != null && _shareDiff != null) ...[
                            const SizedBox(height: 11),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: c.card2,
                                border: Border.all(color: c.line2),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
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
                                  McKvRow('新增', '${_shareDiff!.added.length} 个'),
                                  McKvRow('有更新', '${_shareDiff!.changed.length} 个'),
                                  McKvRow('本地独有（不删除）', '${_shareDiff!.removed.length} 个'),
                                  McKvRow('无变化', '${_shareDiff!.unchanged.length} 个'),
                                  if (_shareDiff!.added.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      '新增：${_shareDiff!.added.take(5).map((f) => f.path.split('/').last).join('、')}'
                                      '${_shareDiff!.added.length > 5 ? ' 等' : ''}',
                                      style: TextStyle(fontSize: 11, color: c.muted),
                                    ),
                                  ],
                                  const SizedBox(height: 10),
                                  FilledButton.icon(
                                    onPressed: _sharingBusy || _shareDiff!.isEmpty
                                        ? null
                                        : _applyIncrement,
                                    icon: const Icon(Icons.system_update_alt, size: 16),
                                    label: Text(_shareDiff!.isEmpty
                                        ? '已是最新'
                                        : '应用增量（${_shareDiff!.added.length + _shareDiff!.changed.length}）'),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (_installing ||
                        _downloading ||
                        _sharingBusy ||
                        _localizing ||
                        _repacking) ...[
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                        value: _localizing
                            ? _localizeProgress
                            : (_repacking ? _repackProgress : _progress?.ratio),
                      ),
                      if (_localizing)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            _localizeProgress == null
                                ? _localizeStage
                                : '$_localizeStage · ${(_localizeProgress! * 100).round()}%',
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        )
                      else if (_repacking)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            _repackProgress == null
                                ? _repackStage
                                : '$_repackStage · ${(_repackProgress! * 100).round()}%',
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        )
                      else if (_progress != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${_progress!.stage} ${_progress!.message}',
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ),
                    ],
                    const SizedBox(height: 12),
                    Text(_status, style: TextStyle(fontSize: 12, color: c.text2)),
                    if (_installFailed && !_installing)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _install,
                              icon: const Icon(Icons.refresh, size: 15),
                              label: const Text('重试安装'),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                Clipboard.setData(ClipboardData(
                                    text: '整合包安装失败诊断：\n$_status'
                                    '\n整合包：${_packPath ?? '-'}\n目标目录：$_mcDir'));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                      content: Text('诊断信息已复制，可粘贴反馈'),
                                      duration: Duration(seconds: 2)),
                                );
                              },
                              icon: const Icon(Icons.copy, size: 15),
                              label: const Text('复制诊断'),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 8),
                    const McNote(
                      '三步一键：①解析目录（解包，自动提升 overrides）→ ②一键汉化（页内自动翻译全部'
                      ' Mod，把中文资源包内置进 resourcepacks/）→ ③一键重打包（汉化包随整合包分发，'
                      '安装后自带汉化）。想逐 Mod 精修可点「去汉化工坊精细设置」。'
                      '安装与补下走 PCL 多源镜像 + SHA1 校验，中断可从 .part 续传；'
                      '全程不改动原整合包与原 JAR（故无需 .disabled 备份，移除内置包即恢复原状）。',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
