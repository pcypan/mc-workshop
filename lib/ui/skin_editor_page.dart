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

  void _scheduleDraftSave() {
    _dirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () async {
      final s = await _exportLayer(SkinEditLayer.skin);
      if (s == null) return;
      final c = _capePixels == null ? null : await _exportLayer(SkinEditLayer.cape);
      final ok = await SkinDraftStore.save(
          skinPng: s, capePng: c, slot: 'editor');
      if (mounted && ok) setState(() => _draftStatus = '草稿已自动保存');
    });
  }

  Future<void> _restoreDraft() async {
    final d = _draft;
    if (d == null) return;
    final skin = await decodeLayerPng(d.skinPng, SkinEditLayer.skin);
    if (skin == null || !mounted) return;
    final cape = d.capePng == null
        ? null
        : await decodeLayerPng(d.capePng!, SkinEditLayer.cape);
    if (!mounted) return;
    setState(() {
      _skinPixels = skin;
      _capePixels = cape;
      _layer = SkinEditLayer.skin;
      _undo.clear();
      _redo.clear();
      _undoCape.clear();
      _redoCape.clear();
      _draft = null;
      _dirty = true;
      _sourceColor = null;
      _focus = null;
      _showOriginal = false;
      _dominants = extractDominantColors(skin);
      _recomputeMaskInSetState();
      _status = '已恢复上次换色草稿（尚未应用回生成器）';
    });
    _refreshPreview();
  }

  Future<void> _handleBack(bool didPop, Object? result) async {
    if (didPop) return;
    await _leaveEditor(null);
  }

  /// 离开编辑器并回传导航目标；有未应用修改时先确认，避免直接丢掉换色结果。
  Future<void> _leaveEditor(SkinEditResult? result) async {
    if (_dirty) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('还有未应用的修改'),
          content: const Text('直接离开会丢失当前换色结果；草稿已自动暂存，下次打开空白编辑器可恢复。'),
          actions: [
            TextButton(
              key: const Key('skin_edit_leave_cancel'),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('继续编辑'),
            ),
            TextButton(
              key: const Key('skin_edit_leave_confirm'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('放弃修改并离开'),
            ),
          ],
        ),
      );
      if (leave != true || !mounted) return;
      setState(() => _dirty = false);
    }
    if (mounted) Navigator.of(context).pop(result);
  }

  Future<void> _loadLibrary() async {
    try {
      await _library.load();
      if (!mounted) return;
      setState(() => _entries = _library.entries);
    } catch (e) {
      widget.onWarn?.call('读取皮肤库失败：$e');
    }
  }

  /// PNG 字节 → 指定层的 64×64 缓冲（披风只填前 32 行）。
  Future<void> _decodeInto(Uint8List png,
      {required SkinEditLayer layer, bool currentOnly = false}) async {
    setState(() => _busy = true);
    try {
      final out = await decodeLayerPng(png, layer);
      if (out == null || !mounted) return;
      setState(() {
        if (layer == SkinEditLayer.cape) {
          _capePixels = out;
          _origCapePixels = Uint8List.fromList(out);
        } else {
          _skinPixels = out;
          _origSkinPixels = Uint8List.fromList(out);
        }
        _undo.clear();
        _redo.clear();
        _focus = null;
        _sourceColor = null;
        _layer = layer;
        _showOriginal = false;
        _dominants = extractDominantColors(out);
        _recomputeMaskInSetState();
        if (currentOnly) {
          _status = '已载入当前皮肤，可点画布取色后换色';
        }
      });
      await _refreshPreview();
    } catch (e) {
      widget.onWarn?.call('解码皮肤失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 从皮肤库载入一条；带披风则一并载入。
  Future<void> _loadEntry(SkinEntry e) async {
    final file =
        File('${_library.rootDir}${Platform.pathSeparator}${e.fileName}');
    if (!file.existsSync()) {
      widget.onWarn?.call('皮肤文件不存在：${e.fileName}');
      return;
    }
    setState(() {
      _selectedEntry = e;
      _skinName = e.name;
      _model = e.model;
    });
    await _decodeInto(await file.readAsBytes(), layer: SkinEditLayer.skin);
    if (e.capeFileName.isNotEmpty) {
      final capeFile =
          File('${_library.rootDir}${Platform.pathSeparator}${e.capeFileName}');
      if (capeFile.existsSync()) {
        await _decodeInto(await capeFile.readAsBytes(),
            layer: SkinEditLayer.cape);
      }
    } else if (mounted) {
      setState(() {
        _capePixels = null;
        _origCapePixels = null;
        _capePreviewPng = null;
        _layer = SkinEditLayer.skin;
        _sourceColor = null;
        _showOriginal = false;
        _recomputeMaskInSetState();
      });
    }
    if (mounted) {
      final withCape = e.capeFileName.isNotEmpty && _capePixels != null;
      setState(() =>
          _status = '已载入「${e.name}」${withCape ? '（含披风）' : ''}');
    }
  }

  /// 从单个 PNG 载入皮肤，或单独追加一张披风。
  Future<void> _pickFromFolder({bool cape = false}) async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png'],
      allowMultiple: false,
      dialogTitle: cape ? '选择披风 PNG（64×32）' : '选择皮肤 PNG',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    final file = File(path);
    if (!file.existsSync()) return;
    if (!cape) {
      setState(() {
        _selectedEntry = null;
        _skinName = file.uri.pathSegments.last.replaceFirst(RegExp(r'\.png$'), '');
      });
    }
    final layer = cape ? SkinEditLayer.cape : SkinEditLayer.skin;
    await _decodeInto(await file.readAsBytes(), layer: layer);
    if (mounted) {
      setState(() => _status = cape
          ? '已载入披风：${file.uri.pathSegments.last}'
          : '已载入本地文件：${file.uri.pathSegments.last}');
    }
  }

  void _switchLayer(SkinEditLayer to) {
    if (to == SkinEditLayer.cape && _capePixels == null) {
      widget.onWarn?.call('当前皮肤没有披风，请先点「载入披风 PNG」。');
      return;
    }
    setState(() {
      _layer = to;
      _focus = null;
      _sourceColor = null;
      _undo.clear();
      _redo.clear();
      _showOriginal = false;
      final p = _pixels;
      if (p != null) _dominants = extractDominantColors(p);
      _recomputeMaskInSetState();
      _status = '当前编辑：${to.label}';
    });
  }

  // ===== 撤销 / 重做 =====
  void _pushUndo({bool includeCape = false}) {
    final p = _pixels;
    if (p == null) return;
    _undo.add(Uint8List.fromList(p));
    _undoCape.add(includeCape && _capePixels != null
        ? Uint8List.fromList(_capePixels!)
        : null);
    if (_undo.length > _undoLimit) {
      _undo.removeAt(0);
      if (_undoCape.isNotEmpty) _undoCape.removeAt(0);
    }
    _redo.clear();
    _redoCape.clear();
  }

  void _undoStep() {
    if (_undo.isEmpty || _pixels == null) return;
    setState(() {
      _showOriginal = false;
      _redo.add(Uint8List.fromList(_pixels!));
      final undoCape = _undoCape.isEmpty ? null : _undoCape.removeLast();
      _redoCape.add(undoCape != null && _capePixels != null
          ? Uint8List.fromList(_capePixels!)
          : null);
      _setActivePixels(Uint8List.fromList(_undo.removeLast()));
      if (undoCape != null) _capePixels = Uint8List.fromList(undoCape);
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  void _redoStep() {
    if (_redo.isEmpty || _pixels == null) return;
    setState(() {
      _showOriginal = false;
      _undo.add(Uint8List.fromList(_pixels!));
      final redoCape = _redoCape.isEmpty ? null : _redoCape.removeLast();
      _undoCape.add(redoCape != null && _capePixels != null
          ? Uint8List.fromList(_capePixels!)
          : null);
      _setActivePixels(Uint8List.fromList(_redo.removeLast()));
      if (redoCape != null) _capePixels = Uint8List.fromList(redoCape);
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  // ===== 换色 =====
  UvRect? get _bounds => _focus == null
      ? null
      : UvRect(_focus!.x, _focus!.y, _focus!.w, _focus!.h);

  /// 点击画布取色：作为换色源色。
  void _pickSource(int gx, int gy) {
    final p = _pixels;
    if (p == null) return;
    if (_showOriginal) {
      widget.onWarn?.call('当前显示原图（对比模式），关闭对比后再取色。');
      return;
    }
    final i = (gy * 64 + gx) * 4;
    if (p[i + 3] == 0) {
      widget.onWarn?.call('这个格是透明的，取不到颜色。');
      return;
    }
    setState(() {
      _showOriginal = false;
      _sourceColor = Color.fromARGB(255, p[i], p[i + 1], p[i + 2]);
      _recomputeMaskInSetState();
      _status = '已取源色，选目标颜色后点「应用换色」';
    });
  }

  /// 在 setState 内重算换色预览掩码。
  void _recomputeMaskInSetState() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null || _showOriginal) {
      _recolorMask = null;
      _recolorCount = 0;
      return;
    }
    final m = recolorMatchMask(
      p,
      source: src,
      hueTolerance: _hueTolerance,
      saturationTolerance: _saturationTolerance,
      bounds: _limitToRegion ? _bounds : null,
    );
    _recolorMask = m;
    _recolorCount = countMask(m);
  }

  void _applyRecolor() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null) {
      widget.onWarn?.call('请先在画布上点一下要改的颜色（取源色）。');
      return;
    }
    final linkCape = _linkCapeRecolor &&
        _layer == SkinEditLayer.skin &&
        _capePixels != null;
    _pushUndo(includeCape: linkCape);
    final changed = recolorFamily(
      p,
      source: src,
      target: _targetColor,
      hueTolerance: _hueTolerance,
      saturationTolerance: _saturationTolerance,
      bounds: _limitToRegion ? _bounds : null,
    );
    var capeChanged = 0;
    if (linkCape) {
      capeChanged = recolorFamily(
        _capePixels!,
        source: src,
        target: _targetColor,
        hueTolerance: _hueTolerance,
        saturationTolerance: _saturationTolerance,
      );
    }
    setState(() {
      _dominants = extractDominantColors(p);
      _recomputeMaskInSetState();
      _status = changed == 0
          ? '没有匹配的像素：试试放宽色相容差，或关掉「只换当前部位」'
          : '已换色 $changed 格（${_layer.label}'
              '${_limitToRegion && _focus != null ? ' · ${_focus!.name}' : ''}）'
              '${linkCape ? ' · 披风联动换色 $capeChanged 格' : ''}';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  /// 精确替换：只换与源色完全相同的格，不走色系容差。
  void _applyExactReplace() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null) {
      widget.onWarn?.call('请先取源色。');
      return;
    }
    final linkCape = _linkCapeRecolor &&
        _layer == SkinEditLayer.skin &&
        _capePixels != null;
    _pushUndo(includeCape: linkCape);
    final changed = replaceColor(
      p,
      from: src,
      to: _targetColor,
      bounds: _limitToRegion ? _bounds : null,
    );
    final capeChanged = linkCape
        ? replaceColor(_capePixels!, from: src, to: _targetColor)
        : 0;
    setState(() {
      _dominants = extractDominantColors(p);
      _recomputeMaskInSetState();
      _status = changed == 0 && capeChanged == 0
          ? '没有与源色完全相同的像素'
          : '已精确替换 $changed 格'
              '${linkCape ? ' · 披风 $capeChanged 格' : ''}';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  void _toggleCompare() {
    if (_layer == SkinEditLayer.skin && _origSkinPixels == null) return;
    if (_layer == SkinEditLayer.cape && _origCapePixels == null) return;
    setState(() {
      _showOriginal = !_showOriginal;
      _recomputeMaskInSetState();
      _status = _showOriginal ? '正在显示原图（对比模式，只读）' : '已回到当前编辑结果';
    });
  }

  /// 历史快照：撤销栈（旧→新）+ 当前态。
  List<Uint8List> get _historySnapshots => [
        ..._undo,
        if (_pixels != null) Uint8List.fromList(_pixels!),
      ];

  /// 点历史缩略图回到那一步（末尾当前态无需操作）。
  void _restoreHistory(int i) {
    if (i >= _undo.length || _pixels == null) return;
    setState(() {
      _showOriginal = false;
      _redo.add(Uint8List.fromList(_pixels!));
      _redoCape.add(null);
      final target = Uint8List.fromList(_undo[i]);
      _undo.removeRange(i, _undo.length);
      if (_undoCape.length > i) _undoCape.removeRange(i, _undoCape.length);
      _setActivePixels(target);
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
      _status = '已回到历史第 ${i + 1} 步';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  /// 去手动绘制页微调，返回后把结果载回本页（保留继续换色/导出的能力）。
  Future<void> _openManualPolish() async {
    if (_busy || _skinPixels == null) return;
    final sPng = await _exportLayer(SkinEditLayer.skin);
    if (sPng == null || !mounted) return;
    final cPng = _capePixels == null ? null : await _exportLayer(SkinEditLayer.cape);
    if (!mounted) return;
    final result = await Navigator.of(context).push<ManualPaintResult>(
      MaterialPageRoute<ManualPaintResult>(
        fullscreenDialog: true,
        builder: (_) => ManualSkinPainterPage(
          initialPng: sPng,
          initialCapePng: cPng,
          initialModel: _model,
          title: '手绘微调',
          onWarn: widget.onWarn,
        ),
      ),
    );
    if (result == null || !mounted) return;
    final skin = await decodeLayerPng(result.png, SkinEditLayer.skin);
    final cape = result.capePng == null
        ? null
        : await decodeLayerPng(result.capePng!, SkinEditLayer.cape);
    if (!mounted) return;
    _pushUndo();
    setState(() {
      if (skin != null) _skinPixels = skin;
      _capePixels = cape;
      _showOriginal = false;
      if (_layer == SkinEditLayer.cape && _capePixels == null) {
        _layer = SkinEditLayer.skin;
      }
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
      _status = '已应用手绘微调${cape != null ? '（含披风）' : ''}';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  // ===== 实时预览 / 导出 =====
  Future<void> _refreshPreview() async {
    final s = _skinPixels;
    final cp = _capePixels;
    final sPng = s == null ? null : await encodeLayerPng(s, SkinEditLayer.skin);
    final cPng =
        cp == null ? null : await encodeLayerPng(cp, SkinEditLayer.cape);
    if (!mounted) return;
    setState(() {
      _previewPng = sPng;
      _capePreviewPng = cPng;
      _previewKey = 'p${DateTime.now().microsecondsSinceEpoch}';
    });
  }

  Future<Uint8List?> _exportLayer(SkinEditLayer layer) async {
    final b = layer == SkinEditLayer.cape ? _capePixels : _skinPixels;
    if (b == null) return null;
    return encodeLayerPng(b, layer);
  }

  Future<void> _useIt() async {
    if (_busy) return;
    _dirty = false;
    _draftTimer?.cancel();
    unawaited(SkinDraftStore.clear(slot: 'editor'));
    final png = await _exportLayer(SkinEditLayer.skin);
    if (png == null || !mounted) return;
    final capePng = _capePixels == null
        ? null
        : await _exportLayer(SkinEditLayer.cape);
    if (!mounted) return;
    Navigator.of(context).pop(SkinEditResult(
      png,
      name: _skinName.trim().isEmpty ? '编辑皮肤' : _skinName.trim(),
      capePng: capePng,
      model: _model,
    ));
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

  Widget _editorTabs(McColors c) {
    Widget tab(String label, bool active, {SkinEditResult? result}) => InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: result == null
              ? null
              : () => _leaveEditor(result),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: active ? c.grass : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? c.grassDeep : c.text2,
              ),
            ),
          ),
        );
    return Container(
      color: c.page,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        children: [
          tab('账户', false, result: kSkinEditNavAccount),
          tab('皮肤库', false, result: kSkinEditNavLibrary),
          tab('编辑外观', true),
          tab('皮肤工坊', false, result: kSkinEditNavCraft),
          const Spacer(),
          if (_undo.isNotEmpty)
            Text(
              '草稿已自动保存',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
        ],
      ),
    );
  }

  Widget _buildCanvasColumn(McColors c, BoxConstraints cons) {
    final side = (cons.maxWidth >= 760
            ? (cons.maxWidth * 0.36)
            : (cons.maxWidth - 32))
        .clamp(180.0, 380.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFF8FBFF), Color(0xFFEAF4FF), Color(0xFFD3E8FC)],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white, width: 1.2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    '编辑预览',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1F3850),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _showOriginal
                          ? '原图对比（只读）'
                          : '实时 3D · 外层与披风同步显示',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFF6B859E),
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      '3D 可拖动旋转',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF2F5F96),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SkinEditPreview(
                skinPng: _previewPng,
                capePng: _capePreviewPng,
                cacheKey: _previewKey,
                slim: _model == SkinModel.slim,
                name: _skinName.isEmpty ? '编辑中的皮肤' : _skinName,
                figureHeight: 230,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.line2.withValues(alpha: 0.7)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sectionLabel(c, Icons.layers, '编辑图层'),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _layerChip(c, SkinEditLayer.skin)),
                  const SizedBox(width: 8),
                  Expanded(child: _layerChip(c, SkinEditLayer.cape)),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _layer == SkinEditLayer.skin
                    ? '皮肤贴图 64×64，含内层本体与外层配件。'
                    : '披风贴图 64×32，编辑时会显示在下方预览的背面小人上。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 14),
              _sectionLabel(c, Icons.colorize,
                  _showOriginal ? '画布 · 原图对比（只读）' : '画布 · 点一下取要改的颜色'),
              const SizedBox(height: 10),
              Center(child: _buildCanvas(c, side)),
              if (_undo.isNotEmpty) ...[
                const SizedBox(height: 10),
                SkinHistoryStrip(
                  snapshots: _historySnapshots,
                  onSelect: _restoreHistory,
                  bufferHeight: _layer.bufferRows,
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('skin_edit_to_manual'),
                onPressed: _skinPixels == null || _busy
                    ? null
                    : _openManualPolish,
                icon: const Icon(Icons.draw_outlined, size: 18),
                label: const Text('去手绘微调（逐格画笔 / 选区）'),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 40)),
              ),
              if (_layer == SkinEditLayer.skin) ...[
                const SizedBox(height: 12),
                _buildRegionJumper(c),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _layerChip(McColors c, SkinEditLayer layer) {
    final on = _layer == layer;
    final disabled = layer == SkinEditLayer.cape && _capePixels == null;
    return InkWell(
      key: Key('skin_edit_layer_${layer.name}'),
      onTap: disabled ? null : () => _switchLayer(layer),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: on
              ? c.diamond.withValues(alpha: 0.18)
              : disabled
                  ? c.card2.withValues(alpha: 0.5)
                  : c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? c.diamond : c.line),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(layer == SkinEditLayer.skin
                ? Icons.person_outline
                : Icons.flag_outlined,
                size: 15,
                color: on ? c.diamond : c.muted),
            const SizedBox(width: 6),
            Text(
              disabled ? '无披风' : layer.label,
              style: TextStyle(fontSize: 12, color: on ? c.diamond : c.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCanvas(McColors c, double side) {
    final region = _focus;
    final viewW = region?.w ?? 64;
    final viewH = region?.h ?? _layer.bufferRows;
    final cell = side / (viewW > viewH ? viewW : viewH);
    final shownPixels = _showOriginal
        ? (_layer == SkinEditLayer.cape ? _origCapePixels : _origSkinPixels)
        : _pixels;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(4),
      ),
      width: cell * viewW,
      height: cell * viewH,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          final p = _toGrid(d.localPosition, cell, region);
          if (p != null) _pickSource(p.$1, p.$2);
        },
        child: CustomPaint(
          painter: _EditorCanvasPainter(
            pixels: shownPixels,
            region: region,
            bufferHeight: _layer.bufferRows,
            gridLine: c.line.withValues(alpha: 0.35),
            focusRing: c.diamond,
            sourceColor: _sourceColor,
            previewMask: _showOriginal ? null : _recolorMask,
            previewColor: _targetColor,
          ),
        ),
      ),
    );
  }

  (int, int)? _toGrid(Offset local, double cell, PaintRegion? region) {
    final ox = region?.x ?? 0;
    final oy = region?.y ?? 0;
    final gx = (local.dx / cell).floor() + ox;
    final gy = (local.dy / cell).floor() + oy;
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= _layer.bufferRows) return null;
    return (gx, gy);
  }

  Widget _buildRegionJumper(McColors c) {
    final all = <PaintRegion>[
      ...kBaseRegions,
      for (final e in kOuterBlocks.entries)
        PaintRegion('外层·${_cnPart(e.key)}', e.value[0], e.value[1],
            e.value[2] * 3, e.value[4], outer: true),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('限定部位', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 6),
            const Tooltip(
              message: kOuterLayerHint,
              child: Icon(Icons.info_outline, size: 14),
            ),
            const SizedBox(width: 8),
            if (_focus != null)
              TextButton.icon(
                key: const Key('skin_edit_focus_clear'),
                onPressed: () => setState(() {
                  _focus = null;
                  _recomputeMaskInSetState();
                }),
                icon: const Icon(Icons.fullscreen_exit, size: 15),
                label: const Text('全图', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final r in all)
              Tooltip(
                message: r.outer ? kOuterLayerHint : '内层：角色本体。',
                child: InkWell(
                  key: Key('skin_edit_region_${r.name}'),
                  onTap: () => setState(() {
                    _focus = r;
                    _recomputeMaskInSetState();
                  }),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: _focus?.name == r.name
                          ? c.diamond.withValues(alpha: 0.18)
                          : c.card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _focus?.name == r.name ? c.diamond : c.line,
                      ),
                    ),
                    child: Text(r.name,
                        style: TextStyle(
                            fontSize: 11,
                            color: r.outer ? c.grass : c.text)),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  String _cnPart(String key) => switch (key) {
        'head' => '帽子',
        'body' => '上身',
        'rightArm' => '右袖',
        'leftArm' => '左袖',
        'rightLeg' => '右裤',
        'leftLeg' => '左裤',
        _ => key,
      };

  Widget _buildTools(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_draft != null && !_dirty)
            Container(
              key: const Key('skin_edit_draft_banner'),
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.diamond.withValues(alpha: 0.6)),
              ),
              child: Row(
                children: [
                  Icon(Icons.restore, size: 16, color: c.diamond),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      draftBannerText(
                        savedAtMs: _draft!.savedAt,
                        hasCape: _draft!.hasCape,
                        kind: '换色草稿',
                      ),
                      style: TextStyle(fontSize: 12, color: c.text),
                    ),
                  ),
                  TextButton(
                    key: const Key('skin_edit_restore_draft'),
                    onPressed: _restoreDraft,
                    child: const Text('恢复草稿'),
                  ),
                  TextButton(
                    key: const Key('skin_edit_dismiss_draft'),
                    onPressed: () => setState(() => _draft = null),
                    child: const Text('忽略'),
                  ),
                ],
              ),
            ),
          _sectionLabel(c, Icons.folder_open, '1 · 载入皮肤'),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _sourceChip(c, _LoadSource.library, Icons.library_books,
                      '皮肤库'),
                ),
                Expanded(
                  child: _sourceChip(
                      c, _LoadSource.folder, Icons.folder, '文件夹 PNG'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (_loadSource == _LoadSource.library) _buildLibraryPicker(c),
          if (_loadSource == _LoadSource.folder)
            OutlinedButton.icon(
              key: const Key('skin_edit_pick_folder'),
              onPressed: _busy ? null : () => _pickFromFolder(),
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('选择皮肤 PNG 文件'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 44)),
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('skin_edit_pick_cape'),
            onPressed: _busy ? null : () => _pickFromFolder(cape: true),
            icon: const Icon(Icons.flag_outlined, size: 18),
            label: Text(_capePixels == null ? '追加披风 PNG（可选）' : '重新载入披风 PNG'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 40)),
          ),
          const SizedBox(height: 6),
          if (_pixels == null)
            Text('先从皮肤库或文件夹载入一张皮肤，就能开始换色。',
                style: TextStyle(fontSize: 12, color: c.muted, height: 1.5)),
          const SizedBox(height: 18),

          _sectionLabel(c, Icons.swap_horiz, '2 · 智能换色'),
          const SizedBox(height: 10),
          Text(
            '在画布上点一下要改的颜色（源色），再选目标颜色，点「应用换色」。'
            '全图同色系的像素会一起换，阴影和高光层次会保留。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _colorSwatch(c, '源色', _sourceColor, onTap: () {
                widget.onWarn?.call('请直接在画布上点一下要改的颜色');
              }),
              const SizedBox(width: 8),
              Icon(Icons.arrow_forward, size: 18, color: c.muted),
              const SizedBox(width: 8),
              _colorSwatch(c, '目标色', _targetColor, onTap: () async {
                final picked = await ColorPickerDialog.show(
                  context,
                  initialColor: _targetColor,
                  title: '换成的目标颜色',
                );
                if (picked != null) {
                  setState(() {
                    _targetColor = picked;
                    _recomputeMaskInSetState();
                  });
                }
              }),
            ],
          ),
          if (_dominants.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('主色（点一下设为源色，当前 ${_layer.label}）：',
                style: TextStyle(fontSize: 11.5, color: c.muted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final d in _dominants.take(8))
                  InkWell(
                    key: Key('skin_edit_dom_${d.color.toARGB32()}'),
                    onTap: () => setState(() {
                      _showOriginal = false;
                      _sourceColor = d.color;
                      _recomputeMaskInSetState();
                    }),
                    borderRadius: BorderRadius.circular(5),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: d.color,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: _sourceColor?.toARGB32() == d.color.toARGB32()
                              ? c.diamond
                              : c.line,
                          width: _sourceColor?.toARGB32() == d.color.toARGB32()
                              ? 2
                              : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text('目标色自动色阶（点一下切换目标色）：',
              style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < toneRampColors(_targetColor).length; i++)
                Tooltip(
                  message: '色阶 ${i + 1}/${toneRampColors(_targetColor).length}',
                  child: InkWell(
                    key: Key('skin_edit_ramp_$i'),
                    onTap: () => setState(() {
                      _targetColor = toneRampColors(_targetColor)[i];
                      _recomputeMaskInSetState();
                    }),
                    borderRadius: BorderRadius.circular(5),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: toneRampColors(_targetColor)[i],
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: toneRampColors(_targetColor)[i]
                                      .toARGB32() ==
                                  _targetColor.toARGB32()
                              ? c.diamond
                              : c.line,
                          width: toneRampColors(_targetColor)[i]
                                      .toARGB32() ==
                                  _targetColor.toARGB32()
                              ? 2
                              : 1,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          _slider(c, '色相容差', _hueTolerance, 5, 60, (v) => setState(() {
                _hueTolerance = v;
                _recomputeMaskInSetState();
              })),
          _slider(c, '饱和容差', _saturationTolerance, 0.05, 0.5,
              (v) => setState(() {
                    _saturationTolerance = v;
                    _recomputeMaskInSetState();
                  })),
          FilterChip(
            key: const Key('skin_edit_limit_region'),
            avatar: const Icon(Icons.center_focus_strong, size: 14),
            label: const Text('只换当前部位（仅皮肤层）',
                style: TextStyle(fontSize: 12)),
            selected: _limitToRegion && _layer == SkinEditLayer.skin,
            visualDensity: VisualDensity.compact,
            onSelected: (v) => setState(() {
              _limitToRegion = v;
              _recomputeMaskInSetState();
            }),
          ),
          if (_capePixels != null && _layer == SkinEditLayer.skin)
            FilterChip(
              key: const Key('skin_edit_link_cape'),
              avatar: const Icon(Icons.flag_outlined, size: 14),
              label: const Text('披风同色系联动换色', style: TextStyle(fontSize: 12)),
              selected: _linkCapeRecolor,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => setState(() => _linkCapeRecolor = v),
            ),
          const SizedBox(height: 8),
          Text(
            _sourceColor == null
                ? '先在画布上点取源色，这里会预览将被替换的格数。'
                : '预览：将替换 $_recolorCount 格（画布高亮处）',
            key: const Key('skin_edit_preview_count'),
            style: TextStyle(
                fontSize: 12,
                color: _recolorCount > 0 ? c.grass : c.muted,
                height: 1.5),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const Key('skin_edit_apply'),
            onPressed: _pixels == null || _sourceColor == null || _busy
                ? null
                : _applyRecolor,
            icon: const Icon(Icons.swap_horiz, size: 18),
            label: const Text('应用换色'),
            style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 44)),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('skin_edit_replace_exact'),
            onPressed: _pixels == null || _sourceColor == null || _busy
                ? null
                : _applyExactReplace,
            icon: const Icon(Icons.format_color_reset_outlined, size: 18),
            label: const Text('精确替换同色（不走容差）'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 40)),
          ),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_status,
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5)),
          ],
          if (_draftStatus.isNotEmpty && _dirty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_draftStatus,
                  style: TextStyle(fontSize: 11, color: c.muted)),
            ),
          const SizedBox(height: 18),
          _sectionLabel(c, Icons.info_outline, '说明'),
          const SizedBox(height: 8),
          Text(
            '换色只在内存里改，导出后点右上「用这张」回到生成器，'
            '再点「保存并启用」才写入皮肤库。原皮肤不会被覆盖。'
            '肤色和衣服都是暖色时，建议开「只换当前部位」避免互伤；'
            '披风是独立图层，需单独切换后换色。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.6),
          ),
        ],
      );

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 17, color: c.grass),
          const SizedBox(width: 8),
          Text(text,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
        ],
      );

  Widget _sourceChip(McColors c, _LoadSource s, IconData icon, String label) {
    final on = _loadSource == s;
    return InkWell(
      key: Key('skin_edit_source_${s.name}'),
      onTap: () => setState(() => _loadSource = s),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: on ? c.diamond.withValues(alpha: 0.18) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: on ? c.diamond : c.muted),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 12, color: on ? c.diamond : c.text)),
          ],
        ),
      ),
    );
  }

  Widget _buildLibraryPicker(McColors c) {
    if (_entries.isEmpty) {
      return Text('皮肤库还是空的，去「文件夹 PNG」选一张，或先在皮肤管理页导入。',
          style: TextStyle(fontSize: 12, color: c.muted, height: 1.5));
    }
    return Container(
      constraints: const BoxConstraints(maxHeight: 180),
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: WheelScrollView(
        axis: Axis.vertical,
        child: ListView.builder(
          primary: false,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _entries.length,
          itemBuilder: (ctx, i) {
          final e = _entries[i];
          final on = _selectedEntry?.id == e.id;
          return ListTile(
            key: Key('skin_edit_entry_${e.id}'),
            dense: true,
            selected: on,
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.person_outline,
                    size: 18, color: on ? c.diamond : c.muted),
                if (e.capeFileName.isNotEmpty) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.flag, size: 13, color: c.diamond),
                ],
              ],
            ),
            title: Text(e.name,
                style: TextStyle(fontSize: 12, color: c.text),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            onTap: _busy ? null : () => _loadEntry(e),
          );
        },
        ),
      ),
    );
  }

  Widget _colorSwatch(McColors c, String label, Color? color,
      {required VoidCallback onTap}) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: color ?? c.card2,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: c.line),
                ),
              ),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(fontSize: 12, color: c.muted)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _slider(McColors c, String label, double value, double min, double max,
      ValueChanged<double> onChanged) {
    return Row(
      children: [
        SizedBox(
            width: 72,
            child: Text(label,
                style: TextStyle(fontSize: 11.5, color: c.muted))),
        Expanded(
          child: Slider(
            key: Key('skin_edit_slider_$label'),
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
            width: 36,
            child: Text(value.toStringAsFixed(2),
                style: TextStyle(fontSize: 11, color: c.text))),
      ],
    );
  }
}

