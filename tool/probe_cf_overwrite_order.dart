// 第三方启动器场景模拟：验证 CF 汉化包里
//   manifest.json files[]  → 指向 CurseForge CDN 的**原版** Mod
//   overrides/mods/          → 放的是**汉化版** jar（同名）
// 两者文件名相同时，最终生效的是哪一个？
//
// 三种安装器行为模拟：
//   A. 先下载 files[] → 再解 overrides/（覆盖写）
//   B. 先解 overrides/ → 再下载 files[](不覆盖已存在)
//   C. 先下载 files[] → 再解 overrides/（已存在则跳过）← 工坊自己的做法
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

const workDir = r'D:\MC 模组工坊\userdata\modpack_work\DeceasedCraft_Beta';

Future<void> main() async {
  final wd = Directory(workDir);
  if (!wd.existsSync()) {
    stdout.writeln('工作目录不存在，跳过');
    exit(0);
  }

  // 取几个真实汉化 jar 作为样本（原版内容用假内容模拟，重点看文件名冲突）
  final modsDir = Directory('$workDir${Platform.pathSeparator}mods');
  final samples = modsDir
      .listSync()
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.jar'))
      .take(6)
      .toList();

  stdout.writeln('=== 样本汉化 jar（文件名 = 原版文件名）===');
  for (final s in samples) {
    stdout.writeln('  ${s.path.split(Platform.pathSeparator).last}');
  }

  // 构造一个最小 CF 包：files[] 声明这 6 个 jar（对应原版），overrides/ 放汉化版
  final tmp = Directory.systemTemp.createTempSync('cf_overwrite');
  final zip = Archive();
  final manifest = {
    'manifestType': 'minecraftModpack',
    'manifestVersion': 1,
    'name': 'OverwriteProbe',
    'version': '1.0.0',
    'overrides': 'overrides',
    'minecraft': {'version': '1.20.1'},
    'files': <Map<String, dynamic>>[
      for (var i = 0; i < samples.length; i++)
        {'projectID': 100000 + i, 'fileID': 200000 + i, 'required': true},
    ],
  };
  zip.addFile(ArchiveFile('manifest.json', jsonEncode(manifest).length,
      jsonEncode(manifest).codeUnits));
  for (final s in samples) {
    final rel = 'overrides/mods/${s.path.split(Platform.pathSeparator).last}';
    final bytes = s.readAsBytesSync();
    zip.addFile(ArchiveFile(rel, bytes.length, bytes));
  }
  final packPath = '${tmp.path}${Platform.pathSeparator}probe.zip';
  File(packPath).writeAsBytesSync(ZipEncoder().encode(zip));

  final decoded = ZipDecoder().decodeBytes(File(packPath).readAsBytesSync());

  Future<void> scenario(
    String label,
    bool downloadFirst,
    bool overwriteOnExtract,
  ) async {
    final dir = Directory(
        '${tmp.path}${Platform.pathSeparator}${label.replaceAll(' ', '_')}');
    final mods = Directory('${dir.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);

    // 模拟 files[] 下载：写入「原版」内容（同名文件）
    void downloadOriginals() {
      for (final s in samples) {
        final name = s.path.split(Platform.pathSeparator).last;
        File('${mods.path}${Platform.pathSeparator}$name')
            .writeAsStringSync('ORIGINAL_UNTRANSLATED_CONTENT');
      }
    }

    // 模拟解 overrides/
    void extractOverrides() {
      for (final f in decoded.files) {
        final n = f.name.replaceAll('\\', '/');
        if (!n.startsWith('overrides/')) continue;
        final rel = n.substring('overrides/'.length);
        final out = File('${dir.path}${Platform.pathSeparator}'
            '${rel.replaceAll('/', Platform.pathSeparator)}');
        out.parent.createSync(recursive: true);
        if (out.existsSync() && !overwriteOnExtract) continue; // 跳过已存在
        out.writeAsBytesSync(f.content);
      }
    }

    if (downloadFirst) {
      downloadOriginals();
      extractOverrides();
    } else {
      extractOverrides();
      downloadOriginals(); // 后下载，通常不覆盖已存在
    }

    // 判定
    var translated = 0;
    var original = 0;
    for (final s in samples) {
      final name = s.path.split(Platform.pathSeparator).last;
      final f = File('${mods.path}${Platform.pathSeparator}$name');
      if (!f.existsSync()) continue;
      final head = f.readAsBytesSync().take(64).toList();
      final isOrig = String.fromCharCodes(head).contains('ORIGINAL_UNTRANSLATED');
      if (isOrig) {
        original++;
      } else {
        translated++;
      }
    }
    stdout.writeln('');
    stdout.writeln('[$label]');
    stdout.writeln('  顺序: ${downloadFirst ? "先下载原版 → 再解 overrides" : "先解 overrides → 再下载"}'
        '  | 解压时: ${overwriteOnExtract ? "覆盖写" : "已存在则跳过"}');
    stdout.writeln('  结果: 汉化版 $translated 个 / 原版 $original 个 '
        '→ ${original == 0 ? "✅ 汉化保住" : "❌ 汉化被原版覆盖"}');
  }

  stdout.writeln('\n=== 第三方安装器行为模拟 ===');
  await scenario('A 先下载后覆盖', true, true);
  await scenario('B 先解压后下载', false, false);
  await scenario('C 先下载后跳过(工坊做法)', true, false);

  tmp.deleteSync(recursive: true);
}
