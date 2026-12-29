// 皮肤卡片悬停壳、头像缩略图与脸部绘制器。
part of 'skin_tab.dart';

/// 卡片悬停壳：250 张皮肤排成网格，没有 hover 反馈时很难判断鼠标停在哪张。
/// 只负责 hover 状态，样式仍由卡片自己决定（内置卡与本地卡边框规则不同）。
class _SkinTile extends StatefulWidget {
  const _SkinTile({required this.child});

  final Widget Function(bool hover) child;

  @override
  State<_SkinTile> createState() => _SkinTileState();
}

class _SkinTileState extends State<_SkinTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: widget.child(_hover),
  );
}





/// 卡片头像：从 64×64 / 64×32 皮肤贴图里裁出正面脸部（含外层帽/头饰），
/// 用最近邻缩放保持像素感；比整身缩略图在 3 列小卡里更容易辨认。
class _SkinFaceThumb extends StatefulWidget {
  const _SkinFaceThumb.file(this.path, {this.size = 46})
      : assetPath = null;

  const _SkinFaceThumb.asset(this.assetPath, {this.size = 46})
      : path = null;

  final String? path;
  final String? assetPath;
  final double size;

  @override
  State<_SkinFaceThumb> createState() => _SkinFaceThumbState();
}

class _SkinFaceThumbState extends State<_SkinFaceThumb> {
  ui.Image? _image;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _SkinFaceThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.assetPath != widget.assetPath) {
      _failed = false;
      _load();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      Uint8List? bytes;
      final path = widget.path;
      final assetPath = widget.assetPath;
      if (path != null) {
        final file = File(path);
        if (!file.existsSync()) {
          if (mounted) setState(() => _failed = true);
          return;
        }
        bytes = file.readAsBytesSync();
      } else if (assetPath != null) {
        final data = await rootBundle.load(assetPath);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      }
      if (bytes == null) return;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      final old = _image;
      setState(() => _image = frame.image);
      old?.dispose();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Icon(Icons.person_outline_rounded,
          size: widget.size * 0.62, color: const Color(0xFF8FA8BF));
    }
    if (_image == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 1.5),
          ),
        ),
      );
    }
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: CustomPaint(painter: _FacePainter(_image!)),
    );
  }
}

class _FacePainter extends CustomPainter {
  const _FacePainter(this.image);
  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    final dst = Offset.zero & size;
    final paint = Paint()
      ..filterQuality = FilterQuality.none
      ..isAntiAlias = false;
    canvas.drawImageRect(
      image,
      const Rect.fromLTWH(8, 8, 8, 8),
      dst,
      paint,
    );
    if (image.width >= 64 && image.height >= 64) {
      canvas.drawImageRect(
        image,
        const Rect.fromLTWH(40, 8, 8, 8),
        dst,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FacePainter oldDelegate) =>
      oldDelegate.image != image;
}
