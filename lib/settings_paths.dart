part of 'settings_tab.dart';

extension _SettingsPaths on _SettingsTabState {
  /// 一条路径配置：输入框 + 浏览 + 恢复默认。
  /// [defaultValue] 是恢复按钮要填回的内置默认路径（可为空串）。
  Future<void> _openFolder(String path) async {
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      if (Platform.isWindows) {
        await Process.run('explorer', [path]);
      } else {
        await Process.run('open', [path]);
      }
    } catch (e) {
      widget.onLog('打开目录失败：$e');
    }
  }

  /// 路径行（效果图 31）：左侧标题+说明，中间路径框，右侧「更改 / 打开 / 恢复默认」。
  Widget _pathRowV2({
    required String label,
    required String subtitle,
    TextEditingController? ctl,
    String readOnlyPath = '',
    String defaultValue = '',
    void Function(String value)? apply,
    String? pickerTitle,
  }) {
    final c = McColors.of(context);
    final editable = ctl != null && apply != null;
    final display = editable ? ctl.text : readOnlyPath;
    final canReset = editable && display != defaultValue;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 188,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 10, color: c.muted, height: 1.25),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2),
              ),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, size: 15, color: c.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: editable
                        ? TextField(
                            controller: ctl,
                            onChanged: (v) {
                              apply(v);
                              _schedulePersist();
                            },
                            decoration: const InputDecoration(
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              isDense: true,
                              contentPadding: EdgeInsets.zero,
                            ),
                            style: TextStyle(fontSize: 11.5, color: c.text),
                          )
                        : Text(
                            display,
                            style: TextStyle(fontSize: 11.5, color: c.text2),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 34,
            child: TextButton(
              onPressed: editable
                  ? () async {
                      final dir = await FilePicker.platform.getDirectoryPath(
                        dialogTitle: pickerTitle ?? '选择$label',
                      );
                      if (dir == null || !mounted) return;
                      ctl.text = dir;
                      apply(dir);
                      _persist();
                    }
                  : null,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('更改', style: TextStyle(fontSize: 11)),
            ),
          ),
          SizedBox(
            width: 34,
            child: TextButton(
              onPressed: () => _openFolder(display),
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('打开', style: TextStyle(fontSize: 11)),
            ),
          ),
          SizedBox(
            width: 52,
            child: TextButton(
              onPressed: canReset
                  ? () {
                      ctl.text = defaultValue;
                      apply(defaultValue);
                      _persist();
                    }
                  : null,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 30),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('恢复默认', style: TextStyle(fontSize: 11)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pathGroupTitle(McColors c, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: c.muted,
        ),
      ),
    );
  }

  /// 路径与存储（效果图 31）：按「应用数据 / 游戏与下载 / 运行创作导出」三组。
  Widget _downloadPathsBlock() {
    final c = McColors.of(context);
    final cfg = widget.cfg;
    final sep = Platform.pathSeparator;
    final gameRootDefault = _defaultGameRoot();
    final gameRoot = cfg.gameCenterRoot(gameRootDefault);
    final installDir = AppConfig.appInstallDir();
    final gcSuspect = AppConfig.gameCenterDirSuspect(cfg.gameCenterDownloadDir);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _pathGroupTitle(c, '应用数据'),
        _pathRowV2(
          label: '应用数据目录',
          subtitle: '配置、词库、日志、皮肤缓存',
          readOnlyPath: cfg.dataDir,
        ),
        _pathGroupTitle(c, '游戏与下载'),
        _pathRowV2(
          label: '默认游戏根目录',
          subtitle: '扫描和查找游戏版本',
          ctl: _gameCenterDirCtl,
          defaultValue: gameRootDefault,
          apply: (v) =>
              cfg.gameCenterDownloadDir = _storeOrEmpty(v, _defaultGameRoot()),
        ),
        if (gcSuspect != null)
          Container(
            margin: const EdgeInsets.fromLTRB(198, 0, 0, 6),
            padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
            decoration: BoxDecoration(
              color: c.gold.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.gold.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '这一项按设计应指向游戏根（.minecraft），当前值可能不是。'
                  '若下载落空，多半是这里填错了。',
                  style: TextStyle(fontSize: 11, color: c.gold),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: () {
                        _refreshUi(() {
                          _gameCenterDirCtl.text = gcSuspect;
                          cfg.gameCenterDownloadDir = gcSuspect;
                        });
                        _persist();
                      },
                      child: Text(
                        '改为 $gcSuspect',
                        style: const TextStyle(fontSize: 10.5),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        _refreshUi(() {
                          _gameCenterDirCtl.text = '';
                          cfg.gameCenterDownloadDir = '';
                        });
                        _persist();
                      },
                      child: const Text(
                        '清空跟随默认',
                        style: TextStyle(fontSize: 10.5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        _pathRowV2(
          label: '原版游戏安装目录',
          subtitle: '原版与加载器版本保存在其下 versions',
          readOnlyPath: '$gameRoot${sep}versions',
        ),
        _pathRowV2(
          label: '资源下载目录',
          subtitle: 'Mod、资源包、光影和数据包',
          ctl: _resourceDirCtl,
          defaultValue: AppConfig.resourceDownloadDefault(),
          apply: (v) => cfg.resourceDownloadDir = _storeOrEmpty(
            v,
            AppConfig.resourceDownloadDefault(),
          ),
        ),
        _pathRowV2(
          label: '整合包下载目录',
          subtitle: '下载的 .mrpack 与整合包 zip',
          ctl: _modpackDownloadDirCtl,
          defaultValue: AppConfig.modpackDownloadDefault(),
          apply: (v) => cfg.modpackDownloadDir = _storeOrEmpty(
            v,
            AppConfig.modpackDownloadDefault(),
          ),
        ),
        _pathRowV2(
          label: '整合包安装目录',
          subtitle: '安装后的整合包实例',
          ctl: _modpackInstallDirCtl,
          defaultValue: AppConfig.modpackInstallDefault(),
          apply: (v) => cfg.modpackInstallDir = _storeOrEmpty(
            v,
            AppConfig.modpackInstallDefault(),
          ),
        ),
        _pathGroupTitle(c, '运行、创作与导出'),
        _pathRowV2(
          label: 'Java 运行时目录',
          subtitle: '自动下载的 JDK / JRE 保存在这里',
          readOnlyPath: '$installDir${sep}java',
        ),
        _pathRowV2(
          label: '皮肤库目录',
          subtitle: '导入、下载与生成的本地皮肤',
          readOnlyPath: '${cfg.dataDir}${sep}skins',
        ),
        _pathRowV2(
          label: '备份与导出默认目录',
          subtitle: '实例备份、配置备份和打包产物',
          readOnlyPath: '${cfg.dataDir}${sep}backups',
        ),
        _pathRowV2(
          label: '汉化资源包默认导出',
          subtitle: '新建汉化任务时预填的保存位置',
          readOnlyPath: '$installDir${sep}exports${sep}resourcepacks',
        ),
      ],
    );
  }

  ({int total, int bytes}) _snapshotUsage() {
    final dir = Directory(widget.cfg.dataDir);
    if (!dir.existsSync()) return (total: 0, bytes: 0);
    var total = 0;
    var bytes = 0;
    try {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        final matched = kSnapshotRules.any(
          (r) => RegExp(r.pattern).hasMatch(name),
        );
        if (!matched && !isPinnedBackup(name)) continue;
        total++;
        try {
          bytes += e.lengthSync();
        } catch (_) {}
      }
    } catch (_) {}
    return (total: total, bytes: bytes);
  }
}
