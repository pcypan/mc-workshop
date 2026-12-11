/// 皮肤编辑器：加载皮肤库 / 文件夹里的现成皮肤 PNG，智能换色 + 逐格微调。
///
/// 与「手动绘制器」的区别：
/// - 手动绘制从空白（或当前预览）开始，靠画笔一格格画；
/// - 本页以**已有的完整皮肤**为底，核心动作是「智能换色」——点一下某个颜色，
///   全图同色系的像素（含明暗阴影变体）一起换成新颜色，且保留明暗层次。
///   画笔/填充只作为换色后的细节补救。
///
/// 来源两条：皮肤库（SkinLibrary.shared）、本地文件夹或单张 PNG（FilePicker）。
/// 两者统一解码成 64×64 RGBA，走同一套编辑与导出链路。
/// 导出后由调用方复用皮肤生成器的「保存并启用」链路（写库 + setCurrent）。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../launcher/pixel_skin_painter.dart' show kOuterBlocks;
import '../launcher/skin_service.dart' show SkinLibrary, SkinEntry;
import 'color_picker_dialog.dart';
import 'draggable_app_bar.dart';
import 'manual_skin_painter_page.dart' show PaintRegion, kBaseRegions;
import 'theme.dart';
import 'uv_paint_ops.dart';

/// 皮肤编辑结果。
class SkinEditResult {
  final Uint8List png;
  final String name;
  const SkinEditResult(this.png, {required this.name});
}

/// 加载来源。
enum _LoadSource { library, folder }

class SkinEditorPage extends StatefulWidget {
  const SkinEditorPage({
    super.key,
    required this.dataDir,
    this.initialPng,
    this.onWarn,
  });

  /// 皮肤库根目录（dataDir/skins）。
  final String dataDir;

  /// 进入时如果已有皮肤（生成器当前预览），可作为「当前皮肤」快捷载入。
  final Uint8List? initialPng;
  final void Function(String)? onWarn;

  @override
  State<SkinEditorPage> createState() => _SkinEditorPageState();
}

class _SkinEditorPageState extends State<SkinEditorPage> {
  Uint8List? _pixels; // 64×64×4 RGBA
  String _skinName = '';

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

  /// 当前聚焦部位（null = 全图）。用于换色范围限定 + 画布放大。
  PaintRegion? _focus;

  /// 最近从皮肤提取的主色（供一键选源色）。
  List<({Color color, int count})> _dominants = const [];

  final List<Uint8List> _undo = [];
  final List<Uint8List> _redo = [];
  static const int _undoLimit = 40;

  bool _busy = false;
  String _status = '';

