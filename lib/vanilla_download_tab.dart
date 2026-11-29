/// 「原版游戏」下载模块：PCL 下载栏风格的版本清单与一键安装。
///
/// 底层复用 [fetchVersionManifest] + [installVanilla]（BMCLAPI 镜像优先），
/// 本模块只负责版本分组展示、目标目录选择、进度与取消。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'core/app_config.dart';
import 'launcher/downloader.dart';
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/loader_missing_check.dart';
import 'launcher/loader_version_resolver.dart';
import 'launcher/vanilla_versions.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

class VanillaDownloadTab extends StatefulWidget {
  const VanillaDownloadTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    this.onLoaderInstalled,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 安装完成后通知启动器刷新实例列表。
  final VoidCallback onInstalled;

  /// 加载器安装成功后回调新版本 id；宿主切到该版本，
  /// 避免实例仍停原版、启动反复提示缺加载器。
  final ValueChanged<String>? onLoaderInstalled;

  @override
  State<VanillaDownloadTab> createState() => _VanillaDownloadTabState();
}

class _VanillaDownloadTabState extends State<VanillaDownloadTab> {
  late LauncherStore _store;
  bool _useMirror = true;
  bool _loading = false;
  bool _busy = false;
  bool _cancelRequested = false;
  String _status = '';
  List<RemoteVersion> _versions = const [];
  DownloadTaskProgress? _progress;

  /// 正在安装的版本 id（同一时刻只允许一个安装任务）。
  String? _installing;

  /// 加载器对话框：MC 版本 / 自定义加载器版本输入与忙碌标志。
  final TextEditingController _loaderMcCtl = TextEditingController();
  final TextEditingController _loaderVerCtl = TextEditingController();
  bool _loaderBusy = false;

  @override
  void dispose() {
    _loaderMcCtl.dispose();
    _loaderVerCtl.dispose();
    super.dispose();
  }

  /// 四组展开状态：默认展开正式版与预览版。
  final Map<VanillaGroup, bool> _expanded = {
    VanillaGroup.release: true,
    VanillaGroup.snapshot: true,
    VanillaGroup.ancient: false,
    VanillaGroup.aprilFools: false,
  };

  @override
  void initState() {
    super.initState();
    _store = LauncherStore.load(widget.cfg.dataDir);
    _useMirror = _store.downloadMirror != 'official';
  }

  String get _mcDir => _store.minecraftDir.isNotEmpty
      ? _store.minecraftDir
      : '${widget.cfg.dataDir}${Platform.pathSeparator}.minecraft';

  DownloadSource get _source => DownloadSource(useMirror: _useMirror);

