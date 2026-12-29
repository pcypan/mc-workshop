part of 'glossary_tab.dart';

extension _GlossaryEdit on _GlossaryTabState {
  // ------------------------------------------------ 撤销 / 备份

  void _pushUndo() {
    _undoStack.add(Map<String, String>.from(widget.cfg.glossary));
    if (_undoStack.length > 20) _undoStack.removeAt(0);
    _backupPending = true;
  }

  /// 后台落盘：若本次编辑需要备份，先在同一条串行链里备份磁盘上的旧词库，
  /// 再调 AppConfig 的排队后台写盘，保证备份一定早于新内容覆盖。
  void _persistGlossary() {
    final withBackup = _backupPending;
    _backupPending = false;
    final cfg = widget.cfg;
    final path = cfg.glossaryPath;
    final onLog = widget.onLog;
    _writeChain = _writeChain
        .then((_) async {
          if (withBackup) {
            await runCpuTask(() => backupGlossaryFileSync(path));
          }
          await cfg.persistGlossaryInBackground();
        })
        .catchError((Object e) {
          onLog('词库后台保存失败：$e');
        });
  }

  void _undo() {
    if (_undoStack.isEmpty) return;
    widget.cfg.glossary = _undoStack.removeLast();
    _persistGlossary();
    widget.cfg.saveConfig();
    widget.onLog('已撤销上一步操作，词库恢复为 ${widget.cfg.glossary.length} 条。');
    _refresh(statsChanged: true);
  }

  // ------------------------------------------------ 词条维护

  void _add() {
    final en = _enCtl.text.trim();
    final zh = _zhCtl.text.trim();
    if (en.isEmpty || zh.isEmpty) return;
    _pushUndo();
    // 归一化后若已有相同词条（大小写/首尾空格差异），直接合并覆盖，
    // 不再产生一条重复键。复用 AppConfig 的增量术语索引缓存（18 万条约 130ms）。
    final idx = widget.cfg.beginGlossaryEdit();
    final r = upsertTerm(widget.cfg.glossary, idx, en, zh);
    widget.cfg.commitGlossaryEdit();
    _persistGlossary();
    _enCtl.clear();
    _zhCtl.clear();
    if (r.isOverwrite) {
      widget.onLog('已合并覆盖相同词条：$en → ${r.key} = $zh（原译文：${r.previous}）');
      _toast('检测到相同词条，已合并覆盖：${r.key}');
    } else {
      widget.onLog(
        '已新增词条：${r.key} = $zh [${termTypeLabel(termTypeOf(r.key))}]',
      );
    }
    _refresh(statsChanged: true);
  }

