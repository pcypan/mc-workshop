// 真实 mod jar 端到端探针：禁用模式避让出的 .disabled.N 能否被「一键还原」
// 正确识别、且优先还原当前原版而不是更早的旧备份。
// 运行：dart run tool/restore_numbered_probe.dart
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_utils.dart';

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  const src = r'D:\PCL2\蛊真人\电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)\.minecraft\versions\DeceasedCraft - Urban Zombie Apocalypse\mods\CraftPresence-2.7.0+1.20.1-forge.jar';
  final source = File(src);
  if (!source.existsSync()) {
    stderr.writeln('找不到真实 jar：$src');
    exit(1);
  }
  final tmp = Directory.systemTemp.createTempSync('restore_numbered_probe');
  final sep = Platform.pathSeparator;
  final jar = '${tmp.path}${sep}CraftPresence.jar';
  source.copySync(jar);
  final original = source.readAsBytesSync();
  print('真实 jar：${original.length} B');

  // 上次翻译留下的旧备份，时间戳明显更早
  final oldBak = '$jar.disabled';
  File(oldBak).writeAsBytesSync(const [9, 9, 9]);
  File(oldBak).setLastModifiedSync(DateTime(2020, 1, 1));

  final langs = findLangFiles(jar);
  print('语言文件数：${langs.length}，示例：${langs.first}');

  final r = repackJar(
    jar,
    langs.first,
    '{"probe":"OK"}'.codeUnits,
    backupMode: JarBackupMode.disableOriginal,
  );
  print('生成的备份：${r.backupPath!.split(sep).last}');
  print('原 jar 已禁用：${!File(jar).existsSync()}');
  print('hasBackup：${hasBackup(jar)}');
  print('候选顺序：${backupCandidates(jar).map((e) => e.split(sep).last).toList()}');

  final (ok, msg) = restoreBackup(jar);
  print('还原结果：$ok / $msg');
  print('还原后字节与原版一致：${_sameBytes(File(jar).readAsBytesSync(), original)}');
  print('序号备份仍保留：${File(r.backupPath!).existsSync()}');
  print('旧备份仍保留：${File(oldBak).existsSync()}');

  // 批量还原路径（同一套候选）
  final batch = restoreBackupBatch([jar]);
  print('批量还原：restored=${batch.restored}/${batch.total}, failed=${batch.failed}, '
      'src=${batch.items.first.msg}');

  // 硬编码 tab 的还原入口：只有 .disabled.N
  final hardJar = '${tmp.path}${sep}hard.jar';
  File(hardJar).writeAsBytesSync(const [1]);
  File('$hardJar.disabled.4').writeAsBytesSync(const [4, 2]);
  final (hok, hmsg) = restoreHardcodedBackup(hardJar);
  print('硬编码还原：$hok / $hmsg，字节=${File(hardJar).readAsBytesSync()}');

  // 目录扫描：序号备份计入 skippedDisabled，不混进待汉化清单
  print('禁用文件名识别：${isDisabledModFileName('a.jar.disabled.12')} / '
      '${isDisabledModFileName('a.jar.disabled.bak')}');

  tmp.deleteSync(recursive: true);
}