  Future<void> _loadVersions() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _status = '正在获取版本清单（${_useMirror ? 'BMCLAPI 镜像' : 'Mojang 官方'}）…';
    });
    try {
      final list = await fetchVersionManifest(
        _source,
        cancel: () => _cancelRequested,
      );
      if (!mounted) return;
      setState(() {
        _versions = list;
        _status = list.isEmpty
            ? '没有取到版本清单，检查网络或切换下载源重试'
            : '已加载 ${list.length} 个版本';
      });
      widget.onLog('原版版本清单：${list.length} 个');
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '获取失败：$e');
      widget.onWarn('获取版本清单失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _chooseDir() async {
    try {
      final picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择 Minecraft 游戏目录（.minecraft）',
        initialDirectory: Directory(_mcDir).existsSync() ? _mcDir : null,
      );
      if (picked == null || picked.isEmpty || !mounted) return;
      setState(() {
        _store.minecraftDir = picked;
        _store.save();
      });
      widget.onLog('原版下载目标目录：$picked');
    } catch (e) {
      widget.onWarn('选择目录失败：$e');
    }
  }

  void _toggleMirror(bool value) {
    setState(() {
      _useMirror = value;
      _store.downloadMirror = value ? 'bmclapi' : 'official';
      _store.save();
      _status = value ? '已切换到 BMCLAPI 镜像' : '已切换到 Mojang 官方源';
    });
  }

  Future<void> _install(RemoteVersion v) async {
    if (_busy) return;
    final dir = _mcDir;
    // 目标目录不存在则在这里创建，避免 installVanilla 写到意外位置。
    try {
      Directory(dir).createSync(recursive: true);
    } catch (e) {
      widget.onWarn('无法创建游戏目录 $dir：$e');
      return;
    }
    setState(() {
      _busy = true;
      _installing = v.id;
      _cancelRequested = false;
      _progress = null;
      _status = '正在安装 ${v.id}…';
    });
    widget.onLog('开始安装原版 ${v.id} → $dir');
    final tracker = DownloadManager.instance.startStaged(
      '安装原版 ${v.id}',
      stages: const ['版本描述', 'client.jar', '库', '资源'],
    );
    try {
      await installVanilla(
        dir,
        v,
        _source,
        cancel: () => _cancelRequested || tracker.cancelled,
        onProgress: (p) {
          tracker.report(p);
          if (!mounted) return;
          setState(() {
            _progress = p;
            _status = '${p.stage}：${p.message}';
          });
        },
      );
      tracker.finish();
      if (!mounted) return;
      setState(() {
        _status = '已安装 ${v.id}，可到「启动入口」选择该版本启动';
        _installing = null;
        _progress = null;
      });
      widget.onLog('原版 ${v.id} 安装完成');
      widget.onInstalled();
    } on DownloadCancelledError {
      tracker.fail('已取消');
      if (!mounted) return;
      setState(() {
        _status = '已取消安装 ${v.id}';
        _installing = null;
        _progress = null;
      });
      widget.onLog('取消安装 ${v.id}');
    } catch (e) {
      tracker.fail(e);
      if (!mounted) return;
      setState(() {
        _status = '安装失败：$e';
        _installing = null;
        _progress = null;
      });
      widget.onWarn('安装原版 ${v.id} 失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 弹出「获取加载器」对话框：填 MC 版本，选 Forge/NeoForge/Fabric/Quilt，
  /// OptiFine 走官网下载 installer + 本机选文件安装。
  Future<void> _showLoaderDialog() async {
    // 默认填最新版本（若已取到清单），省得用户手输。
    final (latestRelease, latestSnapshot) = latestReleaseAndSnapshot(_versions);
    if (_loaderMcCtl.text.isEmpty) {
      _loaderMcCtl.text =
          (latestRelease ?? latestSnapshot)?.id ?? '';
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('获取加载器', style: TextStyle(fontSize: 16)),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '为指定 MC 版本安装 mod 加载器。留空版本号会自动选适配的最新版。',
                  style: TextStyle(fontSize: 12, height: 1.6),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _loaderMcCtl,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'MC 版本（如 1.20.1）',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _loaderVerCtl,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '加载器版本（留空 = 自动最新）',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _loaderBtn(
                      ctx,
                      label: 'Forge',
                      icon: Icons.local_fire_department_outlined,
                      kind: ModLoaderKind.forge,
                    ),
                    _loaderBtn(
                      ctx,
                      label: 'NeoForge',
                      icon: Icons.local_fire_department_outlined,
                      kind: ModLoaderKind.neoForge,
                    ),
                    _loaderBtn(
                      ctx,
                      label: 'Fabric',
                      icon: Icons.layers_outlined,
                      kind: ModLoaderKind.fabric,
                    ),
                    _loaderBtn(
                      ctx,
                      label: 'Quilt',
                      icon: Icons.layers_outlined,
                      kind: ModLoaderKind.quilt,
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _loaderBusy ? null : _installOptiFine,
                      icon: const Icon(Icons.auto_awesome_outlined, size: 15),
                      label: const Text(
                        'OptiFine',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _loaderBusy ? null : _openOptiFineSite,
                      icon: const Icon(Icons.open_in_browser, size: 14),
                      label: const Text(
                        'OptiFine 官网',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ),
                if (_loaderBusy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(minHeight: 4),
                  if (_status.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        _status,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                ],
                const SizedBox(height: 10),
                const Text(
                  'Fabric/Quilt 需先装同版本原版；Forge/NeoForge 会调用官方安装器，'
                  '需 Java 8+，耗时 1–3 分钟。OptiFine 需先从官网下载对应 MC 版本的 '
                  'installer，再点 OptiFine 选择本地文件安装。',
                  style: TextStyle(fontSize: 11, height: 1.6),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _loaderBusy ? null : () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _loaderBtn(
    BuildContext ctx, {
    required String label,
    required IconData icon,
    required ModLoaderKind kind,
  }) {
    return FilledButton.tonalIcon(
      onPressed: _loaderBusy ? null : () => _installLoader(kind),
      icon: Icon(icon, size: 15),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12),
      ),
    );
  }

  /// OptiFine 官方不提供稳定直链，走「官网下载 installer → 本机选文件」：
  /// 用与 Forge 安装器相同的 --installClient 静默参数安装到当前游戏目录。
  Future<void> _installOptiFine() async {
    if (_loaderMcCtl.text.trim().isEmpty) {
      widget.onWarn('先填 MC 版本');
      return;
    }
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jar'],
      dialogTitle: '选择从 optifine.net 下载的 OptiFine installer',
    );
    final installer = picked?.files.singleOrNull?.path;
    if (installer == null) return;
    final javas = await findJavaRuntimes(minecraftDir: _mcDir);
    if (javas.isEmpty) {
      widget.onWarn('未找到 Java，OptiFine 安装需要 Java 8+');
      return;
    }
    final java = javas.firstWhere(
      (j) => j.major >= 17,
      orElse: () => javas.first,
    );
    if (!mounted) return;
    setState(() {
      _loaderBusy = true;
      _status = '正在运行 OptiFine 安装器…';
    });
    try {
      final p = await Process.start(
        java.path,
        ['-jar', installer, '--installClient', _mcDir],
        workingDirectory: _mcDir,
      );
      // 不读输出会撑满管道缓冲区导致安装器卡死；这里直接排空。
      final outDone = p.stdout.drain<void>();
      final errDone = p.stderr.drain<void>();
      final code = await p.exitCode;
      await Future.wait([outDone, errDone]);
      if (code != 0) throw Exception('安装器退出码 $code');
      if (!mounted) return;
      widget.onLog('OptiFine 安装完成（MC ${_loaderMcCtl.text.trim()}）');
      widget.onInstalled();
      if (mounted && context.mounted) Navigator.pop(context);
    } catch (e) {
      widget.onWarn('安装 OptiFine 失败：$e');
      if (mounted) setState(() => _status = '安装 OptiFine 失败：$e');
    } finally {
      if (mounted) setState(() => _loaderBusy = false);
    }
  }

  Future<void> _openOptiFineSite() async {
    try {
      await Process.run('cmd', [
        '/c',
        'start',
        '',
        'https://optifine.net/downloads',
      ]);
    } catch (e) {
      widget.onWarn('打开官网失败：$e，请手动访问 https://optifine.net/downloads');
    }
  }

  Future<void> _installLoader(ModLoaderKind kind) async {
    final mc = _loaderMcCtl.text.trim();
    if (mc.isEmpty) {
      widget.onWarn('先填 MC 版本');
      return;
    }
    final isForgeLike =
        kind == ModLoaderKind.forge || kind == ModLoaderKind.neoForge;
    final label = switch (kind) {
      ModLoaderKind.forge => 'Forge',
      ModLoaderKind.neoForge => 'NeoForge',
      ModLoaderKind.fabric => 'Fabric',
      ModLoaderKind.quilt => 'Quilt',
    };

    setState(() {
      _loaderBusy = true;
      _status = '正在解析 $label 版本…';
    });

    final tracker = DownloadManager.instance.startStaged(
      '安装 $label 加载器',
      stages: const ['加载器', '加载器库', '安装包', '安装'],
    );
    try {
      // 自动选版：Forge/NeoForge 联网解析推荐版；Fabric/Quilt 留空由安装函数选。
      var loaderVer = _loaderVerCtl.text.trim();
      if (loaderVer.isEmpty && isForgeLike) {
        loaderVer = await resolveLoaderVersion(kind, mc) ?? '';
      }

      String javaPath = '';
      if (isForgeLike) {
        final javas = await findJavaRuntimes(minecraftDir: _mcDir);
        if (javas.isEmpty) {
          throw Exception('未找到 Java，Forge/NeoForge 需要 Java 8+');
        }
        final java = javas.firstWhere(
          (j) => j.major >= 17,
          orElse: () => javas.first,
        );
        javaPath = java.path;
      }

      if (!mounted) {
        // 窗口已在联网解析/Java 查找期间关闭：必须终结阶段会话，
        // 否则下载管理页会留下一条永不结束的「进行中」僵尸会话。
        tracker.fail('窗口已关闭，安装中断');
        return;
      }
      setState(() => _status = '正在安装 $label（MC $mc）…');
      widget.onLog('获取加载器：$label for $mc → $_mcDir');

      void report(DownloadTaskProgress p) {
        tracker.report(p);
        if (!mounted) return;
        setState(() => _status = '${p.stage}：${p.message}');
      }

      final id = isForgeLike
          ? await installForgeLike(
              _mcDir,
              mcVersion: mc,
              loaderVersion: loaderVer,
              javaPath: javaPath,
              neoForge: kind == ModLoaderKind.neoForge,
              source: _source,
              onProgress: report,
              cancel: () => _cancelRequested || tracker.cancelled,
            )
          : await installFabricLike(
              _mcDir,
              mcVersion: mc,
              quilt: kind == ModLoaderKind.quilt,
              loaderVersion: loaderVer,
              source: _source,
              onProgress: report,
              cancel: () => _cancelRequested || tracker.cancelled,
            );
      tracker.finish();
      if (!mounted) return;
      widget.onLog('$label 安装完成：$id');
      widget.onLoaderInstalled?.call(id);
      widget.onInstalled();
      if (mounted && context.mounted) {
        Navigator.pop(context);
      }
      if (mounted) {
        setState(() => _status = '✓ 已安装 $id');
      }
    } on DownloadCancelledError {
      tracker.fail('已取消');
      if (mounted) setState(() => _status = '已取消安装 $label');
    } catch (e) {
      tracker.fail(e);
      widget.onWarn('安装 $label 失败：$e');
      if (mounted) setState(() => _status = '安装失败：$e');
    } finally {
      if (mounted) setState(() => _loaderBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final grouped = groupVanillaVersions(_versions);
    final (latestRelease, latestSnapshot) = latestReleaseAndSnapshot(_versions);
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const McSectionLabel('原版游戏版本下载'),
              const Spacer(),
              Tooltip(
                message: '切换下载源后需重新获取版本清单',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.swap_horiz_outlined,
                      size: 14,
                      color: c.muted,
                    ),
                    const SizedBox(width: 4),
                    Text('镜像', style: TextStyle(fontSize: 11.5, color: c.text2)),
                    SizedBox(
                      width: 40,
                      height: 28,
                      child: Switch(
                        value: _useMirror,
                        onChanged: _busy ? null : _toggleMirror,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                onPressed: _loading || _busy ? null : _loadVersions,
                icon: const Icon(Icons.cloud_download_outlined, size: 16),
                label: Text(_loading ? '获取中…' : '获取版本清单'),
              ),
              const SizedBox(width: 6),
              FilledButton.tonalIcon(
                onPressed: _busy || _loaderBusy ? null : _showLoaderDialog,
                icon: const Icon(Icons.extension_outlined, size: 16),
                label: const Text('获取加载器', style: TextStyle(fontSize: 11.5)),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '游戏目录：$_mcDir',
                  style: TextStyle(fontSize: 11, color: c.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: _busy ? null : _chooseDir,
                icon: const Icon(Icons.folder_open_outlined, size: 14),
                label: const Text('更改', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          if (_status.isNotEmpty) ...[
            Text(_status, style: TextStyle(fontSize: 11.5, color: c.text2)),
            if (_progress != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: LinearProgressIndicator(
                  value: _progress!.ratio,
                  minHeight: 4,
                ),
              ),
            const SizedBox(height: 6),
          ],
          if (_busy)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _cancelRequested = true),
                icon: const Icon(Icons.cancel_outlined, size: 15),
                label: const Text('取消安装'),
              ),
            ),
          const SizedBox(height: 8),
          Expanded(
            child: _versions.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.inventory_2_outlined,
                          size: 46,
                          color: c.muted,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '点右上角「获取版本清单」加载可下载的原版版本',
                          style: TextStyle(fontSize: 12.5, color: c.muted),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '默认走 BMCLAPI 国内镜像，含正式版 / 快照 / 远古版 / 愚人节版',
                          style: TextStyle(fontSize: 11, color: c.muted),
                        ),
                      ],
                    ),
                  )
                : ListView(
                    children: [
                      if (latestRelease != null || latestSnapshot != null)
                        McCardBox(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const McSectionLabel('最新版本', compact: true),
                              if (latestRelease != null)
                                _latestRow(c, latestRelease, '最新正式版'),
                              if (latestSnapshot != null)
                                _latestRow(c, latestSnapshot, '最新预览版'),
                            ],
                          ),
                        ),
                      const SizedBox(height: 10),
                      for (final g in VanillaGroup.values)
                        _groupCard(c, g, grouped[g] ?? const []),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _latestRow(McColors c, RemoteVersion v, String tag) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: c.grassSoft,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              Icons.terrain_outlined,
              size: 20,
              color: tag == '最新正式版' ? c.grass : c.gold,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  v.id,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                Text(
                  '$tag，发布于 ${formatReleaseDate(v.releaseTime)}',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ],
            ),
          ),
          FilledButton.tonal(
            onPressed: _busy ? null : () => _install(v),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: const Text('下载安装', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  Widget _groupCard(McColors c, VanillaGroup g, List<RemoteVersion> list) {
    return McCardBox(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        initiallyExpanded: _expanded[g] ?? false,
        onExpansionChanged: (open) =>
            setState(() => _expanded[g] = open),
        leading: Icon(
          switch (g) {
            VanillaGroup.release => Icons.verified_outlined,
            VanillaGroup.snapshot => Icons.science_outlined,
            VanillaGroup.ancient => Icons.history_outlined,
            VanillaGroup.aprilFools => Icons.casino_outlined,
          },
          size: 18,
          color: g == VanillaGroup.release ? c.grass : c.muted,
        ),
        title: Row(
          children: [
            Text(
              g.label,
              style: TextStyle(fontSize: 13, color: c.text),
            ),
            const SizedBox(width: 8),
            Text(
              '${list.length} 个版本',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
        ),
        children: list.isEmpty
            ? [
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    '暂无该类型版本',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ),
              ]
            : [
                for (final v in list)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            v.id,
                            style: TextStyle(fontSize: 11.5, color: c.text2),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          formatReleaseDate(v.releaseTime),
                          style: TextStyle(fontSize: 10.5, color: c.muted),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 56,
                          height: 28,
                          child: OutlinedButton(
                            onPressed: _busy ? null : () => _install(v),
                            style: OutlinedButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: Size.zero,
                            ),
                            child: Text(
                              _installing == v.id ? '安装中' : '安装',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 6),
              ],
      ),
    );
  }
}
