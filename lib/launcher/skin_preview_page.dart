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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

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

class _SkinPreviewPageState extends State<SkinPreviewPage> {
  WebviewController? _controller;
  String? _error;
  bool _pushing = false;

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
  /// 临时目录用 `skin3d/` 固定子目录，每次覆盖写：避免每次打开都堆新目录，
  /// 也避免并发打开两个预览时互相踩（后写覆盖同内容，无副作用）。
  Future<Uri> _materializePage() async {
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}skin3d');
    if (!dir.existsSync()) dir.createSync(recursive: true);

    final htmlFile = File('${dir.path}${Platform.pathSeparator}index.html');
    final bundleFile =
        File('${dir.path}${Platform.pathSeparator}skinview3d.bundle.js');

    // 只在内容变化时写，减少无谓 IO（bundle 466KB，反复写没必要）
    final html = await rootBundle.loadString('assets/skinview3d/preview.html');
    if (!htmlFile.existsSync() || htmlFile.lengthSync() != html.length) {
      htmlFile.writeAsStringSync(html);
    }
    final bundleData = await rootBundle.load('assets/skinview3d/skinview3d.bundle.js');
    if (!bundleFile.existsSync() ||
        bundleFile.lengthSync() != bundleData.lengthInBytes) {
      bundleFile.writeAsBytesSync(bundleData.buffer.asUint8List());
    }
    return htmlFile.uri;
  }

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
