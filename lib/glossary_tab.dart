import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/about_info.dart';
import '../core/backend_factory.dart';
import '../core/builtin_glossary.dart';
import '../core/cfpa_glossary.dart';
import '../core/glossary.dart';
import '../core/glossary_audit.dart';
import '../core/openai_translate.dart';
import '../core/backup/snapshot_manager.dart';
import '../core/term_display.dart';
import '../main.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'core/async_env.dart';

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

/// 术语表管理 tab：三视图（我的/内置/全部）+ 正则检索 + 命中高亮 +
/// 维护（撤销/备份/清空/复制为我的）+ 词库内翻译 + 替换译词。
class GlossaryTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  const GlossaryTab({super.key, required this.cfg, required this.onLog});

  @override
  State<GlossaryTab> createState() => _GlossaryTabState();
}

class _GlossaryTabState extends State<GlossaryTab> {
  /// 拖拽导入词库时的高亮态。
  bool _dragOver = false;
  // 视图与检索
  String _source = 'user'; // user / builtin / all
  final TextEditingController _searchCtl = TextEditingController();
  bool _regex = false;
  bool _hideDup = false;
  String _matchInfo = '';
  // 排序与词条类型筛选（只影响显示，不改变落盘顺序）
  GlossarySort _sort = GlossarySort.enAsc;
  String _typeFilter = 'all'; // all / word / phrase
  late GlossaryStats _stats;
  // 紧凑显示：列表里的英文 / 中文过长时保留开头和结尾、中间用省略号。
  // 只是渲染层开关，词库数据、搜索、编辑、翻译、自检、落盘全部仍用原文。
  bool _compactDisplay = true;
  Timer? _searchTimer; // 输入防抖：连打字符只重建一次列表
  // 大词库滚动优化：固定行高 + 行内局部刷新 + 滚动时暂停 Tooltip。
  // 滚动过程中鼠标下方的行会不断触发 Tooltip 的 hover，频繁创建/销毁
  // OverlayEntry 是上万条列表滚轮卡顿的主要来源。
  final ScrollController _scrollCtrl = ScrollController();
  final ValueNotifier<bool> _scrolling = ValueNotifier<bool>(false);
  Timer? _scrollIdleTimer;
  // 状态栏的「生效词条数」缓存：原实现每次 setState 都把内置+用户词库
  // 合并成一个上万个键的新 Map，仅为了读 length。
  late int _effectiveCount;

  // 字母索引（通讯录式分块跳转）。只在英文升序/降序时有意义——其它排序下
  // 词条不按首字母聚集，索引栏隐藏。offset 是行号，点击时按固定行高跳转。
  final ValueNotifier<String?> _activeLetter = ValueNotifier<String?>(null);
  Map<String, int> _letterOffsets = const {};
  List<String> _letterJumpOrder = const [];

  // 新增词条输入
  final TextEditingController _enCtl = TextEditingController();
  final TextEditingController _zhCtl = TextEditingController();
  final TextEditingController _quickCtl = TextEditingController();
  // 词库试译（纯本地精确+模糊匹配，不调用任何在线后端）
  final TextEditingController _trialCtl = TextEditingController();
  String? _trialZh;
  String _trialKind = ''; // working / exact / fuzzy / miss / asis
  int _trialSeq = 0; // 递增序列号，丢弃过期的试译结果

  // 撤销栈（快照，最多 20 步）
  final List<Map<String, String>> _undoStack = [];

  // 当前列表条目
  List<_GlossaryRow> _rows = [];
  bool _translating = false;

  // 预排序缓存：词库的条目顺序在两次编辑之间不变，搜索/类型筛选只取子集。
  // 缓存住排序后的基底列表，敲搜索词时不必再给上万条命中结果重排。
  // key 覆盖所有影响顺序/成员的因素；词库内容或忽略集变化由调用方显式清空。
  String? _sortedCacheKey;
  List<_SortedEntry>? _sortedCache;

  /// 大词库首屏异步加载中（隔离计算统计/排序/行）。
  bool _initializing = false;

  /// 当前这次编辑在落盘前需要先备份磁盘上的旧词库。
  bool _backupPending = false;

  /// 词库备份 → 写盘的串行链，保证备份先于覆盖且多次编辑按顺序落盘。
  Future<void> _writeChain = Future<void>.value();

  /// 刷新序号：重计算异步返回时若已有更新请求则丢弃旧结果。
  int _refreshSeq = 0;

  /// 统计/排序缓存待重算：后台重算被更新请求打断时保持为 true，
  /// 下一次刷新会重新派发后台重算，避免沿用编辑前的旧统计与旧排序缓存。
  bool _statsDirty = false;

