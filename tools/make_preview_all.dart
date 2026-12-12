// 把「全部内置皮肤」打包成一个可直接双击打开的 3D 预览页。
//
// 与 make_preview_demo.dart 的区别：那个只塞 4 张代表性皮肤、用来验证拖拽手感；
// 这个是**全量 200 张**，底部做成可搜索的切换条，用来看整套库的成色。
//
// 关键点（沿用 demo 的结论）：
// - bundle 不能内联进 <script>（里面有 </script 片段会截断），必须独立文件放同目录；
// - 皮肤图走 data: URL 内联，避免 file:// 下读本地图片被 CORS 拦掉。
//
// 用法：dart run tools/make_preview_all.dart
// 输出：Output/preview_all/index.html + skinview3d.bundle.js
import 'dart:convert';
import 'dart:io';

const _out = 'Output/preview_all';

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

  final avail = <Map<String, String>>[];
  for (final m in manifest) {
    final file = m['file'].toString();
    final p = 'assets/builtin_skins/$file';
    // 披风贴图不是独立皮肤，跳过（文件名以 _cape 结尾）。
    if (file.endsWith('_cape.png')) continue;
    if (!File(p).existsSync()) continue;
    avail.add({
      'file': file,
      'name': (m['name'] ?? file).toString(),
      'cat': (m['category'] ?? '').toString(),
      'url': 'data:image/png;base64,'
          '${base64Encode(File(p).readAsBytesSync())}',
    });
  }
  if (avail.isEmpty) {
    stderr.writeln('没有任何可用皮肤，中止');
    exit(1);
  }

  // 底部切换条：搜索框 + 横向滚动的皮肤按钮列表（200 个按钮平铺会撑爆屏）。
  final bar = StringBuffer('''
<div id="demo-bar" style="position:fixed;left:0;right:0;bottom:0;z-index:99;
  display:flex;gap:10px;align-items:center;padding:10px 14px;
  background:rgba(16,18,22,.9);backdrop-filter:blur(8px);
  border-top:1px solid rgba(255,255,255,.12);
  font:13px/1.4 system-ui,'Microsoft YaHei',sans-serif;color:#dfe4ea">
  <input id="demo-q" placeholder="搜索皮肤名…" style="flex:0 0 150px;
    background:rgba(255,255,255,.08);border:1px solid rgba(255,255,255,.18);
    color:#dfe4ea;border-radius:6px;padding:5px 9px;font-size:12px;outline:none">
  <span id="demo-pick" style="display:flex;gap:6px;overflow-x:auto;
    max-width:calc(100vw - 480px);padding-bottom:2px"></span>
  <span id="demo-cur" style="flex:1;text-align:right;opacity:.7;
    white-space:nowrap;overflow:hidden;text-overflow:ellipsis"></span>
</div>
<script>
(function () {
  var skins = ${jsonEncode(avail)};
  var box = document.getElementById('demo-pick');
  var q = document.getElementById('demo-q');
  var cur = document.getElementById('demo-cur');

  function btn(s, i) {
    var b = document.createElement('button');
    b.textContent = s.name;
    b.dataset.name = s.name.toLowerCase();
    b.style.cssText = 'cursor:pointer;border:1px solid rgba(255,255,255,.18);' +
      'background:rgba(255,255,255,.06);color:#dfe4ea;border-radius:6px;' +
      'padding:5px 11px;font-size:12px;white-space:nowrap;transition:.15s';
    b.onmouseenter = function(){ b.style.background='rgba(255,255,255,.16)'; };
    b.onmouseleave = function(){ b.style.background='rgba(255,255,255,.06)'; };
    b.onclick = function () {
      window.loadSkin({ dataUrl: s.url });
      cur.textContent = s.name;
    };
    box.appendChild(b);
  }
  skins.forEach(btn);

  q.oninput = function () {
    var k = q.value.trim().toLowerCase();
    Array.prototype.forEach.call(box.children, function (b) {
      b.style.display = (!k || b.dataset.name.indexOf(k) >= 0) ? '' : 'none';
    });
  };

  cur.textContent = skins[0].name;
  setTimeout(function(){ window.loadSkin({ dataUrl: skins[0].url }); }, 60);
})();
</script>
''');

  html = html.replaceFirst('</body>', '$bar</body>');
  File('$_out/index.html').writeAsStringSync(html);

  print('输出目录：$_out');
  print('  index.html                 ${File('$_out/index.html').lengthSync()} bytes');
  print('  skinview3d.bundle.js       '
      '${File('$_out/skinview3d.bundle.js').lengthSync()} bytes');
  print('  内联皮肤 ${avail.length} 张');
  print('双击 index.html 即可离线拖拽查看全部内置皮肤。');
}
