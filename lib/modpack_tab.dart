/// 整合包汉化：识别 / 解包 / 汉化工坊翻译 / 补下缺失 Mod / 重打包 / 安装。
///
/// 从「资源获取」迁到「汉化工具」分组；在线下载交给资源获取栏的
/// 「整合包下载」入口。本地处理沿用 core/modpack.dart，
/// 下载安装统一走自包含安装：在目标目录建同名子目录并备齐游戏版本。
library;

import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'core/modpack.dart';
import 'core/modpack_share.dart';
import 'core/modrinth_hash_lookup.dart' show lookupModrinthVersions;
import 'core/modrinth_pack_export.dart';
import 'core/one_click_flow.dart';
import 'core/stats/stats.dart';
import 'launcher/launcher_store.dart';
import 'launcher/net_engine.dart';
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

  // 一键汉化状态

  // 重打包状态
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

  bool get _busy => _sharingBusy || _pipelineRunning;

  /// 识别一个路径（文件或目录）并刷新界面。
  void _detectAndShow(String p) {
    final info = detectModpack(p);
    setState(() {
      _packPath = p;
      _info = info;
      _unpackDir = null;
      // 换了整合包，之前的汉化与重打包结果作废。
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
    return task;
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
      setState(() => _unpackDir = root);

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
        final manualNote =
            result.manualBooks > 0 || result.manualFtbFiles > 0
                ? '，手册 ${result.manualBooks} 本 / 任务书 ${result.manualFtbFiles} 份'
                : '';
        _status = '$fetchNote一键汉化并打包完成：${result.modCount} 个 Mod'
            '$manualNote，新译 ${result.appliedKeys} 条 · $packedPath';
      });
      widget.onLog(
        '整合包一键汉化流水线完成：${result.modCount} mods，'
        '手册 ${result.manualBooks} 本 / 任务书 ${result.manualFtbFiles} 份，'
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



  /// 把当前游戏实例导出为可分享的 mrpack（含私有清单 + overrides）。
  Future<void> _exportShare() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「分享与增量更新」里设置有效的实例目录');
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
    final res = exportModpack(ModpackExportConfig(
      sourceInstanceDir: _mcDir,
      outputPath: out,
      name: _info?.name ?? '共享整合包',
      packVersion: '1.0.0',
      mcVersion: _info?.mcVersion ?? '',
      loader: _info?.loader ?? '',
      mode: ModpackExportMode.share,
      includeConfig: _includeConfig,
    ));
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

  /// 导出 Modrinth 上传包：先用本地 SHA1 反查 Modrinth，把托管 mod 转成
  /// files[].downloads（不进 zip），未托管/汉化过的留 overrides。
  ///
  /// 反查失败或超时不阻断导出——退化成"全部进 overrides"仍是标准可安装包。
  Future<void> _exportUpload() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「分享与增量更新」里设置有效的实例目录');
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出 Modrinth 上传包',
      fileName: 'upload_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack'],
    );
    if (out == null || out.isEmpty) return;
    setState(() {
      _sharingBusy = true;
      _status = '正在反查 Modrinth 托管信息…';
    });

    // 扫描本地 mod 的 SHA1，批量反查 Modrinth（单次 POST）。
    final localSha1 = <String, String>{};
    final modsDir = Directory('$_mcDir${Platform.pathSeparator}mods');
    if (modsDir.existsSync()) {
      for (final e in modsDir.listSync(recursive: true)) {
        if (e is! File) continue;
        if (!e.path.toLowerCase().endsWith('.jar')) continue;
        final rel = e.path
            .substring(modsDir.path.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/'), '');
        try {
          localSha1[rel] = sha1.convert(e.readAsBytesSync()).toString();
        } catch (_) {}
      }
    }
    final identities = await lookupModrinthVersions(
      localSha1.values,
      fetchTitles: false, // 导出只需要下载链接，不必额外拉项目名。
    );
    final hosted = buildHostedMap(localSha1: localSha1, identities: identities);

    final res = exportModpack(ModpackExportConfig(
      sourceInstanceDir: _mcDir,
      outputPath: out,
      name: _info?.name ?? '整合包',
      packVersion: '1.0.0',
      mcVersion: _info?.mcVersion ?? '',
      loader: _info?.loader ?? '',
      mode: ModpackExportMode.modrinth,
      includeConfig: _includeConfig,
      hosted: hosted,
      description: '由 MC 模组工坊导出的 Modrinth 整合包',
    ));
    if (mounted) setState(() => _sharingBusy = false);
    if (res.ok) {
      setState(() => _status = res.message);
      widget.onLog(res.message);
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
                    _quickPipelinePanel(c),
                    const SizedBox(height: 12),
                    McPanel(
                      title: '游戏中心安装',
                      note: '把汉化好的整合包交给游戏中心安装',
                      icon: Icons.sports_esports_outlined,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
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
                                style: TextStyle(fontSize: 11, color: c.muted),
                              ),
                            ),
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
                            '实例目录用于导出分享包、对比并应用增量更新；'
                            '安装整合包请走上方「游戏中心安装」。',
                            style: TextStyle(fontSize: 11.5, color: c.muted),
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
                          Text(
                            '导出会把当前游戏目录的 mods${_includeConfig ? ' 与 config' : ''} '
                            '打成一个可直接安装的 mrpack；'
                            '对方拿到后用「游戏中心安装」即可一键装好。',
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
                                onPressed: _sharingBusy ? null : _exportUpload,
                                icon: const Icon(Icons.upload_file, size: 16),
                                label: const Text('导出上传包'),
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
                    if (_sharingBusy) ...[
                      const SizedBox(height: 10),
                      const LinearProgressIndicator(),
                    ],
                    const SizedBox(height: 12),
                    Text(_status, style: TextStyle(fontSize: 12, color: c.text2)),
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
            ),
          ),
        ),
      ],
    );
  }
}
