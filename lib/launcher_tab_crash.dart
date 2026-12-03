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
        // JPMS 冲突：直接扫描 jar 定位内嵌 net/minecraft 类的文件，
        // 不再让用户自己在几百个 mod 里猜。
        final isJpms = _diag?.causes
                .any((c) => c.title.contains('JPMS')) ??
            false;
        if (isJpms) {
          await _showJpmsSuspects();
          break;
        }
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
          widget.onWarn('请在「原版游戏」页选择版本后点「补全文件」');
          widget.onNavigate?.call(11);
        }
    }
  }

  /// JPMS 冲突专用：扫描 mods 目录里内嵌 net/minecraft 类的 jar，
  /// 按证据强度列出可疑文件，让用户直接定位到具体 mod。
  Future<void> _showJpmsSuspects() async {
    if (!Directory(_modsDir).existsSync()) {
      widget.onWarn('当前实例没有 mods 目录：$_modsDir');
      return;
    }
    widget.onLog('正在扫描 jar 定位 JPMS 冲突来源…');
    List<JpmsSuspect> suspects;
    try {
      suspects = await scanJpmsSuspectsInIsolate(
        _modsDir,
        _diag?.jpmsModules ?? const [],
      );
    } catch (e) {
      widget.onWarn('扫描 mod jar 失败：$e');
      LauncherTabState._openPath(_modsDir);
      return;
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('定位 JPMS 冲突来源', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                suspects.isEmpty
                    ? '未在 $_modsDir 的 jar 中发现内嵌 net/minecraft 类或 module-info。'
                    : '按可疑度排序（模块名匹配 > 内嵌游戏类 > module-info）：',
                style: const TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 340),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final s in suspects.take(20))
                        Card(
                          margin: const EdgeInsets.only(bottom: 6),
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  s.fileName,
                                  style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 3),
                                Text(s.summary,
                                    style: const TextStyle(fontSize: 11.5)),
                                for (final c in s.sampleClasses.take(3))
                                  Text(
                                    '  $c',
                                    style: McColors.mono.copyWith(fontSize: 10.5),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (suspects.length > 20)
                        Text('还有 ${suspects.length - 20} 个，未全部列出。',
                            style: const TextStyle(fontSize: 11)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                '处理：换回未汉化的原版 jar，或用汉化器重新汉化（不要把 net/minecraft 类打进 mod）。',
                style: TextStyle(fontSize: 11.5, height: 1.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              LauncherTabState._openPath(_modsDir);
            },
            child: const Text('打开 mods 目录'),
          ),
        ],
      ),
    );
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
