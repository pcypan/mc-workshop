import 'dart:io';

import 'package:flutter/material.dart';

import '../core/download.dart';
import '../core/stats.dart';
import '../core/web_launcher.dart';
import '../main.dart';
import 'ui/theme.dart';

/// 下载中心 tab：Modrinth / CurseForge 搜索 + 队列并发下载。
class DownloadTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  const DownloadTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  @override
  State<DownloadTab> createState() => _DownloadTabState();
}

/// 单个下载任务
class _DownloadTask {
  final ModSearchResult result;
  String status; // 排队 / 下载中 / 完成 / 失败 / 已取消
  String detail;
  double progress;
  String outPath = '';
  String url = '';
  bool cancelRequested = false;
  _DownloadTask(this.result) : status = '排队', detail = '', progress = 0;
}

class _DownloadTabState extends State<DownloadTab> {
  final TextEditingController _queryCtl = TextEditingController();
  String _mcVersion = '';
  String _loader = '';
  bool _searching = false;
  List<ModSearchResult> _results = [];
  String? _error;

  // 队列与并发
  final List<_DownloadTask> _queue = [];
  int _active = 0;
  static const int _maxConcurrent = 2;

  static const _versions = [
    '',
    '1.21.1',
    '1.21',
    '1.20.6',
    '1.20.4',
    '1.20.1',
    '1.20',
    '1.19.4',
    '1.19.2',
    '1.19',
    '1.18.2',
    '1.18',
    '1.17.1',
    '1.16.5',
    '1.16.4',
    '1.16.1',
    '1.15.2',
    '1.14.4',
    '1.12.2',
    '1.7.10',
  ];
  static const _loaders = ['', 'Forge', 'Fabric', 'NeoForge', 'Quilt'];

