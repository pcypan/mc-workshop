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

  /// JPMS 冲突专用：先按日志里的模块对判定冲突类型，再扫版本目录、
  /// `libraries/net/minecraft` 与 mods 找出实际文件。
  ///
  /// 之所以要分类型：`Module _1_20_1 and minecraft export package ...` 是
  /// 「两份客户端 jar 重复」，mods 里一个都翻不到；只有 `thirdParty` 才该翻 mods。
  Future<void> _showJpmsSuspects() async {
    final inst = _instance;
    if (inst == null) {
      widget.onWarn('没有选中实例，无法定位 JPMS 冲突来源');
      return;
    }
    final conflict = _diag?.jpmsConflict;
    final hints = _diag?.jpmsModules ?? const <String>[];
    // 优先用本次启动实际使用的 JVM 参数：`-p` 上挂了哪些 jar 是实锤，
    // 目录里可能躺着别的整合包遗留的旧客户端，扫目录会把它们误算成「两份」。
    final moduleJars = modulePathJarsFromJvmArgs(_lastJvmArgs);
    final fromArgs = moduleJars.isNotEmpty;
    widget.onLog(fromArgs
        ? '正在核对本次启动 -p 上的 ${moduleJars.length} 个 jar…'
        : '没有取到本次启动的模块路径，改为扫描 ${inst.id} 的版本目录、libraries 与 mods…');

    List<JpmsProvider> providers;
    try {
      providers = fromArgs
          ? await scanJpmsProvidersFromArgsInIsolate(_lastJvmArgs, hints)
          : await scanJpmsProvidersInIsolate(
              instanceDir: inst.dir,
              root: _store.minecraftDir,
              mcVersion: inst.mcVersion,
              modsDir: _modsDir,
              moduleHints: hints,
            );
    } catch (e) {
      widget.onWarn('扫描 jar 失败：$e');
      LauncherTabState._openPath(inst.dir);
      return;
    }
    if (!mounted) return;

    // 只有真正含有 net/minecraft 类的 jar 才算「客户端提供者」；
    // 仅声明模块名或仅含 module-info 的另算，避免把普通模块化库算成客户端。
    final versionJars = providers
        .where((p) => p.origin == 'versions' && p.minecraftClassCount > 0)
        .toList();
    final libJars = providers
        .where((p) => p.origin == 'libraries' && p.minecraftClassCount > 0)
        .toList();
    final modJars = providers.where((p) => p.origin == 'mods').toList();
    final selfClaimed = providers
        .where((p) => p.declaredModule.toLowerCase() == 'minecraft')
        .toList();
    final clientProviders = providers
        .where((p) => p.minecraftClassCount > 0)
        .length;
    final forgeLike = inst.loader.toLowerCase().contains('forge');
    final fabricReader = conflict != null &&
        RegExp(r'jankson|fabric|quilt', caseSensitive: false)
            .hasMatch(conflict.reader);

    final evidence = <String>[];
    if (fromArgs) {
      // 实锤：本次启动的模块路径就是这些，几份就是几份。
      evidence.add(
        '本次启动的模块路径（-p）上共 ${moduleJars.length} 个 jar，'
        '其中 $clientProviders 个提供 net/minecraft 包。',
      );
    } else if (_lastJvmArgs.isNotEmpty) {
      // 本次启动走 classpath：JPMS 冲突不可能由它产生，直接点破日志来源问题。
      evidence.add(
        '本次启动的 JVM 参数里没有 `-p`（走 classpath），'
        'JPMS 冲突不可能来自这次启动——这份日志大概率是别的实例或之前导入的。',
      );
    } else {
      evidence.add(
        '没取到本次启动参数（可能是导入的日志），按实例目录实际内容判断。',
      );
    }
    if (clientProviders >= 2) {
      evidence.add(
        fromArgs
            ? '模块路径上有 $clientProviders 份客户端 jar，JVM 解析阶段直接中止。'
            : '本机找到 $clientProviders 份提供 net/minecraft 包的 jar'
                '（版本目录 ${versionJars.length} 份、libraries ${libJars.length} 份）。'
                '注意 libraries 里可能是别的整合包遗留的旧版本，只有进了 -p 才会冲突。',
      );
    } else if (clientProviders == 1 && !fromArgs) {
      evidence.add(
        '本机只有 1 份提供 net/minecraft 包的 jar（${providers.firstWhere((p) => p.minecraftClassCount > 0).fileName}）。'
        '日志里出现两个模块名，说明另一份来自启动参数额外挂载的 jar（例如整合包自带的 module-path 条目）。',
      );
    } else if (clientProviders == 0) {
      evidence.add(
        '本机没找到提供 net/minecraft 包的 jar，冲突来自 mods 里内嵌的游戏类，'
        '或启动参数里额外挂载的 jar。',
      );
    }
    if (selfClaimed.isNotEmpty) {
      evidence.add(
        '有 ${selfClaimed.length} 个 jar 在 MANIFEST.MF 里自称 minecraft 模块：'
        '${selfClaimed.map((p) => p.fileName).take(3).join('、')}'
        '${selfClaimed.length > 3 ? ' 等' : ''}。',
      );
    }
    if (fabricReader && forgeLike) {
      evidence.add(
        '读取方 ${conflict.reader} 属于 Fabric 生态，当前实例是 ${inst.loader}：'
        'Forge 实例里混进了 Fabric 组件（jankson 会被当成自动模块并读取所有模块，'
        '于是把两份客户端都暴露出来）。',
      );
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final c = McColors.of(ctx);
        Widget row(String title, String value) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '$title：',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.muted,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    TextSpan(
                      text: value,
                      style: McColors.mono.copyWith(fontSize: 11.5),
                    ),
                  ],
                ),
              ),
            );

        return AlertDialog(
          title: const Text('定位 JPMS 冲突来源', style: TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 620,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ① 判定：冲突双方是谁、抢什么包、谁在读取
                  if (conflict != null) ...[
                    Text(
                      conflict.headline,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 6),
                    row('冲突模块', conflict.pair),
                    row('被争抢的包', conflict.packageName),
                    if (conflict.reader.isNotEmpty) row('读取方', conflict.reader),
                    row('实例', '${inst.id}（${inst.loader} · ${inst.mcVersion}）'),
                    const SizedBox(height: 6),
                  ] else ...[
                    Text(
                      '日志里没有解析到「Module A and B export package …」这种成对写法，'
                      '下面按本机实际扫描结果判断。',
                      style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
                    ),
                    const SizedBox(height: 6),
                  ],
                  for (final e in evidence)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '· $e',
                        style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.6),
                      ),
                    ),
                  const SizedBox(height: 10),
                  // ② 处置：按冲突类型给不同做法
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      conflict?.advice ??
                          '先确认 mods 里有没有 jar 内嵌 net/minecraft 类；'
                              '若没有，检查启动参数里是否重复挂载了客户端 jar。',
                      style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.7),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // ③ 证据：按来源分组列出实际文件
                  Text(
                    fromArgs
                        ? '本次启动 -p 上的 jar（提供客户端或声明模块名的）'
                        : clientProviders >= 2
                            ? '本机找到的客户端 jar（保留一份，其余删掉）'
                            : '疑似相关文件',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.muted,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (providers.isEmpty)
                    Text(
                      '没有扫到符合特征的 jar。',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                  for (final p in providers.take(20))
                    Card(
                      margin: const EdgeInsets.only(bottom: 6),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 5, vertical: 1),
                                  decoration: BoxDecoration(
                                    color: c.card2,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    p.originLabel,
                                    style: TextStyle(fontSize: 10, color: c.muted),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    p.fileName,
                                    style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(p.summary,
                                style: const TextStyle(fontSize: 11.5)),
                            Text(
                              p.path,
                              style: McColors.mono
                                  .copyWith(fontSize: 10.5, color: c.muted),
                            ),
                            for (final cls in p.sampleClasses.take(2))
                              Text(
                                '  $cls',
                                style: McColors.mono.copyWith(fontSize: 10.5),
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (providers.length > 20)
                    Text('还有 ${providers.length - 20} 个，未全部列出。',
                        style: const TextStyle(fontSize: 11)),
                  if (modJars.isNotEmpty && conflict?.kind == JpmsConflictKind.thirdParty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'mods 里带游戏类或模块声明的 ${modJars.length} 个 jar 已在上面列出，'
                        '优先换回未汉化的原版 jar。',
                        style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                LauncherTabState._openPath(inst.dir);
              },
              child: const Text('打开版本目录'),
            ),
            if (_modsDir.isNotEmpty)
              FilledButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  LauncherTabState._openPath(_modsDir);
                },
                child: const Text('打开 mods 目录'),
              ),
          ],
        );
      },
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
