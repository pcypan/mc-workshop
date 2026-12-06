/// KubeJS / CraftTweaker 脚本汉化：抽取、防误伤、回写与还原。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/script_localizer.dart';

import 'support/temp_cleanup.dart';

const String _kubejs = r'''
// Component.literal("Should not translate in comment")
PlayerEvents.loggedIn(event => {
  event.player.tell(Component.literal("Welcome to the server"))
  event.player.tell(Component.literal("minecraft:stone"))
  event.player.tell(Component.literal("item.kubejs.example"))
  event.player.tell(Text.translatable("quest.start"))
  event.player.tell(Text.of("Quest started!"))
  let label = name("foo")
  let label2 = name("Shop Keeper")
  let id = Component.literal("kubejs")
})
''';

void main() {
  group('抽取', () {
    test('高置信方法抓到人话，技术串与注释不抓', () {
      final hits = extractScriptTexts('kubejs/server.js', _kubejs);
      final sources = hits.map((h) => h.source).toList();
      expect(sources, contains('Welcome to the server'));
      expect(sources, contains('Quest started!'));
      // 注释里的不抓
      expect(sources, isNot(contains('Should not translate in comment')));
      // 资源 id、lang key 不抓
      expect(sources, isNot(contains('minecraft:stone')));
      expect(sources, isNot(contains('item.kubejs.example')));
      expect(sources, isNot(contains('quest.start')));
      // 单字标识符不抓
      expect(sources, isNot(contains('foo')));
      expect(sources, isNot(contains('kubejs')));
    });

    test('歧义方法要求多词：name("Shop Keeper") 才算', () {
      final hits = extractScriptTexts('kubejs/server.js', _kubejs);
      final bySource = {for (final h in hits) h.source: h};
      expect(bySource.containsKey('Shop Keeper'), isTrue);
      expect(bySource['Shop Keeper']!.method, 'name');
    });

    test('区间精确：替换后只动字面量内容', () {
      final hits = extractScriptTexts('kubejs/server.js', _kubejs);
      final hit = hits.firstWhere((h) => h.source == 'Welcome to the server');
      expect(_kubejs.substring(hit.start, hit.end), 'Welcome to the server');
      expect(hit.line, greaterThan(1));
    });

    test('block 注释整段跳过', () {
      const text = '''
/*
Component.literal("Hidden in block comment")
*/
Component.literal("Visible text here")
''';
      final hits = extractScriptTexts('a.js', text);
      expect(hits.length, 1);
      expect(hits.single.source, 'Visible text here');
    });

    test('CraftTweaker .zs：只抓 setLocalization 的显示文本，不抓配方名', () {
      const text = '''
recipes.addShaped("My Cool Recipe", <minecraft:stone>, []);
game.setLocalization("quest.reward", "Your reward is ready");
game.setLocalization("quest.done", "已完成");
''';
      final hits = extractScriptTexts('scripts/a.zs', text);
      expect(hits.map((h) => h.source), contains('Your reward is ready'));
      // 配方名是标识符，翻了会导致 JEI/配方查询对不上
      expect(hits.any((h) => h.source == 'My Cool Recipe'), isFalse);
      // 已有中文的不抓
      expect(hits.any((h) => h.source == '已完成'), isFalse);
    });
  });

  group('回写', () {
    test('单双引号按原样转义，其余代码不动', () {
      final path = _writeFile('server.js', _kubejs);
      final hits = extractScriptTexts(path, _kubejs);
      hits.firstWhere((h) => h.source == 'Welcome to the server').translation =
          '欢迎来到服务器';
      final apostrophe = hits.firstWhere((h) => h.source == 'Shop Keeper');
      apostrophe.translation = "店主 '老张'";

      final res = applyScriptTextsToFile(path, hits);
      expect(res.changed, isTrue);
      expect(res.textsWritten, 2);
      final out = File(path).readAsStringSync();
      expect(out, contains('Component.literal("欢迎来到服务器")'));
      expect(out, contains("name(\"店主 '老张'\")"));
      expect(out, contains('Component.literal("minecraft:stone")'));
      expect(out, contains('// Component.literal("Should not translate in comment")'));
      expect(File('$path.bak').readAsStringSync(), _kubejs);
    });

    test('占位符变化与无中文译文被拒，原文件不变', () {
      const text = 'tell(Component.literal("You got %s coins"))\n';
      final path = _writeFile('ph.js', text);
      final hits = extractScriptTexts(path, text);
      hits.single.translation = '你获得了金币';
      final skipped = <String>[];
      final res = applyScriptTextsToFile(path, hits, onSkip: skipped.add);
      expect(res.changed, isFalse);
      expect(File(path).readAsStringSync(), text);
      expect(skipped.single, contains('占位符不一致'));
      expect(File('$path.bak').existsSync(), isFalse);
    });

    test('反复写回不覆盖第一份备份；可还原', () {
      final path = _writeFile('again.js', _kubejs);
      final hits = extractScriptTexts(path, _kubejs);
      hits.firstWhere((h) => h.source == 'Welcome to the server').translation =
          '欢迎来到服务器';
      applyScriptTextsToFile(path, hits);
      final bakFirst = File('$path.bak').readAsStringSync();

      final again = File(path).readAsStringSync();
      final hits2 = extractScriptTexts(path, again);
      hits2.firstWhere((h) => h.source == 'Quest started!').translation = '任务开始！';
      applyScriptTextsToFile(path, hits2);
      expect(File('$path.bak').readAsStringSync(), bakFirst);

      final (ok, msg) = restoreScriptBackup(path);
      expect(ok, isTrue, reason: msg);
      expect(File(path).readAsStringSync(), _kubejs);
    });
  });

  group('目录扫描', () {
    test('只收 kubejs/ 与 scripts/ 下的 js/zs', () {
      final dir = Directory.systemTemp.createTempSync('script_scan_');
      addTearDown(() => deleteTempDirQuietly(dir));
      final sep = Platform.pathSeparator;

      void write(String rel, String text) {
        File('${dir.path}$sep$rel')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(text);
      }

      write('kubejs/server_scripts/a.js',
          'tell(Component.literal("Hello there friend"))');
      write('kubejs/client_scripts/b.js', '');
      write('scripts/c.zs',
          'game.setLocalization("recipe.name", "Recipe unlocked")');
      write('mods/other.js', 'tell(Component.literal("Not in scope"))');
      write('config/d.js', 'tell(Component.literal("Also not in scope"))');

      final scans = scanScriptDir(dir.path);
      expect(scans.length, 2);
      expect(scans.every((s) => s.hits.isNotEmpty), isTrue);
      expect(
        scans.any((s) => s.path.contains('mods')),
        isFalse,
        reason: '范围外脚本不能进流水线',
      );
    });
  });
}

String _writeFile(String name, String text) {
  final dir = Directory.systemTemp.createTempSync('script_one_');
  addTearDown(() => deleteTempDirQuietly(dir));
  final f = File('${dir.path}${Platform.pathSeparator}$name')
    ..writeAsStringSync(text);
  return f.path;
}
