// 「单文件 / 批量」入口的 jar 内长尾格式（Patchouli 手册 / 服务器插件）回归测试。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart' show JarBackupMode;
import 'package:mc_localizer_flutter/core/long_tail_jar.dart';
import 'package:mc_localizer_flutter/core/server_plugin_l10n.dart'
    show looksLikeServerPluginText;
import 'package:test/test.dart';

void _writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

List<int> _jsonBytes(Object value) => utf8.encode(jsonEncode(value));

Map<String, String> _readJarText(String jarPath) {
  final archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
  final out = <String, String>{};
  for (final f in archive) {
    if (!f.isFile) continue;
    out[f.name] = utf8.decode(f.content as List<int>, allowMalformed: true)
        .replaceAll('\uFEFF', '');
  }
  return out;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('lt_jar'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('扫描：Patchouli 手册被识别，普通 jar 不算插件', () {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}guide.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/book.json': _jsonBytes({
        'name': 'The Guide',
      }),
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json':
          _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Hello world'},
        ],
      }),
      'assets/guide/lang/en_us.json': _jsonBytes({'item.a': 'A'}),
    });

    final scan = scanJarLongTail(jar);
    expect(scan.hasPatchouli, isTrue);
    expect(scan.bookCount, 1);
    expect(scan.patchouliFiles, 2);
    expect(scan.hasPlugin, isFalse);
    expect(scan.isEmpty, isFalse);
    expect(scan.hasPending, isTrue);
    expect(scan.label, contains('Patchouli'));
  });

  test('扫描：插件 jar（只有 plugin.yml + messages.yml）也能进单文件链路', () {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}AuthPlugin.jar';
    _writeJar(jar, {
      'plugin.yml': utf8.encode('name: AuthPlugin\nmain: a.b.C\n'),
      'messages.yml': utf8.encode('kick: "You are not allowed"\n'
          'welcome: "Welcome back"\n'),
    });

    final scan = scanJarLongTail(jar);
    expect(scan.hasPlugin, isTrue);
    expect(scan.pluginTexts, greaterThanOrEqualTo(1));
    expect(scan.hasPatchouli, isFalse);
    expect(scan.isEmpty, isFalse);
    // 只有长尾内容、没有语言文件的 jar 必须被判为可处理，
    // 否则单文件页会以「未找到语言文件」把它挡在门外。
    expect(jarPathLooksLikeLongTailOnly(jar), isTrue);
  });

  test('翻译：复用整合包链路（术语表预填 + 占位符校验）', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}guide.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json':
          _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Click \$(l:entries/next) to continue'},
          {'text': 'Deal %s damage'},
        ],
      }),
    });
    final scan = scanJarLongTail(jar);
    final seen = <String>[];
    final res = await translateJarLongTail(
      scan,
      (flat) async {
        seen.addAll(flat.values);
        return (
          flat.map(
            (k, v) => MapEntry(k, v.contains('%s') ? '缺少占位符' : '中文：$v'),
          ),
          const <String>[],
        );
      },
      glossary: const {'Introduction': '简介'},
    );
    expect(res.prefilledTexts, greaterThanOrEqualTo(1));
    expect(res.rejectedTexts, 1, reason: '%s 被破坏的译文必须拦截');
    expect(seen, isNotEmpty, reason: '未命中的文本应送到后端');
    expect(res.appliedTexts, greaterThanOrEqualTo(1));
    // 宏在送翻前被私有区 token 保护、回填时还原：产物里必须是原样的 $(l:...)
    final applied = applyJarLongTail(scan, writePatchouliIntoJar: false);
    final json = utf8.decode(applied.patchouliEntries.values.first);
    expect(json, contains(r'$(l:entries/next)'));
    expect(json.contains('\uE000'), isFalse);
  });

  test('纯长尾 jar 的资源包必须真的产出一个 zip（旧实现静默丢结果）', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}onlybook.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json':
          _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Hello world'},
        ],
      }),
    });
    final before = File(jar).readAsBytesSync();
    final scan = scanJarLongTail(jar);
    expect(scan.hasPatchouli, isTrue);
    // 没有语言文件，单文件页走 _runLongTailOnly
    expect(jarPathLooksLikeLongTailOnly(jar), isTrue);

    await translateJarLongTail(
      scan,
      (flat) async =>
          (flat.map((k, v) => MapEntry(k, '中文：$v')), const <String>[]),
      glossary: const {},
    );
    final out = '${tmp.path}${sep}onlybook_pack.zip';
    final path = await exportLongTailResourcePack(scan, out, packFormat: 15);
    expect(path, out);
    expect(File(path!).existsSync(), isTrue, reason: '必须真的落盘一个 zip');
    final names = [
      for (final f in ZipDecoder().decodeBytes(File(path).readAsBytesSync()))
        if (f.isFile) f.name,
    ];
    expect(names, contains('pack.mcmeta'));
    expect(
      names.any((n) => n.contains('patchouli_books') && n.contains('/zh_cn/')),
      isTrue,
    );
    // 原 jar 仍然不动
    expect(File(jar).readAsBytesSync(), before);
  });

  test('没有手册条目时导出返回 null（纯插件 jar，插件走就地写回）', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}onlyplugin.jar';
    _writeJar(jar, {
      'plugin.yml': utf8.encode('name: Demo\nmain: com.demo.Main'),
      'messages.yml': utf8.encode('welcome: "&a欢迎回来"\n'),
    });
    final scan = scanJarLongTail(jar);
    expect(scan.hasPatchouli, isFalse);
    final path = await exportLongTailResourcePack(
      scan,
      '${tmp.path}${sep}none.zip',
      packFormat: 15,
    );
    expect(path, isNull);
    expect(File('${tmp.path}${sep}none.zip').existsSync(), isFalse);
  });

  test('写回：资源包模式不碰原 jar，只产出 zh_cn 条目', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}guide.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json':
          _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Hello world'},
        ],
      }),
    });
    final before = File(jar).readAsBytesSync();
    final scan = scanJarLongTail(jar);
    await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '中文：$v')), const <String>[]),
      glossary: const {},
    );
    final applied = applyJarLongTail(scan, writePatchouliIntoJar: false);

    expect(applied.patchouliWrittenToJar, isFalse);
    expect(applied.hasResourcePackEntries, isTrue);
    expect(
      applied.patchouliEntries.keys.any((k) => k.contains('/zh_cn/')),
      isTrue,
    );
    // 原 jar 一个字节都不该变，也不该出现 .disabled
    expect(File(jar).readAsBytesSync(), before);
    expect(File('$jar.disabled').existsSync(), isFalse);
  });

  test('写回：就地模式把 zh_cn 写进 jar，并留 .disabled 原版', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}guide.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json':
          _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Hello world'},
        ],
      }),
    });
    final before = File(jar).readAsBytesSync();
    final scan = scanJarLongTail(jar);
    await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '中文：$v')), const <String>[]),
      glossary: const {},
    );
    final applied = applyJarLongTail(scan, writePatchouliIntoJar: true);

    expect(applied.patchouliWrittenToJar, isTrue);
    expect(applied.hasResourcePackEntries, isFalse);
    final after = _readJarText(jar);
    expect(
      after.keys.any((k) => k.contains('/zh_cn/')),
      isTrue,
      reason: '就地模式应把 zh_cn 条目补进 jar',
    );
    expect(File('$jar.disabled').readAsBytesSync(), before);
    // 再次写回不应覆盖掉原版备份
    applyJarLongTail(scan, writePatchouliIntoJar: true);
    expect(File('$jar.disabled').readAsBytesSync(), before);
  });

  test('写回：插件 jar 译文就地写回 messages.yml', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}AuthPlugin.jar';
    _writeJar(jar, {
      'plugin.yml': utf8.encode('name: AuthPlugin\nmain: a.b.C\n'),
      'messages.yml': utf8.encode('kick: "You are not allowed"\n'),
    });
    final scan = scanJarLongTail(jar);
    await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '你被禁止进入')), const <String>[]),
      glossary: const {},
    );
    final applied = applyJarLongTail(scan, writePatchouliIntoJar: false);
    expect(applied.pluginTextsWritten, greaterThanOrEqualTo(1));
    final after = _readJarText(jar);
    expect(after['messages.yml'], contains('你被禁止进入'));
    expect(File('$jar.disabled').existsSync(), isTrue);
  });

  test('写回：disableOriginal 口径透传给长尾（插件就地写回走同一备份模式）', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}DisablePlugin.jar';
    _writeJar(jar, {
      'plugin.yml': utf8.encode('name: DisablePlugin\nmain: a.b.C\n'),
      'messages.yml': utf8.encode('kick: "You are not allowed"\n'),
    });
    final scan = scanJarLongTail(jar);
    await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '你被禁止进入')), const <String>[]),
      glossary: const {},
    );
    final applied = applyJarLongTail(
      scan,
      writePatchouliIntoJar: false,
      backupMode: JarBackupMode.disableOriginal,
    );
    // disable 模式语义：原 jar 被重命名为 .disabled，不再多留一份原 jar。
    expect(applied.pluginTextsWritten, greaterThanOrEqualTo(1));
    expect(File('$jar.disabled').existsSync(), isTrue);
    expect(File(jar).existsSync(), isTrue,
        reason: 'disableOriginal 下汉化产物仍占原文件名（由 rewriteJarEntries 重新写出）');
  });

  test('重复调用 apply 不重复翻：全译后 hasPending 为 false', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}guide.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json':
          _jsonBytes({
        'name': 'Introduction',
      }),
    });
    final scan = scanJarLongTail(jar);
    await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '简介')), const <String>[]),
      glossary: const {},
    );
    applyJarLongTail(scan, writePatchouliIntoJar: true);
    // 已全译的 jar：扫描后应判为无待译，批量链路据此跳过
    final again = scanJarLongTail(jar);
    expect(again.hasPending, isFalse);
    final res = await translateJarLongTail(
      again,
      (flat) async {
        fail('已全译的 jar 不应再调后端');
      },
      glossary: const {},
    );
    expect(res.appliedTexts, 0);
  });

  test('备份模式可指定为 none（资源包模式不产生 .disabled）', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}AuthPlugin.jar';
    _writeJar(jar, {
      'plugin.yml': utf8.encode('name: AuthPlugin\n'),
      'messages.yml': utf8.encode('kick: "No entry"\n'),
    });
    final scan = scanJarLongTail(jar);
    await translateJarLongTail(
      scan,
      (flat) async => (flat.map((k, v) => MapEntry(k, '禁止进入')), const <String>[]),
      glossary: const {},
    );
    applyJarLongTail(
      scan,
      writePatchouliIntoJar: false,
      backupMode: JarBackupMode.none,
    );
    expect(File('$jar.disabled').existsSync(), isFalse);
  });

  test('颜色码开头的提示语也要识别（服务器插件最常态的写法）', () {
    // 回归：以前见到 `&` 就整条丢弃，插件里 80% 的提示语恰好都以颜色码开头。
    expect(looksLikeServerPluginText('&cYou do not have permission'), isTrue);
    expect(looksLikeServerPluginText('&aWelcome back, %player%!'), isTrue);
    expect(looksLikeServerPluginText('&7Right-click to claim'), isTrue);
    // 纯颜色码 / 纯技术值仍然要挡住
    expect(looksLikeServerPluginText('&8[&aShop&8]'), isFalse);
    expect(looksLikeServerPluginText('&c'), isFalse);
    expect(looksLikeServerPluginText('&lmaterials.yml'), isFalse);
  });

  test('YAML 序列项（- "文案"）被抽取并原格式写回', () {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}KitsPlugin.jar';
    _writeJar(jar, {
      'plugin.yml': utf8.encode('name: Kits\nmain: a.b.C\n'),
      'messages.yml': utf8.encode('kits:\n'
          '  - "Starter kit"\n'
          '  - "&7Premium kit unlocked"\n'
          '  - 12\n'),
    });
    final scan = scanJarLongTail(jar);
    expect(scan.pluginTexts, 2, reason: '纯数字的列表项不算文案');
    expect(
      scan.plugin!.scan.texts.map((t) => t.path).toList(),
      containsAll(<String>['kits[0]', 'kits[1]']),
    );
  });

  test('已含官方中文的手册文件跳过，理由可读', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}HasZh.jar';
    _writeJar(jar, {
      'assets/hz/patchouli_books/b/en_us/book.json':
          _jsonBytes({'name': 'Official Book'}),
      'assets/hz/patchouli_books/b/zh_cn/book.json':
          _jsonBytes({'name': '官方中文明'}),
    });
    final scan = scanJarLongTail(jar);
    expect(scan.hasPatchouli, isTrue);
    expect(scan.patchouliWithZh, 1);
    expect(scan.hasPending, isFalse, reason: '已有 zh_cn 不该再机翻');
    expect(scan.label, contains('已含官方中文'));
    expect(scan.skipReason, contains('已含官方中文'));
    // 后端一次都不该被调用
    var calls = 0;
    await translateJarLongTail(
      scan,
      (flat) async {
        calls++;
        return (flat.map((k, v) => MapEntry(k, '中文')), const <String>[]);
      },
      glossary: const {},
    );
    expect(calls, 0);
  });
}


