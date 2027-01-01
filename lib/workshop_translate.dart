part of 'workshop_tab.dart';

extension _WorkshopTranslate on WorkshopTabState {
  Future<void> _scan() async {
    if (_running) return;
    final dir = _dirCtl.text.trim();
    if (dir.isEmpty || !Directory(dir).existsSync()) {
      widget.onWarn('请先选择存在的项目目录（.minecraft / mods / 整合包目录）。');
      return;
    }
    // 手工输入目录后点扫描时，如果实例目录还是旧的外部路径（如旧版 PCL2），
    // 同步成本地启动器/当前版本对应的目录。
    final derivedInstance = _deriveInstanceDir(dir);
    final localRoot = LauncherStore.load(widget.cfg.dataDir).minecraftDir
        .trim();
    final currentInstance = _instanceCtl.text.trim();
    if (derivedInstance != null &&
        (currentInstance.isEmpty ||
            (localRoot.isNotEmpty &&
                !_isSameOrChildPath(currentInstance, localRoot)))) {
      _instanceCtl.text = derivedInstance;
    }
    _persist();
    _refreshUi(() {
      _running = true;
      _phase = '正在扫描语言文件…';
      _entries.clear();
    });
    try {
      // 先把「正在扫描」这一帧画出来，再取生效词库（启动时已在后台预热，
      // 缓存未命中也会走后台 isolate 合并，不在主线程卡顿）。
      await Future<void>.delayed(Duration.zero);
      final glossary = await widget.cfg.effectiveGlossaryAsync();
      var lastPhaseMs = 0;
      final result = await scanWorkshopDirectory(
        dir,
        glossary: glossary,
        useFuzzy: widget.cfg.useFuzzy,
        termTypes: widget.cfg.fuzzyTermTypes,
        progressCb: (done, total) {
          if (!mounted) return;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (done != total && now - lastPhaseMs < 120) return;
          lastPhaseMs = now;
          _refreshUi(() => _phase = '正在扫描语言文件 $done / $total…');
        },
      );
      if (!mounted) return;
      _refreshUi(() {
        _entries
          ..clear()
          ..addAll(result.entries);
        _phase = '';
      });
      final jarCount = result.entries
          .where((e) => e.prep != null)
          .map((e) => e.path)
          .toSet()
          .length;
      widget.onLog(
        '汉化工坊扫描完成：$jarCount 个 Mod（${result.entries.length} 个语言目标），'
        '跳过汉化包 ${result.skippedLocalized} 个 / 禁用 ${result.skippedDisabled} 个。',
      );
      if (result.truncated) {
        widget.onWarn('目录条目超过扫描上限，结果可能不完整，请缩小目录范围。');
      }
      for (final w in result.warnings) {
        widget.onWarn('扫描提示：$w');
      }
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _phase = '');
      widget.onWarn('扫描失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _running = false);
    }
  }

  bool _ensureApiReady() {
    final cfg = widget.cfg;
    switch (_backend) {
      case BackendKind.freeOnline:
        // 免费在线后端开箱即用，无需 Key；连通性失败时引擎会保留英文原文。
        return true;
      case BackendKind.openai:
        if (_keyCtl.text.trim().isEmpty) {
          widget.onWarn('请填写 API Key。密钥只存在本机，但会随翻译请求发送给上面填写的接口。');
          return false;
        }
        if (_baseCtl.text.trim().isEmpty || _modelCtl.text.trim().isEmpty) {
          widget.onWarn('请填写接口地址和模型名。');
          return false;
        }
        if (_useDualVerify && _verifyModelCtl.text.trim().isEmpty) {
          widget.onWarn('已开启双模型交叉验证，请填写复核模型名，或关闭该选项。');
          return false;
        }
        return true;
      case BackendKind.ollama:
        if (cfg.engine.ollamaHost.trim().isEmpty) {
          widget.onWarn('请先在设置页填写 Ollama 服务地址。');
          return false;
        }
        return true;
      case BackendKind.baidu:
        if (cfg.engine.baiduAppid.trim().isEmpty ||
            cfg.engine.baiduSecret.trim().isEmpty) {
          widget.onWarn('请先在设置页填写百度翻译的 AppID 与密钥。');
          return false;
        }
        return true;
      case BackendKind.deepl:
        if (cfg.engine.deeplKey.trim().isEmpty) {
          widget.onWarn('请先在设置页填写 DeepL Auth Key。');
          return false;
        }
        return true;
    }
  }

  Future<void> _translate() => _translateWithMode(_mode);

  /// 仅重试上次翻译失败的键：复用翻译流程，但强制以 retryFailed 模式运行。
  /// 没有失败键时给出提示，不浪费请求。
  Future<void> _retryFailed() async {
    final hasFailed = _entries.any((e) => e.failedKeys.isNotEmpty);
    if (!hasFailed) {
      widget.onWarn('没有可重试的失败项。翻译失败（空译文 / 占位符丢失 / 网络异常）的键会列在这里。');
      return;
    }
    await _translateWithMode(WorkshopTranslateMode.retryFailed);
  }

