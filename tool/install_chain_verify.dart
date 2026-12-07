/// 真实安装链路验证：整合包 → 自包含安装 → 登记版本库 → 版本列表分组。
///
/// 跑的是 UI 同一套代码（installSelfContainedModpack / registerInstalledModpackInLibrary
/// / scanGameVersions / groupLibraryRows），不做 mock。
///
/// 用法：
///   dart run tool/install_chain_verify.dart <整合包> [安装根] [数据目录]
///
/// 默认安装根 = `<安装目录>/.minecraft/versions`（1.7.7 的包根布局）；
/// 默认数据目录 = 本机工坊配置目录。
library;

import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/modpack_registry.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      '用法：dart run tool/install_chain_verify.dart <整合包> [安装根] [数据目录]',
    );
    exit(2);
  }
  final pack = args[0];
  final root = args.length > 1
      ? args[1]
      : r'D:\MC 模组工坊\.minecraft\versions';
  final dataDir = args.length > 2
      ? args[2]
      : r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_flutter';
  final sep = Platform.pathSeparator;
  final gameRoot = Directory(root).parent.path;

  if (!File(pack).existsSync()) {
    stderr.writeln('整合包不存在：$pack');
    exit(2);
  }

  // ① 安装根防护：选成版本目录必须被拦下，正常根必须放行。
  final fakeVersion = '$root${sep}__probe_1.20.1';
  Directory(fakeVersion).createSync(recursive: true);
  File('$fakeVersion${sep}__probe_1.20.1.json').writeAsStringSync('{}');
  final bad = installRootProblem(fakeVersion);
  Directory(fakeVersion).deleteSync(recursive: true);
  final good = installRootProblem(root);
  print('STEP guard 版本目录 → ${bad ?? "未拦截（失败）"}');
  print('STEP guard 安装根 → ${good ?? "通过"}');
  if (bad == null || good != null) {
    print('RESULT ok=false guard 不生效');
    exit(3);
  }

  // ② 真实安装。
  print('STEP install $pack → $root');
  final t0 = DateTime.now();
  final res = await installSelfContainedModpack(
    pack,
    root,
    searchRoots: [gameRoot],
    onStage: (s, d, t, m) => print('STAGE $s $d/$t $m'),
    onFailures: (n) => print('WARN 下载失败 $n 个'),
  );
  final cost = DateTime.now().difference(t0).inSeconds;
  print('RESULT target=${res.targetDir}');
  print(
    'RESULT name=${res.name} files=${res.fileCount} '
    'source=${res.source.name} cost=${cost}s',
  );

  // ③ 落点检查：包根必须在 `<安装根>/<包名>`，不能再套一层 versions。
  final lower = res.targetDir.replaceAll('\\', '/').toLowerCase();
  final doubleNested = lower.contains('/versions/versions/');
  final insideRoot =
      lower.startsWith(root.replaceAll('\\', '/').toLowerCase() + '/');
  print('CHECK 落在安装根内 => $insideRoot（应为 true）');
  print('CHECK 没有 versions 套 versions => ${!doubleNested}（应为 true）');

  // ④ 登记 + 扫描：确认版本列表里这个包被收成一组。
  final added = registerInstalledModpackInLibrary(
    dataDir: dataDir,
    targetDir: res.targetDir,
    packName: res.name,
  );
  print('STEP register 新增条目 = $added');

  final entries = scanGameVersions(gameRoot, skipDirNames: const {});
  final rows = groupLibraryRows(entries);
  print('STEP scan 共 ${entries.length} 个版本条目，${rows.length} 行');
  for (final r in rows) {
    if (r is PackGroupRow) {
      print('GROUP ${r.pack}（${r.count} 个版本）');
    } else if (r is EntryRow) {
      final e = r.entry;
      print('  - ${e.id}  pack=${e.packLabel}  launchable=${e.launchable}');
    }
  }

  final ok = insideRoot && !doubleNested && rows.any((r) => r is PackGroupRow);
  print('RESULT ok=$ok');
  exit(ok ? 0 : 4);
}