  @override
  void dispose() {
    _queryCtl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final q = _queryCtl.text.trim();
    if (q.isEmpty) {
      setState(() => _error = '请输入搜索关键词');
      return;
    }
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final mr = await modrinthSearch(
        q,
        gameVersion: _mcVersion,
        loader: _loader,
      );
      setState(() => _results = mr);
      widget.onLog('Modrinth 搜索「$q」：${mr.length} 条结果');
    } catch (e) {
      setState(() => _error = '搜索失败：$e');
      widget.onWarn('搜索失败：$e');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  /// 把搜索结果加入下载队列并启动调度。
  Future<void> _enqueue(ModSearchResult r) async {
    if (r.source != 'modrinth') {
      widget.onWarn('当前仅支持 Modrinth 直链下载（CurseForge 需打开网页手动下载）');
      await openWebUrl(r.pageUrl);
      return;
    }
    final task = _DownloadTask(r);
    setState(() {
      task.status = '解析中…';
      _queue.add(task);
    });
    try {
      final (url, filename) = await modrinthResolveDownload(
        r.projectId,
        gameVersion: _mcVersion,
        loader: _loader,
      );
      if (!mounted) return;
      if (url == null || filename == null) {
        setState(() {
          task.status = '失败';
          task.detail = '未找到匹配版本的下载文件';
        });
        return;
      }
      final dir = '${widget.cfg.dataDir}${Platform.pathSeparator}downloads';
      // 安全：filename 来自 Modrinth 响应（由 mod 上传者决定），属不可信输入。
      // 只取最后一段基名，丢弃任何目录成分，避免 ../ 或绝对路径把文件写出 downloads 目录。
      final safeName = filename.split(RegExp(r'[\\/]')).last.trim();
      if (safeName.isEmpty ||
          safeName == '.' ||
          safeName == '..' ||
          safeName.contains('\u0000')) {
        throw Exception('非法的下载文件名：$filename');
      }
      task.outPath = '$dir${Platform.pathSeparator}$safeName';
      task.url = url;
      setState(() {
        task.status = '排队';
        task.detail = '等待下载';
      });
      _pump();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        task.status = '失败';
        task.detail = '解析失败：$e';
      });
      widget.onWarn('解析下载地址失败：$e');
    }
  }

  /// 调度器：队列里「排队」的任务，并发数未满则启动。
  void _pump() {
    if (_active >= _maxConcurrent) return;
    _DownloadTask? next;
    for (final t in _queue) {
      if (t.status == '排队') {
        next = t;
        break;
      }
    }
    if (next == null) return;
    setState(() {
      next!.status = '下载中';
      _active++;
    });
    _downloadTask(next);
  }

  Future<void> _downloadTask(_DownloadTask task) async {
    widget.onLog('开始下载：${task.result.title}');
    try {
      await downloadFileStream(
        task.url,
        task.outPath,
        // 边界目录由调用方声明：落点必须落在 downloads 内，否则拒写。
        guardRoot: '${widget.cfg.dataDir}${Platform.pathSeparator}downloads',
        progressCb: (done, total) {
          if (!mounted) return;
          setState(() {
            task.progress = total > 0 ? done / total : 0;
            task.detail = total > 0
                ? '${(done / 1024 / 1024).toStringAsFixed(1)} MB / '
                      '${(total / 1024 / 1024).toStringAsFixed(1)} MB'
                : '${(done / 1024 / 1024).toStringAsFixed(1)} MB';
          });
        },
        cancelRequested: () => task.cancelRequested,
      );
      if (!mounted) return;
      setState(() {
        task.status = '完成';
        task.progress = 1;
        task.detail = '已保存到 downloads 目录';
      });
      widget.onLog('下载完成：${task.outPath}');
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: 1,
              keys: 0,
              translated: 0,
              glossaryHit: 0,
              durationMs: 0,
              source: 'download',
              detail: task.result.title,
            ),
          );
    } on DownloadCancelled {
      if (!mounted) return;
      setState(() {
        task.status = '已取消';
        task.detail = '用户取消';
      });
      widget.onLog('已取消下载：${task.result.title}');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        task.status = '失败';
        task.detail = '$e';
      });
      widget.onWarn('下载失败 ${task.result.title}：$e');
    } finally {
      if (mounted) setState(() => _active--);
      _pump();
    }
  }

  void _cancel(_DownloadTask task) {
    setState(() => task.cancelRequested = true);
  }

  void _clearFinished() {
    setState(() {
      _queue.removeWhere(
        (t) => t.status == '完成' || t.status == '失败' || t.status == '已取消',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _queryCtl,
            decoration: const InputDecoration(
              labelText: '搜索 mod',
              hintText: '例如：jei、rei、storage drawer…',
              prefixIcon: Icon(Icons.search),
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) => _search(),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _mcVersion,
                  decoration: const InputDecoration(
                    labelText: 'MC 版本',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final v in _versions)
                      DropdownMenuItem(
                        value: v,
                        child: Text(v.isEmpty ? '全部' : v),
                      ),
                  ],
                  onChanged: (v) => setState(() => _mcVersion = v ?? ''),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  initialValue: _loader,
                  decoration: const InputDecoration(
                    labelText: '加载器',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final l in _loaders)
                      DropdownMenuItem(
                        value: l,
                        child: Text(l.isEmpty ? '全部' : l),
                      ),
                  ],
                  onChanged: (v) => setState(() => _loader = v ?? ''),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _searching ? null : _search,
                icon: _searching
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search),
                label: const Text('搜索'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_error!, style: const TextStyle(color: Colors.red)),
            ),
          const SizedBox(height: 4),
          Expanded(
            flex: 3,
            child: _results.isEmpty
                ? const Center(child: Text('输入关键词搜索 Modrinth（免 API Key）'))
                : ListView.builder(
                    itemCount: _results.length,
                    itemBuilder: (context, i) {
                      final r = _results[i];
                      final inQueue = _queue.any(
                        (t) => t.result.projectId == r.projectId,
                      );
                      return Card(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        child: ListTile(
                          leading: r.iconUrl != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.network(
                                    r.iconUrl!,
                                    width: 40,
                                    height: 40,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) =>
                                        const Icon(Icons.image),
                                  ),
                                )
                              : const Icon(Icons.extension, size: 40),
                          title: Text(
                            r.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${r.author} · ${r.downloads} 下载\n${r.description}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          isThreeLine: true,
                          trailing: inQueue
                              ? const Text(
                                  '已入队',
                                  style: TextStyle(color: Colors.green),
                                )
                              : FilledButton.tonal(
                                  onPressed: () => _enqueue(r),
                                  child: const Text('下载'),
                                ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 12),
          Row(
            children: [
              Text(
                '下载队列（并发 $_maxConcurrent）',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              TextButton(onPressed: _clearFinished, child: const Text('清除已完成')),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            flex: 2,
            child: _queue.isEmpty
                ? const Center(child: Text('暂无下载任务'))
                : ListView.builder(
                    itemCount: _queue.length,
                    itemBuilder: (context, i) {
                      final t = _queue[i];
                      final icon = switch (t.status) {
                        '完成' => Icons.check_circle,
                        '失败' => Icons.error,
                        '已取消' => Icons.cancel,
                        '下载中' => Icons.downloading,
                        _ => Icons.schedule,
                      };
                      final c = McColors.of(context);
                      final color = switch (t.status) {
                        '完成' => c.grass,
                        '失败' => c.red,
                        '已取消' => c.muted,
                        '下载中' => c.diamond,
                        _ => c.gold,
                      };
                      return ListTile(
                        dense: true,
                        leading: Icon(icon, color: color),
                        title: Text(
                          t.result.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t.detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (t.status == '下载中')
                              LinearProgressIndicator(
                                value: t.progress,
                                minHeight: 3,
                              ),
                          ],
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(t.status),
                            if (t.status == '下载中')
                              IconButton(
                                icon: const Icon(
                                  Icons.stop_circle_outlined,
                                  size: 20,
                                ),
                                tooltip: '取消下载',
                                onPressed: () => _cancel(t),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