  @override
  void initState() {
    super.initState();
    _library = SkinLibrary.shared(widget.dataDir);
    _loadLibrary();
    if (widget.initialPng != null) {
      _decodeIntoPixels(widget.initialPng!, currentOnly: true);
    }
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

  /// 把 PNG 字节解码到 64×64 像素（最近邻缩放，兼容 64×32 / 64×128）。
  Future<void> _decodeIntoPixels(Uint8List png,
      {bool currentOnly = false}) async {
    setState(() => _busy = true);
    try {
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bd == null || !mounted) return;
      final src = bd.buffer.asUint8List();
      final out = Uint8List(64 * 64 * 4);
      for (var y = 0; y < 64; y++) {
        for (var x = 0; x < 64; x++) {
          final sx = (x * img.width ~/ 64).clamp(0, img.width - 1);
          final sy = (y * img.height ~/ 64).clamp(0, img.height - 1);
          final si = (sy * img.width + sx) * 4;
          final di = (y * 64 + x) * 4;
          out[di] = src[si];
          out[di + 1] = src[si + 1];
          out[di + 2] = src[si + 2];
          out[di + 3] = src[si + 3];
        }
      }
      if (!mounted) return;
      setState(() {
        _pixels = out;
        _undo.clear();
        _redo.clear();
        _focus = null;
        _sourceColor = null;
        _dominants = extractDominantColors(out);
        if (currentOnly) {
          _status = '已载入当前皮肤，可点画布取色后换色';
        }
      });
    } catch (e) {
      widget.onWarn?.call('解码皮肤失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 从皮肤库载入一条。
  Future<void> _loadEntry(SkinEntry e) async {
    final file = File('${_library.rootDir}${Platform.pathSeparator}${e.fileName}');
    if (!file.existsSync()) {
      widget.onWarn?.call('皮肤文件不存在：${e.fileName}');
      return;
    }
    setState(() {
      _selectedEntry = e;
      _skinName = e.name;
    });
    await _decodeIntoPixels(await file.readAsBytes());
    if (mounted) setState(() => _status = '已载入「${e.name}」');
  }

  /// 从文件夹 / 单张 PNG 载入。文件夹时列出其中所有 png 供选。
  Future<void> _pickFromFolder() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png'],
      allowMultiple: false,
      dialogTitle: '选择皮肤 PNG（也可从皮肤文件夹里选）',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    final file = File(path);
    if (!file.existsSync()) return;
    setState(() {
      _selectedEntry = null;
      _skinName = file.uri.pathSegments.last.replaceFirst(RegExp(r'\.png$'), '');
    });
    await _decodeIntoPixels(await file.readAsBytes());
    if (mounted) setState(() => _status = '已载入本地文件：${file.uri.pathSegments.last}');
  }

  // ===== 撤销 / 重做 =====
  void _pushUndo() {
    if (_pixels == null) return;
    _undo.add(Uint8List.fromList(_pixels!));
    if (_undo.length > _undoLimit) _undo.removeAt(0);
    _redo.clear();
  }

  void _undoStep() {
    if (_undo.isEmpty || _pixels == null) return;
    setState(() {
      _redo.add(Uint8List.fromList(_pixels!));
      _pixels = Uint8List.fromList(_undo.removeLast());
      _dominants = extractDominantColors(_pixels!);
    });
  }

  void _redoStep() {
    if (_redo.isEmpty || _pixels == null) return;
    setState(() {
      _undo.add(Uint8List.fromList(_pixels!));
      _pixels = Uint8List.fromList(_redo.removeLast());
      _dominants = extractDominantColors(_pixels!);
    });
  }

  // ===== 换色 =====
  UvRect? get _bounds => _focus == null
      ? null
      : UvRect(_focus!.x, _focus!.y, _focus!.w, _focus!.h);

  /// 点击画布取色：作为换色源色。取到后自动把「目标色」设为对比明显的色，
  /// 省得用户还要手动开拾色器才有得换。
  void _pickSource(int gx, int gy) {
    final p = _pixels;
    if (p == null) return;
    final i = (gy * 64 + gx) * 4;
    if (p[i + 3] == 0) {
      widget.onWarn?.call('这个格是透明的，取不到颜色。');
      return;
    }
    setState(() {
      _sourceColor = Color.fromARGB(255, p[i], p[i + 1], p[i + 2]);
      _status = '已取源色，选目标颜色后点「应用换色」';
    });
  }

  void _applyRecolor() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null) {
      widget.onWarn?.call('请先在画布上点一下要改的颜色（取源色）。');
      return;
    }
    _pushUndo();
    final changed = recolorFamily(
      p,
      source: src,
      target: _targetColor,
      hueTolerance: _hueTolerance,
      saturationTolerance: _saturationTolerance,
      bounds: _limitToRegion ? _bounds : null,
    );
    setState(() {
      _dominants = extractDominantColors(p);
      _status = changed == 0
          ? '没有匹配的像素：试试放宽色相容差，或关掉「限定部位」'
          : '已换色 $changed 格${_limitToRegion && _focus != null ? '（${_focus!.name}）' : '（全图）'}';
    });
  }

  // ===== 导出 =====
  Future<Uint8List?> _exportPng() async {
    final p = _pixels;
    if (p == null) return null;
    final buffer = await ui.ImmutableBuffer.fromUint8List(p);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: 64,
      height: 64,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    return bd?.buffer.asUint8List();
  }

