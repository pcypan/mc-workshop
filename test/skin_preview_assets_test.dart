// 3D 预览链路的离线可验证部分：
//   ① assets 里三份资源都在、bundle 大小合理；
//   ② preview.html 不引用任何外部 URL（离线硬要求）；
//   ③ preview.html 里引用 bundle 的方式与 Flutter 侧的落盘方式一致；
//   ④ 落盘流程能把两份文件正确写到临时目录（模拟 _materializePage）。
//
// 之所以不在测试里真的起 WebView2：flutter test 跑在无 GUI 的测试宿主里，
// 拿不到窗口句柄也起不了 WebView2 合成层。真正端到端由人工点开预览页确认，
// 这里把「不依赖 GUI 就能判定错」的部分全部机械验证掉，避免打包后才发现
// 资源缺失或 HTML 引了 CDN 这种低级但致命的错误。
//
// 用法：flutter test test/skin_preview_assets_test.dart
import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('skinview3d 资源齐全且体积合理', () async {
    final bundle =
        await rootBundle.load('assets/skinview3d/skinview3d.bundle.js');
    // 466KB 左右（含内联 three.js）。过小说明下载/打包被截断。
    expect(bundle.lengthInBytes, greaterThan(400 * 1024));
    expect(bundle.lengthInBytes, lessThan(900 * 1024));

    final html = await rootBundle.loadString('assets/skinview3d/preview.html');
    expect(html, contains('skinview3d.bundle.js'));
    expect(html, contains('window.loadSkin'));
    expect(html, contains('setOuterLayerVisible'));
  });

  test('preview.html 不引用任何外部 URL（离线硬要求）', () async {
    final html = await rootBundle.loadString('assets/skinview3d/preview.html');
    // 允许的只有注释里的 http（threejs 文档链接之类）不应存在于资源中。
    // 这里直接禁掉一切 http/https 出现——页面必须能完全断网工作。
    expect(
      RegExp(r'https?://').hasMatch(html),
      isFalse,
      reason: 'preview.html 里出现了外部 URL，会破坏离线可用性',
    );
    // src 只能指向同目录的 bundle
    final srcs = RegExp(r'src\s*=\s*"([^"]+)"')
        .allMatches(html)
        .map((m) => m.group(1)!)
        .toList();
    expect(srcs, equals(['skinview3d.bundle.js']),
        reason: 'preview.html 的 script src 被改动了：$srcs');
  });

  test('落盘流程能把页面与 bundle 写到临时目录', () async {
    final base = Directory.systemTemp.createTempSync('skin3d_test_');
    addTearDown(() => base.deleteSync(recursive: true));

    final html = await rootBundle.loadString('assets/skinview3d/preview.html');
    final bundle =
        await rootBundle.load('assets/skinview3d/skinview3d.bundle.js');

    final htmlFile = File('${base.path}${Platform.pathSeparator}index.html')
      ..writeAsStringSync(html);
    final bundleFile = File(
        '${base.path}${Platform.pathSeparator}skinview3d.bundle.js')
      ..writeAsBytesSync(bundle.buffer.asUint8List());

    expect(htmlFile.existsSync(), isTrue);
    expect(bundleFile.existsSync(), isTrue);
    expect(bundleFile.lengthSync(), bundle.lengthInBytes);
    // URI 必须是 file:// 且指向 index.html——Flutter 侧用它 loadUrl
    expect(htmlFile.uri.scheme, 'file');
    expect(htmlFile.uri.path, endsWith('index.html'));
  });

  test('bundle 里不含会截断 <script> 的序列', () async {
    // 这一条是为此前踩的坑加的：把 bundle 内联进 <script> 会报
    // SyntaxError: Unexpected token '<'。即使最终方案改成独立文件加载，
    // 也保留这条断言，防止有人图省事又去内联。
    final bundle =
        await rootBundle.loadString('assets/skinview3d/skinview3d.bundle.js');
    expect(RegExp(r'</script', caseSensitive: false).hasMatch(bundle), isFalse);
    expect(bundle.contains('<!--'), isFalse);
  });

  // ---------------------------------------------------------------------
  // MC 风格渲染的硬约束
  //
  // 这几条锁的是「观感对齐 MC 游戏」的关键参数。它们很容易在后续改动中被
  // 悄悄退回默认值，而退回后画面依然是「能看的」——只是变回塑料玩偶观感，
  // 肉眼不并排对比很难发现。所以用文本断言把参数钉住。
  // ---------------------------------------------------------------------
  group('MC 风格渲染参数', () {
    late String html;
    setUpAll(() async {
      html = await rootBundle.loadString('assets/skinview3d/preview.html');
    });

    test('使用近正交投影（小 fov），不用默认的 45° 强透视', () {
      // skinview3d 默认 fov=45。压到 12 会让相机自动拉远，透视畸变大幅
      // 收敛，头身比例接近 MC 游戏内的正交观感。
      expect(html, contains('MC_FOV'));
      final m = RegExp(r'MC_FOV\s*=\s*(\d+)').firstMatch(html);
      expect(m, isNotNull, reason: '找不到 MC_FOV 常量');
      final fov = int.parse(m!.group(1)!);
      expect(fov, lessThanOrEqualTo(15), reason: 'fov=$fov 太大，透视仍然明显');
      expect(fov, greaterThanOrEqualTo(6), reason: 'fov=$fov 太小，视野过窄容易裁切');
    });

    test('材质压掉 PBR 高光（metalness=0 / roughness=1 / flatShading）', () {
      // MC 皮肤贴图本质无光照，贴图颜色就是最终颜色。默认的
      // MeshStandardMaterial 会算出高光，观感像塑料模型。
      expect(html, contains('metalness'));
      expect(html, contains('roughness'));
      expect(html, contains('flatShading'));
      expect(html, contains('= 0'), reason: '应有 metalness = 0 的赋值');
      expect(html, contains('= 1'), reason: '应有 roughness = 1 的赋值');
    });

    test('贴图用最近邻采样（1003），避免像素画被插值糊掉', () {
      // THREE.NearestFilter === 1003。线性插值会把 64×64 的像素画抹成糊团，
      // 这是 MC 皮肤渲染的经典错误。
      expect(html, contains('1003'));
      expect(html, contains('generateMipmaps = false'));
    });

    test('环境光按 1/π 补偿（不是 1.05，那个值只有贴图三成亮度）', () {
      expect(html, contains('globalLight'));
      // three.js 的 AmbientLight 是 Lambert 漫反射，输出乘 1/π；
      // 写裸 1.05 实测渲染/贴图亮度比只有 0.22~0.32。
      // 现在的值是 π×1.05 ≈ 3.30，详见 test/preview_lighting_test.dart。
      expect(html, contains('Math.PI * 1.05'),
          reason: '环境光强度被改动：1/π 补偿丢了会把所有皮肤压暗成黑块');
    });

    test('相机点光被调低（默认 0.6 在模型体内，明暗全反）', () {
      expect(html, contains('cameraLight'));
      expect(html, contains('intensity = 0.45'));
    });

    test('关闭色调映射，让贴图颜色 1:1 呈现', () {
      expect(html, contains('toneMapping'));
      expect(html, contains('toneMapping = 0'));
    });

    test('构图目标点取玩家真实包围盒中心，不是硬编码的 16', () {
      // 实测 playerWrapper 包围盒 y ∈ [-16.3, 22.0]，中心约 2.85。
      // 曾经把 target.y 写成 16，导致人物被推到画面下缘、脚被裁掉。
      expect(html, contains('playerBox'));
      expect(RegExp(r'target\.set\(\s*0\s*,\s*cy\s*,\s*0\s*\)').hasMatch(html),
          isTrue,
          reason: 'target.y 应取包围盒中心 cy，而不是硬编码数值');
      expect(RegExp(r'target\.set\(\s*0\s*,\s*16\s*,\s*0\s*\)').hasMatch(html),
          isFalse,
          reason: 'target.y 又被硬编码成 16 了');
    });
  });

  // ---------------------------------------------------------------------
  // 交互手感参数（对标 namemc.com 的「鼠标任意角度拖拽查看」）
  //
  // 渲染质量（上面那组）解决「看起来像不像 MC」；这一组解决「拖起来顺不顺」。
  // 两件事完全独立：画面可以很像 MC，但拖一下飞出去 95°、松手急停，手感依旧
  // 糟糕。skinview3d 的 OrbitControls 默认值对「看小人」这个场景并不合适：
  //   enableDamping=false  → 松手立刻停，像在拖一张静态图
  //   rotateSpeed=1        → 拖 200px 转过 95°，稍一动就转到背面
  //   polarAngle 0~180     → 能翻到头顶上方 / 脚底下方，模型颠倒看得头晕
  // 所以下面把「已调好的那一套」钉死，防止被退回默认值。
  // ---------------------------------------------------------------------
  group('交互手感参数', () {
    late String html;
    setUpAll(() async {
      html = await rootBundle.loadString('assets/skinview3d/preview.html');
    });

    /// 取 applyViewerFeel() 函数体，避免断言误命中页面别处的同名数字。
    String feelBody() {
      final start = html.indexOf('function applyViewerFeel()');
      expect(start, greaterThan(0), reason: 'applyViewerFeel() 不见了');
      final end = html.indexOf('\n  }', start);
      expect(end, greaterThan(start));
      return html.substring(start, end);
    }

    double numOf(String body, String key) {
      final m = RegExp('$key\\s*=\\s*([0-9.]+)').firstMatch(body);
      expect(m, isNotNull, reason: 'applyViewerFeel() 里找不到 $key 的赋值');
      return double.parse(m!.group(1)!);
    }

    test('阻尼开启，松手后有惯性滑行（默认 false 是急停）', () {
      expect(feelBody(), contains('enableDamping = true'));
    });

    test('阻尼系数落在「滑得自然但不失控」区间', () {
      // 0.05 太滑（松手转半圈才停），0.15 太钝（几乎没惯性）。
      // 实测 0.085 下松手 400ms 续航约 22%。
      final f = numOf(feelBody(), 'dampingFactor');
      expect(f, greaterThanOrEqualTo(0.06), reason: 'dampingFactor=$f 太滑');
      expect(f, lessThanOrEqualTo(0.12), reason: 'dampingFactor=$f 太钝');
    });

    test('旋转灵敏度降下来（拖 200px 约 45°，不是默认的 95°）', () {
      final s = numOf(feelBody(), 'rotateSpeed');
      expect(s, lessThanOrEqualTo(0.8), reason: 'rotateSpeed=$s 太灵敏');
      expect(s, greaterThanOrEqualTo(0.4), reason: 'rotateSpeed=$s 太迟滞');
    });

    test('缩放速度略降，滚一格不会一步到位', () {
      final z = numOf(feelBody(), 'zoomSpeed');
      expect(z, lessThan(1.0));
      expect(z, greaterThan(0.5));
    });

    test('禁止平移，模型必须始终居中', () {
      expect(feelBody(), contains('enablePan = false'));
    });

    test('极角限制在 15°~165°：能看头顶和鞋底，但翻不过去', () {
      // 极角从 +Y 轴往下量：0° = 正上方俯视，180° = 正下方仰视。
      // 全放开会让模型颠倒，观感晕。上下各留 15° 余量。
      final body = feelBody();
      final min = RegExp(r'minPolarAngle\s*=\s*(\d+)\s*\*\s*Math\.PI')
          .firstMatch(body);
      final max = RegExp(r'maxPolarAngle\s*=\s*(\d+)\s*\*\s*Math\.PI')
          .firstMatch(body);
      expect(min, isNotNull, reason: 'minPolarAngle 没设');
      expect(max, isNotNull, reason: 'maxPolarAngle 没设');
      expect(int.parse(min!.group(1)!), inInclusiveRange(10, 20));
      expect(int.parse(max!.group(1)!), inInclusiveRange(160, 170));
    });

    test('手感参数在 resetPose() 之后调用', () {
      // resetPose() 内部会重设 min/maxDistance 并调 controls.update()。
      // 若先设手感再 resetPose，update() 会把刚设的极角限制按旧姿态重新夹
      // 一遍，表现为限制偶发失效。顺序写错是很隐蔽的 bug，钉住它。
      final iReset = html.indexOf('resetPose();');
      final iFeel = html.indexOf('applyViewerFeel();');
      expect(iReset, greaterThan(0));
      expect(iFeel, greaterThan(0));
      expect(iFeel, greaterThan(iReset),
          reason: 'applyViewerFeel() 必须排在 resetPose() 之后');
    });
  });
}
