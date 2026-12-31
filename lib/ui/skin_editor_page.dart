/// 皮肤编辑器：加载皮肤库 / 文件夹里的现成皮肤 PNG，智能换色 + 逐格微调。
///
/// 与「手动绘制器」的区别：
/// - 手动绘制从空白（或当前预览）开始，靠画笔一格格画；
/// - 本页以**已有的完整皮肤**为底，核心动作是「智能换色」——点一下某个颜色，
///   全图同色系的像素（含明暗阴影变体）一起换成新颜色，且保留明暗层次。
///   画笔/填充只作为换色后的细节补救。
///
/// 两个图层：皮肤（64×64）与可选披风（真实 64×32，内部放 64×64 缓冲前 32 行）。
/// 载入皮肤库条目时若带披风（capeFileName）会一并载入；切层后换色/取色作用于
/// 当前层。导出时两层各自编码，回传给生成器一起保存。
///
/// 来源两条：皮肤库（SkinLibrary.shared）、本地单个 PNG（FilePicker）。
/// 导出后由调用方复用皮肤生成器的「保存并启用」链路（写库 + setCurrent）。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../launcher/pixel_skin_painter.dart' show kOuterBlocks;
import '../launcher/skin_service.dart' show SkinLibrary, SkinEntry, SkinModel;
import 'color_picker_dialog.dart';
import 'pixel_checker.dart';
import 'draggable_app_bar.dart';
import 'manual_skin_painter_page.dart'
    show PaintRegion, kBaseRegions, ManualSkinPainterPage, ManualPaintResult;
import 'skin_draft_store.dart';
import 'skin_history_strip.dart';
import 'skin_edit_layers.dart';
import 'skin_edit_preview.dart';
import 'theme.dart';
import 'uv_paint_ops.dart';
import 'wheel_scroll.dart';

part 'skin_editor_io.dart';
part 'skin_editor_ops.dart';
part 'skin_editor_ui_canvas.dart';
part 'skin_editor_ui_tools.dart';
part 'skin_editor_painter.dart';

/// 皮肤编辑结果。
class SkinEditResult {
  final Uint8List? png;
  final String name;

  /// 编辑后的披风 PNG（64×32）；为空表示这次没有披风。
  final Uint8List? capePng;

  /// 皮肤模型（随库条目带回，保存时沿用，避免 slim 被存成 classic）。
  final SkinModel model;

  /// 非空表示这是页签导航而不是「用这张」：library / craft / account。
  final String? action;

  const SkinEditResult(
    this.png, {
    required this.name,
    this.capePng,
    this.model = SkinModel.classic,
    this.action,
  });
}

final SkinEditResult kSkinEditNavLibrary =
    const SkinEditResult(null, name: '', action: 'library');
final SkinEditResult kSkinEditNavCraft =
    const SkinEditResult(null, name: '', action: 'craft');
final SkinEditResult kSkinEditNavAccount =
    const SkinEditResult(null, name: '', action: 'account');

/// 加载来源。
enum _LoadSource { library, folder }

class SkinEditorPage extends StatefulWidget {
  const SkinEditorPage({
    super.key,
    required this.dataDir,
    this.initialPng,
    this.initialCapePng,
    this.initialModel = SkinModel.classic,
    this.onWarn,
  });

  /// 皮肤库根目录（dataDir/skins）。
  final String dataDir;

  /// 进入时如果已有皮肤（生成器当前预览），可作为「当前皮肤」快捷载入。
  final Uint8List? initialPng;

  /// 当前已有的披风 PNG（若生成器当前结果带披风）。
  final Uint8List? initialCapePng;

  final SkinModel initialModel;
  final void Function(String)? onWarn;

  @override
  State<SkinEditorPage> createState() => _SkinEditorPageState();
}

class _SkinEditorPageState extends State<SkinEditorPage> {
  Uint8List? _skinPixels; // 64×64×4 RGBA
  Uint8List? _capePixels; // 64×64×4 RGBA，仅前 32 行有效；null = 无披风
  SkinEditLayer _layer = SkinEditLayer.skin;
  SkinModel _model = SkinModel.classic;
  String _skinName = '';

  /// 当前编辑层的像素。换色/取色/画布都读它，切层只需改 [_layer]。
  Uint8List? get _pixels =>
      _layer == SkinEditLayer.cape ? _capePixels : _skinPixels;

  void _setActivePixels(Uint8List v) {
    if (_layer == SkinEditLayer.cape) {
      _capePixels = v;
    } else {
      _skinPixels = v;
    }
  }

  // ===== 来源 =====
  late final SkinLibrary _library;
  List<SkinEntry> _entries = const [];
  _LoadSource _loadSource = _LoadSource.library;
  SkinEntry? _selectedEntry;

  // ===== 换色工具 =====
  Color? _sourceColor; // 点击画布取的源色
  Color _targetColor = const Color(0xFF2266CC);
  double _hueTolerance = 22;
  double _saturationTolerance = 0.20;
  bool _limitToRegion = true; // 默认限定当前部位，避免肤色/暖色衣服互伤

