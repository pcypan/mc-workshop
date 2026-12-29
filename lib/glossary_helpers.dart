part of 'glossary_tab.dart';

/// 词库试译在后台 isolate 中的纯计算：生效词库合并 + 精确/模糊匹配。
/// 独立成顶层函数，确保闭包只携带纯数据（Map/Set/String），可跨 isolate 传递。
({String? zh, String kind}) glossaryTrialInIsolate(
  String en,
  Map<String, String> userGlossary,
  Set<String> ignore,
  bool useBuiltin,
  bool useFuzzy,
  Set<GlossaryTermType>? termTypes,
) {
  final effective = useBuiltin
      ? getEffectiveGlossary(userGlossary, ignore: ignore)
      : userGlossary;
  final direct = effective[en];
  if (direct != null && direct.trim().isNotEmpty) {
    return (zh: direct.trim(), kind: 'exact');
  }
  const key = '__glossary_trial__';
  final (prefilled, _, fuzzyKeys) = applyGlossaryFuzzy(
    {key: en},
    effective,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
  );
  final zh = prefilled[key];
  if (zh != null && zh.trim().isNotEmpty) {
    return (zh: zh.trim(), kind: fuzzyKeys.contains(key) ? 'fuzzy' : 'exact');
  }
  return (zh: null, kind: 'miss');
}

/// 超过该条数时，词库页初始化与编辑后的统计/重排/筛选放到后台 isolate，
/// 避免在 UI 线程同步分析、排序十几万条词库导致卡顿。
const int _kHeavyGlossaryThreshold = 50000;

/// 词库页备份文件的纯 IO 操作，供后台 isolate 调用：
/// 拷贝固定备份与带时间戳的滚动快照各一份，并按统一策略回收旧快照。
void backupGlossaryFileSync(String p) {
  try {
    if (p.isEmpty || !File(p).existsSync()) return;
    final dir = File(p).parent.path;
    final sep = Platform.pathSeparator;
    // 固定名（兼容旧的「还原备份」入口）
    File(p).copySync('$dir${sep}glossary.backup.json');
    // 只保留一份固定备份会被下一次编辑覆盖，导致更早的词库版本再也找不回。
    // 额外滚动保留最近 10 份带时间戳快照，任何时候都能回到历史版本。
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-')
        .substring(0, 19);
    File(p).copySync('$dir${sep}glossary.snap.$stamp.json');
    // 复用统一的快照保留策略（与启动清理、设置页手动清理一致）。
    // 只回收滚动快照这一类，避免误删用户尚未确认的其它备份。
    final plan = planSnapshotCleanup(
      dir,
      rules: const [
        SnapshotRule(
          id: 'rolling',
          label: '词库滚动快照',
          pattern: r'^glossary\.snap\..*\.json$',
          keep: 10,
        ),
      ],
    );
    applySnapshotCleanup(plan);
  } catch (_) {}
}

/// 跨 isolate 返回的初始化/刷新结果（只含 final 字段与简单容器）。
class _InitRow {
  final String en;
  final String zh;
  final String source;
  final bool enHit;
  final bool zhHit;
  final GlossaryTermType type;
  const _InitRow(
    this.en,
    this.zh,
    this.source,
    this.enHit,
    this.zhHit,
    this.type,
  );
}

class _GlossaryViewData {
  final GlossaryStats stats;
  final int effectiveCount;
  final List<_SortedEntry> sorted;
  final List<_InitRow> rows;
  final bool regexInvalid;
  const _GlossaryViewData({
    required this.stats,
    required this.effectiveCount,
    required this.sorted,
    required this.rows,
    required this.regexInvalid,
  });
}

