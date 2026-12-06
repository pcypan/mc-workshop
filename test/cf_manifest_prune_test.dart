// CF 格式汉化包的**同名覆盖**回归（v1.7.27 修复的真实缺陷）：
//
// 背景：CF 格式的 manifest.json 里 `files[]` 声明的是 CurseForge CDN 上的
// **原版** Mod（projectID/fileID），而汉化包 `overrides/mods/` 里放的是
// **汉化版** jar —— 两者**文件名完全相同**（汉化是原地改写 jar，不改名）。
//
// 第三方启动器装包时都会先按 files[] 联网下载原版，再解 overrides/：
//   · PCL    —— 下载前用 FileChecker 校验 hash，汉化版对不上原版 hash
//                → 判定「本地不是这个 Mod」→ 重新下载并**覆盖**汉化版；
//   · HMCL   —— 先下载原版，再用 setReplaceExistentFile(true) 覆盖解压
//                overrides/ → 汉化版赢；
//   · 谁最后写谁赢取决于实现顺序 → 结果不确定。
//
// 实测 DeceasedCraft_Beta：317 条 files[] 里 **316 条**的 fileName 与包内
// 汉化版 jar 完全同名，只有 1 条（Corgilib）包内确实没有。
//
// 修法（pruneCfManifestFiles）：把**包内已存在同名文件**的 files[] 条目
// 剔除，第三方只解压 overrides/、不再下载原版；包内确实没有的条目保留在
// 清单里，由第三方照常下载补齐 —— 既保住汉化成果，又不丢 Mod。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cf_prune'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  /// 建一个 CF 汉化包工作目录。
  ///
  /// [mods] 是包内 mods/ 下的文件名；[files] 是 manifest 里声明的
  /// (projectID, fileID) 三元组列表。fileName 通过 [cfFileNames] 提供。
  Directory makeWorkDir({
    required List<String> mods,
    required List<(int, int, String)> files,
    Map<String, String> cfFileNames = const {},
    bool withModlist = true,
  }) {
    final root = Directory(p('work'))..createSync(recursive: true);
    for (final m in mods) {
      File('${root.path}${Platform.pathSeparator}mods${Platform.pathSeparator}$m')
        ..createSync(recursive: true)
        ..writeAsStringSync('translated-$m');
    }
    File('${root.path}${Platform.pathSeparator}manifest.json')
      ..writeAsStringSync(
        jsonEncode({
          'minecraft': {'version': '1.20.1'},
          'manifestType': 'minecraftModpack',
          'manifestVersion': 1,
          'name': 'TestPack',
          'version': '1.0.0',
          'author': 't',
          'overrides': 'overrides',
          'files': [
            for (final (pid, fid, _) in files)
              {'projectID': pid, 'fileID': fid, 'required': true},
          ],
        }),
      );
    if (withModlist) {
      File('${root.path}${Platform.pathSeparator}modlist.html')
          .writeAsStringSync('<html></html>');
    }
    return root;
  }

  Map<String, dynamic> readManifest(String root) =>
      jsonDecode(File('$root${Platform.pathSeparator}manifest.json').readAsStringSync())
          as Map<String, dynamic>;

  List<Map<String, dynamic>> filesOf(String root) =>
      (readManifest(root)['files'] as List)
          .cast<Map<String, dynamic>>();

  test('包内已有同名文件 → 该 files[] 条目被剔除（PCL 不再覆盖汉化）', () {
    final root = makeWorkDir(
      mods: ['AlwaysEat-5.2.jar'],
      files: [(257814, 6383884, 'AlwaysEat-5.2.jar')],
      cfFileNames: {'257814:6383884': 'AlwaysEat-5.2.jar'},
    );

    final result = pruneCfManifestFiles(
      root.path,
      {'257814:6383884': 'AlwaysEat-5.2.jar'},
    );

    expect(result, isNotNull);
    expect(result!.removed, 1);
    expect(result.kept, 0);
    expect(filesOf(root.path), isEmpty);
  });

  test('包内没有对应文件 → 条目保留在清单里，第三方照常下载补齐', () {
    final root = makeWorkDir(
      mods: ['AlwaysEat-5.2.jar'],
      files: [
        (257814, 6383884, 'AlwaysEat-5.2.jar'),
        (693313, 6616784, 'Corgilib-Forge-1.20.1-4.0.3.4.jar'),
      ],
      cfFileNames: {
        '257814:6383884': 'AlwaysEat-5.2.jar',
        '693313:6616784': 'Corgilib-Forge-1.20.1-4.0.3.4.jar',
      },
    );

    final result = pruneCfManifestFiles(root.path, {
      '257814:6383884': 'AlwaysEat-5.2.jar',
      '693313:6616784': 'Corgilib-Forge-1.20.1-4.0.3.4.jar',
    });

    expect(result, isNotNull);
    expect(result!.removed, 1);
    expect(result.kept, 1);
    final left = filesOf(root.path);
    expect(left.length, 1);
    expect(left.first['projectID'], 693313);
  });

  test('文件名大小写不同也判定为同名（Windows 不区分大小写）', () {
    final root = makeWorkDir(
      mods: ['alwaysEat-5.2.jar'],
      files: [(1, 2, 'AlwaysEat-5.2.jar')],
      cfFileNames: {'1:2': 'AlwaysEat-5.2.jar'},
    );

    final result =
        pruneCfManifestFiles(root.path, {'1:2': 'AlwaysEat-5.2.jar'});
    expect(result, isNotNull);
    expect(result!.removed, 1);
  });

  test('拿不到文件名映射 → 清单原样不动（宁可不改也不能错删）', () {
    final root = makeWorkDir(
      mods: ['AlwaysEat-5.2.jar'],
      files: [(257814, 6383884, 'AlwaysEat-5.2.jar')],
    );

    final result = pruneCfManifestFiles(root.path, const {});
    expect(result, isNull);
    expect(filesOf(root.path).length, 1);
  });

  test('包内无同名文件时不做任何修改', () {
    final root = makeWorkDir(
      mods: ['Other-1.0.jar'],
      files: [(1, 2, 'AlwaysEat-5.2.jar')],
      cfFileNames: {'1:2': 'AlwaysEat-5.2.jar'},
    );

    final result =
        pruneCfManifestFiles(root.path, {'1:2': 'AlwaysEat-5.2.jar'});
    expect(result, isNull);
    expect(filesOf(root.path).length, 1);
  });

  test('非 CF 包（无 manifest.json）→ 返回 null，不报错', () {
    final root = Directory(p('empty'))..createSync(recursive: true);
    expect(pruneCfManifestFiles(root.path, const {'1:2': 'x.jar'}), isNull);
  });

  test('packModpack(CF 模式) 打包时自动裁剪清单', () async {
    final root = makeWorkDir(
      mods: ['AlwaysEat-5.2.jar'],
      files: [
        (257814, 6383884, 'AlwaysEat-5.2.jar'),
        (693313, 6616784, 'Corgilib-Forge-1.20.1-4.0.3.4.jar'),
      ],
      cfFileNames: {
        '257814:6383884': 'AlwaysEat-5.2.jar',
        '693313:6616784': 'Corgilib-Forge-1.20.1-4.0.3.4.jar',
      },
    );
    final out = p('cf.zip');

    final (path, msg) = await packModpack(
      root.path,
      out,
      kind: 'curseforge',
      cfFileNames: {
        '257814:6383884': 'AlwaysEat-5.2.jar',
        '693313:6616784': 'Corgilib-Forge-1.20.1-4.0.3.4.jar',
      },
    );

    expect(path, isNotNull, reason: msg);
    // 工作目录里的 manifest.json 已被裁剪
    expect(filesOf(root.path).length, 1);
    expect(filesOf(root.path).first['projectID'], 693313);
  });

  test('packModpack(CF 模式) 不传映射时清单原样保留', () async {
    final root = makeWorkDir(
      mods: ['AlwaysEat-5.2.jar'],
      files: [(257814, 6383884, 'AlwaysEat-5.2.jar')],
    );
    final out = p('cf2.zip');

    final (path, msg) =
        await packModpack(root.path, out, kind: 'curseforge');
    expect(path, isNotNull, reason: msg);
    expect(filesOf(root.path).length, 1);
  });
}
