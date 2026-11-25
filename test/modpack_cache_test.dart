// 整合包 / 翻译缓存补充测试。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String mrpackZipPath;
  late String cfDir;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('modpack_test');
    // 构造 mrpack zip
    final buildDir = '${tmp.path}${Platform.pathSeparator}build_mr';
    Directory('$buildDir/overrides/mods').createSync(recursive: true);
    File('$buildDir/modrinth.index.json').writeAsStringSync(
      jsonEncode({
        'name': 'Test Pack',
        'versionId': '1.0.0',
        'game': 'minecraft',
        'dependencies': {'minecraft': '1.20.1', 'fabric-loader': '0.15.0'},
        'files': [
          {'path': 'mods/example.jar', 'downloads': [], 'hashes': {}},
        ],
      }),
    );
    File('$buildDir/overrides/mods/config.txt').writeAsStringSync('x=1');
    mrpackZipPath = '${tmp.path}${Platform.pathSeparator}test.mrpack';
    _zipDir(buildDir, mrpackZipPath); // overrides 打进 zip，由引擎解包后提升

    // 构造 curseforge 目录
    cfDir = '${tmp.path}${Platform.pathSeparator}cf_dir';
    Directory('$cfDir/mods').createSync(recursive: true);
    Directory('$cfDir/config').createSync(recursive: true);
    File('$cfDir/manifest.json').writeAsStringSync(
      jsonEncode({
        'name': 'CF Pack',
        'version': '2.0',
        'minecraft': {'version': '1.19.2'},
        'files': [],
        'author': 'Someone',
      }),
    );
    File('$cfDir/mods/a.jar').writeAsStringSync('jar');
  });

  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('detectModpack 识别 mrpack 文件', () {
    final info = detectModpack(mrpackZipPath);
    expect(info.ok, isTrue);
    expect(info.kind, ModpackKind.mrpack);
    expect(info.name, 'Test Pack');
    expect(info.mcVersion, '1.20.1');
    expect(info.loader, 'Fabric 0.15.0');
  });

  test('detectModpack 识别 curseforge 目录', () {
    final info = detectModpack(cfDir);
    expect(info.ok, isTrue);
    expect(info.kind, ModpackKind.curseforge);
    expect(info.name, 'CF Pack');
    expect(info.version, '2.0');
    expect(info.author, 'Someone');
  });

  test('detectModpack 不存在的路径', () {
    final info = detectModpack('${tmp.path}${Platform.pathSeparator}nope');
    expect(info.ok, isFalse);
    expect(info.error, contains('不存在'));
  });

  test('detectModpack 非 zip 文件', () {
    final f = '${tmp.path}${Platform.pathSeparator}readme.txt';
    File(f).writeAsStringSync('hello');
    final info = detectModpack(f);
    expect(info.ok, isFalse);
  });

  test('unpackModpack 解包 mrpack + overrides 提升', () {
    final out = '${tmp.path}${Platform.pathSeparator}unpacked';
    final (info, msg, stats) = unpackModpack(mrpackZipPath, out);
    expect(info, isNotNull);
    expect(info!.ok, isTrue);
    // modrinth.index.json 解出
    expect(
      File('$out${Platform.pathSeparator}modrinth.index.json').existsSync(),
      isTrue,
    );
    // overrides 提升到根：overrides/mods/config.txt → mods/config.txt
    expect(
      File(
        '$out${Platform.pathSeparator}mods${Platform.pathSeparator}config.txt',
      ).existsSync(),
      isTrue,
      reason: 'overrides 应提升到 mods/ 下，实际：$msg',
    );
    // overrides 目录已删除
    expect(
      Directory('$out${Platform.pathSeparator}overrides').existsSync(),
      isFalse,
    );
    expect(stats.files, greaterThan(0));
  });

  test('unpackModpack 恶意条目名不得逃出目标目录（zip-slip 加固）', () {
    // 攻击场景：整合包作者在 zip 条目名里放 Windows 路径花样，
    // 旧实现只拒绝字面 ..，尾随点/设备名/ADS/盘符等可绕过。
    final buildDir = '${tmp.path}${Platform.pathSeparator}build_evil';
    Directory(buildDir).createSync(recursive: true);
    File('$buildDir/ok.txt').writeAsStringSync('正常文件');

    final evilNames = [
      '../escape_parent.txt',
      '..\\escape_win.txt',
      'sub/../../escape_deep.txt',
      'evil.  ',          // 尾随空格
      'CON.txt',          // 保留设备名
      'aux',              // 保留设备名（无扩展名）
      'a:b.txt',          // NTFS 数据流
      'C:/escape_drive.txt', // 盘符限定
    ];
    final evilZip = '${tmp.path}${Platform.pathSeparator}evil.mrpack';
    final archive = Archive();
    for (final n in evilNames) {
      final b = utf8.encode('payload');
      archive.addFile(ArchiveFile(n, b.length, b));
    }
    final okBytes = utf8.encode('正常文件');
    archive.addFile(ArchiveFile('ok.txt', okBytes.length, okBytes));
    File(evilZip).writeAsBytesSync(ZipEncoder().encode(archive)!);

    final out = '${tmp.path}${Platform.pathSeparator}unpack_evil';
    unpackModpack(evilZip, out);

    // 正常条目必须解出
    expect(File('$out${Platform.pathSeparator}ok.txt').existsSync(), isTrue);

    // 目标目录之外不得出现任何被写入的文件
    final parent = tmp.path;
    for (final leaked in ['escape_parent.txt', 'escape_win.txt', 'escape_deep.txt']) {
      expect(
        File('$parent${Platform.pathSeparator}$leaked').existsSync(),
        isFalse,
        reason: '文件逃出了目标目录：$leaked',
      );
    }
    // 设备名/ADS/盘符条目不应当被当作普通文件写入
    expect(
      Directory(out).listSync().whereType<File>().map((f) => f.path.split(Platform.pathSeparator).last).toSet(),
      isNot(contains('CON.txt')),
      reason: 'CON.txt 属保留设备名，不应被写入',
    );
  });

  test('scanModpackMods 扫描 mods 目录', () {
    final mods = scanModpackMods(cfDir);
    expect(mods.any((m) => m.endsWith('a.jar')), isTrue);
  });

  test('modpackMissingMods 对比清单缺失', () {
    final info = detectModpack(cfDir);
    expect(info.index, isNotNull);
    final missing = modpackMissingMods(cfDir, info.index);
    // cf_dir manifest files 为空 → 无缺失
    expect(missing, isEmpty);
  });

  group('TranslateCache', () {
    late String cachePath;
    setUp(() {
      cachePath = '${tmp.path}${Platform.pathSeparator}cache.json';
    });

    test('写入后读取命中', () {
      final cache = TranslateCache(cachePath);
      cache.put('key1', '译文1');
      expect(cache.get('key1'), '译文1');
      expect(cache.get('nokey'), isNull);
    });

    test('持久化后重新加载', () {
      final c1 = TranslateCache(cachePath);
      c1.put('a', '甲');
      c1.put('b', '乙');
      c1.save(); // 落盘
      // 新实例读同一文件
      final c2 = TranslateCache(cachePath);
      expect(c2.get('a'), '甲');
      expect(c2.get('b'), '乙');
    });

    test('损坏缓存文件不崩溃', () {
      File(cachePath).writeAsStringSync('{broken');
      final c = TranslateCache(cachePath);
      expect(c.get('x'), isNull);
      c.put('y', 'z'); // 能继续写
      expect(c.get('y'), 'z');
    });
  });
}

void _zipDir(String srcDir, String outZip, {String? skipPrefix}) {
  final script =
      '''
import zipfile, os
src = r'${srcDir.replaceAll("'", r"\\'")}'
out = r'${outZip.replaceAll("'", r"\\'")}'
skip = ${skipPrefix == null ? 'None' : "r'${skipPrefix.replaceAll("'", r"\\'")}'"}
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for f in files:
            p = os.path.join(root, f)
            rel = os.path.relpath(p, src).replace('\\\\', '/')
            if skip and rel.startswith(skip):
                continue
            z.write(p, rel)
print('ok')
''';
  final result = Process.runSync('python', ['-c', script]);
  if (result.exitCode != 0) {
    throw Exception('zip fail: ${result.stderr}');
  }
}
