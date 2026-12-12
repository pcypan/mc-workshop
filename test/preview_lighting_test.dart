/// 3D 预览光照回归：环境光必须按 1/π 补偿，否则整体只剩三成亮度。
///
/// 背景：three.js 的 AmbientLight 是 Lambert 漫反射，输出要乘 1/π。
/// 强度写 1.05 时实测「渲染亮度 / 贴图亮度」= 0.22~0.32，渲染后 88% 以上
/// 像素是暗块（皮肤贴图里已经烤好了明暗，再压一次就黑成一片）。
/// 标定（tools/calibrate_light.py）：π×1.05 ≈ 3.30 时比值回到 1.0 附近；
/// 再往上到 π×1.2 会把银色/浅灰材质洗成白色，所以上限也卡住。
///
/// 这个测试不渲染（渲染要 Edge + puppeteer，跑不进 flutter test），
/// 只守住参数：真正的亮度比对靠 tools/brightness_compare.py。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final html = File('assets/skinview3d/preview.html').readAsStringSync();

  test('环境光强度按 π 的倍数给，且落在 1.0~1.2π', () {
    final m = RegExp(r'globalLight\.intensity\s*=\s*Math\.PI\s*\*\s*([0-9.]+)')
        .firstMatch(html);
    expect(m, isNotNull,
        reason: '环境光应写成 Math.PI * k（k≈1.05），写成裸数字会丢掉 1/π 补偿');
    final k = double.parse(m!.group(1)!);
    expect(k, greaterThanOrEqualTo(1.0), reason: '低于 1.0π 会把皮肤压暗');
    expect(k, lessThanOrEqualTo(1.2),
        reason: '高于 1.2π 会把浅色材质洗成白色（ultraman-tiga 的银色会消失）');
  });

  test('没有残留的裸 1.05 环境光设置', () {
    expect(RegExp(r'globalLight\.intensity\s*=\s*1\.05\s*;').hasMatch(html), isFalse,
        reason: '旧值 1.05 是「只有贴图三成亮度」的元凶，不能回退');
  });

  test('相机挂的点光源不当主光用（强度 <= 0.6）', () {
    final m = RegExp(r'cameraLight\.intensity\s*=\s*([0-9.]+)').firstMatch(html);
    if (m != null) {
      expect(double.parse(m.group(1)!), lessThanOrEqualTo(0.6),
          reason: '相机光距离约 161，平方衰减后贡献≈0；调大只会让近处过曝');
    }
  });
}
