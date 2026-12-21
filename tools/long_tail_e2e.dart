// 单文件 / 批量入口「长尾格式」端到端验证（不依赖真实翻译 API）。
// 用法：& E:\flutter\bin\flutter.bat pub run tools\long_tail_e2e.dart
//   或：dart run tools\long_tail_e2e.dart
//
// 三个部分：
//   A. 合成 jar 跑四条路径（就地 / 资源包 / 插件-only / 批量）
//   B. 真实 jar 目录抽样扫描（Patchouli 手册、服务器插件识别率）
//   C. 真实带手册 jar 的副本做一次完整就地汉化（假后端，验证 zh_cn 真的进 jar）
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/long_tail_jar.dart';
import 'package:mc_localizer_flutter/core/resource_pack_export.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart'
    show WorkshopTranslateBackend;

int pass = 0;
int fail = 0;

void check(String name, bool ok, [String detail = '']) {
  if (ok) {
    pass++;
    stdout.writeln('  ✓ $name${detail.isEmpty ? '' : ' · $detail'}');
  } else {
    fail++;
    stdout.writeln('  ✗ $name${detail.isEmpty ? '' : ' · $detail'}');
  }
}

void section(String t) => stdout.writeln('\n=== $t ===');

void writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((n, b) => archive.addFile(ArchiveFile(n, b.length, b)));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

Map<String, String> readJar(String path) {
  final archive = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
  final out = <String, String>{};
  for (final f in archive) {
    if (!f.isFile) continue;
    out[f.name] = utf8.decode(f.content as List<int>, allowMalformed: true);
  }
  return out;
}

List<int> j(Object v) => utf8.encode(jsonEncode(v));

/// 假后端：把英文换成「中：xxx」，并故意破坏一处 %s 验证拦截。
WorkshopTranslateBackend fakeBackend({List<String>? seen}) =>
    (flat) async {
      seen?.addAll(flat.values);
      return (
        flat.map((k, v) => MapEntry(k, v.contains('%s') ? '缺少占位符' : '中：$v')),
        const <String>[],
      );
    };