/// 编辑画布：像素 + 网格 + 聚焦框 + 源色高亮圈。
class _EditorCanvasPainter extends CustomPainter {
  _EditorCanvasPainter({
    required this.pixels,
    required this.region,
    required this.gridLine,
    required this.focusRing,
    this.bufferHeight = 64,
    this.sourceColor,
    this.previewMask,
    this.previewColor,
  });

  final Uint8List? pixels;
  final PaintRegion? region;
  final Color gridLine;
  final Color focusRing;
  final int bufferHeight;
  final Color? sourceColor;

  /// 换色预览掩码（64×64，1=将替换）。
  final Uint8List? previewMask;
  final Color? previewColor;

  @override
  void paint(Canvas canvas, Size size) {
    final r = region;
    final viewX = r?.x ?? 0;
    final viewY = r?.y ?? 0;
    final viewW = r?.w ?? 64;
    final viewH = r?.h ?? bufferHeight;
    final cell = size.width / viewW;
    final cellY = size.height / viewH;

    // 透明棋盘底。
    final checker = Paint();
    for (var y = 0; y < viewH; y += 2) {
      for (var x = 0; x < viewW; x += 2) {
        checker.color = ((x ~/ 2 + y ~/ 2) % 2 == 0)
            ? const Color(0xFF2A2A2E)
            : const Color(0xFF1E1E22);
        canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cellY, cell * 2, cellY * 2), checker);
      }
    }

    final p = Paint()..isAntiAlias = false;
    final px = pixels;
    if (px != null) {
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          final i = (gy * 64 + gx) * 4;
          if (px[i + 3] == 0) continue;
          p.color = Color.fromARGB(px[i + 3], px[i], px[i + 1], px[i + 2]);
          canvas.drawRect(
              Rect.fromLTWH(x * cell, y * cellY, cell, cellY), p);
        }
      }
    }

    // 换色预览高亮：半透明盖目标色，并在掩码边界描白边。
    final pm = previewMask;
    final pc = previewColor;
    if (pm != null && pc != null) {
      final fill = Paint()
        ..color = pc.withValues(alpha: 0.55)
        ..isAntiAlias = false;
      final edge = Paint()
        ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..isAntiAlias = false;
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          if (pm[gy * 64 + gx] == 0) continue;
          final rect =
              Rect.fromLTWH(x * cell, y * cellY, cell, cellY);
          canvas.drawRect(rect, fill);
          bool inMask(int ax, int ay) =>
              ax >= 0 &&
              ay >= 0 &&
              ax < 64 &&
              ay < bufferHeight &&
              pm[ay * 64 + ax] != 0;
          if (!inMask(gx, gy - 1)) {
            canvas.drawLine(rect.topLeft, rect.topRight, edge);
          }
          if (!inMask(gx, gy + 1)) {
            canvas.drawLine(rect.bottomLeft, rect.bottomRight, edge);
          }
          if (!inMask(gx - 1, gy)) {
            canvas.drawLine(rect.topLeft, rect.bottomLeft, edge);
          }
          if (!inMask(gx + 1, gy)) {
            canvas.drawLine(rect.topRight, rect.bottomRight, edge);
          }
        }
      }
    }

    if (cell >= 5) {
      final g = Paint()
        ..color = gridLine
        ..strokeWidth = 0.6;
      for (var x = 1; x < viewW; x++) {
        canvas.drawLine(Offset(x * cell, 0), Offset(x * cell, size.height), g);
      }
      for (var y = 1; y < viewH; y++) {
        canvas.drawLine(Offset(0, y * cellY), Offset(size.width, y * cellY), g);
      }
    }
    if (r != null) {
      final f = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRect(
          Rect.fromLTWH(1, 1, size.width - 2, size.height - 2), f);
    }
  }

  @override
  bool shouldRepaint(covariant _EditorCanvasPainter old) =>
      old.pixels != pixels ||
      old.region != region ||
      old.bufferHeight != bufferHeight ||
      old.sourceColor != sourceColor ||
      old.previewMask != previewMask ||
      old.previewColor != previewColor;
}
