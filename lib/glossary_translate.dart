part of 'glossary_tab.dart';

extension _GlossaryTranslate on _GlossaryTabState {
  // ------------------------------------------------ 词库内翻译

  List<_GlossaryRow> _selectedRows() => _rows.where((r) => r.selected).toList();

  void _flushSearch() {
    if (_searchTimer?.isActive ?? false) {
      _searchTimer!.cancel();
      _refresh();
    }
  }

  List<_GlossaryRow> _visibleRows() {
    _flushSearch(); // 防抖期间点「翻译全部可见」要先用最新结果
    return List.of(_rows);
  }

  bool _checkBackend() {
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    if (!engine.isConfigured) {
      _toast('后端「${engine.name}」未配置，请先到「设置」填写所需信息');
      return false;
    }
    return true;
  }

  void _startTranslate(List<String> enList, String title) {
    if (_translating || enList.isEmpty) {
      if (enList.isEmpty) _toast('请先在列表里选中至少一个英文词条。');
      return;
    }
    if (!_checkBackend()) return;
    _refreshUi(() => _translating = true);
    widget.onLog('[词库] $title：准备翻译 ${enList.length} 条英文…');
    _doTranslate(enList, title);
  }

  Future<void> _doTranslate(List<String> enList, String title) async {
    try {
      final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
      final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
      final backend = engineToBackend(
        engine,
        widget.cfg.engine,
        cache: cache,
        useCache: widget.cfg.useCache,
        progressCb: (done, total) {
          if (mounted) _refreshUi(() {});
        },
      );
      final flat = {for (final en in enList) en: en};
      final (tr, warns) = await backend(flat);
      if (!mounted) return;
      final snapshot = Map<String, String>.from(widget.cfg.glossary);
      final idx = widget.cfg.beginGlossaryEdit();
      var added = 0, skipped = 0;
      for (final en in enList) {
        final zh = tr[en] ?? '';
        if (zh.trim().isNotEmpty && zh != en) {
          upsertTerm(widget.cfg.glossary, idx, en, zh.trim());
          added++;
        } else {
          skipped++;
        }
      }
      if (added > 0) {
        widget.cfg.commitGlossaryEdit();
        _undoStack.add(snapshot);
        if (_undoStack.length > 20) _undoStack.removeAt(0);
        _backupPending = true;
        _persistGlossary();
      }
      widget.onLog(
        '[词库] $title 完成：成功翻译 $added 条'
        '${skipped > 0 ? '，跳过 $skipped 条' : ''}，已写入「我的词库」。',
      );
      for (final w in warns) {
        widget.onLog('[词库][警告] $w');
      }
      _refreshUi(() => _translating = false);
      _refresh(statsChanged: true);
      _toast('$title 完成：成功 $added 条${skipped > 0 ? '，跳过 $skipped' : ''}');
    } catch (e) {
      if (mounted) {
        _refreshUi(() => _translating = false);
        _toast('$title 翻译失败：$e');
      }
    }
  }

  void _quickTranslate(String en) {
    final enS = en.trim();
    if (enS.isEmpty) {
      _toast('请在「快速翻译」框里输入或粘贴要翻译的英文。');
      return;
    }
    _startTranslate([enS], '快速翻译');
  }

  // ------------------------------------------------ 词库试译（纯本地）

  /// 只用本地生效词库试译，不调用任何在线后端。
  /// 生效范围与实际汉化一致：内置（含 CFPA）+ 我的词库，忽略集对内置生效。
  ///
  /// 合并 13 万条词库 + 模糊索引构建放到后台 isolate，避免卡住 UI 线程；
  /// 用递增序列号丢弃过期结果，防止快速连续输入时旧结果覆盖新结果。
  Future<void> _glossaryTrial() async {
    final en = _trialCtl.text.trim();
    if (en.isEmpty) {
      _toast('请先输入要试译的英文词条或句子。');
      return;
    }
    // 已经是中文的输入原样返回，避免把中文当成词条写进用户词库。
    if (!en.contains(RegExp(r'[A-Za-z]'))) {
      if (mounted) {
        _refreshUi(() {
          _trialZh = en;
          _trialKind = 'asis';
        });
      }
      return;
    }
    final seq = ++_trialSeq;
    if (mounted) {
      _refreshUi(() {
        _trialKind = 'working';
        _trialZh = null; // 清掉上次结果，防止 working 时误点「加入词库」
      });
    }
    final user = Map<String, String>.from(widget.cfg.glossary);
    final ignore = Set<String>.from(widget.cfg.glossaryIgnore);
    final useBuiltin = widget.cfg.useBuiltinGlossary;
    final useFuzzy = widget.cfg.useFuzzy;
    final termTypes = widget.cfg.fuzzyTermTypes;
    try {
      // 让 working 状态先渲染一帧，再做词库合并/模糊索引计算。
      // 索引在 applyGlossaryFuzzy 内按词库实例缓存，仅首次约 200ms，
      // 之后命中缓存；放微任务队列可避免按钮按下瞬间完全无反馈。
      await Future<void>.delayed(Duration.zero);
      final result = glossaryTrialInIsolate(
        en,
        user,
        ignore,
        useBuiltin,
        useFuzzy,
        termTypes,
      );
      if (!mounted || seq != _trialSeq) return; // 过期结果，丢弃
      _refreshUi(() {
        _trialZh = result.zh;
        _trialKind = result.kind;
      });
    } catch (e) {
      if (!mounted || seq != _trialSeq) return;
      _refreshUi(() {
        _trialZh = null;
        _trialKind = 'miss';
      });
      widget.onLog('词库试译失败：$e');
    }
  }

