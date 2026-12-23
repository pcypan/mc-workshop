/// 皮肤 3D 预览页：把 64×64 皮肤贴到标准人形模型上，可拖拽旋转、滚轮缩放。
///
/// ## 为什么用 WebView 而不是自绘
///
/// 我们原本有一套 CPU 光栅化的四视角渲染器（`tools/skin_3d_preview.dart`），
/// 能出静态图，但做不了「交互旋转」：每换一个角度都要整张重算，滑一下就卡。
/// 而且**外层壳**（帽子层 / 外套 / 袖子 / 裤腿的半透明外壳）根本没画——
/// 那是 NameMC 之类站点预览最关键的一层，没有它看不到帽檐和外套的体积。
///
/// 自己补外层壳 + 透明排序 + 深度缓冲 + 手势交互，等于重写一遍 skinview3d。
/// skinview3d 是 MIT 许可、业界事实标准的实现（NameMC、skinviewer 系列都用
/// 同一套 UV 与几何），直接复用比自己写更正确也更省事。
///
/// ## 离线保证
///
/// `assets/skinview3d/skinview3d.bundle.js` 里已经把 three.js 内联进来，
/// `preview.html` 不引用任何 CDN。皮肤 PNG 由 Dart 侧读成字节后转 base64
/// data URL，通过 `executeScript` 推进去。因此**断网也能用**——这对一个
/// 「离线可玩的 MC 启动器」是硬要求。
///
/// ## 为什么要把 HTML 落到临时目录再 loadUrl
///
/// 踩过的坑：最初把 466KB 的 bundle 用字符串替换内联进 `<script>` 再
/// `loadHtmlString`，页面必报 `SyntaxError: Unexpected token '<'`。
/// 单独测 bundle 内联（最小页面）是正常的，bundler 产物里也没有
/// `</script>` / `<!--` 这类会截断 script 的序列——但大体积内联脚本在
/// WebView2 里就是会被 HTML 解析器在某处截断。把 HTML 与 bundle 作为
/// **两个独立文件**放进临时目录、用 `loadUrl(file://)` 打开则完全正常。
/// 所以这里坚持落盘再用 file:// 加载，不做字符串内联。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import 'skin_view_assets.dart' show materializeSkinViewPage;

/// 导出选项：姿势 / 背景 / 倍率（二期③）。
class SkinExportOptions {
  const SkinExportOptions({
    this.pose = 'stand',
    this.bg = 'page',
    this.scale = 1,
  });

  /// stand / idle / walk / wave / run（与 preview.html 的 EXPORT_POSES 对应）。
  final String pose;

  /// transparent / page / #ffffff / #000000 等。
  final String bg;

  /// 1 或 2。
  final int scale;
}

/// 解析页面 `window.exportRenderPng()` 的返回值。
///
/// WebView2 的 executeScript 可能回 String(JSON) 或已解码的 Map，两者都接。
/// 返回 null 表示不是可识别的导出结果（页面未就绪等），调用方按其报错。
class SkinExportResult {
  const SkinExportResult({
    required this.ok,
    this.dataUrl,
    this.width = 0,
    this.height = 0,
    this.error,
  });
  final bool ok;
  final String? dataUrl;
  final int width;
  final int height;
  final String? error;
}

SkinExportResult? parseSkinExportResult(Object? raw) {
  dynamic data = raw;
  if (data is String) {
    try {
      data = jsonDecode(data);
    } catch (_) {
      return null;
    }
  }
  if (data is! Map) return null;
  final ok = data['ok'] == true;
  if (!ok) {
    return SkinExportResult(
        ok: false, error: (data['error'] ?? '导出失败').toString());
  }
  final url = data['dataUrl'];
  if (url is! String || !url.startsWith('data:image/png;base64,')) {
    return const SkinExportResult(ok: false, error: '导出的 PNG 数据为空');
  }
  final w = data['width'];
  final h = data['height'];
  return SkinExportResult(
    ok: true,
    dataUrl: url,
    width: w is num ? w.round() : 0,
    height: h is num ? h.round() : 0,
  );
}

/// 把导出返回的 PNG data URL 解码成原始字节；格式不对返回 null。
Uint8List? decodeExportPng(String dataUrl) {
  const prefix = 'data:image/png;base64,';
  if (!dataUrl.startsWith(prefix)) return null;
  try {
    return base64Decode(dataUrl.substring(prefix.length));
  } catch (_) {
    return null;
  }
}

/// 3D 预览入参。内置皮肤与用户自己导入的皮肤都走同一条路径。
class SkinPreviewRequest {
  const SkinPreviewRequest({
    required this.name,
    required this.skinPng,
    this.capePng,
    this.slim = false,
  });

  /// 显示在预览页顶部的名字。
  final String name;

  /// 64×64 皮肤 PNG 原始字节。
  final Uint8List skinPng;

  /// 可选披风 PNG（64×32）原始字节。为空则不挂披风，也不显示披风按钮。
  final Uint8List? capePng;

  /// 是否纤细模型（Alex 的 3 宽手臂）。
  final bool slim;
}

