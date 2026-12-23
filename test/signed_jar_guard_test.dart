// 签名 jar 不得改写：这是 1.12 Forge 指纹校验崩溃（Ding NPE）的根因回归。
//
// 上游行为：Forge 校验 jar 的 META-INF/*.SF 后，若 @Mod(certificate=...) 与文件
// 不匹配会抛 FMLFingerprintViolationEvent；iChun 的 Ding 全局订阅该事件且处理
// 函数必 NPE，整包崩在 mod 加载阶段。旧实现「重打包即剥离签名」正好触发它。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/hardcoded_scan.dart';
import 'package:mc_localizer_flutter/core/jar_rewrite.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/server_plugin_l10n.dart';

late Directory tmp;

/// 造一个「带签名」的假 jar：META-INF/TEST.SF + TEST.RSA + en_us.lang。
String makeJar(String name, {required bool signed}) {
  final a = Archive();
  void add(String path, String text) {
    final b = utf8.encode(text);
    a.addFile(ArchiveFile(path, b.length, b));
  }

  add('assets/demo/lang/en_us.lang', 'item.demo.name=Demo Item\n');
  add('data/demo/advancements/root.json',
      '{"display":{"title":"Demo Title","description":"Demo Desc"}}');
  add('demo.class', 'not-a-real-class');
  if (signed) {
    add('META-INF/TEST.SF', 'Signature-Version: 1.0\n');
    add('META-INF/TEST.RSA', 'fake-cert');
  }
  final p = '${tmp.path}${Platform.pathSeparator}$name';
  File(p).writeAsBytesSync(ZipEncoder().encode(a));
  return p;
}

List<int> read(String p) => File(p).readAsBytesSync();