  /// 把试译结果增量并入「我的词库」；已有词条一律不覆盖。
  void _trialAddToUser() {
    final en = _trialCtl.text.trim();
    final zh = _trialZh?.trim();
    if (en.isEmpty || zh == null || zh.isEmpty || _trialKind == 'asis') return;
    _pushUndo();
    final added = widget.cfg.mergeBackGlossary({en: zh});
    if (added == 0) {
      if (_undoStack.isNotEmpty) _undoStack.removeLast();
      _backupPending = false;
      widget.onLog('我的词库已有该词条，未覆盖：$en');
      _toast('我的词库已有该词条，未覆盖');
      return;
    }
    _persistGlossary();
    widget.onLog('词库试译结果已加入我的词库：$en → $zh');
    _toast('已加入我的词库');
    _refresh(statsChanged: true);
  }

  String _trialResultLabel() {
    switch (_trialKind) {
      case 'working':
        return '正在查询词库…';
      case 'exact':
        return '精确命中：${_trialZh ?? ''}';
      case 'fuzzy':
        return '模糊组合：${_trialZh ?? ''}';
      case 'asis':
        return '输入已是中文，无需试译';
      case 'miss':
        return '词库未命中：可改用在线翻译，或手动新增词条';
      default:
        return '';
    }
  }

  // ------------------------------------------------ 替换译词

  void _replaceDialog() {
    final findCtl = TextEditingController();
    final replCtl = TextEditingController();
    var includeBuiltin = false;
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('替换译词'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: findCtl,
                decoration: const InputDecoration(
                  labelText: '在「中文译文」中查找',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: replCtl,
                decoration: const InputDecoration(
                  labelText: '替换为',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                value: includeBuiltin,
                contentPadding: EdgeInsets.zero,
                title: const Text('同时处理内置词库（写入我的覆盖）'),
                onChanged: (v) =>
                    setDlgState(() => includeBuiltin = v ?? false),
              ),
              Text(
                '对所有匹配条目，把中文译文里出现的「查找」子串替换为「替换为」。',
                style: TextStyle(
                  fontSize: 12,
                  color: McColors.of(context).muted,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final find = findCtl.text;
                if (find.isEmpty) {
                  _toast('请填写要查找的词。');
                  return;
                }
                Navigator.pop(ctx);
                _doReplace(find, replCtl.text, includeBuiltin);
              },
              child: const Text('替换'),
            ),
          ],
        ),
      ),
    );
  }

  void _doReplace(String find, String repl, bool includeBuiltin) {
    final snapshot = Map<String, String>.from(widget.cfg.glossary);
    var n = 0;
    for (final en in widget.cfg.glossary.keys.toList()) {
      final zh = widget.cfg.glossary[en] ?? '';
      if (zh.contains(find)) {
        widget.cfg.glossary[en] = zh.replaceAll(find, repl);
        n++;
      }
    }
    if (includeBuiltin) {
      for (final en in builtinGlossary.keys) {
        final zh = builtinGlossary[en] ?? '';
        if (zh.contains(find)) {
          final newZh = zh.replaceAll(find, repl);
          if (newZh != (widget.cfg.glossary[en] ?? zh)) {
            widget.cfg.glossary[en] = newZh;
            n++;
          }
        }
      }
    }
    if (n == 0) {
      _toast('没有找到包含「$find」的译词。');
      return;
    }
    if (!includeBuiltin) {
      // 仅改了译文、键集合未变：刷新索引指纹让增量索引缓存继续有效。
      widget.cfg.commitGlossaryEdit();
    }
    _undoStack.add(snapshot);
    if (_undoStack.length > 20) _undoStack.removeAt(0);
    _backupPending = true;
    _persistGlossary();
    widget.onLog('已替换 $n 条译词（把「$find」→「$repl」）。');
    if (includeBuiltin) _refreshUi(() => _source = 'user');
    _refresh(statsChanged: true);
  }
}