/// 全屏 3D 预览页。
class SkinPreviewPage extends StatefulWidget {
  const SkinPreviewPage({super.key, required this.request});

  final SkinPreviewRequest request;

  /// 便捷打开：从内置皮肤资源加载 PNG 后弹页。
  static Future<void> openBuiltin(
    BuildContext context, {
    required String name,
    required String skinAssetPath,
    String? capeAssetPath,
    bool slim = false,
  }) async {
    final skin = (await rootBundle.load(skinAssetPath)).buffer.asUint8List();
    Uint8List? cape;
    if (capeAssetPath != null && capeAssetPath.isNotEmpty) {
      final d = await rootBundle.load(capeAssetPath);
      cape = d.buffer.asUint8List();
    }
    if (!context.mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => SkinPreviewPage(
          request: SkinPreviewRequest(
            name: name,
            skinPng: skin,
            capePng: cape,
            slim: slim,
          ),
        ),
      ),
    );
  }

  @override
  State<SkinPreviewPage> createState() => _SkinPreviewPageState();
}

class _ExportSectionLabel extends StatelessWidget {
  const _ExportSectionLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Color(0xFFB9C0CC),
        ),
      ),
    );
  }
}

class _SkinPreviewPageState extends State<SkinPreviewPage> {
  WebviewController? _controller;
  String? _error;
  bool _pushing = false;
  bool _exporting = false;

  // ===== 二期③：姿势与渲染图导出 =====