/// 在后台 isolate 中完成词库页的重计算：统计、生效条数、排序基底与筛选行。
/// 纯函数，只读取传入参数与顶层内置词库，不捕获任何 UI 状态。
_GlossaryViewData _computeGlossaryViewData({
  required Map<String, String> user,
  required Set<String> ignore,
  required bool useBuiltin,
  required String source,
  required GlossarySort sort,
  required String typeFilter,
  required bool hideDup,
  required String query,
  required bool regex,
}) {
  final stats = analyzeGlossary(user);
  final effectiveCount = useBuiltin
      ? effectiveGlossaryCount(user, ignore: ignore)
      : user.length;

  final q = query.trim();
  final regexOn = regex && q.isNotEmpty;
  RegExp? pat;
  var regexInvalid = false;
  if (regexOn) {
    try {
      pat = RegExp(q, caseSensitive: false);
    } catch (_) {
      regexInvalid = true;
    }
  }
  final ql = q.toLowerCase();
  bool hit(String text) {
    if (q.isEmpty) return false;
    if (pat != null) return pat.hasMatch(text);
    return text.toLowerCase().contains(ql);
  }

  final entries = <_SortedEntry>[];
  if (source != 'builtin') {
    for (final e in user.entries) {
      if (hideDup && builtinGlossary.containsKey(e.key)) continue;
      entries.add(_SortedEntry(e.key, e.value, 'user'));
    }
  }
  if (source != 'user') {
    for (final e in builtinGlossary.entries) {
      final overridden = user.containsKey(e.key);
      if (hideDup && overridden) continue;
      final ignored = ignore.contains(e.key);
      entries.add(
        _SortedEntry(
          e.key,
          e.value,
          overridden
              ? '内置(已覆盖)'
              : ignored
              ? '内置(已忽略)'
              : '内置',
        ),
      );
    }
  }
  var alreadySorted = true;
  if (entries.length > 1 && source != 'all') {
    for (var i = 1; i < entries.length; i++) {
      final a = entries[i - 1];
      final b = entries[i];
      if (compareTerms(a.en, a.zh, b.en, b.zh, sort) > 0) {
        alreadySorted = false;
        break;
      }
    }
  } else if (source == 'all') {
    alreadySorted = false;
  }
  if (entries.length > 1 && !alreadySorted) {
    entries.sort((a, b) => compareTerms(a.en, a.zh, b.en, b.zh, sort));
  }

  bool typeOk(String en) => switch (typeFilter) {
    'word' => termTypeOf(en) == GlossaryTermType.word,
    'phrase' => termTypeOf(en) == GlossaryTermType.phrase,
    _ => true,
  };
  bool visible(String en, String zh) => q.isEmpty || hit(en) || hit(zh);

  final rows = <_InitRow>[];
  if (!regexInvalid) {
    for (final e in entries) {
      if (!typeOk(e.en) || !visible(e.en, e.zh)) continue;
      rows.add(
        _InitRow(e.en, e.zh, e.source, hit(e.en), hit(e.zh), termTypeOf(e.en)),
      );
    }
  }
  return _GlossaryViewData(
    stats: stats,
    effectiveCount: effectiveCount,
    sorted: entries,
    rows: rows,
    regexInvalid: regexInvalid,
  );
}
/// 预排序缓存里的轻量条目：只存构造行所需的不变信息。
/// 选中态、搜索高亮等易变字段留给 _GlossaryRow 每次按需生成。
class _SortedEntry {
  final String en;
  final String zh;
  final String source;
  const _SortedEntry(this.en, this.zh, this.source);
}

/// 一行词条
class _GlossaryRow {
  final String en;
  final String zh;
  final String source; // user / 内置 / 内置(已覆盖) / 内置(已忽略)
  final bool enHit;
  final bool zhHit;
  final GlossaryTermType type;
  bool selected;
  _GlossaryRow(this.en, this.zh, this.source, this.enHit, this.zhHit, this.type)
    : selected = false;

  // 显示层缓存：滚动时行会反复 build / dispose，同一行的省略串与悬停
  // 全文预览不重复计算。key 覆盖所有会影响显示结果的因素（紧凑开关、
  // 搜索词、正则、可用宽度）；变化时整批按需失效，不做全量预算。
  String? _displayKey;
  late String _enText;
  late String _zhText;
  late String _enPreview;
  late String _zhPreview;

  (String, String, String, String) displayFor(
    String key,
    String Function(String raw, bool hit) display,
  ) {
    if (_displayKey != key) {
      _displayKey = key;
      _enText = display(en, enHit);
      _zhText = display(zh, zhHit);
      _enPreview = termFullPreview(en, label: '英文');
      _zhPreview = termFullPreview(zh, label: '中文');
    }
    return (_enText, _zhText, _enPreview, _zhPreview);
  }
}

