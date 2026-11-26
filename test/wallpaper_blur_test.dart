/// 壁纸毛玻璃模糊强度：默认不模糊、高透明度增强、边界钳制。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/wallpaper_blur.dart';

void main() {
  group('wallpaperBlurSigma', () {
    test('默认 0.18 及以下不模糊，老外观零变化', () {
      expect(wallpaperBlurSigma(0.0), 0.0);
      expect(wallpaperBlurSigma(0.1), 0.0);
      expect(wallpaperBlurSigma(kWallpaperBaseOpacity), 0.0);
    });

    test('透明度越高模糊越强，拉满达到上限', () {
      final low = wallpaperBlurSigma(0.4);
      final mid = wallpaperBlurSigma(0.7);
      final high = wallpaperBlurSigma(1.0);
      expect(low, greaterThan(0));
      expect(mid, greaterThan(low));
      expect(high, greaterThan(mid));
      expect(high, closeTo(kWallpaperMaxBlurSigma, 1e-9));
    });

    test('越界与非有限值钳制/回退，不产生异常', () {
      expect(wallpaperBlurSigma(-1), 0.0);
      expect(wallpaperBlurSigma(2.0), closeTo(kWallpaperMaxBlurSigma, 1e-9));
      expect(wallpaperBlurSigma(double.nan), 0.0,
          reason: '非有限值回退到默认值，默认不模糊');
      expect(wallpaperBlurSigma(double.infinity), 0.0);
    });
  });
}
