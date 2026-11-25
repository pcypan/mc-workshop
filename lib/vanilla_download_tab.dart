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
import 'launcher/launcher_store.dart';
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
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 安装完成后通知启动器刷新实例列表。
  final VoidCallback onInstalled;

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
    try {
      await installVanilla(
        dir,
        v,
        _source,
        cancel: () => _cancelRequested,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            _progress = p;
            _status = '${p.stage}：${p.message}';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _status = '已安装 ${v.id}，可到「启动入口」选择该版本启动';
        _installing = null;
        _progress = null;
      });
      widget.onLog('原版 ${v.id} 安装完成');
      widget.onInstalled();
    } on DownloadCancelledError {
      if (!mounted) return;
      setState(() {
        _status = '已取消安装 ${v.id}';
        _installing = null;
        _progress = null;
      });
      widget.onLog('取消安装 ${v.id}');
    } catch (e) {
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
