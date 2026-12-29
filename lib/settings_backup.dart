part of 'settings_tab.dart';

extension _SettingsBackup on _SettingsTabState {
  /// 打开崩溃日志所在目录（userdata/logs），让用户查看历史崩溃记录。
  Future<void> _openCrashLogs() async {
    final logPath = currentCrashLogPath;
    final dir = logPath.isEmpty
        ? '${widget.cfg.dataDir}${Platform.pathSeparator}logs'
        : File(logPath).parent.path;
    final d = Directory(dir);
    if (!d.existsSync()) {
      widget.onLog('还没有崩溃日志目录：程序至今未发生未捕获异常');
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂无崩溃日志，说明运行很稳定')));
      return;
    }
    try {
      await Process.start('explorer', [dir]);
    } catch (e) {
      widget.onLog('打开日志目录失败：$e');
    }
  }

  /// 把当前会话的崩溃日志另存到用户指定位置，方便反馈问题时附上。
  Future<void> _exportCrashLog() async {
    final logPath = currentCrashLogPath;
    if (logPath.isEmpty || !File(logPath).existsSync()) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('暂无崩溃日志可导出')));
      return;
    }
    try {
      final dest = await FilePicker.platform.saveFile(
        dialogTitle: '导出崩溃日志',
        fileName: 'MC汉化启动器_崩溃日志.txt',
      );
      if (dest == null) return;
      await File(logPath).copy(dest);
      widget.onLog('崩溃日志已导出：$dest');
    } catch (e) {
      widget.onLog('导出崩溃日志失败：$e');
    }
  }

  /// 一键打包诊断信息：脱敏配置 + 最近崩溃日志 + 实例/Mod 清单。
  Future<void> _packDiagnostic() async {
    final result = buildDiagnosticBundle(
      widget.cfg,
      options: DiagnosticBundleOptions(
        recentLog: widget.recentLogProvider?.call() ?? const [],
      ),
    );
    widget.onLog(result.message);
    if (!mounted) return;
    if (!result.ok) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(result.message)));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(result.message),
        action: SnackBarAction(
          label: '打开目录',
          onPressed: () async {
            try {
              final dir = File(result.path).parent.path;
              await Process.start('explorer', [dir]);
            } catch (_) {}
          },
        ),
      ),
    );
  }

  /// 备份配置到用户指定位置（已脱敏，API Key 不写入备份）。
  Future<void> _backupConfig() async {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final dest = await FilePicker.platform.saveFile(
      dialogTitle: '备份配置（API Key 已脱敏，可安全分享）',
      fileName: 'MC汉化启动器_配置备份_$stamp.zip',
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (dest == null) return;
    final r = exportConfigBackup(
      widget.cfg,
      options: ConfigBackupOptions(outputPath: dest),
    );
    widget.onLog(r.message);
    _showConfigResult(r.message, r.ok);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(r.message),
        action: r.ok
            ? SnackBarAction(
                label: '打开目录',
                onPressed: () async {
                  try {
                    await Process.start('explorer', [File(r.path).parent.path]);
                  } catch (_) {}
                },
              )
            : null,
      ),
    );
  }

  /// 从备份 zip 恢复配置：先预览清单并确认，覆盖前自动留 .before_import 备份。
  Future<void> _importConfig() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: '选择配置备份 zip',
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (picked == null || picked.files.single.path == null) return;
    final path = picked.files.single.path!;
    final preview = inspectConfigBackup(path, widget.cfg.dataDir);
    if (!preview.ok) {
      widget.onLog('无法导入配置备份：${preview.message}');
      _showConfigResult('无法导入：${preview.message}', false);
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认导入配置备份'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '将恢复以下文件：',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              ...preview.entries.map(
                (e) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    '• ${e.name}（${(e.size / 1024).toStringAsFixed(0)} KB）'
                    '${e.overwrites ? ' — 覆盖现有文件（会自动备份）' : ' — 新建'}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '覆盖前会自动生成 .before_import_* 备份；导入后需重启生效。'
                '配置备份已脱敏、不含 API Key，恢复后需在设置页重新填写密钥。',
                style: TextStyle(
                  fontSize: 12,
                  color: McColors.of(context).muted,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认导入'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final r = importConfigBackup(path, widget.cfg);
    widget.onLog(r.message);
    _showConfigResult(r.message, r.ok);
  }

  void _showConfigResult(String msg, bool ok) {
    if (!mounted) return;
    _refreshUi(() {
      _configBackupResult = msg;
      _configBackupOk = ok;
    });
  }

  Widget _configResultCard() {
    if (_configBackupResult.isEmpty) return const SizedBox.shrink();
    final c = McColors.of(context);
    final color = _configBackupOk ? c.grass : c.red;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        border: Border.all(color: color.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _configBackupOk ? Icons.check_circle_outline : Icons.error_outline,
            size: 15,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _configBackupResult,
              style: TextStyle(fontSize: 12, color: color, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}
