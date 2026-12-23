// 可视化拾色器：SV 饱和度/明度面板 + Hue 竖条 + HEX 输入 + 预置色。
// 供设置页「界面底色 → 自定义」使用，纯展示组件不含业务配置逻辑。
library;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// RGB → HSV。h ∈ [0,360)，s/v ∈ [0,1]。
({double h, double s, double v}) mcRgbToHsv(Color color) {
  final hsv = HSVColor.fromColor(color);
  return (h: hsv.hue, s: hsv.saturation, v: hsv.value);
}

/// HSV → RGB，入参越界时钳制到合法范围。
Color mcHsvToColor(double h, double s, double v) => HSVColor.fromAHSV(
      1.0,
      h.clamp(0.0, 360.0).toDouble(),
      s.clamp(0.0, 1.0).toDouble(),
      v.clamp(0.0, 1.0).toDouble(),
    ).toColor();

/// Color → #RRGGBB（大写十六进制），丢弃 alpha。
String mcColorToHex(Color color) =>
    '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// 常用预置色：兼顾内置底色档与参考图里的浅灰 #EEEEEE。
const List<Color> kColorPickerPresets = [
  Color(0xFFFFFFFF),
  Color(0xFFEEEEEE),
  Color(0xFFDCE9D9),
  Color(0xFFEFE7DA),
  Color(0xFFDCE4F0),
  Color(0xFF1A2126),
  Color(0xFF1C2B24),
  Color(0xFF29221A),
  Color(0xFF18223A),
  Color(0xFF241D19),
];

/// 拾色器弹窗。确认返回选中的 [Color]，取消返回 null。
class ColorPickerDialog extends StatefulWidget {
  const ColorPickerDialog({
    super.key,
    required this.initialColor,
    this.title = '选择颜色',
    this.presets = kColorPickerPresets,
  });

  final Color initialColor;
  final String title;
  final List<Color> presets;

  /// 便捷调用：显示弹窗并返回用户确认的颜色。
  static Future<Color?> show(
    BuildContext context, {
    required Color initialColor,
    String title = '选择颜色',
    List<Color> presets = kColorPickerPresets,
  }) {
    return showDialog<Color>(
      context: context,
      builder: (_) => ColorPickerDialog(
        initialColor: initialColor,
        title: title,
        presets: presets,
      ),
    );
  }

  @override
  State<ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<ColorPickerDialog> {
  late double _h;
  late double _s;
  late double _v;
  late final TextEditingController _hexCtl;
  static const double _svHeight = 190.0;
  static const double _hueWidth = 26.0;

  Color get _current => mcHsvToColor(_h, _s, _v);

  @override
  void initState() {
    super.initState();
    final hsv = mcRgbToHsv(widget.initialColor);
    _h = hsv.h;
    _s = hsv.s;
    _v = hsv.v;
    _hexCtl = TextEditingController(text: mcColorToHex(widget.initialColor));
  }

  @override
  void dispose() {
    _hexCtl.dispose();
    super.dispose();
  }

  void _setColor(Color color) {
    final hsv = mcRgbToHsv(color);
    setState(() {
      _h = hsv.h;
      _s = hsv.s;
      _v = hsv.v;
      _hexCtl.text = mcColorToHex(color);
    });
  }

  void _updateSv(Offset p, Size size) {
    setState(() {
      _s = (p.dx / size.width).clamp(0.0, 1.0).toDouble();
      _v = (1 - p.dy / size.height).clamp(0.0, 1.0).toDouble();
      _hexCtl.text = mcColorToHex(_current);
    });
  }

  void _updateHue(double dy, double height) {
    setState(() {
      _h = (dy / height * 360).clamp(0.0, 360.0).toDouble();
      _hexCtl.text = mcColorToHex(_current);
    });
  }

  Widget _buildSvPanel() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, _svHeight);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => _updateSv(d.localPosition, size),
          onHorizontalDragUpdate: (d) => _updateSv(d.localPosition, size),
          onVerticalDragUpdate: (d) => _updateSv(d.localPosition, size),
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: Stack(
              children: [
                Positioned.fill(child: CustomPaint(painter: _SvPainter(_h))),
                Positioned(
                  left: _s * size.width - 9,
                  top: (1 - _v) * size.height - 9,
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2.5),
                      boxShadow: const [
                        BoxShadow(color: Colors.black54, blurRadius: 3),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHueBar() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (d) => _updateHue(d.localPosition.dy, _svHeight),
      onVerticalDragUpdate: (d) => _updateHue(d.localPosition.dy, _svHeight),
      child: SizedBox(
        width: _hueWidth,
        height: _svHeight,
        child: const CustomPaint(painter: _HuePainter()),
      ),
    );
  }

  Widget _swatch(Color color, {required Color border}) => Container(
        width: 40,
        height: 28,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: border),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return AlertDialog(
      key: const Key('color_picker_dialog'),
      title: Text(widget.title, style: const TextStyle(fontSize: 16)),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // SV 面板 + Hue 竖条
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _buildSvPanel()),
                const SizedBox(width: 10),
                SizedBox(width: _hueWidth, child: _buildHueBar()),
              ],
            ),
            const SizedBox(height: 14),
            // 旧色 → 新色 + HEX 输入
            Row(
              children: [
                _swatch(widget.initialColor, border: c.line),
                const SizedBox(width: 6),
                Icon(Icons.arrow_forward, size: 16, color: c.muted),
                const SizedBox(width: 6),
                _swatch(_current, border: c.line),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: const Key('color_picker_hex'),
                    controller: _hexCtl,
                    decoration: const InputDecoration(
                      prefixText: '# ',
                      border: OutlineInputBorder(),
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    ),
                    onChanged: (v) {
                      final parsed = mcParseSurfaceHex(v);
                      if (parsed != null) {
                        final hsv = mcRgbToHsv(parsed);
                        setState(() {
                          _h = hsv.h;
                          _s = hsv.s;
                          _v = hsv.v;
                        });
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('预置颜色', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                for (final preset in widget.presets)
                  GestureDetector(
                    key: Key('color_picker_preset_${mcColorToHex(preset)}'),
                    onTap: () => _setColor(preset),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: preset,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: preset == _current ? c.grass : c.line,
                          width: preset == _current ? 2 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('color_picker_confirm'),
          onPressed: () => Navigator.of(context).pop(_current),
          child: const Text('确认'),
        ),
      ],
    );
  }
}

/// SV 面板：底层纯 hue 色 + 白横向渐变 + 黑纵向渐变。
class _SvPainter extends CustomPainter {
  const _SvPainter(this.hue);

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final pure = mcHsvToColor(hue, 1, 1);
    canvas.drawRect(rect, Paint()..color = pure);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.white, pure.withValues(alpha: 0)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [Colors.transparent, Colors.black],
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(rect),
    );
    canvas.drawRect(
      rect.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.black26,
    );
  }

  @override
  bool shouldRepaint(_SvPainter old) => old.hue != hue;
}

/// Hue 竖条：红 → 黄 → 绿 → 青 → 蓝 → 品红 → 红。
class _HuePainter extends CustomPainter {
  const _HuePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final colors = [
      for (var i = 0; i <= 6; i++) mcHsvToColor(i * 60.0, 1, 1),
    ];
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: colors,
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
        ).createShader(rect),
    );
    canvas.drawRect(
      rect.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = Colors.black26,
    );
  }

  @override
  bool shouldRepaint(_HuePainter old) => false;
}