  @override
  void initState() {
    super.initState();
    // 恢复上次的视图偏好；枚举名做合法性校验，避免手改 config.json 导致断言崩溃。
    if (GlossarySort.values.any((s) => s.name == widget.cfg.glossarySort)) {
      _sort = GlossarySort.values.firstWhere(
        (s) => s.name == widget.cfg.glossarySort,
      );
    }
    if (const [
      'all',
      'word',
      'phrase',
    ].contains(widget.cfg.glossaryTypeFilter)) {
      _typeFilter = widget.cfg.glossaryTypeFilter;
    }
    if (widget.cfg.glossary.length >= _kHeavyGlossaryThreshold) {
      // 大词库：把统计、生效条数、排序与首屏过滤整体放到后台 isolate。
      _initializing = true;
      _stats = const GlossaryStats(
        total: 0,
        words: 0,
        phrases: 0,
        duplicateGroups: 0,
        duplicateExtra: 0,
      );
      _effectiveCount = widget.cfg.glossary.length;
      _rows = [];
      unawaited(_loadInitialHeavy());
      return;
    }
    _stats = analyzeGlossary(widget.cfg.glossary);
    _effectiveCount = _countEffective();
    _rows = _buildRows(); // 首屏即显示词条，不必先点一次筛选
    _rebuildLetterIndex();
  }

  Future<void> _loadInitialHeavy() async {
    final cfg = widget.cfg;
    final user = cfg.glossary;
    final ignore = Set<String>.of(cfg.glossaryIgnore);
    final useBuiltin = cfg.useBuiltinGlossary;
    final sort = _sort;
    final typeFilter = _typeFilter;
    final hideDup = _hideDup;
    try {
      final view = await runCpuTask(
        () => _computeGlossaryViewData(
          user: user,
          ignore: ignore,
          useBuiltin: useBuiltin,
          source: 'user',
          sort: sort,
          typeFilter: typeFilter,
          hideDup: hideDup,
          query: '',
          regex: false,
        ),
      );
      if (!mounted) return;
      setState(() {
        _stats = view.stats;
        _effectiveCount = view.effectiveCount;
        _sortedCacheKey = 'user|${sort.name}|$typeFilter|$hideDup';
        _sortedCache = view.sorted;
        _rows = [
          for (final r in view.rows)
            _GlossaryRow(r.en, r.zh, r.source, r.enHit, r.zhHit, r.type),
        ];
        _initializing = false;
      });
      _rebuildLetterIndex();
    } catch (_) {
      // 后台计算失败时退回同步路径，保证页面仍可用。
      if (!mounted) return;
      setState(() {
        _stats = analyzeGlossary(widget.cfg.glossary);
        _effectiveCount = _countEffective();
        _rows = _buildRows();
        _initializing = false;
      });
      _rebuildLetterIndex();
    }
  }

