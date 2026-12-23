/// 启动期发现新版本时的提示弹窗。
///
/// 三个动作：
/// - 立即更新：复用 AutoUpdater（下载 → 校验官方 SHA256 → 启动静默安装），
///   弹窗内显示进度；
/// - 打开下载页：走统一的 openWebUrl，手动获取安装包；
/// - 不再提醒此版本：把版本号写回配置，同一版本以后不再弹。
///
/// 网络失败由调用方静默处理，本弹窗只在确实发现新版时出现。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'core/auto_updater.dart';
import 'core/update_checker.dart' show UpdateInfo;
import 'core/web_launcher.dart' show isHttpUrl, openWebUrl;

enum UpdateDialogAction {
  /// 跳转到下载页手动获取。
  openPage,

  /// 记住该版本，下次不再提示。
  ignoreVersion,

  /// 用户直接关闭弹窗（本次不处理，下次启动仍会提示）。
  dismissed,
}

/// 显示更新提示弹窗。
///
/// [dataDir] 用于放置下载的安装包；[onLog] 写运行日志；
/// [onIgnoreVersion] 由调用方把版本写回配置并保存。
/// [updater] / [openUrl] 可注入以便单测。
Future<UpdateDialogAction?> showUpdateDialog({
  required BuildContext context,
  required UpdateInfo info,
  required String currentVersion,
  required String dataDir,
  required void Function(String) onLog,
  required Future<void> Function(String version) onIgnoreVersion,
  AutoUpdater? updater,
  Future<void> Function(String url)? openUrl,
}) {
  return showDialog<UpdateDialogAction>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(
      info: info,
      currentVersion: currentVersion,
      dataDir: dataDir,
      onLog: onLog,
      onIgnoreVersion: onIgnoreVersion,
      updater: updater,
      openUrl: openUrl ?? _defaultOpenUrl,
    ),
  );
}

Future<void> _defaultOpenUrl(String url) async {
  if (isHttpUrl(url)) await openWebUrl(url);
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({
    required this.info,
    required this.currentVersion,
    required this.dataDir,
    required this.onLog,
    required this.onIgnoreVersion,
    required this.updater,
    required this.openUrl,
  });

  final UpdateInfo info;
  final String currentVersion;
  final String dataDir;
  final void Function(String) onLog;
  final Future<void> Function(String version) onIgnoreVersion;
  final AutoUpdater? updater;
  final Future<void> Function(String url) openUrl;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _updating = false;
  double _progress = 0;
  String _status = '';

  Future<void> _startUpdate() async {
    if (_updating) return;
    setState(() {
      _updating = true;
      _progress = 0;
      _status = '正在准备下载…';
    });
    final updater = widget.updater ?? const AutoUpdater();
    final saveDir = '${widget.dataDir}${Platform.pathSeparator}updates';
    final result = await updater.run(
      info: widget.info,
      saveDir: saveDir,
      onProgress: (step, downloaded, total) {
        if (!mounted) return;
        setState(() {
          switch (step) {
            case AutoUpdateStep.preparing:
              _status = '正在准备下载 v${widget.info.version}…';
            case AutoUpdateStep.downloading:
              _progress = total > 0
                  ? (downloaded / total).clamp(0.0, 1.0).toDouble()
                  : 0;
              _status = total > 0
                  ? '正在下载 v${widget.info.version}：'
                      '${(_progress * 100).toStringAsFixed(0)}%'
                  : '正在下载 v${widget.info.version}：'
                      '${(downloaded / 1024 / 1024).toStringAsFixed(1)} MB';
            case AutoUpdateStep.verifying:
              _status = '正在校验安装包…';
            case AutoUpdateStep.launching:
              _status = '正在启动安装程序…';
            case AutoUpdateStep.done:
            case AutoUpdateStep.failed:
              break;
          }
        });
      },
    );
    widget.onLog('启动更新：${result.step.name} · ${result.message}');
    if (!mounted) return;
    setState(() {
      _updating = false;
      _status = result.message;
      if (result.ok) _progress = 1;
    });
  }

  void _finish(UpdateDialogAction action) {
    Navigator.of(context).pop(action);
  }

  Future<void> _openPage() async {
    final url = widget.info.url.trim();
    if (url.isNotEmpty) await widget.openUrl(url);
    if (!mounted) return;
    _finish(UpdateDialogAction.openPage);
  }

  Future<void> _ignoreVersion() async {
    await widget.onIgnoreVersion(widget.info.version);
    if (!mounted) return;
    _finish(UpdateDialogAction.ignoreVersion);
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final notes = info.notes.trim();
    final pageUrl = info.url.trim();
    final canAutoUpdate = info.installerDownloadUrl.isNotEmpty;
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            Icons.system_update,
            color: Theme.of(context).colorScheme.primary,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(child: Text('发现新版本 v${info.version}')),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '当前版本 v${widget.currentVersion}，更新后可获得最新功能与修复。',
              style: const TextStyle(fontSize: 13, color: Colors.black87),
            ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.04),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(notes, style: const TextStyle(fontSize: 12.5)),
                  ),
                ),
              ),
            ],
            if (_status.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(_status, style: const TextStyle(fontSize: 12.5)),
              if (_progress > 0)
                LinearProgressIndicator(value: _progress)
              else if (_updating)
                const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _updating ? null : () => _finish(UpdateDialogAction.dismissed),
          child: const Text('稍后'),
        ),
        TextButton(
          onPressed: _updating ? null : _ignoreVersion,
          child: const Text('不再提醒此版本'),
        ),
        if (pageUrl.isNotEmpty)
          TextButton(
            onPressed: _updating ? null : _openPage,
            child: const Text('打开下载页'),
          ),
        FilledButton.icon(
          onPressed: _updating || !canAutoUpdate ? null : _startUpdate,
          icon: const Icon(Icons.download, size: 16),
          label: Text(_updating ? '更新中…' : (canAutoUpdate ? '立即更新' : '暂无直链')),
        ),
      ],
    );
  }
}