  Future<void> _translateWithMode(WorkshopTranslateMode mode) async {
    if (_running) return;
    if (!_ensureApiReady()) return;
    final selected = _entries.where((e) => e.selected).toList();
    if (selected.isEmpty) {
      widget.onWarn('请先扫描并勾选至少一个 Mod。');
      return;
    }
    _persist();
    // 翻译前先落一份完整扫描快照，中途崩溃也能恢复到「已扫描未翻译」状态。
    _saveSession();
    _lastCheckpointMs = DateTime.now().millisecondsSinceEpoch;
    _refreshUi(() {
      _running = true;
      _phase = '正在翻译 0 / 0…';
    });
    try {
      final cfg = widget.cfg;
      final engineConfig = cfg.engine;
      final engine = buildEngine(_backend, engineConfig);
      final cache = await TranslateCache.loadAsync(cfg.cachePath);
      // force 模式必须绕过缓存，否则会命中旧译文，强制重译失效。
      final force = mode == WorkshopTranslateMode.force;
      // 上下文提示词增强：注入术语表 + 同批词条，提升术语一致性。
      final glossary = await cfg.effectiveGlossaryAsync();
      String Function(String, List<String>)? promptBuilder;
      if (cfg.useContextPrompt && glossary.isNotEmpty) {
        promptBuilder = (base, batchKeys) =>
            buildContextPrompt(base, glossary: glossary, batchKeys: batchKeys);
      }
      VerifyBackend coreBackend = engineToBackend(
        engine,
        engineConfig,
        cache: cache,
        useCache: cfg.useCache && !force,
        progressCb: _reportProgress,
        apiKeys: cfg.apiKeys,
        verifyModel: cfg.verifyModel,
        verifyApiKey: cfg.effectiveVerifyApiKey,
        verifyBaseUrl: cfg.verifyBaseUrl,
        promptBuilder: promptBuilder,
      );

      // 双模型交叉验证：次模型复核主译文，成本翻倍但更准。
      if (cfg.useDualVerification &&
          cfg.verifyModel.trim().isNotEmpty &&
          _backend == BackendKind.openai) {
        final verifyCfg = EngineConfig()
          ..apiKey = cfg.effectiveVerifyApiKey
          ..baseUrl = cfg.verifyBaseUrl.trim().isEmpty
              ? cfg.engine.baseUrl
              : cfg.verifyBaseUrl.trim()
          ..model = cfg.verifyModel.trim()
          ..temperature = cfg.engine.temperature
          ..systemPrompt = cfg.engine.systemPrompt
          ..maxWorkers = cfg.engine.maxWorkers
          ..timeoutSeconds = cfg.engine.timeoutSeconds;
        final verifyEngine = buildEngine(BackendKind.openai, verifyCfg);
        // 次引擎不挂缓存、不重复计入进度，纯复核。
        final secondary = engineToBackend(
          verifyEngine,
          verifyCfg,
          cache: null,
          useCache: false,
          promptBuilder: promptBuilder,
        );
        coreBackend = withDualVerification(coreBackend, secondary);
      }

      // 翻译记忆包装在最外层：命中的键不再发请求，未命中翻译后回填。
      final backend = cfg.useTranslationMemory
          ? withTranslationMemory(
              coreBackend,
              _tm,
              onNotes: (notes) {
                if (notes.isNotEmpty) {
                  widget.onLog('TM 记忆复用 ${notes.length} 条');
                }
              },
            )
          : coreBackend;

      final result = await translateWorkshopEntries(
        _entries,
        backend,
        mode: mode,
      );
      // 记忆库落盘，供下次会话/其他 Mod 复用（后台写，不卡 UI）。
      if (cfg.useTranslationMemory) {
        await _tm.saveAsync(cfg.translationMemoryPath);
      }
      final learned = collectWorkshopLearnedTerms(_entries);
      final added = cfg.mergeBackGlossary(learned);
      // 18 万条用户词库同步排序 + 缩进编码 + 写盘实测 0.5s 以上，正好卡在
      // 「翻译刚结束、用户想切页」的时机；改后台写，失败只记日志不打断流程。
      unawaited(
        cfg.persistGlossaryInBackground().catchError((Object e) {
          if (mounted) widget.onLog('词库后台保存失败：$e');
        }),
      );
      cfg.saveConfig();
      if (!mounted) return;
      _refreshUi(() {
        _phase = '';
        // 有新译文落盘，磁盘上的旧 zip 已过期，必须重新导出再应用。
        if (result.appliedKeys > 0) _translationDirty = true;
      });
      // 翻译成功后更新快照（此时还没导出，崩溃后仍需能恢复译文继续导出）。
      _saveSession();
      final modeLabel = switch (mode) {
        WorkshopTranslateMode.append => '增量（只翻未译）',
        WorkshopTranslateMode.skipCovered => '跳过高覆盖',
        WorkshopTranslateMode.force => '强制全量重译',
        WorkshopTranslateMode.retryFailed => '仅重试失败项',
      };
      final extra = switch (mode) {
        WorkshopTranslateMode.skipCovered =>
          '，跳过 ${result.skippedEntries} 个已达标 Mod',
        WorkshopTranslateMode.force => '，覆盖旧译文 ${result.overwrittenKeys} 条',
        _ => '',
      };
      final failHint = result.failedKeys > 0
          ? '，仍有 ${result.failedKeys} 条失败可再重试'
          : '';
      final verb = switch (mode) {
        WorkshopTranslateMode.force => '重译',
        WorkshopTranslateMode.retryFailed => '重试成功',
        _ => '新译',
      };
      widget.onLog(
        '汉化工坊翻译完成（$modeLabel）：处理 ${result.changedEntries} 个 Mod，'
        '$verb ${result.appliedKeys} 条，'
        '校验拦截 ${result.rejectedKeys} 条$extra$failHint，回填词库 $added 条。',
      );
    } catch (e) {
      if (!mounted) return;
      // 把错误留在状态栏，用户不必切到「日志」页才知道失败了。
      _refreshUi(() => _phase = '翻译失败：$e');
      widget.onWarn('翻译失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _running = false);
    }
  }
}
