/// jar 条目的原地改写工具。
///
/// 从 [deep_scan.dart] 抽出，供 deep_scan 与 hardcoded_scan 共用，避免
/// 两个扫描引擎为了调用它而形成循环 import。
library;

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import 'jar_utils.dart'
    show JarBackupMode, backupJarOriginalOrThrow, hasSignature;

/// 把 jar 内指定条目替换为新字节（其余原样保留），原地覆盖。
/// 返回 (path, backup, signed, skipped)。
///
/// **签名 jar 一律不写**：直接返回 `skipped: true`，既不改文件也不做备份。
/// 旧实现在重打包时剥离 META-INF/*.SF / *.RSA，Forge 于是判定 jar 被篡改并抛
/// `FMLFingerprintViolationEvent`；1.12 的 iChun Ding 收到该事件必 NPE，
/// 整包崩在 mod 加载阶段（ThaumicRenaissance 实测即此）。
///
/// [baseArchive] 可由调用方传入已解析的 Archive，避免重复解析 zip。
/// 未替换的条目直接复用原 ArchiveFile：ZipEncoder 会沿用其原始压缩数据
/// （rawContent），不会把纹理/音效等二进制解压后再压缩一遍。
///
/// 备份**必须排在读取原包之后**：`disableOriginal` 会把原 jar 重命名走，
/// 提前做会让后面的 `File(jarPath).readAsBytesSync()` 直接报
/// PathNotFoundException（原地改写还多一个坑：备份前该路径已不是原版）。
/// 顺序为：读原包 → 备份原版 → 写临时文件 → 覆盖。
({String path, String? backup, bool signed, bool skipped}) rewriteJarEntries(
  String jarPath,
  Map<String, List<int>> newEntries, {
  String? backupDir,
  JarBackupMode? backupMode,
  Archive? baseArchive,
}) {
  final signed = hasSignature(jarPath);
  if (signed) {
    return (path: jarPath, backup: null, signed: true, skipped: true);
  }
  // 先把原包读进内存：后面的备份可能把 jarPath 改名走（disableOriginal）。
  final input = baseArchive ?? ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());

  String? backupPath;
  if (backupMode != null) {
    // 新逻辑：与原目录 `.disabled` 口径一致，PCL 可识别、可直接一键还原。
    // 原地改写会覆盖 jarPath 本身，备份失败必须中止（fail-closed），
    // 否则原版被无声冲掉。BackupFailedException 由各调用点的 try-catch 兜住。
    backupPath = backupJarOriginalOrThrow(jarPath, backupMode);
  } else if (backupDir != null) {
    // 旧逻辑保留兼容：独立目录内的 xxx(n).jar 备份。
    Directory(backupDir).createSync(recursive: true);
    final base = jarPath.split(Platform.pathSeparator).last;
    var p = '$backupDir${Platform.pathSeparator}$base';
    var n = 1;
    final dot = base.lastIndexOf('.');
    final stem = dot > 0 ? base.substring(0, dot) : base;
    final ext = dot > 0 ? base.substring(dot) : '';
    while (File(p).existsSync()) {
      p = '$backupDir${Platform.pathSeparator}$stem($n)$ext';
      n++;
    }
    File(jarPath).copySync(p);
    backupPath = p;
  }

  final tmp = '$jarPath.tmp_ds';
  final drop = {for (final n in newEntries.keys) n.toUpperCase()};
  final out = Archive();
  for (final item in input) {
    final up = item.name.toUpperCase();
    if (drop.contains(up)) continue;
    // 签名 jar 已在入口拦掉，这里不再剥离 META-INF 签名文件。
    // 直接复用原 ArchiveFile（含 rawContent），避免强制解压整包。
    out.addFile(item);
  }
  newEntries.forEach((n, b) {
    out.addFile(ArchiveFile(n, b.length, b));
  });
  final bytes = ZipEncoder().encode(out);
  File(tmp).writeAsBytesSync(bytes);
  File(tmp).renameSync(jarPath); // 原地覆盖
  return (path: jarPath, backup: backupPath, signed: signed, skipped: false);
}