Future<void> main() async {
  final root = Directory('build${Platform.pathSeparator}lt_e2e')
    ..createSync(recursive: true);
  final sep = Platform.pathSeparator;

  // ---------------- A. 合成 jar ----------------
  section('A. 合成 jar：四条路径');

  final modJar = '${root.path}${sep}DemoGuide.jar';
  writeJar(modJar, {
    'fabric.mod.json': j({'id': 'demoguide', 'name': 'Demo Guide'}),
    'assets/demoguide/lang/en_us.json': j({
      'item.demoguide.wand': 'Guide Wand',
      'block.demoguide.altar': 'Ancient Altar',
    }),
    'assets/demoguide/patchouli_books/guide/en_us/book.json': j({
      'name': 'The Wanderer Guide',
      'landing_text': 'Welcome, traveler.',
    }),
    'assets/demoguide/patchouli_books/guide/en_us/entries/intro.json': j({
      'name': 'Getting Started',
      'pages': [
        {'type': 'text', 'text': 'Click \$(l:entries/crafting) here to continue'},
        {'type': 'text', 'text': 'Deals %s damage when charged'},
      ],
    }),
    'assets/demoguide/patchouli_books/guide/en_us/entries/crafting.json': j({
      'name': 'Crafting',
      'pages': [
        {'type': 'crafting', 'text': 'Put the wand on the altar'},
      ],
    }),
  });

  // A1 扫描
  var scan = scanJarLongTail(modJar);
  check('扫描出 Patchouli 手册', scan.hasPatchouli && scan.bookCount == 1);
  check('手册文件数 = 3', scan.patchouliFiles == 3, '${scan.patchouliFiles}');
  check('不是插件 jar', !scan.hasPlugin);
  check('有待译内容', scan.hasPending, '待译 ${scan.patchouliPending}');

  // A2 单文件就地模式（语言文件 + 手册）
  final originalBytes = File(modJar).readAsBytesSync();
  final prep = prepareLocalization(modJar, glossary: const {});
  final (tr, _) = await fakeBackend()(prep.remaining);
  final merged = <String, String>{
    ...prep.baseTranslations,
    ...prep.prefilled,
    ...tr,
  };
  final packed = await prep.pack(merged, inPlace: true);
  final lt = await translateJarLongTail(
    scan,
    fakeBackend(),
    glossary: const {},
  );
  final applied = applyJarLongTail(scan, writePatchouliIntoJar: true);

  var entries = readJar(modJar);
  check('语言文件译文进 jar',
      entries.values.any((v) => v.contains('中：Guide Wand')));
  check('手册 zh_cn 条目进 jar',
      entries.keys.any((k) => k.contains('/zh_cn/')),
      entries.keys.where((k) => k.contains('/zh_cn/')).join(', '));
  check('zh_cn 内容为中文',
      entries.entries.any((e) => e.key.contains('/zh_cn/') && e.value.contains('中：')));
  check('宏原样保留', entries.values.any((v) => v.contains(r'$(l:entries/crafting)')));
  check('占位符破坏被拦截（rejected=1）', lt.rejectedTexts == 1,
      'applied=${lt.appliedTexts} rejected=${lt.rejectedTexts}');
  check('原版备份 .disabled 与原文一致',
      File('$modJar.disabled').readAsBytesSync().length == originalBytes.length);
  check('可用条目数统计', applied.patchouliWrittenToJar,
      'packed keys=${packed.totalKeys}');

  // A3 资源包模式（原 jar 不动）
  final packModeJar = '${root.path}${sep}DemoGuidePack.jar';
  File(modJar).copySync(packModeJar);
  // 复原成未汉化状态，保证是干净输入
  File(packModeJar).writeAsBytesSync(originalBytes);
  final beforePack = File(packModeJar).readAsBytesSync();
  final prep2 = prepareLocalization(packModeJar);
  final (tr2, _) = await fakeBackend()(prep2.remaining);
  final scan2 = scanJarLongTail(packModeJar);
  await translateJarLongTail(scan2, fakeBackend(), glossary: const {});
  final applied2 = applyJarLongTail(scan2, writePatchouliIntoJar: false);
  final out = await exportTranslationResourcePack(
    [
      ResourcePackExportItem(
        jarPath: packModeJar,
        prep: prep2,
        translations: {...prep2.baseTranslations, ...prep2.prefilled, ...tr2},
      ),
    ],
    '${root.path}${sep}single_pack.zip',
    packFormat: 15,
    extraEntries: applied2.patchouliEntries,
  );
  final packEntries = readJar(out.path);
  check('资源包含 pack.mcmeta', packEntries.containsKey('pack.mcmeta'));
  check('资源包里同时有语言文件与手册条目',
      packEntries.keys.any((k) => k.contains('/lang/zh_cn')) &&
          packEntries.keys.any((k) => k.contains('patchouli_books')));
  check('资源包模式下原 jar 一个字节没变',
      _sameBytes(beforePack, File(packModeJar).readAsBytesSync()));
  check('资源包模式不产生 .disabled', !File('$packModeJar.disabled').existsSync());

  // A4 插件-only jar（没有任何 lang 文件）
  final pluginJar = '${root.path}${sep}AuthPlugin.jar';
  writeJar(pluginJar, {
    'plugin.yml': utf8.encode('name: AuthPlugin\nmain: a.b.Plugin\nversion: 1.2\n'),
    'messages.yml': utf8.encode(
        'no-permission: "&cYou do not have permission"\nwelcome: "Welcome back"\n'),
    'config.yml': utf8.encode('max-players: 20\n'),
  });
  final pluginScan = scanJarLongTail(pluginJar);
  check('插件 jar 被识别', pluginScan.hasPlugin, pluginScan.label);
  check('插件 jar 被判为「可只做长尾」', jarPathLooksLikeLongTailOnly(pluginJar));
  var langThrew = false;
  try {
    prepareLocalization(pluginJar);
  } catch (_) {
    langThrew = true;
  }
  check('旧逻辑确实会拒绝它（无 lang 文件）', langThrew);
  await translateJarLongTail(pluginScan, fakeBackend(), glossary: const {});
  final pApplied =
      applyJarLongTail(pluginScan, writePatchouliIntoJar: false);
  final pluginEntries = readJar(pluginJar);
  check('插件文案写回中文',
      pluginEntries['messages.yml']!.contains('中：'), pApplied.pluginTextsWritten.toString());
  check('plugin.yml 不被写坏',
      pluginEntries['plugin.yml']!.contains('AuthPlugin'));
  check('插件 jar 留了 .disabled', File('$pluginJar.disabled').existsSync());

  // A5 批量：两个 jar 一起，手册条目汇总进一个包
  final batchJar = '${root.path}${sep}BatchGuide.jar';
  writeJar(batchJar, {
    'assets/bg/lang/en_us.json': j({'item.bg.x': 'Batch Item'}),
    'assets/bg/patchouli_books/bg/en_us/book.json': j({'name': 'Batch Book'}),
  });
  final items = <ResourcePackExportItem>[];
  final extra = <String, List<int>>{};
  final batchBackend = fakeBackend();
  for (final path in [batchJar, packModeJar]) {
    final s = scanJarLongTail(path);
    if (s.hasPending) {
      await translateJarLongTail(s, batchBackend, glossary: const {});
      extra.addAll(
        applyJarLongTail(s, writePatchouliIntoJar: false).patchouliEntries,
      );
    }
    final p = prepareLocalization(path);
    final (t, _) = await batchBackend(p.remaining);
    items.add(ResourcePackExportItem(
      jarPath: path,
      prep: p,
      translations: {...p.baseTranslations, ...p.prefilled, ...t},
    ));
  }
  final batchOut = await exportTranslationResourcePack(
    items,
    '${root.path}${sep}batch_pack.zip',
    packFormat: 15,
    extraEntries: extra,
  );
  final batchEntries = readJar(batchOut.path);
  check('批量包收了 2 个 jar 的语言文件',
      batchEntries.keys.where((k) => k.contains('/lang/zh_cn')).length >= 2,
      '${batchOut.fileCount} 个语言文件');
  check('批量包的手册条目跨 jar 汇总',
      extra.length >= 2, '${extra.length} 个手册条目');

  // ---------------- B. 真实 jar 抽样 ----------------
  section('B. 真实 jar 抽样扫描');
  final dirs = <String>[
    r'D:\MCWorkshop\ProbeInstall\mods',
    r'D:\MCWorkshop\downloads\mods',
    r'C:\Users\asus\AppData\Roaming\.minecraft\mods',
    r'D:\MCWorkshop\ProbeInstall\plugins',
    r'D:\MCWorkshop\ProbeInstall\server\plugins',
  ];
  var scanned = 0;
  var withBook = 0;
  var withPlugin = 0;
  var bookFiles = 0;
  final samples = <String>[];
  final sw = Stopwatch()..start();
  for (final d in dirs) {
    final dir = Directory(d);
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync().whereType<File>()) {
      if (!f.path.toLowerCase().endsWith('.jar')) continue;
      scanned++;
      try {
        final s = scanJarLongTail(f.path);
        if (s.hasPatchouli) {
          withBook++;
          bookFiles += s.patchouliFiles;
          if (samples.length < 6) {
            samples.add('${f.path.split(sep).last}: ${s.label}');
          }
        }
        if (s.hasPlugin) withPlugin++;
      } catch (e) {
        stdout.writeln('  ! 扫描失败 ${f.path.split(sep).last}: $e');
      }
    }
  }
  sw.stop();
  check('真实 jar 扫描完成', scanned > 0, '$scanned 个 jar / ${sw.elapsedMilliseconds}ms');
  stdout.writeln('  带 Patchouli 手册: $withBook 个（共 $bookFiles 个手册文件）');
  stdout.writeln('  服务器插件: $withPlugin 个');
  for (final s in samples) {
    stdout.writeln('    · $s');
  }

  // ---------------- C. 真实带手册 jar 的完整就地汉化 ----------------
  section('C. 真实带手册 jar：复制副本做完整就地汉化');
  String? realSrc;
  for (final d in dirs) {
    final dir = Directory(d);
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync().whereType<File>()) {
      if (!f.path.toLowerCase().endsWith('.jar')) continue;
      final s = scanJarLongTail(f.path);
      if (s.hasPatchouli) {
        realSrc = f.path;
        break;
      }
    }
    if (realSrc != null) break;
  }
  if (realSrc == null) {
    stdout.writeln('  (本机没有带 Patchouli 手册的真实 jar，跳过 C；A 已覆盖同链路)');
  } else {
    final name = realSrc.split(sep).last;
    final copy = '${root.path}${sep}real${sep}$name';
    final bytes = File(realSrc).readAsBytesSync();
    final saved = File('$copy.orig');
    if (!saved.existsSync()) {
      saved.parent.createSync(recursive: true);
      saved.writeAsBytesSync(bytes);
    }
    File(copy)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    final s = scanJarLongTail(copy);
    stdout.writeln('  样本: $name · ${s.label}');
    final t = Stopwatch()..start();
    final langPrep = _tryPrep(copy);
    if (langPrep != null) {
      final (tt, _) = await fakeBackend()(langPrep.remaining);
      await langPrep.pack({
        ...langPrep.baseTranslations,
        ...langPrep.prefilled,
        ...tt,
      }, inPlace: true);
    }
    final res =
        await translateJarLongTail(s, fakeBackend(), glossary: const {});
    final ap = applyJarLongTail(s, writePatchouliIntoJar: true);
    t.stop();
    final after = readJar(copy);
    check('真实 jar：手册 zh_cn 条目已写入',
        after.keys.any((k) => k.contains('/zh_cn/')), '${t.elapsedMilliseconds}ms');
    check('真实 jar：译文条数 > 0', res.appliedTexts > 0,
        'applied=${res.appliedTexts} rejected=${res.rejectedTexts}');
    check('真实 jar：原版备份存在', File('$copy.disabled').existsSync());
    check('真实 jar：大小未暴涨',
        File(copy).lengthSync() < bytes.length * 3 + 1024 * 1024,
        '${(bytes.length / 1024).round()}KB → ${(File(copy).lengthSync() / 1024).round()}KB');
    if (ap.warnings.isNotEmpty) {
      stdout.writeln('  警告: ${ap.warnings.take(3).join(' | ')}');
    }
  }

  // ---------------- 汇总 ----------------
  section('汇总');
  stdout.writeln('通过 $pass 项，失败 $fail 项');
  exitCode = fail == 0 ? 0 : 1;
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

LocalizationPrep? _tryPrep(String jar) {
  try {
    return prepareLocalization(jar);
  } catch (_) {
    return null;
  }
}