  void _editEntry(_GlossaryRow row) {
    final enCtl = TextEditingController(text: row.en);
    final zhCtl = TextEditingController(text: row.zh);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑词条'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: enCtl,
              readOnly: true, // 可鼠标选中复制完整英文，但不能改主键
              decoration: const InputDecoration(
                labelText: '英文术语',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: zhCtl,
              decoration: const InputDecoration(
                labelText: '中文翻译',
                border: OutlineInputBorder(),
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
              final newZh = zhCtl.text.trim();
              if (newZh.isEmpty) return;
              _pushUndo();
              widget.cfg.glossary[row.en] = newZh;
              widget.cfg.commitGlossaryEdit(); // 键集合未变，索引缓存继续有效
              _persistGlossary();
              widget.onLog('已更新词条：${row.en} → $newZh');
              Navigator.pop(ctx);
              _refresh(statsChanged: true);
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }

  void _deleteEntry(_GlossaryRow row) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认删除'),
        content: Text('确定删除词条「${row.en}」？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              _pushUndo();
              widget.cfg.glossary.remove(row.en);
              _persistGlossary();
              widget.onLog('已删除词条：${row.en}');
              Navigator.pop(ctx);
              _refresh(statsChanged: true);
            },
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  void _copyAsUser(_GlossaryRow row) {
    _pushUndo();
    final idx = widget.cfg.beginGlossaryEdit();
    final r = upsertTerm(widget.cfg.glossary, idx, row.en, row.zh);
    widget.cfg.commitGlossaryEdit();
    _persistGlossary();
    _refreshUi(() => _source = 'user');
    widget.onLog('已复制内置词条为我的词条：${r.key} → ${row.zh}');
    _refresh(statsChanged: true);
  }

  void _toggleIgnore(_GlossaryRow row) {
    final en = row.en;
    if (widget.cfg.glossaryIgnore.contains(en)) {
      widget.cfg.glossaryIgnore.remove(en);
      widget.onLog('已取消忽略内置词：$en');
    } else {
      widget.cfg.glossaryIgnore.add(en);
      widget.onLog('已忽略内置词（翻译时不再套用）：$en');
    }
    _invalidateSortedCache(); // 忽略会改变内置词的状态标签
    widget.cfg.saveConfig();
    _refresh();
  }

  void _clearUser() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空我的词库'),
        content: Text('确定清空「我的词库」全部 ${widget.cfg.glossary.length} 条？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              _pushUndo();
              widget.cfg.glossary.clear();
              _persistGlossary();
              widget.onLog('已清空我的词库。');
              Navigator.pop(ctx);
              _refresh(statsChanged: true);
            },
            child: const Text('清空'),
          ),
        ],
      ),
    );
  }

  Future<void> _import() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '导入词库（合并）',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (result == null || result.files.single.path == null) return;
    await _importPath(result.files.single.path!);
  }

  /// 从指定路径导入词库，供文件选择器与拖拽共用（读盘放后台 isolate）。
  Future<void> _importPath(String path) async {
    if (!path.toLowerCase().endsWith('.json')) {
      _toast('只支持 .json 词库文件。');
      return;
    }
    Map<String, String> imported;
    try {
      imported = await runCpuTask(() => loadGlossary(path));
    } catch (_) {
      imported = const {};
    }
    if (!mounted) return;
    if (imported.isEmpty) {
      _toast('文件为空或不是有效的词库 JSON。');
      return;
    }
    final before = widget.cfg.glossary.length;
    _pushUndo();
    final idx = widget.cfg.beginGlossaryEdit();
    final r = upsertTerms(widget.cfg.glossary, imported, index: idx);
    widget.cfg.commitGlossaryEdit();
    _persistGlossary();
    widget.onLog(
      '已导入 ${imported.length} 条：新增 ${r.added}、合并覆盖相同词条 ${r.overwritten}'
      '（其中 ${r.mergedWritings} 条写法归一）；我的词库 $before → '
      '${widget.cfg.glossary.length} 条。',
    );
    _toast('导入完成：新增 ${r.added}，合并覆盖 ${r.overwritten}');
    _refresh(statsChanged: true);
  }

  /// 从 CFPA 简体中文资源包（zip）提取标准译名，合并进「我的词库」。
  /// 软件已内置一套 CFPA 标准译名；此处可导入更新版本覆盖内置词条。
  /// 词条来自 CC BY-NC-SA 4.0 社区项目，详见 cfpa_builtin_glossary.dart。
  Future<void> _importCfpa() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 CFPA 资源包（zip）',
      type: FileType.custom,
      allowedExtensions: ['zip'],
    );
    if (result == null || result.files.single.path == null) return;
    final path = result.files.single.path!;
    CfpaImportResult parsed;
    try {
      parsed = await runCpuTask(() {
        final bytes = File(path).readAsBytesSync();
        return parseCfpaZip(bytes);
      });
    } catch (_) {
      if (!mounted) return;
      _toast('读取资源包失败。');
      return;
    }
    if (!mounted) return;
    if (!parsed.ok) {
      _toast(parsed.error.isEmpty ? '资源包里没有可配对的词条。' : parsed.error);
      return;
    }
    final before = widget.cfg.glossary.length;
    _pushUndo();
    final idx = widget.cfg.beginGlossaryEdit();
    final r = upsertTerms(widget.cfg.glossary, parsed.entries, index: idx);
    widget.cfg.commitGlossaryEdit();
    _persistGlossary();
    widget.onLog(
      '已从 CFPA 资源包导入 ${parsed.terms} 条标准译名'
      '（${parsed.namespaces} 个命名空间，跳过 ${parsed.skipped} 条）：'
      '新增 ${r.added}、合并覆盖 ${r.overwritten}；'
      '我的词库 $before → ${widget.cfg.glossary.length} 条。',
    );
    _toast('CFPA 标准译名已导入：新增 ${r.added}，覆盖 ${r.overwritten}');
    _refresh(statsChanged: true);
  }

  Future<void> _export() async {
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出我的词库',
      fileName: 'glossary_export.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (out == null) return;
    final glossary = widget.cfg.glossary;
    final count = glossary.length;
    await runCpuTask(() => saveGlossary(out, glossary));
    if (!mounted) return;
    widget.onLog('已导出我的词库（$count 条）到 $out');
  }

  Future<void> _loadGlossaryFile() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择术语库文件',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (result == null || result.files.single.path == null) return;
    final p = result.files.single.path!;
    final data = await runCpuTask(() => loadGlossary(p));
    if (!mounted) return;
    widget.cfg.glossary = data;
    widget.cfg.glossaryPath = p;
    _persistGlossary();
    widget.cfg.saveConfig();
    widget.onLog('已加载术语库：${data.length} 条，来自 $p');
    _refresh(statsChanged: true);
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// 复制的始终是词库里的原始字符串，不是列表里被省略过的显示串。
  Future<void> _copyFullEntry(_GlossaryRow r, String what) async {
    final text = switch (what) {
      'en' => r.en,
      'zh' => r.zh,
      _ => '${r.en} = ${r.zh}',
    };
    await Clipboard.setData(ClipboardData(text: text));
    final label = switch (what) {
      'en' => '完整英文',
      'zh' => '完整中文',
      _ => '完整对照',
    };
    _toast('已复制$label（原文，不受省略显示影响）');
  }

  Future<void> _showRowMenu(
    BuildContext context,
    Offset pos,
    _GlossaryRow r,
  ) async {
    final v = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx + 1, pos.dy + 1),
      items: const [
        PopupMenuItem(value: 'en', child: Text('复制完整英文')),
        PopupMenuItem(value: 'zh', child: Text('复制完整中文')),
        PopupMenuItem(value: 'pair', child: Text('复制英文 = 中文')),
      ],
    );
    if (v != null) await _copyFullEntry(r, v);
  }

  // ------------------------------------------------ 词库自检

  void _showAudit() {
    final report = auditGlossary(widget.cfg.glossary);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('词库自检'),
        content: SizedBox(
          width: 640,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 420),
            child: SingleChildScrollView(
              child: SelectionArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '总词条 ${report.stats.total} 条：单词 ${report.stats.words} / '
                      '短语 ${report.stats.phrases}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '相同词条 ${report.stats.duplicateGroups} 组'
                      '（可合并 ${report.stats.duplicateExtra} 条）',
                    ),
                    Text(
                      '问题合计 ${report.totalIssues} 项，'
                      '其中可自动修复 ${report.fixableCount} 项',
                    ),
                    const Divider(height: 16),
                    for (final kind in GlossaryIssueKind.values)
                      if ((report.counts[kind] ?? 0) > 0)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            '· ${kind.label}：${report.counts[kind]} 项'
                            '${kind.autoFixable ? '（可自动修复）' : ''} — ${kind.advice}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                    if (report.totalIssues == 0)
                      Text(
                        '未发现问题，词库状态良好。',
                        style: TextStyle(color: McColors.of(ctx).grass),
                      ),
                    const Divider(height: 16),
                    Text(
                      '明细（每类最多列 12 项，共 ${report.issues.length} 行，可用鼠标选中复制）',
                      style: TextStyle(
                        fontSize: 12,
                        color: McColors.of(context).muted,
                      ),
                    ),
                    Text(
                      '残留英文 / 共用译文 / 占位符 / 过长 等提示类问题仅供参考；'
                      '一键修复会清理空白与非法字符，并把重复词条合并、保留质量最高的译文。',
                      style: TextStyle(
                        fontSize: 11,
                        color: McColors.of(context).muted,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final i in report.issues)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Text(
                          '[${i.label}] ${i.key.isEmpty ? '(空键)' : i.key} — ${i.detail}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
          TextButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: report.toText()));
              _toast('自检报告已复制到剪贴板');
            },
            icon: const Icon(Icons.copy_all_outlined, size: 16),
            label: const Text('复制报告'),
          ),
          FilledButton.icon(
            onPressed: report.fixableCount == 0
                ? null
                : () {
                    Navigator.pop(ctx);
                    _runAutoFix();
                  },
            icon: const Icon(Icons.build_outlined, size: 16),
            label: Text('一键修复 (${report.fixableCount})'),
          ),
        ],
      ),
    );
  }

  void _runAutoFix() {
    final before = widget.cfg.glossary.length;
    final fix = autoFixGlossary(widget.cfg.glossary);
    final changed = fix.removed + fix.trimmed + fix.cleaned + fix.merged;
    if (changed == 0) {
      _toast('没有需要自动修复的问题。');
      return;
    }
    _pushUndo(); // 修复前先把磁盘上的旧词库备份好（含滚动快照）
    widget.cfg.glossary = fix.glossary;
    _persistGlossary();
    widget.onLog(
      '[词库自检] ${fix.summary}；词条 $before → ${fix.glossary.length} 条。',
    );
    _refresh(statsChanged: true);
    _toast('已修复：${fix.summary}');
  }
}
