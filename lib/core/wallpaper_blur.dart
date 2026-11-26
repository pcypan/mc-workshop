/// 壁纸毛玻璃模糊强度计算。
///
/// 壁纸透明度调高后，遮罩变薄、壁纸花纹会透到文字底下导致看不清。
/// 解决思路：透明度越高，给壁纸施加越强的背景模糊，让壁纸退成柔和的
/// 色块氛围，而叠在上面的文字始终保持足够对比度。
///
/// 纯 Dart 无 Flutter 依赖，便于单测。
library;

/// 默认壁纸可见度。低于/等于该值时不模糊，保证老用户外观零变化。
const double kWallpaperBaseOpacity = 0.18;

/// 透明度拉满（1.0）时的最大高斯模糊半径（sigma）。
/// 足够让壁纸退化为柔和色块，但不会糊成一团纯色、仍保留色彩氛围。
const double kWallpaperMaxBlurSigma = 18.0;

/// 按壁纸可见度返回高斯模糊半径。
///
/// - opacity <= 0.18：返回 0（不模糊，历史外观不变）；
/// - 0.18 < opacity < 1：线性增长；
/// - opacity >= 1：返回 [kWallpaperMaxBlurSigma]。
///
/// 传入非有限值或缺省时回退到默认，不做任何钳制外的行为。
double wallpaperBlurSigma(double opacity) {
  final v = opacity.isFinite ? opacity : kWallpaperBaseOpacity;
  if (v <= kWallpaperBaseOpacity) return 0.0;
  final t = ((v - kWallpaperBaseOpacity) / (1.0 - kWallpaperBaseOpacity))
      .clamp(0.0, 1.0);
  return (t * kWallpaperMaxBlurSigma).toDouble();
}
