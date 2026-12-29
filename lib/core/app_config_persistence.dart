// 配置保存、词库落盘与增量合并。
part of 'app_config.dart';

mixin _AppConfigPersistence on _AppConfigCache {
  /// 保存配置。返回是否成功；失败不再无声无息（调用方可按需提示用户）。
  /// 写入采用「先写 .tmp 再 rename」的原子替换，降低写一半崩溃导致 config
  /// 损坏的概率。
  bool saveConfig() {
    try {
      // 先对齐：interface 只有一份真源，落盘前把「模型属于哪一家」和当前
      // 翻译地址对齐，避免写下一份自相矛盾的配置（跨家的模型名 = 必然 404）。
      //
      // 返回值同样不能丢：手改接口地址（没走设置页那个下拉）时这里也会清
      // 模型，而设置页那条 SnackBar 根本不会触发。留痕到待提示记录里，启动
      // 流程会补一句 —— 「模型怎么没了」必须能问出答案。
      final reset = normalizeImageProvider();
      if (!reset.isEmpty) {
        // 先取走旧的再合并，不把「上一次已经说过的」续进这一次：设置页弹完
        // 提示就取走了它；但如果旧记录没被取走（比如没有设置页的路径），
        // 下一次 saveConfig 会把它原样续回来，设置页就会把一句旧话再弹一遍。
        // 一次调用只对它自己清掉（或恢复）的模型负责。
        final earlier = pendingSkinModelReset;
        pendingSkinModelReset = const SkinModelReset.none();
        pendingSkinModelReset = earlier.merge(reset);
      }
      // 记一笔「这家现在用的是什么」：下次切回来直接恢复，不用重选。
      // 三个槽全空 = 用户显式清空了这家，删记录，避免切换时把它复活。
      rememberSkinModels(
        effectiveImageProvider,
        t2i: imageApiT2iModel,
        i2i: imageApiI2iModel,
        expand: imageApiExpandModel,
      );
      final data = {
        'useFuzzy': useFuzzy,
        'useCache': useCache,
        'mergeBack': mergeBack,
        'useOnlineDict': useOnlineDict,
        'fuzzyTermMode': fuzzyTermMode,
        'localizeBackToOriginal': localizeBackToOriginal,
        'backupMode': backupMode,
        'showPreview': showPreview,
        'outputMode': outputMode,
        'lastJarPath': lastJarPath,
        'themeMode': themeMode,
        'accentColor': accentColor,
        'accentCustomHex': accentCustomHex,
        'surfaceColor': surfaceColor,
        'surfaceCustomHex': surfaceCustomHex,
        'lanAddressMode': lanAddressMode,
        'textColor': textColor,
        'wallpaperPath': wallpaperPath,
        'wallpaperOpacity': wallpaperOpacity,
        'uiTextScale': uiTextScale,
        'uiCardRadius': uiCardRadius,
        'updateUrl': updateUrl,
        'autoCheckUpdate': autoCheckUpdate,
        'ignoredUpdateVersion': ignoredUpdateVersion,
        'maxWorkersMigrated': maxWorkersMigrated,
        'downloadUrl': downloadUrl,
        'usageStatsEnabled': usageStatsEnabled,
        'workshopInputDir': workshopInputDir,
        'workshopOutputDir': workshopOutputDir,
        'workshopInstanceDir': workshopInstanceDir,
        'workshopMcVersion': workshopMcVersion,
        'workshopTranslateMode': workshopTranslateMode,
        'useTranslationMemory': useTranslationMemory,
        'preflightSkipLocalized': preflightSkipLocalized,
        'useContextPrompt': useContextPrompt,
        'extraApiKeys': extraApiKeys.isEmpty ? '' : kKeyPlaceholder,
        'curseforgeApiKey': curseforgeApiKey,
        'useDualVerification': useDualVerification,
        'verifyModel': verifyModel,
        'verifyApiKey': verifyApiKey.isEmpty ? '' : kKeyPlaceholder,
        'verifyBaseUrl': verifyBaseUrl,
        'centerKind': centerKind,
        'centerPlatform': centerPlatform,
        'centerCategory': centerCategory,
        'centerVersion': centerVersion,
        'centerLoader': centerLoader,
        'centerSort': centerSort,
        'modpackDownloadDir': modpackDownloadDir,
        'gameCenterDownloadDir': gameCenterDownloadDir,
        // 双写新键：新版只读新键/旧键兼容，旧版降级仍能读旧键，避免丢设置。
        'gameRootOverride': gameCenterDownloadDir,
        'resourceDownloadDir': resourceDownloadDir,
        'modpackInstallDir': modpackInstallDir,
        'glossarySort': glossarySort,
        'glossaryTypeFilter': glossaryTypeFilter,
        // 图像接口没有自己的地址（恒跟随翻译接口）；供应商这一格记录的是
        // 「图像模型属于哪一家」，用来在换接口后判断模型名是否还有效。
        'imageApiProvider': imageApiProvider,
        'imageApiBaseUrl': '',
        'imageApiT2iModel': imageApiT2iModel,
        'imageApiI2iModel': imageApiI2iModel,
        'imageApiExpandModel': imageApiExpandModel,
        'skinModelMemory': {
          for (final e in skinModelMemory.entries)
            if (!e.value.isEmpty) e.key: e.value.toJson(),
        },
        'skinVisionModel': skinVisionModel,
        'skinLookReview': skinLookReview,
        'skinRepairRound': skinRepairRound,
        // 图像 Key 真实值在凭据库，config.json 只写占位符。
        'imageApiKey': imageApiKey.isEmpty ? '' : kKeyPlaceholder,
        'workshopFilter': workshopFilter,
        'windowX': windowX,
        'windowY': windowY,
        'windowWidth': windowWidth,
        'windowHeight': windowHeight,
        'windowMaximized': windowMaximized,
        'glossaryPath': glossaryPath,
        'useBuiltinGlossary': useBuiltinGlossary,
        'backend': backendKindName(backend),
        // 占位符而非明文：真实 Key 在系统凭据库，config.json 可安全分享/同步。
        'openaiKey': engine.apiKey.isEmpty ? '' : kKeyPlaceholder,
        'openaiBase': engine.baseUrl,
        'openaiModel': engine.model,
        'temperature': engine.temperature,
        'maxWorkers': engine.maxWorkers,
        'timeoutSeconds': engine.timeoutSeconds,
        'systemPrompt': engine.systemPrompt,
        'targetLanguage': normalizeTargetLanguage(engine.targetLanguage),
        'ollamaHost': engine.ollamaHost,
        'ollamaModel': engine.ollamaModel,
        'baiduAppid': engine.baiduAppid,
        'baiduSecret': engine.baiduSecret,
        'deeplKey': engine.deeplKey,
        'deeplFree': engine.deeplFree,
        'myMemoryEmail': engine.myMemoryEmail,
        'useMyMemory': engine.useMyMemory,
        'useMsEdge': engine.useMsEdge,
        'useGoogle': engine.useGoogle,
        'glossaryIgnore': glossaryIgnore.toList(),
        'ignoredHardcoded': ignoredHardcoded.toList(),
        'lastHardcodedJarPath': lastHardcodedJarPath,
        'hasSeenWelcome': hasSeenWelcome,
        'dashboardLayout': dashboardLayout.toJson(),
        'dashboardPresets': [for (final p in dashboardPresets) p.toJson()],
      };
      final content = jsonEncode(data);
      final target = File(configPath);
      final tmp = File('$configPath.tmp');
      try {
        tmp.writeAsStringSync(content);
        // Windows 上 rename 到已存在文件会失败，先删目标再改名为兜底。
        // 删除可能被安全软件静默吞掉——那就直接走下面的覆盖写分支，
        // 不在这里硬 rename（会失败并丢失「已写入 tmp」的机会）。
        if (target.existsSync()) deleteFileVerified(configPath);
        if (!target.existsSync()) {
          tmp.renameSync(configPath);
          // 改名也要复查：确认不了就不算成功。
          if (target.existsSync()) return true;
        }
      } catch (_) {}
      // 原子替换失败则退回直接写入，尽量保住用户设置。
      try {
        target.writeAsStringSync(content);
        deleteFileVerified('$configPath.tmp');
        return target.existsSync();
      } catch (_) {
        return false;
      }
    } catch (_) {
      return false;
    }
  }

  void persistGlossary() {
    saveGlossary(glossaryPath, glossary);
  }

  Future<void> _glossarySaveChain = Future<void>.value();

  /// 词库后台落盘：排序 / 缩进 JSON 编码 / 写盘整段放到后台 isolate。
  ///
  /// 18 万条用户词库同步写盘实测 0.5~0.6s，正好卡在「翻译刚结束、用户想切页」
  /// 的时机。连续触发时按顺序排队，保证后写覆盖先写；返回的 Future 带错误，
  /// 调用方可决定是否提示，链自身不会因一次失败而中断。
  Future<void> persistGlossaryInBackground() {
    final path = glossaryPath;
    final source = glossary;
    final fp = _glossaryFingerprint();
    final next = _glossarySaveChain.then((_) async {
      await runCpuTask(() => saveGlossary(path, source));
      // 写盘期间词库又被改动（比如用户顺手编辑了词条）：补写一次最新内容，
      // 否则这份旧快照落到磁盘会把刚保存的新词条盖回去。
      if (_glossaryFingerprint() != fp) {
        await runCpuTask(() => saveGlossary(path, glossary));
      }
    });
    _glossarySaveChain = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  /// 把「本次翻译学到的新词」增量并入「我的词库」。
  /// 铁律：只添加词库中尚不存在的键；绝不覆盖用户手工维护/编辑过的词条，
  /// 绝不清空或整体替换词库。返回实际新增条数。
  /// 修复「翻译后 / 更新后词库被重置」——此前调用方直接
  /// `cfg.glossary = result.mergedGlossary` 会整体替换，冲掉用户词条。
  int mergeBackGlossary(Map<String, String> learned) {
    var added = 0;
    final fp = _glossaryFingerprint();
    final cachedIdx = _termIndexCache;
    final idx = (cachedIdx != null && _termIndexFingerprint == fp)
        ? cachedIdx
        : buildTermIndex(glossary);
    learned.forEach((en, zh) {
      final z = zh.trim();
      if (z.isEmpty || en.trim().isEmpty) return;
      final norm = normalizeTermKey(en);
      // 归一化后已存在（含大小写 / 首尾空格变体）→ 不覆盖、也不新增重复键。
      // 铁律不变：用户手工维护过的词条一律不动。
      if (idx.containsKey(norm)) return;
      final key = canonicalTermKey(en);
      glossary[key] = z;
      idx[norm] = key;
      added++;
    });
    if (added > 0 || cachedIdx == null || _termIndexFingerprint != fp) {
      // 索引与词库同步失效前先存下最新指纹：下次翻译收尾命中缓存即可增量，
      // 不必每次都在主线程重建 18 万条索引。
      _termIndexCache = idx;
      _termIndexFingerprint = _glossaryFingerprint();
    }
    return added;
  }

  /// 词库页手动编辑（新增 / 复制为我的 / 导入 / 词库翻译）复用增量术语索引：
  /// 缓存有效时零重建直接返回；失效才重建一次 18 万条索引（约 130ms）。
  /// 调用方用 `upsertTerm` / `upsertTerms(index: ...)` 改完词库后，须调用
  /// [commitGlossaryEdit] 刷新指纹，下一次才能命中缓存。删除 / 清空 / 撤销等
  /// 会删键的操作不要 commit，让指纹自然失效、下次重建，避免索引里残留旧键。
  Map<String, String> beginGlossaryEdit() {
    final fp = _glossaryFingerprint();
    final cachedIdx = _termIndexCache;
    if (cachedIdx != null && _termIndexFingerprint == fp) return cachedIdx;
    final idx = buildTermIndex(glossary);
    _termIndexCache = idx;
    _termIndexFingerprint = fp;
    return idx;
  }

  /// 编辑落库后刷新索引指纹，使后续 [mergeBackGlossary] / [beginGlossaryEdit]
  /// 直接命中缓存。仅用于「索引与词库仍一致」的写入（upsert 系列 / 仅改译文）。
  void commitGlossaryEdit() {
    if (_termIndexCache != null) {
      _termIndexFingerprint = _glossaryFingerprint();
    }
  }
}
