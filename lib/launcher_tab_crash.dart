// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherCrash on LauncherTabState {
  Future<void> _handleCrashAction(CrashAction a) async {
    switch (a.kind) {
      case CrashActionKind.raiseMemory:
        if (mounted) setState(() => _sub = 0);
        widget.onWarn('请在「设置 → 最大内存」调高分配（建议 4096 MB 起，勿超过物理内存的 70%）');
      case CrashActionKind.switchJava:
        if (mounted) setState(() => _sub = 0);
        widget.onWarn('请在「设置 → Java 运行时」切换到匹配版本的 Java，或点「下载 Java」');
      case CrashActionKind.locateMod:
        if (mounted) setState(() => _sub = 1);
        if (Directory(_modsDir).existsSync()) {
          LauncherTabState._openPath(_modsDir);
        } else {
          widget.onWarn('当前实例没有 mods 目录：$_modsDir');
        }
      case CrashActionKind.repairFiles:
        final key = gameKey(_store.minecraftDir, _store.selectedVersion);
        final e = _store.gameLibrary.where((x) => x.key == key).firstOrNull;
        if (e != null) {
          await _repairVersion(e);
        } else {
          if (mounted) setState(() => _sub = 3);
          widget.onWarn('请在「安装」页选择版本后补全依赖');
        }
    }
  }

  /// 导入本地崩溃日志 / 日志压缩包，和本次启动的分析走同一套规则。
  Future<void> _importCrashLog() async {
    final r = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['log', 'txt', 'zip'],
    );
    final path = r?.files.singleOrNull?.path;
    if (path == null) return;
    try {
      final d = await analyzeCrashArchive(path);
      if (mounted) setState(() => _diag = d);
    } catch (e) {
      widget.onWarn('导入崩溃日志失败：$e');
    }
  }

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


}
