/// 3D 皮肤视图的页面落地：把 `assets/skinview3d/` 里的 HTML 与 bundle
/// 写进临时目录，返回可直接 `loadUrl` 的 file URI。
///
/// 为什么必须落地成文件而不是 `loadHtmlString`：bundle 466KB，页面里用
/// `<script src>` 引它，字符串内联会被 HTML 解析器截断（见
/// `skin_preview_page.dart` 文件头的踩坑记录）。落地成两个真实文件最稳。
///
/// 抽成独立文件的原因：预览页（只读）和手绘页的 3D 拖放面板（可编辑）
/// 是两个入口，落页逻辑必须同源——否则一边改了资源路径、另一边还指着
/// 老路径，表现就是"一个能开一个白屏"。
library;

import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';

/// 临时目录固定用 `skin3d/`，只在内容变化时覆盖写。
///
/// 不每次新建目录：bundle 有 466KB，反复写没必要；两个视图同时打开时
/// 内容也完全一致，谁写都无所谓。
Future<Uri> materializeSkinViewPage() async {
  final base = await getTemporaryDirectory();
  final dir = Directory('${base.path}${Platform.pathSeparator}skin3d');
  if (!dir.existsSync()) dir.createSync(recursive: true);

  final htmlFile = File('${dir.path}${Platform.pathSeparator}index.html');
  final bundleFile =
      File('${dir.path}${Platform.pathSeparator}skinview3d.bundle.js');

  final html = await rootBundle.loadString('assets/skinview3d/preview.html');
  if (!htmlFile.existsSync() || htmlFile.lengthSync() != html.length) {
    htmlFile.writeAsStringSync(html);
  }
  final bundleData =
      await rootBundle.load('assets/skinview3d/skinview3d.bundle.js');
  if (!bundleFile.existsSync() ||
      bundleFile.lengthSync() != bundleData.lengthInBytes) {
    bundleFile.writeAsBytesSync(bundleData.buffer.asUint8List());
  }
  return htmlFile.uri;
}