// 把 3D 预览页打包成「一个单文件、可直接双击打开」的演示页。
//
// 为什么需要它：真实预览跑在 Flutter 的 WebView2 里，要验证手感必须先跑起
// 桌面端。把 preview.html + bundle + 若干张皮肤内联/落盘到同一目录，双击
// index.html 就能亲手拖拽，是验证「阻尼顺不顺、极角挡不挡」最省事的路径。
//
// 关键点：bundle 不能内联进 <script>（里面有 </script 片段会截断），必须作为
// 独立文件放同目录；皮肤图走 data: URL 内联，避免 file:// 下读本地图片被拦。
//
// 用法：dart run tools/make_preview_demo.dart
import 'dart:convert';
import 'dart:io';

const _out = 'Output/preview_demo';

/// 演示用的几张代表性皮肤（覆盖不同配色与造型，方便对比）。
const _skins = <String>[
  'astro-boy-frame.png',
  'azure-robo-cat.png',
  'abyss-diver.png',
  'abyssal-contractee.png',
];

void main() {
  final dir = Directory(_out);
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  dir.createSync(recursive: true);

  var html = File('assets/skinview3d/preview.html').readAsStringSync();
  File('assets/skinview3d/skinview3d.bundle.js')
      .copySync('$_out/skinview3d.bundle.js');

  final manifest = (jsonDecode(
          File('assets/builtin_skins/manifest.json').readAsStringSync())
      as List<dynamic>)
      .cast<Map>();

  final avail = <Map>[];
  for (final m in _skins) {
    final p = 'assets/builtin_skins/$m';
    if (!File(p).existsSync()) {
      print('！缺文件，跳过：$m');
      continue;
    }
    final meta = manifest.firstWhere(
      (e) => e['file'] == m,
      orElse: () => <String, dynamic>{},
    );
    avail.add({
      'file': m,
      'name': (meta['name'] ?? m).toString(),
      'url': 'data:image/png;base64,'
          '${base64Encode(File(p).readAsBytesSync())}',
    });
  }
  if (avail.isEmpty) {
    stderr.writeln('没有任何可用皮肤，中止');
    exit(1);
  }

  // 选择条 + 自检信息面板。插在 </body> 前，不动原页面结构。
  final bar = StringBuffer('''
<div id="demo-bar" style="position:fixed;left:0;right:0;bottom:0;z-index:99;
  display:flex;gap:8px;align-items:center;padding:10px 14px;
  background:rgba(16,18,22,.86);backdrop-filter:blur(8px);
  border-top:1px solid rgba(255,255,255,.12);
  font:13px/1.4 system-ui,'Microsoft YaHei',sans-serif;color:#dfe4ea">
  <span style="opacity:.62;margin-right:2px">皮肤</span>
  <span id="demo-pick" style="display:flex;gap:6px;flex-wrap:wrap"></span>
  <span style="flex:1"></span>
  <span id="demo-hint" style="opacity:.55">左键拖动旋转 · 滚轮缩放 · 上下各留 15° 余量</span>
</div>
<script>
(function () {
  var skins = ${jsonEncode(avail)};
  var box = document.getElementById('demo-pick');
  skins.forEach(function (s, i) {
    var b = document.createElement('button');
    b.textContent = s.name;
    b.style.cssText = 'cursor:pointer;border:1px solid rgba(255,255,255,.18);' +
      'background:rgba(255,255,255,.06);color:#dfe4ea;border-radius:6px;' +
      'padding:5px 11px;font-size:12px;transition:.15s';
    b.onmouseenter = function(){ b.style.background='rgba(255,255,255,.16)'; };
    b.onmouseleave = function(){ b.style.background='rgba(255,255,255,.06)'; };
    b.onclick = function () { window.loadSkin({ dataUrl: s.url }); };
    box.appendChild(b);
    if (i === 0) { setTimeout(function(){ window.loadSkin({ dataUrl: s.url }); }, 60); }
  });
})();
</script>
''');

  html = html.replaceFirst('</body>', '$bar</body>');
  File('$_out/index.html').writeAsStringSync(html);

  print('输出目录：$_out');
  print('  index.html                 ${File('$_out/index.html').lengthSync()} bytes');
  print('  skinview3d.bundle.js       '
      '${File('$_out/skinview3d.bundle.js').lengthSync()} bytes');
  print('  内联皮肤 ${avail.length} 张：'
      '${avail.map((e) => e['name']).join(' / ')}');
  print('双击 index.html 即可离线拖拽查看。');
}
