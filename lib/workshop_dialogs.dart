part of 'workshop_tab.dart';

extension _WorkshopDialogs on WorkshopTabState {
  /// 高级选项：TM 记忆 / 上下文提示词 / 多 Key 轮询 / 双模型交叉验证。
  Widget _buildAdvancedOptions(McColors c) {
    return WorkshopAdvancedOptions(
      c: c,
      running: _running,
      useTm: _useTm,
      useContextPrompt: _useContextPrompt,
      useDualVerify: _useDualVerify,
      verifyModelCtl: _verifyModelCtl,
      verifyBaseCtl: _verifyBaseCtl,
      onUseTmChanged: (v) => _refreshUi(() => _useTm = v),
      onUseContextPromptChanged: (v) => _refreshUi(() => _useContextPrompt = v),
      onUseDualVerifyChanged: (v) => _refreshUi(() => _useDualVerify = v),
    );
  }

  Future<void> _openPreflight() async {
    if (_entries.isEmpty) {
      widget.onWarn('请先扫描 Mod 目录，再做翻译前预检。');
      return;
    }
    final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
    final report = buildPreflightReport(
      _entries,
      cacheHas: (src) => cache.get(src)?.isNotEmpty ?? false,
    );
    if (!mounted) return;
    final c = McColors.of(context);
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('翻译前预检'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '共 ${report.totalKeys} 条 · 需联网翻译 ${report.needTranslate} 条 · '
                '缓存命中 ${report.cacheHits} 条 · 词库预填 ${report.prefilled} 条 · '
                '可跳过 ${report.skipCount} 个 Mod',
              ),
              const SizedBox(height: 6),
              Text(
                '预估消耗约 ${report.estimatedTokens} tokens。',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '额度视角：${report.offlinePercent}% 的条目（自带中文 / 词库 / 缓存）'
                  '无需联网，不消耗免费额度；只有 ${report.onlinePercent}% '
                  '（${report.needTranslate} 条）需要联网。'
                  '免费通道匿名额度 5,000 字符/天，填邮箱后 50,000/天。',
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
              if (widget.cfg.preflightSkipLocalized && report.skipCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '提示：${report.skipCount} 个 Mod 已自带中文或已被词库/缓存完全覆盖，'
                    '增量模式下会自动跳过，不消耗额度。',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              const SizedBox(height: 12),
              ...report.items
                  .take(12)
                  .map(
                    (i) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${i.name}：自带 ${i.existingZh} · 预填 ${i.prefilled} · '
                        '缓存 ${i.cacheHits} · 需译 ${i.needTranslate}'
                        '${i.canSkip ? '（可跳过）' : ''}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
              if (report.items.length > 12)
                Text(
                  '…另有 ${report.items.length - 12} 个 Mod',
                  style: const TextStyle(fontSize: 12),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 打开质检校对对话框：汇总所有已质检 Mod 的问题，逐条改译文后写回。
  Future<void> _openQcReview() async {
    final qcEntries = _entries.where((e) => e.qc != null).toList();
    if (qcEntries.isEmpty) {
      widget.onWarn('还没有质检结果，请先翻译 Mod。');
      return;
    }
    final totalIssues = qcEntries.fold<int>(
      0,
      (sum, e) => sum + e.qc!.issues.length,
    );
    if (totalIssues == 0) {
      widget.onLog('质检通过：未发现明显问题。');
    }
    await showDialog<void>(
      context: context,
      builder: (_) => QcReviewDialog(
        entries: qcEntries,
        onConfirm: (changes) {
          if (changes.isEmpty) return;
          var applied = 0;
          final reviewedTerms = <String, String>{};
          for (final e in _entries) {
            final byKey = changes[e.path];
            if (byKey == null || e.prep == null) continue;
            e.translations.addAll(byKey);
            // 改完即时复检，让徽标与报告反映最新译文。
            e.qc = checkQuality(e.prep!.baseFlat, e.translations);
            applied += byKey.length;
            // 反馈闭环：把人工校对结果按原文回填到记忆库 + 词库候选。
            byKey.forEach((key, zh) {
              final src = e.prep!.baseFlat[key];
              if (src != null &&
                  src.trim().isNotEmpty &&
                  zh.trim().isNotEmpty) {
                _tm.remember(src, zh);
                reviewedTerms[src] = zh;
              }
            });
          }
          if (widget.cfg.useTranslationMemory) {
            unawaited(_tm.saveAsync(widget.cfg.translationMemoryPath));
          }
          // 一键回填「我的词库」：只增不覆盖用户手改词条。
          var glossaryAdded = 0;
          if (reviewedTerms.isNotEmpty) {
            glossaryAdded = widget.cfg.mergeBackGlossary(reviewedTerms);
            if (glossaryAdded > 0) {
              unawaited(
                widget.cfg.persistGlossaryInBackground().catchError((Object e) {
                  widget.onLog('词库后台保存失败：$e');
                }),
              );
              widget.cfg.saveConfig();
            }
          }
          if (applied > 0 && mounted) {
            _refreshUi(() => _translationDirty = true);
            final feedback = glossaryAdded > 0 ? '，并回填词库 $glossaryAdded 条' : '';
            widget.onLog('质检校对：已保存 $applied 条修改$feedback，需重新导出资源包。');
          }
        },
      ),
    );
  }

  Future<void> _export() async {
    if (_running) return;
    final exportable = _entries
        .where((e) => e.selected && e.prep != null)
        .toList();
    if (exportable.isEmpty) {
      widget.onWarn('没有可导出的 Mod，请先扫描。');
      return;
    }
    _persist();
    final out = _outCtl.text.trim().isEmpty
        ? defaultWorkshopPackName(widget.cfg.dataDir)
        : _outCtl.text.trim();
    if (!out.toLowerCase().endsWith('.zip')) {
      widget.onWarn('导出路径需要以 .zip 结尾。');
      return;
    }
    _refreshUi(() {
      _running = true;
      _phase = '正在生成资源包…';
    });
    try {
      final format = workshopPackFormatForVersion(_versionCtl.text);
      final result = await exportWorkshopResourcePack(
        _entries,
        out,
        packFormat: format,
      );
      if (!mounted) return;
      _refreshUi(() {
        _phase = '';
        _translationDirty = false; // 新包已落盘，陈旧告警解除。
        _resumable = null;
      });
      clearWorkshopSession(widget.cfg.dataDir);
      widget.onLog(
        '资源包已导出：$out（${result.entryCount} 个 Mod / '
        '${result.fileCount} 个语言文件，pack_format=$format）',
      );
      for (final warning in result.warnings) {
        widget.onWarn(warning);
      }
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _phase = '');
      widget.onWarn('资源包导出失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _running = false);
    }
  }

  Future<bool> _confirm(String title, String content) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Text(
          content,
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  Future<void> _clear() async {
    if (_entries.isEmpty) return;
    final ok = await _confirm(
      '清空扫描结果',
      '将清除 ${_entries.length} 个 Mod 的扫描与翻译结果，此操作不可撤销。\n'
          '已经导出的资源包文件不受影响。确定要继续吗？',
    );
    if (!ok || !mounted) return;
    _refreshUi(() {
      _entries.clear();
      _phase = '';
      _resumable = null;
    });
    clearWorkshopSession(widget.cfg.dataDir);
  }
}
