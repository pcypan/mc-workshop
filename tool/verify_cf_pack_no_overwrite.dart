// CF 汉化包「同名覆盖」实机验证（真实 DeceasedCraft 工作目录）：
//
// 场景：把真实汉化工作目录重打包成 CF 格式（含清单裁剪），然后按
// 第三方启动器（PCL/HMCL/PrismLauncher）的真实规则安装：
//   1. 按 manifest.json 的 files[] 从 CurseForge CDN 下载**原版** Mod
//      （用同名占位文件模拟下载结果）
//   2. 再解压 overrides/ 覆盖到实例（HMCL/PCL 均为覆盖写）
//
// 判定：
//   A) 修复后清单里不应再有任何与包内文件同名的条目
//   B) 装完后 mods/ 里的 jar 必须是汉化版（未被占位原版覆盖）
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';

const workDir = r'D:\MC 模组工坊\userdata\modpack_work\DeceasedCraft_Beta';
const cachePath = r'D:\MC 模组工坊\userdata\cf_link_cache.json';

Future<void> main() async {
  if (!Directory(workDir).existsSync()) {
    stdout.writeln('工作目录不存在，跳过');
    exit(0);
  }

  final cfNames = CfLinkCache(cachePath).knownFileNames();
  stdout.writeln('CF 文件名映射: ${cfNames.length} 条');

  final manifestPath = '$workDir${Platform.pathSeparator}manifest.json';
  final before = jsonDecode(File(manifestPath).readAsStringSync()) as Map;
  final beforeFiles = (before['files'] as List).length;
  stdout.writeln('重打包前 manifest files[]: $beforeFiles 条');

  final tmp = Directory.systemTemp.createTempSync('cf_prune_real');
  final pack = '${tmp.path}${Platform.pathSeparator}cf_pack.zip';

  stdout.writeln('\n=== 1. 重打包（CF 模式，带清单裁剪）===');
  final (path, msg) = await packModpack(
    workDir,
    pack,
    kind: 'curseforge',
    cfFileNames: cfNames,
  );
  stdout.writeln('  $msg');
  if (path == null) exit(1);

  final after = jsonDecode(File(manifestPath).readAsStringSync()) as Map;
  final afterFiles = (after['files'] as List).length;
  stdout.writeln('  重打包后 manifest files[]: $afterFiles 条'
      '（剔除 ${beforeFiles - afterFiles} 条同名项）');

  // 包内 mods 的文件名集合（小写）
  final modsDir = Directory('$workDir${Platform.pathSeparator}mods');
  final present = <String>{
    for (final e in modsDir.listSync())
      if (e is File) e.path.split(RegExp(r'[\\/]')).last.toLowerCase()
  };

  final links = jsonDecode(File(cachePath).readAsStringSync()) as Map;
  final linkMap = (links['links'] as Map?) ?? const {};

  // A) 清单残留条目不得与包内同名
  var stillConflicting = 0;
  for (final e in (after['files'] as List)) {
    if (e is! Map) continue;
    final pid = (e['projectID'] as num?)?.toInt();
    final fid = (e['fileID'] as num?)?.toInt();
    if (pid == null || fid == null) continue;
    final v = linkMap['$pid:$fid'];
    final fn = (v is Map ? '${v['fileName'] ?? ''}' : '').toLowerCase();
    if (fn.isNotEmpty && present.contains(fn)) stillConflicting++;
  }
  stdout.writeln('  清单残留条目中仍与包内同名: $stillConflicting 个');
  if (stillConflicting != 0) {
    stdout.writeln('  ❌ 仍有同名冲突，修复未生效');
    tmp.deleteSync(recursive: true);
    exit(1);
  }

  stdout.writeln('\n=== 2. 按第三方规则安装（先下载 files[]，再解 overrides）===');
  final inst =
      Directory('${tmp.path}${Platform.pathSeparator}installed')
        ..createSync(recursive: true);
  final instMods =
      Directory('${inst.path}${Platform.pathSeparator}mods')..createSync();

  // 2a. 第三方按 files[] 下载原版 Mod（占位内容模拟 CF CDN 结果）
  var downloaded = 0;
  for (final e in (after['files'] as List)) {
    if (e is! Map) continue;
    final pid = (e['projectID'] as num?)?.toInt();
    final fid = (e['fileID'] as num?)?.toInt();
    if (pid == null || fid == null) continue;
    final v = linkMap['$pid:$fid'];
    final fn = (v is Map ? '${v['fileName'] ?? ''}' : '');
    if (fn.isEmpty) continue;
    File('${instMods.path}${Platform.pathSeparator}$fn')
        .writeAsStringSync('ORIGINAL_FROM_CF_CDN');
    downloaded++;
  }
  stdout.writeln('  模拟从 CF 下载原版: $downloaded 个');

  // 2b. 第三方解 overrides/ 覆盖到实例
  final archive = ZipDecoder().decodeBytes(File(pack).readAsBytesSync());
  var extracted = 0;
  var overridesMods = 0;
  for (final f in archive.files) {
    final n = f.name.replaceAll('\\', '/');
    if (n.endsWith('/')) continue;
    if (!n.startsWith('overrides/')) continue;
    final rel = n.substring('overrides/'.length);
    if (rel.startsWith('mods/')) overridesMods++;
    final out = File(
        '${inst.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}');
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(f.content);
    extracted++;
  }
  stdout.writeln('  解压 overrides: $extracted 个文件（其中 mods/ $overridesMods 个）');

  stdout.writeln('\n=== 3. 判定汉化是否保住 ===');
  // 包里每个 jar 对应实例里的同名文件；内容必须不等于占位内容
  // （jar 是二进制，占位是文本，逐字节比对即可判定是否被覆盖）。
  var translated = 0;
  var overwritten = 0;
  var missing = 0;
  for (final e in modsDir.listSync()) {
    if (e is! File) continue;
    if (!e.path.toLowerCase().endsWith('.jar')) continue;
    final name = e.path.split(RegExp(r'[\\/]')).last;
    final instFile = File('${instMods.path}${Platform.pathSeparator}$name');
    if (!instFile.existsSync()) {
      missing++;
      continue;
    }
    final bytes = instFile.readAsBytesSync();
    final isPlaceholder = bytes.length == 'ORIGINAL_FROM_CF_CDN'.length &&
        latin1.decode(bytes) == 'ORIGINAL_FROM_CF_CDN';
    if (isPlaceholder) {
      overwritten++;
    } else {
      translated++;
    }
  }
  stdout.writeln('  实例 mods/: 汉化版 $translated / 被原版覆盖 $overwritten / 缺失 $missing');
  if (overwritten != 0 || missing != 0) {
    stdout.writeln('  ❌ 汉化丢失');
    tmp.deleteSync(recursive: true);
    exit(1);
  }

  stdout.writeln('\n✅ 通过：清单无同名条目 + 第三方安装后汉化完整保住');
  tmp.deleteSync(recursive: true);
}
