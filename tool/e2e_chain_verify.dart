/// 全链路真实验证（汉化 → 打包 → 安装 → 一致性）。
///
/// 用真实实例目录跑一遍工坊自己的代码路径：
///   1. exportGameInstancePack：真实实例 → 标准 mrpack
///   2. 第三方启动器规则安装：只解 overrides/ + client-overrides/
///      （HMCL: subDirectories = ["/client-overrides", "/overrides"]；
///        PCL / PrismLauncher / Modrinth App 同口径）
///   3. 装完的目录与原实例逐项比对：mods / config / kubejs / 其它
///   4. 汉化资源包是否随包分发、装完是否仍在 resourcepacks/
///
/// 用法：
///   dart run tool/e2e_chain_verify.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/game_instance_pack.dart';
import 'package:mc_localizer_flutter/core/modpack.dart'
    show mrpackIndex, packModpack;
import 'package:mc_localizer_flutter/launcher/instance.dart'
    show resourceDirForPacking;

const String mcDir = r'D:\MC 模组工坊\.minecraft';
const String instId = 'DeceasedCraft_Beta';
const String workDir = r'D:\MC 模组工坊\userdata\modpack_work';

int _countFiles(String dir, {bool recursive = true}) {
  try {
    final d = Directory(dir);
    if (!d.existsSync()) return 0;
    return d
        .listSync(recursive: recursive)
        .whereType<File>()
        .where((f) => f.path.contains(RegExp(r'\.jar(\.disabled)?$')))
        .length;
  } catch (_) {
    return 0;
  }
}

int _countAll(String dir) {
  try {
    final d = Directory(dir);
    if (!d.existsSync()) return 0;
    return d.listSync(recursive: true).whereType<File>().length;
  } catch (_) {
    return 0;
  }
}

/// 第三方启动器口径安装：只解 overrides/ 与 client-overrides/，
/// 其余条目（files[] 索引、manifest）一律忽略。
int _installLikeThirdParty(String mrpack, String outDir) {
  final out = Directory(outDir)..createSync(recursive: true);
  final bytes = File(mrpack).readAsBytesSync();
  final zip = ZipDecoder().decodeBytes(bytes);
  var n = 0;
  for (final f in zip.files) {
    if (!f.isFile) continue;
    final rel = f.name.replaceAll('\\', '/');
    final low = rel.toLowerCase();
    if (!low.startsWith('overrides/') && !low.startsWith('client-overrides/')) {
      continue;
    }
    final sub = low.startsWith('overrides/')
        ? rel.substring('overrides/'.length)
        : rel.substring('client-overrides/'.length);
    if (sub.isEmpty) continue;
    final target = File('${out.path}${Platform.pathSeparator}${sub.replaceAll('/', Platform.pathSeparator)}');
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(f.content);
    n++;
  }
  return n;
}

