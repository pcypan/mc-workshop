part of 'modpack_tab.dart';

extension _ModpackSelection on _ModpackTabState {
  /// 识别一个路径（文件或目录）并刷新界面。
  void _detectAndShow(String p) {
    final info = detectModpack(p);
    _refreshUi(() {
      _packPath = p;
      _info = info;
      _unpackDir = null;
      // 换包后「补下完成待汉化」的中间态必须一起作废，否则会残留一个指向
      // 上一个包工作目录的「继续汉化」按钮，点了只会报「没有可复用目录」。
      _fetchDoneAwaitingLocalize = false;
      _completePackPath = null;
      _completePackFromFailure = false;
      _bundleMode = false;
      _repackedPackPath = null;
      _pipelineProgress = null;
      _pipelinePhase = null;
      _pipelineDetail = '';
      _pipelineFailed = false;
      _phaseProgress.clear();
      _pipelinePhase = null;
      _depProgress = null;
      _modProgress = null;
      _status = info.ok
          ? '识别成功：${info.kindLabel} · ${info.modCount} Mods'
          : '识别失败：${info.error}';
    });
    widget.onLog(
      '整合包识别：${info.kindLabel} '
      '${info.name} ${info.mcVersion} ${info.loader} ${info.modCount} mods',
    );
    _refreshResources();
  }

  /// 清空已选整合包及派生的解包 / 汉化 / 重打包 / 安装状态，
  /// 回到「还没选择文件」时的初始页面。安装目录属于玩家偏好，保留不清。
  void _clearPack() {
    _refreshUi(() {
      _packPath = null;
      _info = null;
      _resources = null;
      _unpackDir = null;
      _repackedPackPath = null;
      _status = '';
      _cancelRequested = false;
      _over = false;
      _depProgress = null;
      _depStage = '';
      _modProgress = null;
      _modStage = '';
      _translateModProgress = null;
      _modBatchProgressSeen = false;
      _translateModStage = '';
      _translateManualProgress = null;
      _translateManualStage = '';
      _manualBookCount = 0;
      _manualFtbFiles = 0;
      _manualBqFiles = 0;
      _manualShaders = 0;
      _manualScripts = 0;
      _manualPlugins = 0;
      _manualTextCount = 0;
      _pipelinePhase = null;
      _pipelineDetail = '';
      _pipelineFailed = false;
      _phaseProgress.clear();
      _pipelineRunning = false;
      _pipelineProgress = null;
      _resourceDownloading = '';
      _fetchDoneAwaitingLocalize = false;
      _completePackPath = null;
      _completePackFromFailure = false;
      _bundleMode = false;
      _localManifest = null;
      _incomingManifest = null;
      _incomingZipPath = null;
      _shareDiff = null;
      _sharingBusy = false;
    });
    widget.onLog('已清除所选整合包，回到选择文件前的状态');
  }

  /// 只清「一键汉化」完成态的进度卡 / 产物行 / 成功文案，保留已选整合包、
  /// 解包目录与安装目录（玩家偏好），清完可立即再次汉化。
  void _clearPipelineResult() {
    _refreshUi(() {
      _repackedPackPath = null;
      _status = '';
      _pipelinePhase = null;
      _pipelineDetail = '';
      _pipelineFailed = false;
      _pipelineProgress = null;
      _pipelineRunning = false;
      _phaseProgress.clear();
      _depProgress = null;
      _depStage = '';
      _modProgress = null;
      _modStage = '';
      _translateModProgress = null;
      _modBatchProgressSeen = false;
      _translateModStage = '';
      _translateManualProgress = null;
      _translateManualStage = '';
      _manualBookCount = 0;
      _manualFtbFiles = 0;
      _manualBqFiles = 0;
      _manualShaders = 0;
      _manualScripts = 0;
      _manualPlugins = 0;
      _manualTextCount = 0;
      _fetchDoneAwaitingLocalize = false;
      // 只清界面状态，磁盘上的完整包留给用户自己处置。
      _completePackPath = null;
      _completePackFromFailure = false;
      _bundleMode = false;
    });
    widget.onLog('已清除汉化完成状态的界面显示');
  }

