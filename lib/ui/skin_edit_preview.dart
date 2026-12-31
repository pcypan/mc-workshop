/// 皮肤编辑实时预览：正/背小人 + 打开完整 3D 预览入口。
///
/// 换色/绘制后由调用方重新编码 PNG 并换 [cacheKey]，[SkinFigure] 会按新
/// bytes 刷新。小人用本地正交渲染，即时无延迟；要看帽檐厚度、外层空隙、
/// 披风摆动这些只有立体视角才成立的效果，点按钮进 WebView 的真 3D 预览。
library;

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../launcher/skin_preview_page.dart'
    show SkinPreviewPage, SkinPreviewRequest;
import '../launcher/skin_service.dart' show SkinModel;
import 'skin_preview.dart' show SkinFigure;
import 'theme.dart';

class SkinEditPreview extends StatelessWidget {
  const SkinEditPreview({
    super.key,
    required this.skinPng,
    this.capePng,
    required this.cacheKey,
    this.slim = false,
    this.name = '编辑中的皮肤',
    this.figureHeight = 150,
  });

  /// 当前皮肤 PNG（每次编辑后重新编码）。
  final Uint8List? skinPng;

  /// 当前披风 PNG（64×32）；为空表示无披风。
  final Uint8List? capePng;

  /// 变化即触发 SkinFigure 重新解码，避免 bytes 相同被缓存命中不刷新。
  final String cacheKey;

  final bool slim;
  final String name;
  final double figureHeight;

  Future<void> _open3d(BuildContext context) async {
    final png = skinPng;
    if (png == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => SkinPreviewPage(
          request: SkinPreviewRequest(
            name: name,
            skinPng: png,
            capePng: capePng,
            slim: slim,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final hasSkin = skinPng != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.account_box, size: 17, color: c.grass),
            const SizedBox(width: 8),
            Text('2D 正反面实时预览',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.text)),
            if (capePng != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: c.diamond.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text('含披风',
                    style: TextStyle(fontSize: 10, color: c.diamond)),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Center(
          child: hasSkin
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkinFigure(
                      key: const Key('skin_edit_preview_front'),
                      bytes: skinPng,
                      cacheKey: 'front_$cacheKey',
                      model: slim ? SkinModel.slim : SkinModel.classic,
                      showOuter: true,
                      width: figureHeight / 2,
                      height: figureHeight,
                    ),
                    const SizedBox(width: 20),
                    SkinFigure(
                      key: const Key('skin_edit_preview_back'),
                      bytes: skinPng,
                      cacheKey: 'back_$cacheKey',
                      model: slim ? SkinModel.slim : SkinModel.classic,
                      back: true,
                      showOuter: true,
                      width: figureHeight / 2,
                      height: figureHeight,
                    ),
                  ],
                )
              : Container(
                  height: figureHeight,
                  alignment: Alignment.center,
                  child: Icon(Icons.person_outline,
                      size: figureHeight * 0.6, color: c.muted),
                ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('skin_edit_open_3d'),
          onPressed: hasSkin ? () => _open3d(context) : null,
          icon: const Icon(Icons.threed_rotation, size: 18),
          label: const Text('打开 3D 预览（可旋转 / 缩放）'),
          style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 42)),
        ),
      ],
    );
  }
}
