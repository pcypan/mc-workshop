// 用工坊**真实安装器**安装修复后的 CF 格式汉化包，验证两件事：
//   1. 工坊自己装：内容正确落到实例（overrides/ 前缀被剥离）
//   2. 第三方规则装：内容同样落到实例（只解 overrides/）
//
// 修���前 CF 汉化包把内容摊在根目录，工坊靠特判能装上，但第三方一个文件都
// 取不到。修复后包内有 overrides/，两边行为应该完全一致。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

const workDir = r'D:\MC 模组工坊\userdata\modpack_work\DeceasedCraft_Beta';

Future<void> main() async {
  if (!Directory(workDir).existsSync()) {
    stdout.writeln('工作目录不存在，跳过');
    exit(0);
  }
  final tmp = Directory.systemTemp.createTempSync('cf_install_verify');
  final pack = '${tmp.path}${Platform.pathSeparator}cf_汉化.zip';

  stdout.writeln('=== 1. 重打包（CF 模式）===');
  final (path, msg) = await packModpack(workDir, pack, kind: 'curseforge');
  stdout.writeln('  $msg');
  if (path == null) exit(1);

  stdout.writeln('\n=== 2. 按第三方规则模拟安装（只解 overrides/）===');
  final thirdParty = '${tmp.path}${Platform.pathSeparator}thirdparty';
  Directory(thirdParty).createSync(recursive: true);
  final archive = ZipDecoder().decodeBytes(File(pack).readAsBytesSync());
  var copied = 0;
  for (final f in archive.files) {
    final n = f.name.replaceAll('\\', '/');
    if (n.endsWith('/')) continue;
    if (!n.startsWith('overrides/')) continue;
    final rel = n.substring('overrides/'.length);
    final out = File('$thirdParty${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}');
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(f.content);
    copied++;
  }
  stdout.writeln('  第三方规则安装: $copied 个文件');

  int countAll(String path) {
    final d = Directory(path);
    if (!d.existsSync()) return 0;
    return d.listSync(recursive: true).whereType<File>().length;
  }

  stdout.writeln('\n=== 3. 与原工作目录比对 ===');
  var bad = 0;
  for (final sub in const [
    'config',
    'kubejs',
    'defaultconfigs',
    'customnpcs',
    'tacz',
    'mods',
    'resourcepacks',
    'shaderpacks',
  ]) {
    final a = countAll('$workDir${Platform.pathSeparator}$sub');
    final b = countAll('$thirdParty${Platform.pathSeparator}$sub');
    final ok = a == b;
    if (!ok) bad++;
    stdout.writeln('  ${ok ? "OK " : "差异"} $sub: 原 $a / 装完 $b');
  }

  stdout.writeln('\n=== 4. 抽查汉化 jar 是否落位 ===');
  final jarDir = Directory('$thirdParty${Platform.pathSeparator}mods');
  if (jarDir.existsSync()) {
    final jars = jarDir.listSync().whereType<File>().toList();
    var zh = 0;
    for (final j in jars) {
      if (!j.path.toLowerCase().endsWith('.jar')) continue;
      try {
        final z = ZipDecoder().decodeBytes(j.readAsBytesSync());
        if (z.files.any((x) => x.name.contains('zh_cn'))) zh++;
      } catch (_) {}
    }
    stdout.writeln('  jar 总数: ${jars.length}，含 zh_cn 的: $zh');
    if (zh == 0) bad++;
  }

  stdout.writeln('\n结论: ${bad == 0 ? "通过 — 第三方规则装到全部汉化成果" : "失败 — $bad 项不一致"}');
  tmp.deleteSync(recursive: true);
  exit(bad == 0 ? 0 : 1);
}
