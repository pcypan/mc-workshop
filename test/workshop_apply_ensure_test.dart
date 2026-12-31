// 启动前兜底启用：汉化包「文件在但没启用」是实测踩到的坑（6 个实例全中），
// 这里把 ensureLocalizePackEnabled / findOwnLocalizePack 的判定规则钉死。
import 'dart:io';

import 'package:mc_localizer_flutter/core/workshop_apply.dart';
import 'package:test/test.dart';

late Directory tmp;

String get sep => Platform.pathSeparator;

/// 造一个实例目录，按需放入 zip 与 options.txt。
String _instance({
  String name = 'inst',
  List<String> packs = const [],
  String? options,
}) {
  final dir = Directory('${tmp.path}$sep$name')..createSync(recursive: true);
  final rp = Directory('${dir.path}${sep}resourcepacks');
  for (final p in packs) {
    if (!rp.existsSync()) rp.createSync(recursive: true);
    File('${rp.path}$sep$p').writeAsBytesSync(const [1, 2, 3]);
  }
  if (options != null) {
    File('${dir.path}${sep}options.txt').writeAsStringSync(options);
  }
  return dir.path;
}

String _readOptions(String inst) =>
    File('$inst${sep}options.txt').readAsStringSync();

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('workshop_ensure'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('包在但未启用 → 补进 resourcePacks 末尾（优先级最高）', () {
    final inst = _instance(
      packs: ['MC模组工坊_整合包汉化包.zip'],
      options: 'fullscreen:false\nresourcePacks:["vanilla","fabric"]\n',
    );

    final r = ensureLocalizePackEnabled(inst);

    expect(r.changed, isTrue);
    expect(r.packName, 'MC模组工坊_整合包汉化包.zip');
    expect(
      _readOptions(inst),
      contains('resourcePacks:["vanilla","fabric","file/MC模组工坊_整合包汉化包.zip"]'),
    );
    expect(_readOptions(inst), contains('fullscreen:false'));
    expect(File('$inst${sep}options.txt.mcworkshop.bak').existsSync(), isTrue);
  });

  test('已启用 → 幂等，不动文件也不重复写', () {
    final inst = _instance(
      packs: ['MC汉化启动器_整合包汉化包.zip'],
      options: 'resourcePacks:["vanilla","file/MC汉化启动器_整合包汉化包.zip"]\n',
    );
    final before = _readOptions(inst);

    final r = ensureLocalizePackEnabled(inst);

    expect(r.changed, isFalse);
    expect(_readOptions(inst), before);
  });

  test('启动兜底不覆盖玩家手动选择的英文语言', () {
    final inst = _instance(
      packs: ['MC汉化启动器_整合包汉化包.zip'],
      options: 'lang:en_us\nresourcePacks:["vanilla","file/MC汉化启动器_整合包汉化包.zip"]\n',
    );
    final before = _readOptions(inst);

    final r = ensureLocalizePackEnabled(inst);

    expect(r.changed, isFalse);
    expect(_readOptions(inst), before);
  });

  test('options.txt 不存在 → 创建最小启用配置（vanilla 在首位）', () {
    final inst = _instance(packs: ['MC模组工坊_整合包汉化包.zip']);

    final r = ensureLocalizePackEnabled(inst);

    expect(r.changed, isTrue);
    expect(
      _readOptions(inst).trim(),
      'resourcePacks:["vanilla","file/MC模组工坊_整合包汉化包.zip"]',
    );
  });

  test('只认本工具的包：第三方汉化包与被替换下来的 .before_ 都不动', () {
    final inst = _instance(
      packs: [
        'Xaero世界地图汉化v1.0.zip',
        'MC模组工坊_整合包汉化包.before_20261221_030546.zip',
      ],
      options: 'resourcePacks:["vanilla"]\n',
    );

    final r = ensureLocalizePackEnabled(inst);

    expect(r.changed, isFalse);
    expect(r.packName, isNull);
    expect(_readOptions(inst), 'resourcePacks:["vanilla"]\n');
  });

  test('多个自有包并存 → 启用最新生成的那个', () {
    final inst = _instance(
      packs: ['MC汉化启动器_整合包汉化包.zip'],
      options: 'resourcePacks:["vanilla"]\n',
    );
    final newer = File(
      '$inst${sep}resourcepacks${sep}MC模组工坊_整合包汉化包.zip',
    )..writeAsBytesSync(const [9, 9, 9]);
    newer.setLastModifiedSync(DateTime.now().add(const Duration(minutes: 5)));

    final r = ensureLocalizePackEnabled(inst);

    expect(r.packName, 'MC模组工坊_整合包汉化包.zip');
    expect(_readOptions(inst), contains('file/MC模组工坊_整合包汉化包.zip'));
  });

  test('resourcePacks 行损坏 → 保留原样并给出提示，不抛异常', () {
    final inst = _instance(
      packs: ['MC模组工坊_整合包汉化包.zip'],
      options: 'resourcePacks:[vanilla,\n',
    );

    final r = ensureLocalizePackEnabled(inst);

    expect(r.changed, isFalse);
    expect(r.warnings, isNotEmpty);
    expect(_readOptions(inst), 'resourcePacks:[vanilla,\n');
  });

  test('实例目录不存在 → 静默返回，不阻断启动', () {
    final r = ensureLocalizePackEnabled('${tmp.path}${sep}not_here');

    expect(r.changed, isFalse);
    expect(r.packName, isNull);
  });
}