  Future<void> _useIt() async {
    if (_busy) return;
    final png = await _exportPng();
    if (png == null || !mounted) return;
    Navigator.of(context).pop(SkinEditResult(
      png,
      name: _skinName.trim().isEmpty ? '编辑皮肤' : _skinName.trim(),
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
        child: Scaffold(
          backgroundColor: c.page,
          appBar: DraggableAppBar(
            title: const Text('皮肤编辑 · 换色'),
            actions: [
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
                  onPressed: _pixels == null || _busy ? null : _useIt,
                  icon: const Icon(Icons.check, size: 18),
                  label: const Text('用这张'),
                ),
              ),
            ],
          ),
          body: LayoutBuilder(
            builder: (ctx, cons) {
              final isWide = cons.maxWidth >= 760;
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                child: isWide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              flex: 3, child: _buildCanvasColumn(c, cons)),
                          const SizedBox(width: 16),
                          Expanded(flex: 4, child: _buildTools(c)),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildCanvasColumn(c, cons),
                          const SizedBox(height: 16),
                          _buildTools(c),
                        ],
                      ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildCanvasColumn(McColors c, BoxConstraints cons) {
    final side = (cons.maxWidth >= 760
            ? (cons.maxWidth * 0.42)
            : (cons.maxWidth - 32))
        .clamp(180.0, 420.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(c, Icons.colorize, '画布 · 点一下取要改的颜色'),
        const SizedBox(height: 10),
        Center(child: _buildCanvas(c, side)),
        const SizedBox(height: 12),
        _buildRegionJumper(c),
      ],
    );
  }

  Widget _buildCanvas(McColors c, double side) {
    final region = _focus;
    final viewW = region?.w ?? 64;
    final viewH = region?.h ?? 64;
    final cell = side / (viewW > viewH ? viewW : viewH);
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
            pixels: _pixels,
            region: region,
            gridLine: c.line.withValues(alpha: 0.35),
            focusRing: c.diamond,
            sourceColor: _sourceColor,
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
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= 64) return null;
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
            const SizedBox(width: 8),
            if (_focus != null)
              TextButton.icon(
                key: const Key('skin_edit_focus_clear'),
                onPressed: () => setState(() => _focus = null),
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
              InkWell(
                key: Key('skin_edit_region_${r.name}'),
                onTap: () => setState(() => _focus = r),
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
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
              onPressed: _busy ? null : _pickFromFolder,
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('选择皮肤 PNG 文件'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 44)),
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
                if (picked != null) setState(() => _targetColor = picked);
              }),
            ],
          ),
          if (_dominants.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('皮肤主色（点一下设为源色）：',
                style: TextStyle(fontSize: 11.5, color: c.muted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final d in _dominants.take(8))
                  InkWell(
                    key: Key('skin_edit_dom_${d.color.toARGB32()}'),
                    onTap: () => setState(() => _sourceColor = d.color),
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
          const SizedBox(height: 14),
          _slider(c, '色相容差', _hueTolerance, 5, 60,
              (v) => setState(() => _hueTolerance = v)),
          _slider(c, '饱和容差', _saturationTolerance, 0.05, 0.5,
              (v) => setState(() => _saturationTolerance = v)),
          FilterChip(
            key: const Key('skin_edit_limit_region'),
            avatar: const Icon(Icons.center_focus_strong, size: 14),
            label: const Text('只换当前部位', style: TextStyle(fontSize: 12)),
            selected: _limitToRegion,
            visualDensity: VisualDensity.compact,
            onSelected: (v) => setState(() => _limitToRegion = v),
          ),
          const SizedBox(height: 12),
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
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_status,
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5)),
          ],
          const SizedBox(height: 18),
          _sectionLabel(c, Icons.info_outline, '说明'),
          const SizedBox(height: 8),
          Text(
            '换色只在内存里改，导出后点右上「用这张」回到生成器，'
            '再点「保存并启用」才写入皮肤库。原皮肤不会被覆盖。'
            '肤色和衣服都是暖色时，建议开「只换当前部位」避免互伤。',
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
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: _entries.length,
        itemBuilder: (ctx, i) {
          final e = _entries[i];
          final on = _selectedEntry?.id == e.id;
          return ListTile(
            key: Key('skin_edit_entry_${e.id}'),
            dense: true,
            selected: on,
            leading: Icon(Icons.person_outline,
                size: 18, color: on ? c.diamond : c.muted),
            title: Text(e.name,
                style: TextStyle(fontSize: 12, color: c.text),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            onTap: _busy ? null : () => _loadEntry(e),
          );
        },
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
    this.sourceColor,
  });

  final Uint8List? pixels;
  final PaintRegion? region;
  final Color gridLine;
  final Color focusRing;
  final Color? sourceColor;

  @override
  void paint(Canvas canvas, Size size) {
    final r = region;
    final viewX = r?.x ?? 0;
    final viewY = r?.y ?? 0;
    final viewW = r?.w ?? 64;
    final viewH = r?.h ?? 64;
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
          if (gx >= 64 || gy >= 64) continue;
          final i = (gy * 64 + gx) * 4;
          if (px[i + 3] == 0) continue;
          p.color = Color.fromARGB(px[i + 3], px[i], px[i + 1], px[i + 2]);
          canvas.drawRect(
              Rect.fromLTWH(x * cell, y * cellY, cell, cellY), p);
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
      old.sourceColor != sourceColor;
}
