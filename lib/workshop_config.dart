part of 'workshop_tab.dart';

extension _WorkshopConfig on WorkshopTabState {
  String get _backendHint => switch (_backend) {
    BackendKind.freeOnline =>
      '免费在线后端：无需 API Key，开箱即用。默认匿名额度 5,000 字符/天；'
          '在设置页填任意邮箱并保存可提升到 50,000/天（10 倍），邮箱只用于提额、不发送邮件。'
          '受免费额度限制，翻译失败时保留英文原文。',
    BackendKind.ollama => '本地 Ollama：请在设置页配置服务地址与模型，无需 API Key。',
    BackendKind.baidu => '百度翻译：请在设置页填写 AppID 与密钥。',
    BackendKind.deepl => 'DeepL：请在设置页填写 Auth Key。',
    BackendKind.openai => '',
  };

  String _presetFrom(String base, String model) =>
      presetIdFromUrlAndModel(base, model);

  void _applyPreset(String value) {
    _refreshUi(() {
      _preset = value;
      // 切供应商后回到「选清单」态，新预设的默认模型确定可用。
      _customModel = false;
    });
    final preset = presetById(value);
    if (preset == null) {
      // custom：保留用户手填，但模型要切成手填态才好编辑。
      _refreshUi(() => _customModel = true);
      return;
    }
    _baseCtl.text = preset.baseUrl;
    _modelCtl.text = preset.model;
    if (preset.note.isNotEmpty) widget.onWarn('${preset.label}：${preset.note}');
  }

