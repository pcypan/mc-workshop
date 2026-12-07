// 修复历史汉化整合包（1.7.27 之前产出的包）：
//
// ① CurseForge 格式把内容摊在压缩包根目录 → 按规范重打包到 overrides/，
//    并按 cf_link_cache 的真实文件名裁剪 manifest 的 files[]，
//    避免第三方启动器下载原版覆盖汉化；
// ② 剔除汉化备份 .bak / .disabled / .tmp_ds、日志、崩溃报告、截图、
//    存档、账号缓存（与 1.7.28 的打包排除口径一致）。
//
// 不改动原包：产物写成同目录的 `<原名>_修复.zip`。
//
// 用法：
//   dart run tool/repair_modpacks.dart "D:\...\DeceasedCraft_Beta-5.10.17_汉化.zip"
//   dart run tool/repair_modpacks.dart "包1" "包2" "包3"
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';

const String _cachePath =
    r'D:\MC 模组工坊\userdata\cf_link_cache.json';
const String _workRoot = r'E:\_pack_repair';

Map<String, String> loadCfFileNames() {
  final f = File(_cachePath);
  if (!f.existsSync()) return const {};
  try {
    final raw = jsonDecode(f.readAsStringSync());
    if (raw is! Map) return const {};
    final links = raw['links'];
    if (links is! Map) return const {};
    final out = <String, String>{};
    for (final e in links.entries) {
      final v = e.value;
      if (v is Map) {
        final name = (v['fileName'] as String?)?.trim() ?? '';
        if (name.isNotEmpty) out['${e.key}'] = name;
      }
    }
    return out;
  } catch (_) {
    return const {};
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('用法：dart run tool/repair_modpacks.dart <包路径>...');
    exit(64);
  }
  final cfFileNames = loadCfFileNames();
  stdout.writeln('CF 直链缓存条目：${cfFileNames.length}');

  for (final pack in args) {
    final file = File(pack);
    if (!file.existsSync()) {
      stdout.writeln('[跳过] 不存在：$pack');
      continue;
    }
    final name = file.path.split(Platform.pathSeparator).last;
    final isMrpackSrc = name.toLowerCase().endsWith('.mrpack');
    final base = name.replaceFirst(
      RegExp(r'\.(zip|mrpack)$', caseSensitive: false),
      '',
    );
    final work = Directory('$_workRoot${Platform.pathSeparator}$base');
    // 扩展名跟随原包：.mrpack 改成 .zip 会让启动器认不出格式。
    final out = '${file.parent.path}${Platform.pathSeparator}${base}_修复'
        '${isMrpackSrc ? '.mrpack' : '.zip'}';
    final sw = Stopwatch()..start();
    stdout.writeln('\n=== $name ===');
    stdout.writeln('解包 → ${work.path}');

    try {
      if (work.existsSync()) work.deleteSync(recursive: true);
      work.createSync(recursive: true);

      final (info, unpackMsg, stats) = unpackModpack(
        pack,
        work.path,
        progressCb: (done, total, phase) {
          if (done % 3000 == 0) {
            stdout.writeln('  $phase $done/$total');
          }
        },
      );
      if (info == null) {
        stdout.writeln('[失败] 解包：$unpackMsg');
        continue;
      }
      stdout.writeln(
        '解包完成：${stats.files} 个文件（${sw.elapsed.inSeconds}s）',
      );

      final isCf = File('${work.path}${Platform.pathSeparator}manifest.json')
          .existsSync();
      final isMr =
          File('${work.path}${Platform.pathSeparator}modrinth.index.json')
              .existsSync();
      final kind = isCf ? 'curseforge' : (isMr ? 'mrpack' : 'zip');
      stdout.writeln('识别格式：$kind');

      final (packed, packMsg) = await packModpack(
        work.path,
        out,
        kind: kind,
        cfFileNames: cfFileNames,
        progressCb: (done, total, phase) {
          if (done % 1000 == 0) {
            stdout.writeln('  $phase $done/$total');
          }
        },
      );
      if (packed == null) {
        stdout.writeln('[失败] 重打包：$packMsg');
        continue;
      }
      final mb = File(packed).lengthSync() / 1024 / 1024;
      stdout.writeln(
        '完成：$packed（${mb.toStringAsFixed(1)} MB，总耗时 ${sw.elapsed.inMinutes}m）',
      );
      stdout.writeln(packMsg);
    } finally {
      try {
        if (work.existsSync()) work.deleteSync(recursive: true);
      } catch (e) {
        stdout.writeln('临时目录清理失败（可手动删）：${work.path} · $e');
      }
    }
  }
}
