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

part 'glossary_helpers.dart';
part 'glossary_list.dart';
part 'glossary_edit.dart';
part 'glossary_translate.dart';
part 'glossary_ui_panels.dart';
part 'glossary_ui_list.dart';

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


  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) => setState(fn);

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

  /// 固定行高：ListTile(dense:true, title+subtitle) 两行约 64px；文本统一
  /// 单行省略后高度恒定，用 itemExtent 让 SliverFixedExtentList 直接按
  /// O(1) 计算滚动几何，上万行滚轮/拖拽不再逐行估算高度。
  static const double _rowHeight = 64.0;

}