  /// 模型选择：预设供应商给下拉清单，选「自定义」才出文本框手填。
  Widget _buildModelPicker(McColors c, bool enabled) {
    final preset = presetById(_preset);
    final cur = _modelCtl.text.trim();

    if (preset == null || preset.models.isEmpty) {
      return TextField(
        key: const Key('workshop_model_custom'),
        controller: _modelCtl,
        enabled: enabled,
        decoration: const InputDecoration(
          isDense: true,
          labelText: '模型',
          hintText: '自行填写该接口支持的型号',
          border: OutlineInputBorder(),
        ),
      );
    }

    // 当前型号不在清单里时插到最前，避免 initialValue 不在 items 里的断言。
    final choices = modelChoicesFor(_preset, cur);
    final safeSelected = _customModel
        ? WorkshopTabState._kCustomModel
        : (choices.models.contains(cur) ? cur : choices.models.first);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const Key('workshop_model_choice'),
          isExpanded: true,
          initialValue: safeSelected,
          decoration: const InputDecoration(
            isDense: true,
            labelText: '模型',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem(
              value: WorkshopTabState._kCustomModel,
              child: Text('自定义（手填）'),
            ),
            for (final m in choices.models)
              DropdownMenuItem(value: m, child: Text(m)),
          ],
          onChanged: !enabled
              ? null
              : (v) {
                  if (v == null) return;
                  _refreshUi(() {
                    if (v == WorkshopTabState._kCustomModel) {
                      _customModel = true;
                    } else {
                      _customModel = false;
                      _modelCtl.text = v;
                    }
                  });
                },
        ),
        if (_customModel) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('workshop_model_custom'),
            controller: _modelCtl,
            enabled: enabled,
            decoration: const InputDecoration(
              isDense: true,
              labelText: '模型名称',
              hintText: '该供应商支持的任意型号',
              border: OutlineInputBorder(),
            ),
          ),
        ] else if (choices.includesCustom) ...[
          const SizedBox(height: 4),
          Text(
            '当前型号不在预设清单内，已作为选项保留。',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      ],
    );
  }

  void _persist() {
    final cfg = widget.cfg;
    cfg.workshopInputDir = _dirCtl.text.trim();
    cfg.workshopOutputDir = _outCtl.text.trim();
    cfg.workshopMcVersion = _versionCtl.text.trim().isEmpty
        ? '1.20.4'
        : _versionCtl.text.trim();
    cfg.workshopInstanceDir = _instanceCtl.text.trim();
    cfg.workshopTranslateMode = workshopTranslateModeName(_mode);
    cfg.backend = _backend;
    // 只有 OpenAI 兼容接口才需要这三个字段；免费/其他后端不覆盖用户设置。
    if (_backend == BackendKind.openai) {
      cfg.engine.baseUrl = _baseCtl.text.trim().isEmpty
          ? 'https://api.deepseek.com/v1'
          : _baseCtl.text.trim();
      cfg.engine.apiKey = _keyCtl.text.trim();
      cfg.engine.model = _modelCtl.text.trim().isEmpty
          ? 'deepseek-chat'
          : _modelCtl.text.trim();
    }
    // 高级：双模型 / 质量增强开关。Key 只有一把，老的 extra/verify/image 槽位不再写值。
    cfg.verifyModel = _verifyModelCtl.text.trim();
    cfg.verifyBaseUrl = _verifyBaseCtl.text.trim();
    cfg.useDualVerification = _useDualVerify;
    cfg.useTranslationMemory = _useTm;
    cfg.useContextPrompt = _useContextPrompt;
    // 先严格写凭据库，成功才把 config.json 写成占位符；失败保留原配置并告警。
    unawaited(_persistSecurely(cfg));
  }

  Future<void> _persistSecurely(AppConfig cfg) async {
    bool ok;
    try {
      ok = await saveApiKeys(cfg);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      widget.onWarn('API Key 未能写入系统凭据库，本次密钥未保存。请检查凭据服务后重试，勿关闭程序。');
      return; // 不写 config.json：避免占位符覆盖后 Key 两头丢
    }
    cfg.saveConfig();
  }

  /// 把当前扫描/翻译进度写成会话快照，崩溃后可恢复。
  ///
  /// 条目和中间译文是引用快照；后台序列化只读取，不在后台写回 State。
  /// 连续多次触发时，后一次会等待前一次落盘完成，避免临时文件互相覆盖。
  void _saveSession({bool completed = false}) {
    if (_entries.isEmpty) return;
    final data = WorkshopSessionData.snapshot(
      _entries,
      inputDir: _dirCtl.text.trim(),
      outputPath: _outCtl.text.trim(),
      mcVersion: _versionCtl.text.trim(),
      instanceDir: _instanceCtl.text.trim(),
      backendName: backendKindName(_backend),
      modeName: workshopTranslateModeName(_mode),
      savedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
      completed: completed,
    );
    final dataDir = widget.cfg.dataDir;
    final previous = _backgroundPersistence ?? Future<void>.value();
    _backgroundPersistence = previous.then((_) async {
      try {
        await Isolate.run(() => saveWorkshopSession(dataDir, data));
        if (completed && mounted) {
          _refreshUi(() => _resumable = null);
        }
      } catch (e) {
        if (mounted) widget.onLog('翻译进度快照保存失败：$e');
      }
    });
  }

  /// 恢复上次未完成的翻译会话：重建条目与配置快照。
  Future<void> _resumeSession() async {
    final data = await loadWorkshopSessionAsync(widget.cfg.dataDir);
    if (data == null) {
      widget.onWarn('会话快照已损坏或版本不匹配，无法恢复。');
      if (mounted) _refreshUi(() => _resumable = null);
      return;
    }
    if (!mounted) return;
    _refreshUi(() {
      _entries
        ..clear()
        ..addAll(data.entries);
      if (data.inputDir.isNotEmpty) _dirCtl.text = data.inputDir;
      if (data.outputPath.isNotEmpty) _outCtl.text = data.outputPath;
      if (data.mcVersion.isNotEmpty) _versionCtl.text = data.mcVersion;
      if (data.instanceDir.isNotEmpty) _instanceCtl.text = data.instanceDir;
      _backend = backendKindFromName(data.backendName);
      _mode = workshopTranslateModeFromName(data.modeName);
      _preset = _presetFrom(_baseCtl.text, _modelCtl.text);
      _resumable = null;
      _filter = 'all';
      _translationDirty = data.entries.any((e) => e.doneKeys > 0);
    });
    widget.onLog(
      '已恢复翻译会话：${data.entries.length} 个 Mod，'
      '${data.info.translatedKeys} 条译文，${data.info.failedKeys} 条失败。',
    );
  }

  /// 切换条目筛选并持久化（只影响展示）。
  void _setFilter(String value) {
    if (_filter == value) return;
    _refreshUi(() => _filter = value);
    widget.cfg.workshopFilter = value;
    widget.cfg.saveConfig();
  }

  void _dismissResume() {
    clearWorkshopSession(widget.cfg.dataDir);
    _refreshUi(() => _resumable = null);
  }

  /// 用资源管理器打开一键产出的资源包所在目录（就地结果卡用）。
  void _openOneClickOutput() {
    final path = _oneClickResult?.packPath;
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      final dir = file.existsSync() ? file.parent.path : path;
      Process.start('explorer', [dir]);
    } catch (_) {}
  }

  Future<void> _pickInputDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 .minecraft 或 mods 文件夹',
    );
    if (dir == null || !mounted) return;
    _loadInputDir(dir);
  }

  /// 拖入目录/文件到扫描目录框：目录直接用，文件取其所在目录。
  /// 与 modpack_tab 的「整合包文件」语义不同——这里要的是可扫描的 mod 集合，
  /// 所以拖单个 jar 时取其父目录（mods），符合工坊「整包扫描」的定位。
  void _handleDirDrop(List<String> paths) {
    if (paths.isEmpty || !mounted) return;
    var dir = paths.first;
    if (!Directory(dir).existsSync()) {
      final parent = _parentOf(dir);
      if (parent != null) dir = parent;
    }
    if (!Directory(dir).existsSync()) {
      widget.onWarn('拖入的不是可扫描的目录：$dir');
      return;
    }
    _loadInputDir(dir, log: '汉化工坊已载入拖入目录：$dir');
  }

  String? _parentOf(String path) {
    final sep = Platform.pathSeparator;
    final i = path.lastIndexOf(sep);
    if (i <= 0) return null;
    return path.substring(0, i);
  }
}