  /// 当前聚焦部位（null = 全图）。仅皮肤层有意义。
  PaintRegion? _focus;

  /// 最近从皮肤提取的主色（供一键选源色）。
  List<({Color color, int count})> _dominants = const [];

  final List<Uint8List> _undo = [];
  final List<Uint8List> _redo = [];
  // 与撤销栈同步的披风快照：只有「披风联动换色」改动披风时才有值。
  final List<Uint8List?> _undoCape = [];
  final List<Uint8List?> _redoCape = [];
  static const int _undoLimit = 40;

  /// 皮肤层换色时把同色系替换同步应用到披风。
  bool _linkCapeRecolor = false;

  bool _busy = false;
  String _status = '';

  // ===== 草稿自动保存 / 未保存提醒 =====
  SkinDraft? _draft;
  Timer? _draftTimer;
  bool _dirty = false;
  String _draftStatus = '';

  // ===== 换色预览 / 原图对比 =====
  /// 当前源色/容差/部位下会被换色命中的掩码，用于画布高亮与格数提示。
  Uint8List? _recolorMask;
  int _recolorCount = 0;

  /// 载入时的原始像素，供「对比原图」查看（不随编辑变化）。
  Uint8List? _origSkinPixels;
  Uint8List? _origCapePixels;
  bool _showOriginal = false;

  // ===== 实时预览 =====
  Uint8List? _previewPng;
  Uint8List? _capePreviewPng;
  String _previewKey = '';

  @override
  void initState() {
    super.initState();
    _library = SkinLibrary.shared(widget.dataDir);
    _model = widget.initialModel;
    _loadLibrary();
    if (widget.initialPng != null) {
      _decodeInto(widget.initialPng!, layer: SkinEditLayer.skin,
          currentOnly: true);
    }
    if (widget.initialCapePng != null) {
      _decodeInto(widget.initialCapePng!, layer: SkinEditLayer.cape);
    }
    if (widget.initialPng == null) {
      SkinDraftStore.load(slot: 'editor').then((d) {
        if (mounted && d != null) setState(() => _draft = d);
      });
    }
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoStep,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoStep,
        const SingleActivator(LogicalKeyboardKey.keyZ,
            control: true, shift: true): _redoStep,
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: !_dirty,
          onPopInvokedWithResult: _handleBack,
          child: Scaffold(
          backgroundColor: c.page,
          appBar: DraggableAppBar(
            title: Row(
              children: [
                TextButton.icon(
                  key: const Key('skin_edit_back_library'),
                  onPressed: () => _leaveEditor(kSkinEditNavLibrary),
                  icon: const Icon(Icons.chevron_left_rounded, size: 18),
                  label: const Text('返回皮肤库'),
                  style: TextButton.styleFrom(
                    foregroundColor: c.text2,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    textStyle: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '角色与皮肤',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '从皮肤库或文件夹载入 PNG，选择图层后替换颜色。',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                key: const Key('skin_edit_compare'),
                tooltip: _showOriginal ? '返回当前编辑结果' : '对比原图（只读）',
                onPressed: (_layer == SkinEditLayer.skin
                            ? _origSkinPixels
                            : _origCapePixels) ==
                        null
                    ? null
                    : _toggleCompare,
                icon: Icon(_showOriginal
                    ? Icons.visibility
                    : Icons.compare),
              ),
              IconButton(
                key: const Key('skin_edit_undo'),
                tooltip: '撤销（Ctrl+Z）',
                onPressed: _undo.isEmpty ? null : _undoStep,
                icon: const Icon(Icons.undo),
              ),
              IconButton(
                key: const Key('skin_edit_redo'),
                tooltip: '重做（Ctrl+Y）',
                onPressed: _redo.isEmpty ? null : _redoStep,
                icon: const Icon(Icons.redo),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: FilledButton.icon(
                  key: const Key('skin_edit_use'),
                  onPressed: _skinPixels == null || _busy ? null : _useIt,
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('用这张'),
                ),
              ),
            ],
          ),
          body: LayoutBuilder(
            builder: (ctx, cons) {
              final isWide = cons.maxWidth >= 760;
              return Column(
                children: [
                  _editorTabs(c),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
                      child: isWide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                    flex: 5,
                                    child: _buildCanvasColumn(c, cons)),
                                const SizedBox(width: 16),
                                Expanded(
                                  flex: 4,
                                  child: Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: c.card,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: c.line2.withValues(alpha: 0.7),
                                      ),
                                      boxShadow: const [
                                        BoxShadow(
                                          color: Color(0x0F2B547D),
                                          blurRadius: 18,
                                          offset: Offset(0, 8),
                                        ),
                                      ],
                                    ),
                                    child: _buildTools(c),
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _buildCanvasColumn(c, cons),
                                const SizedBox(height: 16),
                                Container(
                                  padding: const EdgeInsets.all(14),
                                  decoration: BoxDecoration(
                                    color: c.card,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: c.line2),
                                  ),
                                  child: _buildTools(c),
                                ),
                              ],
                            ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        ),
      ),
    );
  }
}