  Future<void> _openExportDialog() async {
    if (_controller == null) return;
    var pose = 'stand';
    var bg = 'page';
    var scale = 1;
    final options = await showDialog<SkinExportOptions>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Widget chip(String key, String label, bool selected,
                  VoidCallback onTap) =>
              Padding(
                padding: const EdgeInsets.only(right: 6, bottom: 4),
                child: ChoiceChip(
                  key: Key(key),
                  label: Text(label, style: const TextStyle(fontSize: 12)),
                  selected: selected,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => onTap(),
                ),
              );
          return AlertDialog(
            backgroundColor: const Color(0xFF23262F),
            title: const Text(
              '导出渲染图',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFE6E8EE)),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _ExportSectionLabel('姿势（定格在当前视角）'),
                  Wrap(
                    children: [
                      chip('export_pose_stand', '站立', pose == 'stand',
                          () => setLocal(() => pose = 'stand')),
                      chip('export_pose_idle', '待机', pose == 'idle',
                          () => setLocal(() => pose = 'idle')),
                      chip('export_pose_walk', '行走', pose == 'walk',
                          () => setLocal(() => pose = 'walk')),
                      chip('export_pose_wave', '挥手', pose == 'wave',
                          () => setLocal(() => pose = 'wave')),
                      chip('export_pose_run', '奔跑', pose == 'run',
                          () => setLocal(() => pose = 'run')),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const _ExportSectionLabel('背景'),
                  Wrap(
                    children: [
                      chip('export_bg_transparent', '透明',
                          bg == 'transparent',
                          () => setLocal(() => bg = 'transparent')),
                      chip('export_bg_page', '页面底色', bg == 'page',
                          () => setLocal(() => bg = 'page')),
                      chip('export_bg_white', '白色', bg == '#ffffff',
                          () => setLocal(() => bg = '#ffffff')),
                      chip('export_bg_black', '黑色', bg == '#000000',
                          () => setLocal(() => bg = '#000000')),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const _ExportSectionLabel('倍率'),
                  Wrap(
                    children: [
                      chip('export_scale_1', '1×（视图原尺寸）', scale == 1,
                          () => setLocal(() => scale = 1)),
                      chip('export_scale_2', '2×（两倍清晰度）', scale == 2,
                          () => setLocal(() => scale = 2)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '导出当前 3D 视角的静帧 PNG，不改动皮肤数据；\n'
                    '取消保存不会产生文件。透明背景导出为真透明通道。',
                    style: TextStyle(
                        fontSize: 11,
                        height: 1.6,
                        color: Color(0xFF8A92A0)),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                key: const Key('export_cancel'),
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('取消'),
              ),
              FilledButton(
                key: const Key('export_confirm'),
                onPressed: () => Navigator.of(ctx).pop(
                  SkinExportOptions(pose: pose, bg: bg, scale: scale),
                ),
                child: const Text('导出 PNG'),
              ),
            ],
          );
        },
      ),
    );
    if (options == null) return;
    await _exportWith(options);
  }

  Future<void> _exportWith(SkinExportOptions options) async {
    final c = _controller;
    if (c == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final payload = jsonEncode({
        'pose': options.pose,
        'bg': options.bg,
        'scale': options.scale,
      });
      final raw =
          await c.executeScript('window.exportRenderPng($payload);');
      final parsed = parseSkinExportResult(raw);
      if (parsed == null) {
        _toast('导出失败：预览页未返回结果');
        return;
      }
      if (!parsed.ok) {
        _toast('导出失败：${parsed.error ?? '未知错误'}');
        return;
      }
      final bytes = decodeExportPng(parsed.dataUrl!);
      if (bytes == null || bytes.isEmpty) {
        _toast('导出失败：PNG 数据无法解码');
        return;
      }
      final safeName =
          widget.request.name.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
      final defaultName = 'skin_${safeName.isEmpty ? 'preview' : safeName}'
          '_${options.pose}${options.scale == 2 ? '_2x' : ''}'
          '${options.bg == 'transparent' ? '_transparent' : ''}.png';
      final out = await FilePicker.platform.saveFile(
        dialogTitle: '保存渲染图',
        fileName: defaultName,
        type: FileType.custom,
        allowedExtensions: const ['png'],
      );
      if (out == null) return; // 取消保存：不产生文件、不改皮肤数据
      final path = out.toLowerCase().endsWith('.png') ? out : '$out.png';
      await File(path).writeAsBytes(bytes, flush: true);
      _toast('已导出 ${parsed.width}×${parsed.height} 渲染图：$path');
    } catch (e) {
      _toast('导出失败：$e');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg, style: const TextStyle(fontSize: 12)),
        duration: const Duration(seconds: 4),
      ));
  }

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  /// 把预览页与 bundle 落到临时目录，返回 index.html 的 file URI。
  ///
  /// 落在临时目录、每次按长度覆盖写：避免每次打开都堆新目录，也避免并发
  /// 打开两个预览时互相踩（后写覆盖同内容，无副作用）。真正的实现搬到
  /// `skin_view_assets.dart`，手绘页的 3D 拖放面板共用同一份。
  Future<Uri> _materializePage() => materializeSkinViewPage();

  Future<void> _init() async {
    try {
      final pageUri = await _materializePage();

      final controller = WebviewController();
      await controller.initialize();
      await controller.setBackgroundColor(const Color(0xFF1B1D24));
      // 预览页是纯本地页面，关闭右键菜单更清爽
      await controller.setZoomFactor(1.0);

      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);

      await controller.loadUrl(pageUri.toString());
      await _pushSkin();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  /// 把皮肤推给页面。轮询等 `window.loadSkin` 就绪。
  Future<void> _pushSkin() async {
    if (_pushing) return;
    final c = _controller;
    if (c == null) return;
    _pushing = true;

    final r = widget.request;
    final skinUrl = 'data:image/png;base64,${base64Encode(r.skinPng)}';
    final capeUrl =
        r.capePng == null ? '' : 'data:image/png;base64,${base64Encode(r.capePng!)}';

    final payload = jsonEncode({
      'dataUrl': skinUrl,
      'capeUrl': capeUrl,
      'name': r.name,
      'model': r.slim ? 'slim' : 'classic',
      'outer': true,
      'spin': false,
    });

    // loadUrl 返回时页面脚本不一定执行完，轮询等就绪。
    // 每 80ms 试一次，最多 6 秒；超时明确报错而不是留空白画布。
    for (var i = 0; i < 75; i++) {
      try {
        final ok = await c.executeScript(
            'typeof window.loadSkin === "function"');
        if (ok == true) {
          await c.executeScript('window.loadSkin($payload);');
          _pushing = false;
          return;
        }
      } catch (_) {
        // 页面未就绪时 executeScript 会抛，继续等
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    _pushing = false;
    if (!mounted) return;
    setState(() {
      _error = '预览页脚本未在 6 秒内就绪。\n'
          '可能是 WebView2 运行时缺失，或 assets/skinview3d 资源不完整。';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF1B1D24),
      appBar: AppBar(
        backgroundColor: const Color(0xFF23262F),
        foregroundColor: const Color(0xFFE6E8EE),
        elevation: 0,
        title: Text(
          widget.request.name,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            key: const Key('skin_preview_export'),
            tooltip: '导出渲染图（姿势 / 背景 / 倍率）',
            onPressed: _controller == null || _error != null || _exporting
                ? null
                : _openExportDialog,
            icon: _exporting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.save_alt, size: 20),
          ),
          IconButton(
            tooltip: '复位视角',
            onPressed: () {
              _controller?.executeScript(
                  'document.getElementById("btnReset").click();');
            },
            icon: const Icon(Icons.center_focus_strong, size: 20),
          ),
        ],
      ),
      body: _error != null ? _buildError(_error!) : _buildViewer(),
    );
  }

  Widget _buildViewer() {
    final c = _controller;
    if (c == null) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }
    return Webview(c);
  }

  Widget _buildError(String msg) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.view_in_ar_outlined,
                size: 42, color: Color(0xFF7A8291)),
            const SizedBox(height: 14),
            const Text(
              '3D 预览不可用',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: Color(0xFFE6E8EE),
              ),
            ),
            const SizedBox(height: 8),
            SelectableText(
              msg,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12,
                height: 1.7,
                color: Color(0xFF9AA0AD),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              '提示：Windows 上的 3D 预览依赖系统自带的 WebView2 运行时。\n'
              '若系统缺少它，安装「Microsoft Edge WebView2 Runtime」后重试。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 11,
                height: 1.7,
                color: Color(0xFF6E7683),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