void main() {
  setUpAll(() => tmp = Directory.systemTemp.createTempSync('sig_guard_'));
  tearDownAll(() => tmp.deleteSync(recursive: true));

  test('hasSignature 能识别 SF/RSA', () {
    expect(hasSignature(makeJar('s1.jar', signed: true)), isTrue);
    expect(hasSignature(makeJar('u1.jar', signed: false)), isFalse);
  });

  test('repackJar 对签名 jar：跳过、不写文件、不做备份', () {
    final jar = makeJar('s2.jar', signed: true);
    final before = read(jar);
    final r = repackJar(
      jar,
      'assets/demo/lang/en_us.lang',
      utf8.encode('item.demo.name=演示物品\n'),
      inPlace: true,
    );
    expect(r.skippedSigned, isTrue);
    expect(r.outPath, isEmpty);
    expect(r.backupPath, isNull);
    expect(r.skipReason, contains('签名'));
    // 字节完全没动：签名与内容都还在
    expect(read(jar), before);
    expect(hasSignature(jar), isTrue);
    expect(
      Directory(tmp.path)
          .listSync()
          .where((e) => e.path.endsWith('.disabled')),
      isEmpty,
    );
  });

  test('repackJarAsync 同样跳过（isolate 前的闸）', () async {
    final jar = makeJar('s3.jar', signed: true);
    final before = read(jar);
    final r = await repackJarAsync(
      jar,
      'assets/demo/lang/en_us.lang',
      utf8.encode('item.demo.name=演示物品\n'),
      inPlace: true,
    );
    expect(r.skippedSigned, isTrue);
    expect(read(jar), before);
  });

  test('repackJar 对无签名 jar 仍然正常写回', () {
    final jar = makeJar('u2.jar', signed: false);
    final r = repackJar(
      jar,
      'assets/demo/lang/en_us.lang',
      utf8.encode('item.demo.name=演示物品\n'),
      inPlace: true,
    );
    expect(r.skippedSigned, isFalse);
    expect(r.backupPath, isNotNull);
    final names = listAllEntries(jar);
    expect(names, contains('assets/demo/lang/zh_cn.lang'));
  });

  test('rewriteJarEntries 对签名 jar：skipped 且字节不变', () {
    final jar = makeJar('s4.jar', signed: true);
    final before = read(jar);
    final r = rewriteJarEntries(jar, {
      'pack.mcmeta': utf8.encode('{"pack":{"description":"演示"}}'),
    });
    expect(r.skipped, isTrue);
    expect(r.path, jar);
    expect(r.backup, isNull);
    expect(read(jar), before);
  });

  test('rewriteJarEntries 对无签名 jar 仍可写且不剥离任何条目', () {
    final jar = makeJar('u3.jar', signed: false);
    final r = rewriteJarEntries(jar, {
      'pack.mcmeta': utf8.encode('{"pack":{"description":"演示"}}'),
    });
    expect(r.skipped, isFalse);
    final names = listAllEntries(jar);
    expect(names, contains('pack.mcmeta'));
    expect(names, contains('assets/demo/lang/en_us.lang'));
  });

  test('硬编码改写：签名 jar 只回跳过告警，不碰文件', () async {
    final jar = makeJar('s5.jar', signed: true);
    final before = read(jar);
    final hit = HardcodedHit(
      jarEntry: 'data/demo/advancements/root.json',
      kind: HardcodedKind.json,
      field: 'title',
      source: 'Demo Title',
      jsonPath: ['display', 'title'],
    );
    final res = applyHardcodedRewrites(
      jar,
      [hit],
      const {'Demo Title': '演示标题'},
    );
    expect(res.ok, isFalse);
    expect(res.msg, contains('签名'));
    expect(read(jar), before);
  });

  test('硬编码预览：签名 jar 在 preview 阶段就说明「真写回会被跳过」', () {
    final jar = makeJar('s6.jar', signed: true);
    final before = read(jar);
    final hit = HardcodedHit(
      jarEntry: 'data/demo/advancements/root.json',
      kind: HardcodedKind.json,
      field: 'title',
      source: 'Demo Title',
      jsonPath: ['display', 'title'],
    );
    final res = applyHardcodedRewrites(
      jar,
      [hit],
      const {'Demo Title': '演示标题'},
      preview: true,
    );
    // 预览不写盘，但必须把「带签名」这件事提前暴露出来，
    // 而不是给出一张「将改写 1 个文件」的饼、点了写回才发现什么都没写。
    expect(res.preview, isTrue);
    expect(res.signed, isTrue);
    expect(res.msg, contains('签名'));
    expect(res.msg, contains('跳过'));
    expect(res.translated, 0);
    expect(read(jar), before);
  });

  test('服务器插件：签名 jar 走 signedSkipped，不混进条目跳过清单', () {
    final a = Archive();
    void add(String path, String text) {
      final b = utf8.encode(text);
      a.addFile(ArchiveFile(path, b.length, b));
    }

    add('plugin.yml', 'name: DemoPlugin\ndescription: A very nice plugin\n');
    add('META-INF/TEST.SF', 'Signature-Version: 1.0\n');
    add('META-INF/TEST.RSA', 'fake-cert');
    final jar = '${tmp.path}${Platform.pathSeparator}s7.jar';
    File(jar).writeAsBytesSync(ZipEncoder().encode(a));
    final before = read(jar);

    final scan = scanServerPluginJar(jar);
    expect(scan.scan.texts.isNotEmpty, isTrue);
    for (final t in scan.scan.texts) {
      t.translation = '演示描述';
    }
    final r = applyServerPluginTextsToJar(jar, scan.scan.texts);
    expect(r.filesWritten, 0);
    expect(r.textsWritten, 0);
    expect(r.signedSkipped, isTrue);
    // 签名跳过不是「某条译文校验被拒」：skipped 清单里不应出现整包说明。
    expect(r.skipped, isEmpty);
    expect(read(jar), before);
  });

  test('硬编码改写：无签名 jar 仍能正常回写中文', () {
    final jar = makeJar('u5.jar', signed: false);
    final hit = HardcodedHit(
      jarEntry: 'data/demo/advancements/root.json',
      kind: HardcodedKind.json,
      field: 'title',
      source: 'Demo Title',
      jsonPath: ['display', 'title'],
    );
    final res = applyHardcodedRewrites(
      jar,
      [hit],
      const {'Demo Title': '演示标题'},
    );
    expect(res.ok, isTrue);
    final data = readEntry(jar, 'data/demo/advancements/root.json');
    expect(utf8.decode(data), contains('演示标题'));
  });
}