Future<void> main() async {
  final sep = Platform.pathSeparator;
  final tmp = Directory.systemTemp.createTempSync('e2e_chain');

  // ---------- 阶段 1：真实实例 → 标准 mrpack ----------
  print('=== 阶段 1：真实实例打包成标准 mrpack ===');
  final instRoot = '$mcDir${sep}versions$sep$instId';
  final modsDir = resourceDirForPacking(mcDir, instId, 'mods');
  final configDir = resourceDirForPacking(mcDir, instId, 'config');
  final rpDir = resourceDirForPacking(mcDir, instId, 'resourcepacks');
  final spDir = resourceDirForPacking(mcDir, instId, 'shaderpacks');
  final savesDir = resourceDirForPacking(mcDir, instId, 'saves');

  final extraDirs = <String, String>{};
  for (final sub in kInstancePackAutoDirs) {
    final p = resourceDirForPacking(mcDir, instId, sub);
    if (p.isEmpty || !Directory(p).existsSync()) continue;
    extraDirs[sub] = p;
  }
  print('  mods      : $modsDir');
  print('  config    : $configDir');
  print('  自动携带  : ${extraDirs.keys.join(', ')}');

  final outMrpack = '${tmp.path}${sep}${instId}_e2e.mrpack';
  final res = await exportGameInstancePack(
    modsDir: modsDir,
    outputPath: outMrpack,
    name: instId,
    packVersion: '1.0.0',
    mcVersion: '1.20.1',
    loader: 'forge',
    loaderVersion: '47.4.0',
    configDir: configDir,
    resourcePacksDir: rpDir,
    shaderPacksDir: spDir,
    savesDir: savesDir,
    extraDirs: extraDirs,
    options: const InstancePackOptions(
      includeConfig: true,
      includeResourcePacks: true,
      includeShaderPacks: true,
    ),
  );
  print('  结果: ok=${res.ok} ${res.message}');
  if (!res.ok) {
    exit(1);
  }

  // ---------- 阶段 2：产物结构核对 ----------
  print('\n=== 阶段 2：mrpack 产物结构核对 ===');
  final zip = ZipDecoder().decodeBytes(File(outMrpack).readAsBytesSync());
  final names = zip.files.map((f) => f.name.replaceAll('\\', '/')).toList();
  final inOverrides = names.where((n) => n.startsWith('overrides/')).length;
  final inClientOverrides = names.where((n) => n.startsWith('client-overrides/')).length;
  final atRoot = names.where((n) => !n.contains('/')).toList();
  print('  总条目      : ${names.length}');
  print('  overrides/  : $inOverrides');
  print('  client-ovr/ : $inClientOverrides');
  print('  根目录条目  : ${atRoot.join(", ")}');
  print('  含 modrinth.toml? ${names.any((n) => n.contains("modrinth.toml")) ? "是（违规）" : "否"}');

  final idxEntry = zip.files.firstWhere(
    (f) => f.name.replaceAll('\\', '/') == mrpackIndex,
  );
  final idx = jsonDecode(utf8.decode(idxEntry.content)) as Map<String, dynamic>;
  print('  索引 dependencies: ${jsonEncode(idx['dependencies'])}');
  print('  索引 files 条数  : ${(idx['files'] as List).length}');

  // ---------- 阶段 3：第三方规则安装 ----------
  print('\n=== 阶段 3：按第三方启动器规则安装 ===');
  final installed = '${tmp.path}${sep}installed';
  final n = _installLikeThirdParty(outMrpack, installed);
  print('  解出文件数: $n');

  // ---------- 阶段 4：一致性比对 ----------
  print('\n=== 阶段 4：装完内容与原实例比对 ===');
  var bad = 0;
  void cmp(String label, String sub) {
    final a = _countAll('$instRoot$sep$sub');
    final b = _countAll('$installed${sep}$sub');
    // mods 下 .connector 是运行时缓存（Sinytra Connector 转换产物），不参与比对。
    final aReal = sub == 'mods'
        ? a - _countAll('$instRoot${sep}mods${sep}.connector')
        : a;
    final ok = aReal == b;
    if (!ok) bad++;
    print('  ${ok ? "OK " : "差异"} $label: 原实例 $aReal / 装完 $b'
        '${sub == 'mods' ? "（已排除 .connector 缓存 ${a - aReal} 个）" : ""}');
  }

  cmp('mods', 'mods');
  cmp('config', 'config');
  cmp('kubejs', 'kubejs');
  cmp('defaultconfigs', 'defaultconfigs');
  cmp('customnpcs', 'customnpcs');
  cmp('tacz', 'tacz');
  cmp('resourcepacks', 'resourcepacks');
  cmp('shaderpacks', 'shaderpacks');

  // mods 的 jar 逐个对名（排除运行时缓存目录 .connector 等）
  final origJars = Directory('$instRoot${sep}mods')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => !f.path.contains('${sep}.connector${sep}'))
      .map((f) => f.path.split(sep).last.toLowerCase())
      .toSet();
  final instJars = Directory('$installed${sep}mods')
      .existsSync()
      ? Directory('$installed${sep}mods')
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => f.path.split(sep).last.toLowerCase())
          .toSet()
      : <String>{};
  final missing = origJars.difference(instJars).toList();
  print('  ${missing.isEmpty ? "OK " : "差异"} mods 文件名集合: 原 ${origJars.length} / 装 ${instJars.length}'
      '${missing.isEmpty ? "" : "，缺失 ${missing.length} 个: ${missing.take(5).join(",")}"}');
  if (missing.isNotEmpty) bad++;

  // 顶层 jar+zip 计数应与 CurseForge manifest 的 files[] 条数一致
  final cfManifest = '$workDir${sep}$instId${sep}manifest.json';
  if (File(cfManifest).existsSync()) {
    final m = jsonDecode(File(cfManifest).readAsStringSync()) as Map<String, dynamic>;
    final cfCount = (m['files'] as List).length;
    final topLevel = Directory('$instRoot${sep}mods')
        .listSync()
        .whereType<File>()
        .where((f) =>
            f.path.toLowerCase().endsWith('.jar') ||
            f.path.toLowerCase().endsWith('.jar.disabled') ||
            f.path.toLowerCase().endsWith('.zip'))
        .length;
    final ok2 = topLevel == cfCount;
    if (!ok2) bad++;
    print('  ${ok2 ? "OK " : "差异"} 顶层 jar+zip($topLevel) 对齐 CF manifest files[]($cfCount)');
  }

  // 汉化包：实例走「改写 jar」路线，resourcepacks 里本就没有工坊汉化包；
  // 工坊汉化包在汉化工作目录里，由阶段 5 验证随包分发。此处只确认
  // 实例 resourcepacks 内容与原实例一致（阶段 4 已比对），并说明汉化来源。
  final rpInstalled = Directory('$installed${sep}resourcepacks').existsSync()
      ? Directory('$installed${sep}resourcepacks')
          .listSync()
          .whereType<File>()
          .map((f) => f.path.split(sep).last)
          .toList()
      : <String>[];
  print('  装完 resourcepacks: ${rpInstalled.join(", ")}');
  print('  说明：实例汉化走「改写 jar 内置 zh_cn」，工坊汉化包随整合包分发（见阶段 5）');

  // ---------- 阶段 5：汉化工作目录 → 重打包 → 第三方安装 ----------
  print('\n=== 阶段 5：汉化工作目录重打包 → 第三方规则安装 ===');
  final zhWork = '$workDir${sep}$instId';
  if (!Directory(zhWork).existsSync()) {
    print('  跳过：汉化工作目录不存在');
  } else {
    final zhOut = '${tmp.path}${sep}zh.mrpack';
    final (p, msg) = await packModpack(
      zhWork,
      zhOut,
      kind: 'mrpack',
      index: null,
    );
    print('  重打包: ${p != null ? "成功" : "失败 $msg"}');
    if (p != null) {
      final z2 = ZipDecoder().decodeBytes(File(zhOut).readAsBytesSync());
      final n2 = z2.files.map((f) => f.name.replaceAll('\\', '/'));
      final ov = n2.where((n) => n.startsWith('overrides/')).length;
      final root2 = n2.where((n) => !n.contains('/')).toList();
      print('  总条目 ${n2.length}，overrides/ 内 $ov，根目录 ${root2.join(", ")}');
      final zhInstalled = '${tmp.path}${sep}zh_installed';
      final c = _installLikeThirdParty(zhOut, zhInstalled);
      final zhRp = Directory('$zhInstalled${sep}resourcepacks').existsSync()
          ? Directory('$zhInstalled${sep}resourcepacks')
              .listSync()
              .whereType<File>()
              .map((f) => f.path.split(sep).last)
              .where((n) => n.contains('汉化'))
              .toList()
          : <String>[];
      print('  第三方规则装出 $c 个文件；汉化包落位: ${zhRp.join(", ")}');
      if (zhRp.isEmpty) bad++;
    }
  }

  print('\n=== 结论 ===');
  print(bad == 0 ? '全链路一致，无差异。' : '存在 $bad 处差异，需修。');
  try {
    tmp.deleteSync(recursive: true);
  } catch (_) {}
  exit(bad == 0 ? 0 : 2);
}