/// 独立的行组件：
/// - 选中态在行内 setState，不会重建整页（含上万行的 ListView 与工具栏）；
/// - 滚动期间 [showTooltip] 为 false，行与按钮都不挂 Tooltip，避免鼠标
///   下方的行连续滑过时反复创建/销毁 OverlayEntry 造成滚轮卡死；
/// - 文本统一单行省略，行高固定，配合 ListView 的 itemExtent。
class _GlossaryTile extends StatefulWidget {
  final _GlossaryRow row;
  final String enText;
  final String zhText;
  final String enPreview;
  final String zhPreview;
  final String query;
  final bool regex;
  final TextStyle highlightStyle;
  final bool showTooltip;
  final bool ignored;
  final void Function(Offset globalPosition) onSecondaryTap;
  final VoidCallback onCopy;
  final VoidCallback onCopyAsUser;
  final VoidCallback onToggleIgnore;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _GlossaryTile({
    super.key,
    required this.row,
    required this.enText,
    required this.zhText,
    required this.enPreview,
    required this.zhPreview,
    required this.query,
    required this.regex,
    required this.highlightStyle,
    required this.showTooltip,
    required this.ignored,
    required this.onSecondaryTap,
    required this.onCopy,
    required this.onCopyAsUser,
    required this.onToggleIgnore,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  State<_GlossaryTile> createState() => _GlossaryTileState();
}

class _GlossaryTileState extends State<_GlossaryTile> {
  static bool _regexValid(String q) {
    try {
      RegExp(q, caseSensitive: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _highlight(String text, bool hit, bool isBuiltin) {
    final base = TextStyle(
      color: isBuiltin ? McColors.of(context).muted : null,
    );
    final q = widget.query;
    if (!hit || q.isEmpty) {
      return Text(
        text,
        style: base,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    final spans = <TextSpan>[];
    var start = 0;
    if (widget.regex && _regexValid(q)) {
      final re = RegExp(q, caseSensitive: false);
      for (final m in re.allMatches(text)) {
        if (m.start > start) {
          spans.add(TextSpan(text: text.substring(start, m.start)));
        }
        spans.add(TextSpan(text: m.group(0), style: widget.highlightStyle));
        start = m.end;
      }
    } else {
      final low = text.toLowerCase();
      final ql = q.toLowerCase();
      while (true) {
        final idx = low.indexOf(ql, start);
        if (idx < 0) break;
        if (idx > start) {
          spans.add(TextSpan(text: text.substring(start, idx)));
        }
        spans.add(
          TextSpan(
            text: text.substring(idx, idx + q.length),
            style: widget.highlightStyle,
          ),
        );
        start = idx + q.length;
      }
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start)));
    }
    return Text.rich(
      TextSpan(children: spans),
      style: base,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _withTooltip(String message, Widget child) =>
      widget.showTooltip ? Tooltip(message: message, child: child) : child;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final r = widget.row;
    final isUser = r.source == 'user';
    final isBuiltin = r.source.startsWith('内置');
    final tips = widget.showTooltip;
    return GestureDetector(
      onSecondaryTapUp: (d) => widget.onSecondaryTap(d.globalPosition),
      child: ListTile(
        dense: true,
        onTap: () => setState(() => r.selected = !r.selected),
        selected: r.selected,
        leading: Icon(
          isUser ? Icons.person_outline : Icons.menu_book,
          size: 18,
          color: isUser ? c.grass : c.muted,
        ),
        title: _withTooltip(
          widget.enPreview,
          _highlight(widget.enText, r.enHit, isBuiltin),
        ),
        subtitle: _withTooltip(
          widget.zhPreview,
          _highlight(widget.zhText, r.zhHit, isBuiltin),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              termTypeLabel(r.type),
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: r.type == GlossaryTermType.phrase ? c.gold : c.muted,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              r.source,
              style: TextStyle(fontSize: 11, color: McColors.of(context).muted),
            ),
            IconButton(
              icon: const Icon(Icons.copy_all_outlined, size: 18),
              tooltip: tips ? '复制完整词条（原文，不含省略号）' : null,
              onPressed: widget.onCopy,
            ),
            if (isBuiltin) ...[
              IconButton(
                icon: const Icon(Icons.copy, size: 18),
                tooltip: tips ? '复制为我的词条' : null,
                onPressed: widget.onCopyAsUser,
              ),
              IconButton(
                icon: Icon(
                  widget.ignored
                      ? Icons.visibility
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                tooltip: tips
                    ? (widget.ignored ? '取消忽略此内置词条' : '忽略此内置词条')
                    : null,
                onPressed: widget.onToggleIgnore,
              ),
            ] else ...[
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 18),
                tooltip: tips ? '编辑' : null,
                onPressed: widget.onEdit,
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 18),
                tooltip: tips ? '删除' : null,
                onPressed: widget.onDelete,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
