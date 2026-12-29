// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherGamePack on LauncherTabState {
  /// 游戏目录体检：统计各子目录占用，并列出可安全清理的垃圾。
  /// 只清「可再生成 / 历史排障」内容，不碰存档、模组、配置。
  Future<void> _auditGameDir() async {
    final root = _store.minecraftDir.trim();
    if (root.isEmpty || !Directory(root).existsSync()) {
      widget.onWarn('当前游戏目录不存在：$root');
      return;
    }
    widget.onLog('正在统计磁盘占用（大目录需要几秒）…');
    GameDirAudit audit;
    List<CleanupItem> targets;
    try {
      audit = await auditGameDirInIsolate(root);
      targets = findCleanupTargets(root);
    } catch (e) {
      widget.onWarn('统计磁盘占用失败：$e');
      return;
    }
    if (!mounted) return;
    final c = McColors.of(context);
    final canFree = targets.fold<int>(0, (s, t) => s + t.bytes);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.cleaning_services_outlined, size: 19),
            SizedBox(width: 8),
            Text('游戏目录体检', style: TextStyle(fontSize: 15)),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                root,
                style: TextStyle(fontSize: 10.5, color: c.muted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 10),
              Text(
                '合计 ${formatBytes(audit.totalBytes)} · ${audit.totalFiles} 个文件',
                style: TextStyle(fontSize: 12, color: c.text),
              ),
              const SizedBox(height: 8),
              for (final u in audit.usages)
                if (u.exists)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 76,
                          child: Text(
                            u.label,
                            style: TextStyle(fontSize: 11.5, color: c.text2),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            '${u.files} 个文件',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                        ),
                        Text(
                          formatBytes(u.bytes),
                          style: TextStyle(fontSize: 11, color: c.text),
                        ),
                      ],
                    ),
                  ),
              const SizedBox(height: 10),
              Divider(height: 1, color: c.line2),
              const SizedBox(height: 8),
              if (targets.isEmpty)
                Text(
                  '没有可清理的垃圾文件',
                  style: TextStyle(fontSize: 11.5, color: c.grass),
                )
              else ...[
                Text(
                  '可清理 ${targets.length} 项，释放约 ${formatBytes(canFree)}',
                  style: TextStyle(fontSize: 11.5, color: c.gold),
                ),
                const SizedBox(height: 4),
                for (final t in targets.take(6))
                  Text(
                    '· ${t.label}（${formatBytes(t.bytes)}）— ${t.reason}',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (targets.length > 6)
                  Text(
                    '· …另有 ${targets.length - 6} 项',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('关闭'),
          ),
          if (targets.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('清理'),
            ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final blocked = <String>[];
    final freed = cleanItems(targets, blockedOut: blocked);
    final done = targets.length - blocked.length;
    widget.onLog(
      '已清理 $done/${targets.length} 项，释放 ${formatBytes(freed)}'
      '${blocked.isNotEmpty ? '；${blocked.length} 项被系统拦截未删' : ''}',
    );
    if (blocked.isNotEmpty) {
      widget.onWarn(
        '有 ${blocked.length} 项删不掉：删除请求被系统静默拦截，'
        '通常是安全软件的文档保护所致。已改名隔离（.deleted- 前缀），'
        '关闭防护或重启后可手动清理。',
      );
    }
  }

  /// PCL 同款「改版本名」: 只改列表显示名，不动 `versions/<id>` 目录，
  /// 避免把启动定位用的 id 改坏。
  Future<void> _renameGame(GameScanEntry e) async {
    final ctl = TextEditingController(text: versionFolderName(e));
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('修改显示名', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctl,
                autofocus: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '显示名',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '只改版本列表里的名字，启动仍使用原来的版本 id，不会影响存档。',
                style: TextStyle(fontSize: 11, height: 1.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    setState(() {
      final i = _store.gameLibrary.indexWhere((x) => x.key == e.key);
      if (i >= 0) _store.gameLibrary[i] = e.copyWith(displayFolder: name);
    });
    _store.save();
    widget.onLog('版本显示名已改为：$name');
  }

  /// 打包对话框里的包类型单选行（自绘，避开 RadioListTile 的 groupValue 弃用）。
  Widget _packModeTile({
    required bool selected,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final c = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? c.primary : c.outlineVariant,
            width: selected ? 1.4 : 1,
          ),
          color: selected ? c.primary.withValues(alpha: 0.06) : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 17,
              color: selected ? c.primary : c.outline,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF888888),
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 把一个游戏实例打包成整合包，支持两种形态：
  ///
  /// - **标准 mrpack**：只含 mods / 配置 / 资源，游戏本体由启动器按索引下载；
  /// - **完整包**：连 libraries / versions / assets 一起压缩，解压即玩。
  ///
  /// 资源目录按实例真实落点解析：版本目录下有对应子目录就用版本目录
  /// （版本隔离），否则回退 `.minecraft` 根目录。打包不改动原文件。
  Future<void> _packGameInstance(GameScanEntry e) async {
    final mcDir = e.root;
    if (mcDir.isEmpty || !Directory(mcDir).existsSync()) {
      widget.onWarn('游戏目录不存在：$mcDir');
      return;
    }
    final verDir = versionDirOf(e);
    if (!Directory(verDir).existsSync()) {
      widget.onWarn('版本目录已不存在：$verDir');
      return;
    }

    // 必须与「扫描模组 / 游戏实际加载」同一口径：只有版本目录下的子目录真实
    // 存在才算隔离。resourceDirForId 是「下载新资源」口径（版本目录在就隔离），
    // 用在打包上会误指向自包含整合包的空 versions/<id>/mods。
    final modsDir = resourceDirForPacking(mcDir, e.id, 'mods');
    final configDir = resourceDirForPacking(mcDir, e.id, 'config');
    final rpDir = resourceDirForPacking(mcDir, e.id, 'resourcepacks');
    final spDir = resourceDirForPacking(mcDir, e.id, 'shaderpacks');
    final savesDir = resourceDirForPacking(mcDir, e.id, 'saves');
    // 整合包数据目录（KubeJS 脚本 / Forge 默认配置 / 自定义 NPC / 枪械数据…）。
    // 这些是整合包的组成部分，不该因为用户没勾某个开关就丢掉——勾选框只管
    // 「可选内容」，而它们属于「包能不能用」。
    final extraDirs = <String, String>{};
    for (final sub in kInstancePackAutoDirs) {
      final p = resourceDirForPacking(mcDir, e.id, sub);
      if (p.isEmpty) continue;
      if (!Directory(p).existsSync()) continue;
      extraDirs[sub] = p;
    }
    final modCount = Directory(modsDir).existsSync()
        ? Directory(modsDir)
              .listSync(recursive: true)
              .whereType<File>()
              .where(
                (f) =>
                    f.path.toLowerCase().endsWith('.jar') ||
                    f.path.toLowerCase().endsWith('.jar.disabled'),
              )
              .length
        : 0;
    if (modCount == 0) {
      final sep = Platform.pathSeparator;
      final versionMods = '${versionDirOf(e)}${sep}mods';
      final globalMods = '$mcDir${sep}mods';
      widget.onWarn(
        '该实例没有可打包的 Mod。已检查：\n'
        '  版本隔离目录：$versionMods\n'
        '  游戏根目录  ：$globalMods\n'
        '若 Mod 装在其他位置，请先把 .jar 放进上述任一目录再打包。',
      );
      return;
    }

    // 包类型：标准 mrpack（分享用，体积小）/ 完整包（解压即玩，含游戏本体）。
    if (!mounted) return;
    var isFullPack = false;
    var includeConfig = true;
    var includeRp = false;
    var includeSp = false;
    var includeSaves = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('打包成整合包', style: TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 470,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '实例：${versionFolderName(e)}\n'
                    'Mod：$modCount 个 · 来源：$modsDir',
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '包类型',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  _packModeTile(
                    selected: !isFullPack,
                    title: '标准整合包（.mrpack，推荐分享）',
                    subtitle: '只含 Mod / 配置 / 资源，游戏本体由启动器按索引下载；体积几十 MB',
                    onTap: () => setDlg(() => isFullPack = false),
                  ),
                  _packModeTile(
                    selected: isFullPack,
                    title: '完整包（解压即玩，含游戏本体）',
                    subtitle:
                        '含 libraries / versions / assets，解压后指向即可玩；1~2 GB，耗时较久',
                    onTap: () => setDlg(() => isFullPack = true),
                  ),
                  const Divider(height: 20),
                  if (!isFullPack) ...[
                    const Text('一并包含：', style: TextStyle(fontSize: 12.5)),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: includeConfig,
                      onChanged: (v) =>
                          setDlg(() => includeConfig = v ?? false),
                      title: const Text(
                        '配置（config）',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: includeRp,
                      onChanged: (v) => setDlg(() => includeRp = v ?? false),
                      title: const Text(
                        '资源包（resourcepacks）',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: includeSp,
                      onChanged: (v) => setDlg(() => includeSp = v ?? false),
                      title: const Text(
                        '光影（shaderpacks）',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: includeSaves,
                    onChanged: (v) => setDlg(() => includeSaves = v ?? false),
                    title: const Text(
                      '存档（saves，含个人隐私，谨慎分享）',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isFullPack
                        ? '完整包会自动排除日志、崩溃报告、截图、账号凭据与启动器私有配置。'
                        : '产物为标准 mrpack，可被本工具 / HMCL / PCL 等启动器直接安装。\n'
                              '自动携带整合包数据：'
                              '${extraDirs.keys.isEmpty ? '（本实例无）' : extraDirs.keys.join(' / ')}。',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF888888),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('下一步'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;

    final safeName = versionFolderName(e)
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final out = await FilePicker.platform.saveFile(
      dialogTitle: isFullPack ? '保存完整包（解压即玩）' : '保存整合包',
      fileName: isFullPack ? '$safeName-完整包.zip' : '$safeName.mrpack',
      type: FileType.custom,
      allowedExtensions: isFullPack ? const ['zip'] : const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty || !mounted) return;

    // 进度弹窗：用 ValueNotifier 驱动，进度回调只更新数值。
    final progress = ValueNotifier<String>('准备打包…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('正在打包整合包', style: TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 320,
            child: ValueListenableBuilder<String>(
              valueListenable: progress,
              builder: (_, text, _) =>
                  Text(text, style: const TextStyle(fontSize: 12.5)),
            ),
          ),
        ),
      ),
    );

    // 标准包要把加载器具体版本写进索引：写 '*' 时安装器无法定位版本，
    // 本工具会直接抛「整合包需要 Minecraft *」，别的启动器也会装成空壳。
    var loaderVersion = '';
    if (!isFullPack) {
      progress.value = '正在识别加载器版本…';
      try {
        final insts = await scanInstancesInIsolate(
          mcDir,
          isolation: _store.versionIsolation,
        );
        for (final i in insts) {
          if (i.id == e.id) {
            loaderVersion = i.loaderVersion;
            break;
          }
        }
      } catch (_) {}
    }

    final res = isFullPack
        ? await exportFullInstancePack(
            instanceRoot: mcDir,
            outputPath: out,
            name: versionFolderName(e),
            includeSaves: includeSaves,
            readmeText:
                'MC 汉化启动器 · 完整整合包（解压即玩）\n'
                '================================\n'
                '实例：${versionFolderName(e)}\n'
                'Minecraft ${e.mcVersion} · ${e.loader}\n\n'
                '使用方法：\n'
                '1. 把整个压缩包解压到任意目录（路径建议不含特殊符号）。\n'
                '2. 用 PCL / HMCL / MC 汉化启动器，把「游戏目录」指向解压出来的文件夹。\n'
                '3. 直接启动即可，Mod 与配置都已就位。\n\n'
                '说明：已自动排除日志、崩溃报告、截图、账号凭据与启动器私有配置。\n'
                '${includeSaves ? '已包含存档（saves）。' : '未包含存档（saves）。'}',
            progressCb: (done, total, phase) {
              progress.value = '$phase（$done / $total）';
            },
          )
        : await exportGameInstancePack(
            modsDir: modsDir,
            outputPath: out,
            name: versionFolderName(e),
            packVersion: '1.0.0',
            mcVersion: e.mcVersion,
            loader: e.loader,
            loaderVersion: loaderVersion,
            configDir: configDir,
            resourcePacksDir: rpDir,
            shaderPacksDir: spDir,
            savesDir: savesDir,
            extraDirs: extraDirs,
            options: InstancePackOptions(
              includeConfig: includeConfig,
              includeResourcePacks: includeRp,
              includeShaderPacks: includeSp,
              includeSaves: includeSaves,
            ),
            progressCb: (done, total, phase) {
              progress.value = '$phase（$done / $total）';
            },
          );
    progress.dispose();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.pop(context);
    }
    if (!mounted) return;
    if (res.ok) {
      widget.onLog('整合包已导出：$out（${res.message}）');
      LauncherTabState._openPath(File(out).parent.path);
    } else {
      widget.onWarn(res.message);
    }
  }
}