  /// 刷新缺失资源分类。必要依赖检查用最终安装位置 [_depInstallTarget]，
  /// 这样"必要依赖是否已装"的判断与下载/安装阶段的实际目标一致；目标算
  /// 不出来（还没选包/安装根为空）时才退回当前实例目录 [_mcDir]。
  void _refreshResources() {
    final info = _info;
    if (info == null || !info.ok) {
      _resources = null;
      return;
    }
    // CurseForge 清单只有数字 ID，没有文件名。解析过直链的条目已把真实
    // 文件名写进缓存，这里交给分析逻辑，包内自带的 Mod 就不会再报缺失。
    var cfNames = const <String, String>{};
    final dataDir = widget.cfg.dataDir;
    if (info.kind == ModpackKind.curseforge && dataDir.isNotEmpty) {
      try {
        cfNames = CfLinkCache(
          '$dataDir${Platform.pathSeparator}cf_link_cache.json',
        ).knownFileNames();
      } catch (_) {}
    }
    final depTarget = _depInstallTarget;
    _resources = analyzeModpackResources(
      info: info,
      // 选的是「整合包目录」时，它本身就是解包后的内容，直接当本地扫描根；
      // 但不登记成工作目录——汉化会原地改写文件，不能动用户的源目录。
      unpackDir:
          _unpackDir ?? (info.kind == ModpackKind.directory ? info.path : ''),
      gameRoot: depTarget.isNotEmpty ? depTarget : _mcDir,
      archivePath: (_unpackDir == null && _packPath != null) ? _packPath! : '',
      cfFileNames: cfNames,
    );
  }

  /// 可安装的包：优先最近一次重打包产物，其次当前选中的原始整合包文件。
  String? get _installablePackPath {
    final repacked = _repackedPackPath;
    if (repacked != null && File(repacked).existsSync()) return repacked;
    final raw = _packPath;
    if (raw != null && File(raw).existsSync()) return raw;
    return null;
  }

  void _goInstallInLauncher() {
    final path = _installablePackPath;
    if (path == null) {
      widget.onWarn('请先选择整合包文件或完成一键重打包');
      return;
    }
    widget.onInstallInLauncher?.call(path);
  }

  Future<void> _pickPack() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择整合包（.mrpack / .zip）',
      type: FileType.custom,
      allowedExtensions: ['mrpack', 'zip'],
      allowMultiple: false,
    );
    if (result == null || result.files.single.path == null) return;
    _detectAndShow(result.files.single.path!);
  }

  Future<void> _pickDirectory() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择整合包目录',
    );
    if (dir == null) return;
    _detectAndShow(dir);
  }

  Future<void> _pickMcDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择整合包安装目录',
    );
    if (dir == null) return;
    _refreshUi(() {
      _mcDir = dir;
      _mcCtl.text = dir;
    });
    _refreshResources();
  }

  /// 恢复为默认实例目录（当前实例 → 游戏根，可在设置页改游戏目录）。
  void _useDefaultDir() {
    _refreshUi(() {
      _mcDir = _defaultWorkDir();
      _mcCtl.text = _mcDir;
    });
    _refreshResources();
  }

  void _useLauncherDir() {
    final dir = LauncherStore.load(widget.cfg.dataDir).minecraftDir;
    if (dir.isEmpty) {
      widget.onWarn('启动器里还没有设置游戏目录，请先在「游戏启动 → 设置」里选一次');
      return;
    }
    _refreshUi(() {
      _mcDir = dir;
      _mcCtl.text = dir;
    });
    _refreshResources();
  }

  /// 整合包「最终安装位置」——与安装链路 `installSelfContainedModpack` 的口径
  /// **完全一致**：`<整合包安装根>/<清洗后的包名>`。
  ///
  /// 「必要依赖」必须装到这里而不是「当前实例目录」[_mcDir]：否则汉化阶段把
  /// 原版 + 加载器下到当前实例，真正安装时又按新实例目录重下一遍（实测白下
}