  @override
  void dispose() {
    _searchCtl.dispose();
    _enCtl.dispose();
    _zhCtl.dispose();
    _quickCtl.dispose();
    _trialCtl.dispose();
    _searchTimer?.cancel();
    _scrollIdleTimer?.cancel();
    _scrolling.dispose();
    _activeLetter.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// 滚动期间关闭行内 Tooltip，停滚约 200ms 后恢复。
  /// 用 ValueNotifier 而不是 setState，避免每帧滚动都重建整页。
  bool _onScrollNotification(ScrollNotification n) {
    _updateActiveLetter(n.metrics.pixels);
    if (n is ScrollStartNotification ||
        n is ScrollUpdateNotification ||
        n is OverscrollNotification) {
      if (!_scrolling.value) _scrolling.value = true;
      _scheduleScrollIdle();
    } else if (n is ScrollEndNotification) {
      _scheduleScrollIdle(short: true);
    }
    return false; // 不拦截，继续冒泡给 Scrollbar
  }

  void _scheduleScrollIdle({bool short = false}) {
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = Timer(Duration(milliseconds: short ? 200 : 320), () {
      if (mounted) _scrolling.value = false;
    });
  }

  // ------------------------------------------------ 检索与列表

  /// 状态栏的生效词条数：不构造十万级合并 Map，只算数字。
  int _countEffective() => widget.cfg.useBuiltinGlossary
      ? effectiveGlossaryCount(
          widget.cfg.glossary,
          ignore: widget.cfg.glossaryIgnore,
        )
      : widget.cfg.glossary.length;

  /// 词库文件本身按英文序落盘（saveGlossary 与 enAsc 比较器一致），
  /// 默认视图往往已经有序；先做一次 O(n) 检查，有序就跳过 O(n log n) 排序。
  bool _sortedAlready(List<_SortedEntry> rows) {
    for (var i = 1; i < rows.length; i++) {
      final a = rows[i - 1];
      final b = rows[i];
      if (compareTerms(a.en, a.zh, b.en, b.zh, _sort) > 0) return false;
    }
    return true;
  }

  /// 排序后的基底条目（不含搜索结果、选中态等易变信息）。
  /// 词库编辑/忽略集变化时由 [_invalidateSortedCache] 清空；其余切换
  /// （视图/排序/类型/去重）通过 key 自动失效。
  List<_SortedEntry> _sortedEntries() {
    final key = '$_source|${_sort.name}|$_typeFilter|$_hideDup';
    final cached = _sortedCache;
    if (cached != null && _sortedCacheKey == key) return cached;

    final user = widget.cfg.glossary;
    final ignore = widget.cfg.glossaryIgnore;
    final entries = <_SortedEntry>[];
    if (_source != 'builtin') {
      for (final e in user.entries) {
        if (_hideDup && builtinGlossary.containsKey(e.key)) continue;
        entries.add(_SortedEntry(e.key, e.value, 'user'));
      }
    }
    if (_source != 'user') {
      for (final e in builtinGlossary.entries) {
        final overridden = user.containsKey(e.key);
        if (_hideDup && overridden) continue;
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
    // 「全部」视图先用户词后内置词拼接，必然不有序，不做 O(n) 检查；
    // 单源视图本来就按英文序落盘，enAsc 时可以整段跳过排序。
    if (entries.length > 1 && (_source == 'all' || !_sortedAlready(entries))) {
      entries.sort((a, b) => compareTerms(a.en, a.zh, b.en, b.zh, _sort));
    }
    _sortedCacheKey = key;
    _sortedCache = entries;
    return entries;
  }

  void _invalidateSortedCache() {
    _sortedCacheKey = null;
    _sortedCache = null;
  }

  /// 词条首字母分组：A–Z，数字/符号/中文统一归到 '#'。
  String _letterOf(String en) {
    final s = en.trimLeft();
    if (s.isEmpty) return '#';
    final c = s.codeUnitAt(0);
    if (c >= 0x41 && c <= 0x5A) return String.fromCharCode(c);
    if (c >= 0x61 && c <= 0x7A) return String.fromCharCode(c - 32);
    return '#';
  }

  /// 每次列表重建后刷新索引。按 offset 升序排列，索引栏顺序与列表一致
  /// （英文升序时 #→A→Z，降序时 Z→A→#），滚动高亮也按同一顺序查找。
  void _rebuildLetterIndex() {
    final offsets = <String, int>{};
    if (_sort == GlossarySort.enAsc || _sort == GlossarySort.enDesc) {
      for (var i = 0; i < _rows.length; i++) {
        offsets.putIfAbsent(_letterOf(_rows[i].en), () => i);
      }
    }
    _letterOffsets = offsets;
    final order = offsets.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    _letterJumpOrder = List<String>.unmodifiable(order.map((e) => e.key));
    _updateActiveLetter(_scrollCtrl.hasClients ? _scrollCtrl.offset : 0);
  }

  void _updateActiveLetter(double pixels) {
    if (_letterJumpOrder.isEmpty) return;
    final idx = (pixels / _rowHeight).floor();
    String? cur;
    for (final letter in _letterJumpOrder) {
      final off = _letterOffsets[letter];
      if (off == null || off > idx) break;
      cur = letter;
    }
    if (cur != null && cur != _activeLetter.value) _activeLetter.value = cur;
  }

  void _jumpToLetter(String letter) {
    final idx = _letterOffsets[letter];
    if (idx == null || !_scrollCtrl.hasClients) return;
    final max = _scrollCtrl.position.maxScrollExtent;
    final target = (idx * _rowHeight).clamp(0.0, max < 0 ? 0.0 : max);
    _scrollCtrl.animateTo(
      target.toDouble(),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
    _activeLetter.value = letter;
  }

  List<_GlossaryRow> _buildRows() {
    final q = _searchCtl.text.trim();
    final regex = _regex && q.isNotEmpty;
    RegExp? pat;
    if (regex) {
      try {
        pat = RegExp(q, caseSensitive: false);
      } catch (_) {
        return [];
      }
    }
    final ql = q.toLowerCase();
    bool hit(String text) {
      if (q.isEmpty) return false;
      if (pat != null) return pat.hasMatch(text);
      return text.toLowerCase().contains(ql);
    }

    bool visible(String en, String zh) => q.isEmpty || hit(en) || hit(zh);

    bool typeOk(String en) => switch (_typeFilter) {
      'word' => termTypeOf(en) == GlossaryTermType.word,
      'phrase' => termTypeOf(en) == GlossaryTermType.phrase,
      _ => true,
    };

    // 基底已经按当前排序排好，搜索/类型筛选只需顺序过滤，不再重排命中集。
    // 显示排序只影响列表，词库落盘顺序仍由 saveGlossary 固定，保证 diff 稳定。
    final rows = <_GlossaryRow>[];
    for (final e in _sortedEntries()) {
      if (!typeOk(e.en) || !visible(e.en, e.zh)) continue;
      rows.add(
        _GlossaryRow(
          e.en,
          e.zh,
          e.source,
          hit(e.en),
          hit(e.zh),
          termTypeOf(e.en),
        ),
      );
    }
    return rows;
  }

  /// 空态「清空筛选」：恢复数据源/类型/搜索三项，让被筛掉的术语重新可见。
  void _resetFilters() {
    _searchCtl.clear();
    _searchTimer?.cancel();
    setState(() {
      _source = 'all';
      _typeFilter = 'all';
    });
    widget.cfg.glossaryTypeFilter = 'all';
    widget.cfg.saveConfig();
    _refresh();
  }

  /// [statsChanged] 只在词库键集合真的变化时传 true。
  /// 搜索 / 排序 / 切筛选都复用缓存统计（实测全量统计 43.7ms）。
  void _refresh({bool statsChanged = false}) {
    final seq = ++_refreshSeq;
    final selectedEn = {
      for (final r in _rows)
        if (r.selected) r.en,
    };
    final heavy = widget.cfg.glossary.length >= _kHeavyGlossaryThreshold;
    final needStats = statsChanged || _statsDirty;
    if (heavy && (needStats || _sortedCache == null)) {
      // 大词库的统计与排序对「我的 / 内置 / 全部」都放后台：
      // 全部视图合并后可达几十万条，同步排序同样会冻结主线程。
      // 先标记待重算并清空排序缓存，后台结果被更新请求打断时下一次刷新会接力。
      _statsDirty = true;
      _invalidateSortedCache();
      unawaited(_refreshHeavy(seq, selectedEn));
      return;
    }
    if (needStats) {
      _stats = analyzeGlossary(widget.cfg.glossary);
      _statsDirty = false;
      _invalidateSortedCache();
    }
    _effectiveCount = _countEffective();
    _rows = _buildRows();
    _rebuildLetterIndex();
    for (final r in _rows) {
      if (selectedEn.contains(r.en)) r.selected = true;
    }
    if (_searchCtl.text.trim().isEmpty) {
      _matchInfo = '';
    } else if (_regex && !_regexValid()) {
      _matchInfo = '正则无效';
    } else {
      _matchInfo = '命中 ${_rows.length} 条';
    }
    setState(() {});
  }

  /// 大词库编辑后的重计算：统计/生效条数/重排/筛选放后台 isolate，
  /// 回来后一次落位。序号过期说明期间又有新刷新，直接丢弃；由于入口处
  /// 已把 [_statsDirty] 置 true 并清空排序缓存，新刷新会重新派发后台重算。
  Future<void> _refreshHeavy(int seq, Set<String> selectedEn) async {
    final cfg = widget.cfg;
    final user = cfg.glossary;
    final ignore = Set<String>.of(cfg.glossaryIgnore);
    final useBuiltin = cfg.useBuiltinGlossary;
    final source = _source;
    final sort = _sort;
    final typeFilter = _typeFilter;
    final hideDup = _hideDup;
    final query = _searchCtl.text;
    final regex = _regex;
    _GlossaryViewData view;
    try {
      view = await runCpuTask(
        () => _computeGlossaryViewData(
          user: user,
          ignore: ignore,
          useBuiltin: useBuiltin,
          source: source,
          sort: sort,
          typeFilter: typeFilter,
          hideDup: hideDup,
          query: query,
          regex: regex,
        ),
      );
    } catch (_) {
      if (!mounted || seq != _refreshSeq) return;
      _stats = analyzeGlossary(widget.cfg.glossary);
      _statsDirty = false;
      _invalidateSortedCache();
      _effectiveCount = _countEffective();
      _rows = _buildRows();
      _rebuildLetterIndex();
      setState(() {});
      return;
    }
    if (!mounted || seq != _refreshSeq) return;
    _stats = view.stats;
    _statsDirty = false;
    _effectiveCount = view.effectiveCount;
    _invalidateSortedCache();
    if (!view.regexInvalid) {
      _sortedCacheKey = '$source|${sort.name}|$typeFilter|$hideDup';
      _sortedCache = view.sorted;
    }
    final q = query.trim();
    _rows = [
      for (final r in view.rows)
        _GlossaryRow(r.en, r.zh, r.source, r.enHit, r.zhHit, r.type)
          ..selected = selectedEn.contains(r.en),
    ];
    if (q.isEmpty) {
      _matchInfo = '';
    } else if (view.regexInvalid) {
      _matchInfo = '正则无效';
    } else {
      _matchInfo = '命中 ${_rows.length} 条';
    }
    _rebuildLetterIndex();
    setState(() {});
  }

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
    setState(() => _source = 'user');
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
    setState(() => _translating = true);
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
          if (mounted) setState(() {});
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
      setState(() => _translating = false);
      _refresh(statsChanged: true);
      _toast('$title 完成：成功 $added 条${skipped > 0 ? '，跳过 $skipped' : ''}');
    } catch (e) {
      if (mounted) {
        setState(() => _translating = false);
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
        setState(() {
          _trialZh = en;
          _trialKind = 'asis';
        });
      }
      return;
    }
    final seq = ++_trialSeq;
    if (mounted) {
      setState(() {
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
      setState(() {
        _trialZh = result.zh;
        _trialKind = result.kind;
      });
    } catch (e) {
      if (!mounted || seq != _trialSeq) return;
      setState(() {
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
    if (includeBuiltin) setState(() => _source = 'user');
    _refresh(statsChanged: true);
  }

  // ------------------------------------------------ UI

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return const Center(child: CircularProgressIndicator());
    }
    final c = McColors.of(context);
    return DropTarget(
      onDragEntered: (_) => setState(() => _dragOver = true),
      onDragExited: (_) => setState(() => _dragOver = false),
      onDragDone: (details) {
        setState(() => _dragOver = false);
        if (details.files.isNotEmpty) {
          unawaited(_importPath(details.files.first.path));
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          color: _dragOver
              ? c.grassSoft.withValues(alpha: 0.28)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: _dragOver ? Border.all(color: c.grass, width: 1.5) : null,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final mainContent = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildStatusBar(),
                  const SizedBox(height: 8),
                  _buildToolbar(),
                  const SizedBox(height: 8),
                  if (_dragOver)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '松开鼠标导入 .json 词库（合并到「我的词库」）',
                        style: TextStyle(fontSize: 12, color: c.grass),
                      ),
                    ),
                  _buildListView(),
                  const SizedBox(height: 8),
                  // 维护区内容增加（新增/翻译/试译）后，窄屏下可能超过列表外的
                  // 剩余高度；让它自身收缩并可滚动，避免整页 Column 溢出报错。
                  Flexible(
                    fit: FlexFit.loose,
                    child: SingleChildScrollView(child: _buildMaintenanceBar()),
                  ),
                ],
              );
              if (constraints.maxWidth < 1300) return mainContent;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: mainContent),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 244,
                    child: SingleChildScrollView(child: _buildSummarySide(c)),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// 效果图 23 右栏：当前词库构成与质量/快照摘要（只读汇总，不改业务入口）。
  Widget _buildSummarySide(McColors c) {
    final counts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    final total = counts.effective > 0 ? counts.effective : 1;
    Widget bar(String label, int value, Color color) {
      final ratio = (value / total).clamp(0.0, 1.0);
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 11, color: c.text2),
                  ),
                ),
                Text(
                  '$value',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 4,
                backgroundColor: c.line2,
                color: color,
              ),
            ),
          ],
        ),
      );
    }

    Widget infoRow(String title, String note) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ),
          Text(note, style: TextStyle(fontSize: 10.5, color: c.muted)),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '当前词库',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: c.text2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$_effectiveCount',
                key: const Key('glossary_side_effective'),
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '合并去重后的有效内置词条',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
              const SizedBox(height: 12),
              bar('我的词库', counts.user, c.grass),
              bar('CFPA 标准', counts.cfpaBuiltin, c.diamond),
              bar(
                '基础与其他内置',
                counts.baseBuiltin +
                    counts.mc1710Builtin +
                    counts.i18ndictBuiltin +
                    counts.deltaBuiltin,
                c.gold,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '质量与快照',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: c.text2,
                ),
              ),
              infoRow('词库审计', '${_stats.duplicateGroups} 组待处理'),
              Divider(height: 1, color: c.line2),
              infoRow('自动修复', '预览后应用'),
              Divider(height: 1, color: c.line2),
              infoRow('滚动快照', '最近 10 份'),
              Divider(height: 1, color: c.line2),
              infoRow('词库试译', '输入短语测试'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.grassSoft.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '批量操作：翻译、替换与忽略可在左侧列表和下方操作区完成。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.text2,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusBar() {
    final counts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    return Row(
      children: [
        Expanded(
          child: Text(
            '词库：生效 $_effectiveCount 条（基础 ${counts.baseBuiltin} + '
            'CFPA ${counts.cfpaBuiltin} + 1.7.10 ${counts.mc1710Builtin} + '
            'i18n ${counts.i18ndictBuiltin} + 增量 ${counts.deltaBuiltin} + '
            '我的 ${counts.user}）'
            '${counts.ignored > 0 ? ' · 已忽略 ${counts.ignored} 条' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '我的词库：单词 ${_stats.words} · 短语 ${_stats.phrases}'
            '${_stats.duplicateGroups > 0 ? ' · 相同词条 ${_stats.duplicateGroups} 组' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: _stats.duplicateGroups > 0
                  ? Colors.deepOrange
                  : McColors.of(context).muted,
            ),
          ),
        ),
        IconButton(
          key: const Key('glossary_source_info'),
          tooltip: '查看词库来源与合规声明',
          icon: const Icon(Icons.info_outline, size: 17),
          visualDensity: VisualDensity.compact,
          onPressed: () async {
            await showDialog<void>(
              context: context,
              builder: (_) => AlertDialog(
                title: const Text('词库来源与合规'),
                content: SizedBox(width: 520, child: _buildSourcePanel()),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  /// 来源、优先级与合规一屏可见：条数走共享计数函数，不复制 CFPA 词库。
  Widget _buildSourcePanel() {
    final counts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    final c = McColors.of(context);
    return McPanel(
      key: const Key('glossary_source_panel'),
      title: '词库来源与合规',
      note: '基础 → CFPA → 1.7.10 → i18n → 增量 → 我的（优先级递增）',
      icon: Icons.info_outline,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      child: Wrap(
        spacing: 10,
        runSpacing: 3,
        children: [
          McT('基础内置 ${counts.baseBuiltin} 条'),
          McT('CFPA 内置 ${counts.cfpaBuiltin} 条'),
          McT('1.7.10 补全 ${counts.mc1710Builtin} 条'),
          McT('i18n 补全 ${counts.i18ndictBuiltin} 条'),
          McT('增量补丁 ${counts.deltaBuiltin} 条'),
          McT('合并去重 ${counts.mergedBuiltin} 条'),
          McT('我的词库 ${counts.user} 条', bold: true),
          McT('已忽略 ${counts.ignored} 条'),
          McT('生效 ${counts.effective} 条', bold: true),
          Tooltip(
            message: kCommunityCredits,
            waitDuration: const Duration(milliseconds: 300),
            child: Text(
              'CC BY-NC-SA 4.0 · 免费非商业 · 署名 / 相同方式共享',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    // 防止 config.json 里存了未知值导致 DropdownButton 断言失败
    final fuzzyMode =
        const ['all', 'phrase', 'word'].contains(widget.cfg.fuzzyTermMode)
        ? widget.cfg.fuzzyTermMode
        : 'all';
    return Column(
      children: [
        Row(
          children: [
            const Text('词库：', style: TextStyle(fontSize: 13)),
            for (final (v, label) in [
              ('user', '我的词库'),
              ('builtin', '内置词库'),
              ('all', '全部'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(label),
                  selected: _source == v,
                  onSelected: (_) {
                    setState(() => _source = v);
                    _refresh();
                  },
                ),
              ),
            const Spacer(),
            if (_undoStack.isNotEmpty)
              TextButton.icon(
                onPressed: _undo,
                icon: const Icon(Icons.undo, size: 18),
                label: Text('撤销(${_undoStack.length})'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtl,
                decoration: const InputDecoration(
                  labelText: '搜索术语…',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  _searchTimer?.cancel();
                  _searchTimer = Timer(const Duration(milliseconds: 200), () {
                    if (mounted) _refresh();
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            FilterChip(
              label: const Text('正则'),
              selected: _regex,
              onSelected: (v) {
                setState(() => _regex = v);
                _refresh();
              },
            ),
            const SizedBox(width: 8),
            FilterChip(
              label: const Text('🚫 隐藏重复'),
              selected: _hideDup,
              onSelected: (v) {
                setState(() => _hideDup = v);
                _refresh();
              },
            ),
            const SizedBox(width: 8),
            Tooltip(
              message:
                  '只影响列表显示：列表行固定单行高度，过长时按窗口宽度首尾保留、'
                  '中间用省略号；关闭后显示全文开头，超出部分在行尾省略。\n'
                  '词库内容与词库文件不做任何改动。'
                  '搜索时只显示命中附近的片段；悬停看全文，右键或复制按钮可复制完整原文。',
              child: FilterChip(
                label: const Text('紧凑显示'),
                selected: _compactDisplay,
                onSelected: (v) => setState(() => _compactDisplay = v),
              ),
            ),
            const SizedBox(width: 8),
            if (_matchInfo.isNotEmpty)
              Text(
                _matchInfo,
                style: TextStyle(
                  fontSize: 12,
                  color: McColors.of(context).muted,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('类型：', style: TextStyle(fontSize: 13)),
            for (final (v, label) in [
              ('all', '全部'),
              ('word', '单词'),
              ('phrase', '短语'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(label, style: const TextStyle(fontSize: 12)),
                  selected: _typeFilter == v,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    setState(() => _typeFilter = v);
                    widget.cfg.glossaryTypeFilter = v;
                    widget.cfg.saveConfig();
                    _refresh();
                  },
                ),
              ),
            const Text('排序：', style: TextStyle(fontSize: 13)),
            SizedBox(
              width: 150,
              child: DropdownButton<GlossarySort>(
                isExpanded: true,
                isDense: true,
                value: _sort,
                underline: const SizedBox.shrink(),
                items: [
                  for (final s in GlossarySort.values)
                    DropdownMenuItem(
                      value: s,
                      child: Text(
                        glossarySortLabel(s),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _sort = v);
                  widget.cfg.glossarySort = v.name;
                  widget.cfg.saveConfig();
                  _refresh();
                },
              ),
            ),
            const Tooltip(
              message: '控制哪些类型的词条参与「模糊子短语替换」；精确匹配始终不受影响',
              child: Text('模糊匹配：', style: TextStyle(fontSize: 13)),
            ),
            SizedBox(
              width: 96,
              child: DropdownButton<String>(
                isExpanded: true,
                isDense: true,
                value: fuzzyMode,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(
                    value: 'all',
                    child: Text('全部', style: TextStyle(fontSize: 12)),
                  ),
                  DropdownMenuItem(
                    value: 'phrase',
                    child: Text('仅短语', style: TextStyle(fontSize: 12)),
                  ),
                  DropdownMenuItem(
                    value: 'word',
                    child: Text('仅单词', style: TextStyle(fontSize: 12)),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => widget.cfg.fuzzyTermMode = v);
                  widget.cfg.saveConfig();
                  final label = switch (v) {
                    'phrase' => '仅短语',
                    'word' => '仅单词',
                    _ => '全部',
                  };
                  widget.onLog('模糊替换范围已设为「$label」。');
                },
              ),
            ),
            OutlinedButton.icon(
              onPressed: _showAudit,
              icon: const Icon(Icons.health_and_safety_outlined, size: 18),
              label: const Text('词库自检'),
            ),
          ],
        ),
      ],
    );
  }

  /// 固定行高：ListTile(dense:true, title+subtitle) 两行约 64px；文本统一
  /// 单行省略后高度恒定，用 itemExtent 让 SliverFixedExtentList 直接按
  /// O(1) 计算滚动几何，上万行滚轮/拖拽不再逐行估算高度。
  static const double _rowHeight = 64.0;

  Widget _buildListView() {
    if (_rows.isEmpty) {
      final q = _searchCtl.text.trim();
      final filtered = q.isNotEmpty || _typeFilter != 'all' || _source != 'all';
      // 数据源本身是否有词：按当前视图判断，不能用 effectiveCount（含内置，
      // 即使「我的词条」为空也 >0），否则空词库会误报「没有匹配的术语」。
      final sourceEmpty = switch (_source) {
        'user' => widget.cfg.glossary.isEmpty,
        'builtin' => builtinGlossary.isEmpty,
        _ => widget.cfg.glossary.isEmpty && builtinGlossary.isEmpty,
      };
      return Expanded(
        child: McEmpty(
          sourceEmpty ? '词库还没有术语' : '没有匹配的术语',
          icon: Icons.translate_outlined,
          child: filtered && !sourceEmpty
              ? OutlinedButton.icon(
                  onPressed: _resetFilters,
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
                  label: const Text('清空筛选'),
                )
              : null,
        ),
      );
    }
    return Expanded(
      child: Card(
        margin: EdgeInsets.zero,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // 扣掉 leading 图标、行尾徽标/按钮和内边距，得到两行文字的可用宽度。
            var textWidth = constraints.maxWidth - 300;
            if (textWidth < 160) textWidth = 160;
            final q = _searchCtl.text.trim();
            final searching = q.isNotEmpty;
            // 显示串缓存 key：任一影响因素变化时整批失效，行内按需重算。
            final displayKey =
                '$_compactDisplay|$q|$_regex|${textWidth.round()}';

            // 只影响显示：完整模式给全文；紧凑模式下命中行给「命中附近片段」，
            // 其余按窗口宽度首尾保留、中间省略。任何模式都不改词库数据。
            String display(String raw, bool hit) {
              if (!_compactDisplay) return flattenTermForDisplay(raw);
              if (searching && hit) {
                return termSearchSnippet(
                  raw,
                  query: q,
                  regex: _regex,
                  availableWidth: textWidth,
                );
              }
              return elideTermMiddleForWidth(raw, availableWidth: textWidth);
            }

            final scheme = Theme.of(context).colorScheme;
            final highlightStyle = TextStyle(
              backgroundColor: scheme.primaryContainer,
              color: scheme.onPrimaryContainer,
              fontWeight: FontWeight.bold,
            );

            final letterRailVisible = _letterJumpOrder.isNotEmpty;
            return Stack(
              children: [
                Scrollbar(
                  controller: _scrollCtrl,
                  thumbVisibility: true,
                  thickness: 10,
                  radius: const Radius.circular(5),
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScrollNotification,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _scrolling,
                      builder: (context, scrolling, _) => ListView.builder(
                        controller: _scrollCtrl,
                        // 给右侧字母索引留出空间，避免行尾按钮被遮挡。
                        padding: EdgeInsets.only(
                          right: letterRailVisible ? 30 : 0,
                        ),
                        itemCount: _rows.length,
                        itemExtent: _rowHeight,
                        addAutomaticKeepAlives: false,
                        addSemanticIndexes: false,
                        itemBuilder: (context, i) {
                          final r = _rows[i];
                          final t = r.displayFor(displayKey, display);
                          return _GlossaryTile(
                            key: ValueKey<String>('${r.source}|${r.en}'),
                            row: r,
                            enText: t.$1,
                            zhText: t.$2,
                            enPreview: t.$3,
                            zhPreview: t.$4,
                            query: q,
                            regex: _regex,
                            highlightStyle: highlightStyle,
                            showTooltip: !scrolling,
                            ignored: widget.cfg.glossaryIgnore.contains(r.en),
                            onSecondaryTap: (pos) =>
                                _showRowMenu(context, pos, r),
                            onCopy: () => _copyFullEntry(r, 'pair'),
                            onCopyAsUser: () => _copyAsUser(r),
                            onToggleIgnore: () => _toggleIgnore(r),
                            onEdit: () => _editEntry(r),
                            onDelete: () => _deleteEntry(r),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                if (letterRailVisible)
                  _buildLetterRail(context, constraints.maxHeight),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 通讯录式字母索引：贴在列表右侧，点字母跳到该分组首行，滚动时高亮当前组。
  /// [availableHeight] 来自 LayoutBuilder，保证矮窗口下索引栏不会溢出。
  Widget _buildLetterRail(BuildContext context, double availableHeight) {
    if (_letterJumpOrder.isEmpty) return const SizedBox.shrink();
    final c = McColors.of(context);
    const perLetter = 20.0;
    // 极矮窗口下 availableHeight - 16 可能为负；clamp 的 min > max 会抛
    // ArgumentError，这里先夹到 0 再收紧，保证索引栏只会缩成 0 高度。
    final maxRail = availableHeight > 16 ? availableHeight - 16 : 0.0;
    if (maxRail <= 0) return const SizedBox.shrink();
    final railHeight = (_letterJumpOrder.length * perLetter).clamp(
      0.0,
      maxRail,
    );
    return Positioned(
      right: 12,
      top: (availableHeight - railHeight) / 2,
      child: SizedBox(
        height: railHeight,
        child: ValueListenableBuilder<String?>(
          valueListenable: _activeLetter,
          builder: (context, active, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (final letter in _letterJumpOrder)
                Expanded(
                  child: InkWell(
                    key: ValueKey<String>('letter_rail_$letter'),
                    onTap: () => _jumpToLetter(letter),
                    borderRadius: BorderRadius.circular(4),
                    child: Center(
                      child: Text(
                        letter,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1,
                          fontWeight: active == letter
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: active == letter ? c.grass : c.text2,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  bool _regexValid() {
    try {
      RegExp(_searchCtl.text.trim(), caseSensitive: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _buildMaintenanceBar() {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 窄窗口下自动换行，避免 5 个按钮把这一行撑出横向溢出。
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('新增'),
                ),
                OutlinedButton.icon(
                  onPressed: _clearUser,
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: const Text('清空我的词库'),
                ),
                OutlinedButton.icon(
                  onPressed: _import,
                  icon: const Icon(Icons.file_open_outlined),
                  label: const Text('导入 JSON 合并'),
                ),
                Tooltip(
                  message:
                      '软件已内置 CFPA 标准译名；导入更新的资源包可覆盖内置词条。'
                      '词条来自 CFPA 社区项目（CC BY-NC-SA 4.0），鸣谢全体译者',
                  child: OutlinedButton.icon(
                    onPressed: _importCfpa,
                    icon: const Icon(Icons.public),
                    label: const Text('导入 CFPA 资源包'),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _export,
                  icon: const Icon(Icons.save_alt),
                  label: const Text('导出我的词库'),
                ),
                OutlinedButton.icon(
                  onPressed: _loadGlossaryFile,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('词库文件…'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _enCtl,
                    decoration: const InputDecoration(
                      labelText: '英文术语',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _zhCtl,
                    decoration: const InputDecoration(
                      labelText: '中文翻译',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: _translating
                      ? null
                      : () => _startTranslate([
                          for (final r in _selectedRows()) r.en,
                        ], '翻译选中'),
                  icon: const Icon(Icons.translate),
                  label: const Text('翻译选中'),
                ),
                OutlinedButton.icon(
                  onPressed: _translating
                      ? null
                      : () => _startTranslate([
                          for (final r in _visibleRows()) r.en,
                        ], '翻译全部可见'),
                  icon: const Icon(Icons.translate),
                  label: const Text('翻译全部可见'),
                ),
                OutlinedButton.icon(
                  onPressed: _replaceDialog,
                  icon: const Icon(Icons.find_replace),
                  label: const Text('🔁 替换译词'),
                ),
                SizedBox(
                  width: 160,
                  child: TextField(
                    controller: _quickCtl,
                    decoration: const InputDecoration(
                      labelText: '快速翻译',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (v) {
                      _quickTranslate(v);
                      _quickCtl.clear();
                    },
                  ),
                ),
                OutlinedButton(
                  onPressed: _translating
                      ? null
                      : () {
                          _quickTranslate(_quickCtl.text);
                          _quickCtl.clear();
                        },
                  child: const Text('翻译并加入'),
                ),
              ],
            ),
            const Divider(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 260,
                  child: TextField(
                    key: const Key('glossary_trial_input'),
                    controller: _trialCtl,
                    decoration: const InputDecoration(
                      labelText: '词库试译（仅本地，不联网）',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _glossaryTrial(),
                  ),
                ),
                FilledButton.tonalIcon(
                  key: const Key('glossary_trial_button'),
                  onPressed: _glossaryTrial,
                  icon: const Icon(Icons.manage_search),
                  label: const Text('试译'),
                ),
                OutlinedButton.icon(
                  key: const Key('glossary_trial_add_button'),
                  onPressed:
                      (_trialZh != null &&
                          _trialZh!.isNotEmpty &&
                          _trialKind != 'asis')
                      ? _trialAddToUser
                      : null,
                  icon: const Icon(Icons.add),
                  label: const Text('加入我的词库'),
                ),
              ],
            ),
            if (_trialKind.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  key: const Key('glossary_trial_result'),
                  _trialResultLabel(),
                  style: TextStyle(
                    fontSize: 12,
                    color: _trialKind == 'miss'
                        ? Colors.grey
                        : Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              '提示：内置词库（${builtinGlossary.length} 条）只读且自动套用；'
              '「复制为我的词条」可覆盖内置译名，「忽略」可让某条内置词不再套用。'
              '列表默认紧凑显示（只隐藏显示、不改词库）；悬停看全文，右键或复制按钮可复制完整原文。',
              style: TextStyle(fontSize: 12, color: McColors.of(context).muted),
            ),
          ],
        ),
      ),
    );
  }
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
