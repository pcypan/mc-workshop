// jar 处理核心集成测试：用真实构造的 mod jar 验证核心工具函数。
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:test/test.dart';

void main() {
  final tmp = Directory.systemTemp.createTempSync('jar_util_test');
  final base = tmp.path;

  // 构造一个带 en_us.json 的测试 jar（不签名：签名 jar 现在一律拒绝改写）
  final jar = '$base${Platform.pathSeparator}test_mod.jar';
  // 另造一个带签名的 jar，专门验证「签名就跳过」
  final signedJar = '$base${Platform.pathSeparator}signed_mod.jar';
  final langEntry = 'assets/examplemod/lang/en_us.json';

  setUpAll(() {
    final dataDir = '$base${Platform.pathSeparator}src';
    Directory('$dataDir/assets/examplemod/lang').createSync(recursive: true);
    File('$dataDir/$langEntry')
        .writeAsStringSync('{"title":"Test Mod","key.one":"hello"}');
    _zipDir(dataDir, jar);

    final sigDir = '$base${Platform.pathSeparator}src_sig';
    Directory('$sigDir/assets/examplemod/lang').createSync(recursive: true);
    Directory('$sigDir/META-INF').createSync(recursive: true);
    File('$sigDir/$langEntry')
        .writeAsStringSync('{"title":"Test Mod","key.one":"hello"}');
    File('$sigDir/META-INF/MOD.SF').writeAsStringSync('dummy');
    _zipDir(sigDir, signedJar);
  });

  test('findLangFiles 识别语言文件', () {
    final files = findLangFiles(jar);
    expect(files, contains(langEntry));
  });

  test('getLangCode 提取语言代码', () {
    expect(getLangCode(langEntry), 'en_us');
    expect(getLangCode('assets/x/lang/zh_cn.json'), 'zh_cn');
  });

  test('zhEntryName 生成中文路径', () {
    expect(zhEntryName(langEntry), 'assets/examplemod/lang/zh_cn.json');
  });

  test('hasSignature 检测签名', () {
    expect(hasSignature(jar), isFalse);
    expect(hasSignature(signedJar), isTrue); // 有 MOD.SF
  });

  test('repackJar 已压缩格式（png）用 store 不重压缩', () {
    // 构造含 png 素材的 jar
    final dataDir = '$base${Platform.pathSeparator}src_store';
    Directory('$dataDir/assets/examplemod/lang').createSync(recursive: true);
    Directory('$dataDir/assets/examplemod/textures').createSync(recursive: true);
    File('$dataDir/assets/examplemod/lang/en_us.json')
        .writeAsStringSync('{"title":"Test Mod"}');
    // 写入伪 png 字节（随机不可压缩内容，验证 store 后字节一致）
    final pngBytes = List<int>.generate(2048, (i) => (i * 7 + 3) % 251);
    File('$dataDir/assets/examplemod/textures/icon.png')
        .writeAsBytesSync(pngBytes);
    final jarWithPng = '$base${Platform.pathSeparator}store_mod.jar';
    _zipDir(dataDir, jarWithPng);
    final r = repackJar(
      jarWithPng,
      'assets/examplemod/lang/en_us.json',
      '中文'.codeUnits,
      outDir: tmp.path,
    );
    // 重打包后 png 条目应能原样读出
    final pngOut = readEntry(r.outPath, 'assets/examplemod/textures/icon.png');
    expect(pngOut, pngBytes, reason: 'store 条目不重压缩、字节不变');
  });

  test('repackJar 写入中文 + 生成 PCL 格式备份', () {
    final result = repackJar(
      jar,
      langEntry,
      'utf8'.codeUnits,
      outDir: tmp.path,
    );
    expect(result.signed, isFalse); // 原 jar 无签名
    expect(result.skippedSigned, isFalse);
    expect(result.backupPath, endsWith('test_mod.jar.disabled'));
    expect(File(result.backupPath!).existsSync(), isTrue);
    expect(File(result.outPath).existsSync(), isTrue);
    // 新 jar 里应有 zh_cn.json
    final zh = 'assets/examplemod/lang/zh_cn.json';
    expect(readEntry(result.outPath, zh), isNotEmpty);
    // 原始 en_us 仍在
    expect(readEntry(result.outPath, langEntry), isNotEmpty);
  });

  test('repackJar 对签名 jar 跳过改写、不产出文件', () {
    final before = File(signedJar).readAsBytesSync();
    final r = repackJar(
      signedJar,
      langEntry,
      'utf8'.codeUnits,
      outDir: tmp.path,
    );
    expect(r.skippedSigned, isTrue);
    expect(r.outPath, isEmpty);
    expect(r.backupPath, isNull);
    expect(File(signedJar).readAsBytesSync(), before, reason: '签名 jar 一个字节都不能动');
    expect(hasSignature(signedJar), isTrue);
  });

  test('restoreBackup 还原原 jar', () {
    // 先污染原 jar 内容（模拟"汉化后"）
    File(jar).writeAsStringSync('corrupted!!');
    final (ok, msg) = restoreBackup(jar);
    expect(ok, isTrue, reason: msg);
    // 还原后应能读出 en_us.json
    expect(readEntry(jar, langEntry), isNotEmpty);
  });

  test('undoRestoreBackup 用快照字节写回，撤销还原', () {
    final snapshot = File(jar).readAsBytesSync();
    File(jar).writeAsStringSync('changed-after-restore');
    final (ok, msg) = undoRestoreBackup(jar, snapshot);
    expect(ok, isTrue, reason: msg);
    expect(File(jar).readAsBytesSync(), snapshot, reason: '应恢复调用前的 jar 字节');
  });

  test('installToModsDir 复制到 mods 目录', () {
    final mods = '$base${Platform.pathSeparator}mods';
    Directory(mods).createSync(recursive: true);
    final (ok, target) = installToModsDir(jar, mods);
    expect(ok, isTrue);
    expect(File(target).existsSync(), isTrue);
    expect(target, contains('test_mod.jar'));
  });

  test('installToModsDir 空目录返回错误', () {
    final (ok, msg) = installToModsDir(jar, '');
    expect(ok, isFalse);
    expect(msg, contains('未设置'));
  });

  test('installToModsDir 不存在的目录返回错误', () {
    final (ok, msg) = installToModsDir(
      jar,
      '$base${Platform.pathSeparator}no_such_dir',
    );
    expect(ok, isFalse);
    expect(msg, contains('不存在'));
  });

  test('installToModsDir 已有同名原版时重命名为 .disabled 再覆盖', () {
    final mods = '$base${Platform.pathSeparator}mods_exist';
    Directory(mods).createSync(recursive: true);
    // 预置一个"旧原版"（内容不同，方便区分）
    final target = '$mods${Platform.pathSeparator}test_mod.jar';
    File(target).writeAsStringSync('OLD-ORIGINAL');
    final (ok, msg) = installToModsDir(jar, mods);
    expect(ok, isTrue);
    expect(msg, contains('.disabled'));
    // 新文件已覆盖（内容变成 jar 字节）
    expect(
      File(target).readAsBytesSync().length,
      File(jar).readAsBytesSync().length,
    );
    // 原版被重命名为 test_mod.jar.disabled（留在 mods 内，PCL 显示已禁用）
    final disabled = '$mods${Platform.pathSeparator}test_mod.jar.disabled';
    expect(File(disabled).existsSync(), isTrue);
    expect(File(disabled).readAsStringSync(), 'OLD-ORIGINAL');
    // 不再产生 .backup 子目录
    expect(
      Directory('$mods${Platform.pathSeparator}.backup').existsSync(),
      isFalse,
    );
  });

  test('installToModsDir 同名重装时避让已有 .disabled，不覆盖旧备份', () {
    final mods = '$base${Platform.pathSeparator}mods_keep_disabled';
    Directory(mods).createSync(recursive: true);
    final target = '$mods${Platform.pathSeparator}test_mod.jar';
    File(target).writeAsStringSync('CURRENT-ORIGINAL');
    final disabled = '$target.disabled';
    File(disabled).writeAsStringSync('OLD-BACKUP');

    final (ok, msg) = installToModsDir(jar, mods);

    expect(ok, isTrue, reason: msg);
    expect(msg, contains('.disabled.1'));
    expect(
      File(disabled).readAsStringSync(),
      'OLD-BACKUP',
      reason: '已有备份绝不被覆盖',
    );
    expect(File('$disabled.1').readAsStringSync(), 'CURRENT-ORIGINAL');
    expect(
      File(target).readAsBytesSync().length,
      File(jar).readAsBytesSync().length,
      reason: '新文件仍正常安装',
    );
    // 避让出来的名字能被还原侧识别
    expect(hasBackup(target), isTrue);
  });

  test('installToModsDir removeOriginal=true 时直接删除原版', () {
    final mods = '$base${Platform.pathSeparator}mods_rm';
    Directory(mods).createSync(recursive: true);
    final target = '$mods${Platform.pathSeparator}test_mod.jar';
    File(target).writeAsStringSync('OLD-ORIGINAL');
    final (ok, msg) = installToModsDir(jar, mods, removeOriginal: true);
    expect(ok, isTrue);
    expect(msg, contains('已替换原版'));
    // 无 .disabled 残留
    expect(
      File('$mods${Platform.pathSeparator}test_mod.jar.disabled').existsSync(),
      isFalse,
    );
  });

  test('installToModsDir 无同名文件时直接复制（不产生备份目录）', () {
    final mods = '$base${Platform.pathSeparator}mods_fresh';
    Directory(mods).createSync(recursive: true);
    final (ok, target) = installToModsDir(jar, mods);
    expect(ok, isTrue);
    expect(File(target).existsSync(), isTrue);
    expect(
      Directory('$mods${Platform.pathSeparator}.backup').existsSync(),
      isFalse,
    );
  });

  test('stripZhSuffix 从汉化输出名推导原版名', () {
    expect(stripZhSuffix('demo_zh_cn.jar'), 'demo.jar');
    expect(stripZhSuffix('mod.1.0_zh_cn.jar'), 'mod.1.0.jar');
    expect(stripZhSuffix('plain.jar'), 'plain.jar');
    expect(stripZhSuffix('no_ext'), 'no_ext');
  });

  test('installToModsDir 安装汉化 jar 时把原版重命名 .disabled', () {
    final mods = '$base${Platform.pathSeparator}mods_zh';
    Directory(mods).createSync(recursive: true);
    // mods 里已有原版 demo.jar
    final orig = '$mods${Platform.pathSeparator}demo.jar';
    File(orig).writeAsStringSync('ORIGINAL');
    // 汉化输出 demo_zh_cn.jar
    final zh = '$base${Platform.pathSeparator}demo_zh_cn.jar';
    File(zh).writeAsStringSync('ZH-CN');
    final (ok, msg) = installToModsDir(zh, mods);
    expect(ok, isTrue);
    expect(msg, contains('.disabled'));
    // 原版已重命名为 demo.jar.disabled（留在 mods 内）
    expect(File(orig).existsSync(), isFalse);
    expect(
      File('$mods${Platform.pathSeparator}demo.jar.disabled')
          .readAsStringSync(),
      'ORIGINAL',
    );
    // 汉化 jar 已安装
    expect(
      File('$mods${Platform.pathSeparator}demo_zh_cn.jar').existsSync(),
      isTrue,
    );
    // 无 .backup 子目录
    expect(
      Directory('$mods${Platform.pathSeparator}.backup').existsSync(),
      isFalse,
    );
  });

  test('installToModsDir 安装汉化 jar removeOriginal=true 时直接删除原版', () {
    final mods = '$base${Platform.pathSeparator}mods_zh_rm';
    Directory(mods).createSync(recursive: true);
    final orig = '$mods${Platform.pathSeparator}demo.jar';
    File(orig).writeAsStringSync('ORIGINAL');
    final zh = '$base${Platform.pathSeparator}demo_zh_cn.jar';
    File(zh).writeAsStringSync('ZH-CN');
    final (ok, msg) = installToModsDir(zh, mods, removeOriginal: true);
    expect(ok, isTrue);
    expect(msg, contains('已删除'));
    expect(File(orig).existsSync(), isFalse);
    // 原本没有备份，不会凭空生成 .disabled
    expect(
      File('$mods${Platform.pathSeparator}demo.jar.disabled').existsSync(),
      isFalse,
    );
  });

  test('installToModsDir removeOriginal=true 已有的 .disabled 备份保留', () {
    final mods = '$base${Platform.pathSeparator}mods_zh_rm_keep';
    Directory(mods).createSync(recursive: true);
    final orig = '$mods${Platform.pathSeparator}demo.jar';
    File(orig).writeAsStringSync('ORIGINAL');
    final bak = '$mods${Platform.pathSeparator}demo.jar.disabled';
    File(bak).writeAsStringSync('BACKUP-KEEP');
    final zh = '$base${Platform.pathSeparator}demo_zh_cn.jar';
    File(zh).writeAsStringSync('ZH-CN');
    final (ok, msg) = installToModsDir(zh, mods, removeOriginal: true);

    expect(ok, isTrue, reason: msg);
    expect(msg, contains('备份保留'));
    expect(File(orig).existsSync(), isFalse);
    expect(File(bak).readAsStringSync(), 'BACKUP-KEEP');
    expect(
      File('$mods${Platform.pathSeparator}demo_zh_cn.jar').existsSync(),
      isTrue,
    );
  });

  test('installToModsDir 原版已禁用(.disabled)时不再重复禁用', () {
    final mods = '$base${Platform.pathSeparator}mods_zh_disabled';
    Directory(mods).createSync(recursive: true);
    // mods 里已有已禁用的 demo.jar.disabled（模拟用户曾禁用）
    final origDisabled = '$mods${Platform.pathSeparator}demo.jar.disabled';
    File(origDisabled).writeAsStringSync('OLD-DISABLED');
    final zh = '$base${Platform.pathSeparator}demo_zh_cn.jar';
    File(zh).writeAsStringSync('ZH-CN');
    final (ok, msg) = installToModsDir(zh, mods);
    expect(ok, isTrue);
    // 原版 .disabled 保持不动
    expect(File(origDisabled).readAsStringSync(), 'OLD-DISABLED');
    // 汉化 jar 已安装
    expect(
      File('$mods${Platform.pathSeparator}demo_zh_cn.jar').existsSync(),
      isTrue,
    );
  });

  test('modsTargetExists 检测同名/原版/.disabled 冲突', () {
    final mods = '$base${Platform.pathSeparator}mods_conflict';
    Directory(mods).createSync(recursive: true);
    final zh = '$base${Platform.pathSeparator}demo_zh_cn.jar';

    // 无冲突
    expect(modsTargetExists(zh, mods), isFalse, reason: '空目录应无冲突');

    // 同名（汉化 jar 已装）
    File('$mods${Platform.pathSeparator}demo_zh_cn.jar')
        .writeAsStringSync('ZH');
    expect(modsTargetExists(zh, mods), isTrue, reason: '同名文件应检测到');

    // 原版冲突（demo.jar）
    File('$mods${Platform.pathSeparator}demo.jar').writeAsStringSync('ORIG');
    expect(modsTargetExists(zh, mods), isTrue, reason: '原版 jar 应检测到');

    // 原版 .disabled 冲突
    File('$mods${Platform.pathSeparator}demo.jar').deleteSync();
    File('$mods${Platform.pathSeparator}demo.jar.disabled')
        .writeAsStringSync('DIS');
    expect(modsTargetExists(zh, mods), isTrue, reason: '原版 .disabled 应检测到');

    // 空目录
    expect(modsTargetExists(zh, ''), isFalse, reason: '空 mods 目录应返回 false');
  });
}

void _zipDir(String srcDir, String outJar) {
  // 用 Python 构造 zip 更可靠（archive 包对中文路径或目录条目可能挑剔）
  final script =
      '''
import zipfile, os
src = r'${srcDir.replaceAll("'", r"\\'")}'
out = r'${outJar.replaceAll("'", r"\\'")}'
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for f in files:
            p = os.path.join(root, f)
            z.write(p, os.path.relpath(p, src))
print('ok')
''';
  final result = Process.runSync('python', ['-c', script]);
  if (result.exitCode != 0) {
    throw Exception('构造 jar 失败: ${result.stderr}');
  }
}
