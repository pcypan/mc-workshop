/// 服务器插件（Bukkit/Spigot/Paper）文案抽取与回写。
///
/// 这一层是「汉化拓展 · 第一梯队 ③」的地基：插件文案不是 lang JSON，
/// 而是 plugin.yml / config.yml 里的值，抽取和回写都必须保住注释与缩进。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart' show JarBackupMode;
import 'package:mc_localizer_flutter/core/server_plugin_l10n.dart';

import 'support/temp_cleanup.dart';

/// 造一个最小插件 jar：plugin.yml + config.yml + 一个二进制条目。
File buildFakePluginJar(Directory dir, {String pluginYml = _pluginYml, String configYml = _configYml}) {
  final out = Archive();
  void add(String name, String text) {
    final bytes = utf8.encode(text);
    out.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('plugin.yml', pluginYml);
  add('config.yml', configYml);
  final bin = List<int>.generate(64, (i) => i * 3 % 256);
  out.addFile(ArchiveFile('com/example/HomePlus.class', bin.length, bin));
  final f = File('${dir.path}${Platform.pathSeparator}HomePlus.jar');
  f.writeAsBytesSync(ZipEncoder().encode(out));
  return f;
}

const String _pluginYml = '''
name: HomePlus
main: com.example.HomePlus
version: 1.4.2
description: A tiny plugin that adds /home
commands:
  home:
    description: Teleport back to your bed
''';

const String _configYml = '''
# 商店配置
material: DIAMOND_SWORD
motd: Welcome to the server, enjoy your stay!
''';

void main() {
  group('文件识别', () {
    test('plugin.yml 与消息类 YAML 命中，技术文件不命中', () {
      expect(isServerPluginMessageFile('plugin.yml'), isTrue);
      expect(isServerPluginMessageFile('messages.yml'), isTrue);
      expect(isServerPluginMessageFile('config.yml'), isTrue);
      expect(isServerPluginMessageFile('lang/en_US.yml'), isTrue);
      expect(isServerPluginMessageFile('messages/en_US.yml'), isTrue);
      expect(isServerPluginMessageFile('i18n/zh.yml'), isTrue);
      expect(isServerPluginMessageFile('notes.txt'), isFalse);
      expect(isServerPluginMessageFile('data/recipes.yml'), isFalse);
      expect(isServerPluginMessageFile('plugin.jar'), isFalse);
    });
  });

  group('plugin.yml 抽取', () {
    const pluginYml = '''
name: HomePlus
main: com.example.HomePlus
version: 1.4.2
api-version: 1.20
description: A tiny plugin that adds /home
author: someone
commands:
  home:
    description: Teleport back to your bed
    usage: /home [player]
    permission: homeplus.home
  sethome:
    description: Save your current position
    aliases:
      - sh
permissions:
  homeplus.home:
    description: Allows using the home command
    default: true
''';

    test('只抓描述/权限说明，不抓 name/main/version/别名/权限节点', () {
      final r = extractServerPluginTexts({'plugin.yml': pluginYml});
      final paths = r.texts.map((t) => t.path).toList();
      expect(paths, contains('description'));
      expect(paths, contains('commands.home.description'));
      expect(paths, contains('commands.sethome.description'));
      expect(paths, contains('permissions.homeplus.home.description'));
      // 技术键与命令语法一律不进
      expect(paths, isNot(contains('name')));
      expect(paths, isNot(contains('main')));
      expect(paths, isNot(contains('version')));
      expect(paths, isNot(contains('api-version')));
      expect(paths.any((p) => p.contains('aliases')), isFalse);
      expect(r.texts.any((t) => t.source == '/home [player]'), isFalse,
          reason: '命令用法是可执行语法，翻了会让插件提示错乱');
    });

    test('行号指向真实行，译文可回填', () {
      final r = extractServerPluginTexts({'plugin.yml': pluginYml});
      final home = r.texts.firstWhere((t) => t.path == 'commands.home.description');
      expect(home.line, 9);
      expect(home.source, 'Teleport back to your bed');
    });
  });

  group('config / messages 抽取', () {
    const config = '''
# 商店插件
enabled: true
interval: 30
material: DIAMOND_SWORD
world: world_nether
url: https://example.com/shop
prefix: "&8[&aShop&8] &7"
motd: Welcome to the server, enjoy your stay!
kick-message: 'You were kicked: {reason}'
''';

    test('自然语言进候选，技术值/纯颜色码不进', () {
      final r = extractServerPluginTexts({'config.yml': config});
      final values = r.texts.map((t) => t.source).toList();
      expect(values, contains('Welcome to the server, enjoy your stay!'));
      expect(values, contains('You were kicked: {reason}'));
      expect(values, isNot(contains('DIAMOND_SWORD')));
      expect(values, isNot(contains('world_nether')));
      expect(values.any((v) => v.contains('example.com')), isFalse);
      expect(values, isNot(contains('&8[&aShop&8] &7')));
      expect(values, isNot(contains('30')));
    });

    test('已有中文的值跳过，避免二次翻译', () {
      final r = extractServerPluginTexts({
        'messages.yml': 'welcome: 欢迎来到服务器\nbye: See you next time\n',
      });
      expect(r.texts.map((t) => t.source).toList(), ['See you next time']);
    });

    test('引号与转义解析成干净原文', () {
      const yml = '''
a: "Say \\"hi\\" now"
b: 'It''s fine'
''';
      final r = extractServerPluginTexts({'messages.yml': yml});
      expect(r.texts.map((t) => t.source), contains('Say "hi" now'));
      expect(r.texts.map((t) => t.source), contains("It's fine"));
    });
  });

  group('写回', () {
    const yml = '''
# 顶部注释必须留着
description: A tiny plugin    # 行内注释
commands:
  home:
    description: Teleport back to your bed
    usage: /home
''';

    test('保留缩进、行内注释与未触及的行', () {
      final files = {'plugin.yml': yml};
      final r = extractServerPluginTexts(files);
      for (final t in r.texts) {
        t.translation = t.path == 'description' ? '一个小插件' : '传送回你的床边';
      }
      final out = applyServerPluginTranslations(files, r.texts)['plugin.yml']!;
      expect(out, contains('# 顶部注释必须留着'));
      expect(out, contains('description: 一个小插件    # 行内注释'));
      expect(out, contains('    description: 传送回你的床边'));
      expect(out, contains('    usage: /home'));
      expect(out.split('\n').length, yml.split('\n').length);
    });

    test('译文含冒号时自动加引号，不会破坏 YAML', () {
      final files = {'messages.yml': 'hint: Use /home to return\n'};
      final r = extractServerPluginTexts(files);
      r.texts.single.translation = '提示：用 /home: 回家';
      final out = applyServerPluginTranslations(files, r.texts)['messages.yml']!;
      expect(out.trim(), 'hint: "提示：用 /home: 回家"');
    });

    test('原值是双引号时保持双引号并转义', () {
      final files = {'messages.yml': 'a: "Hello world"\n'};
      final r = extractServerPluginTexts(files);
      r.texts.single.translation = '他喊了"你好"';
      final out = applyServerPluginTranslations(files, r.texts)['messages.yml']!;
      expect(out.trim(), 'a: "他喊了\\"你好\\""');
    });

    test('占位符数量不一致的译文被丢弃并回调原因', () {
      final files = {'messages.yml': 'kick: You were kicked: {reason}\n'};
      final r = extractServerPluginTexts(files);
      r.texts.single.translation = '你被踢出服务器了';
      final skipped = <String>[];
      final out = applyServerPluginTranslations(files, r.texts, onSkip: skipped.add);
      expect(out['messages.yml'], files['messages.yml']);
      expect(skipped.single, contains('占位符不一致'));
    });

    test('译文没有中文时丢弃，留英文好过留乱码', () {
      final files = {'messages.yml': 'bye: See you next time\n'};
      final r = extractServerPluginTexts(files);
      r.texts.single.translation = 'See you later';
      final skipped = <String>[];
      final out = applyServerPluginTranslations(files, r.texts, onSkip: skipped.add);
      expect(out['messages.yml'], files['messages.yml']);
      expect(skipped.single, contains('不含中文'));
    });

    test('空译文不产生改动', () {
      final files = {'messages.yml': 'bye: See you next time\n'};
      final r = extractServerPluginTexts(files);
      final out = applyServerPluginTranslations(files, r.texts);
      expect(out['messages.yml'], files['messages.yml']);
    });
  });

  group('整体', () {
    test('多文件混合扫描：统计口径正确', () {
      final files = {
        'plugin.yml': 'name: X\ndescription: Adds homes\n',
        'config.yml': 'motd: Welcome friend\nmaterial: STONE\n',
        'readme.txt': 'Hello there, this is not yaml',
      };
      final r = extractServerPluginTexts(files);
      expect(r.files, ['config.yml', 'plugin.yml']);
      expect(r.totalTexts, 2);
      expect(r.pendingTexts, 2);
      r.texts.first.translation = '欢迎朋友';
      expect(r.pendingTexts, 1);
    });

    test('空内容与缺失文件不崩', () {
      final r = extractServerPluginTexts({'plugin.yml': '', 'messages.yml': ''});
      expect(r.texts, isEmpty);
      expect(applyServerPluginTranslations({'plugin.yml': ''}, []), {'plugin.yml': ''});
    });
  });

  group('jar 级', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('srv_plugin'));
    tearDown(() => deleteTempDirQuietly(tmp));

    test('扫描 jar：认出插件并抽到文案', () {
      final jar = buildFakePluginJar(tmp);
      final scan = scanServerPluginJar(jar.path);
      expect(scan.looksLikePlugin, isTrue);
      expect(scan.files.keys, containsAll(['plugin.yml', 'config.yml']));
      expect(scan.scan.texts.map((t) => t.source), containsAll([
        'A tiny plugin that adds /home',
        'Teleport back to your bed',
        'Welcome to the server, enjoy your stay!',
      ]));
      expect(scan.scan.texts.any((t) => t.source == 'DIAMOND_SWORD'), isFalse);
    });

    test('写回 jar：注释保留、二进制条目字节不变、生成 .disabled 备份', () {
      final jar = buildFakePluginJar(tmp);
      final scan = scanServerPluginJar(jar.path);
      for (final t in scan.scan.texts) {
        t.translation = t.source == 'A tiny plugin that adds /home'
            ? '一个小插件，提供 /home'
            : (t.source == 'Teleport back to your bed' ? '传送回你的床边' : '欢迎来到服务器，好好玩！');
      }
      final before = _entryBytes(jar.path, 'com/example/HomePlus.class');

      final res = applyServerPluginTextsToJar(jar.path, scan.scan.texts);
      expect(res.changed, isTrue);
      expect(res.filesWritten, 2);
      expect(res.textsWritten, 3);
      expect(res.backupPath, isNotNull);
      expect(File(res.backupPath!).existsSync(), isTrue, reason: '原版要留一份可还原');

      final after = scanServerPluginJar(jar.path);
      expect(after.files['config.yml'], contains('# 商店配置'));
      expect(after.files['config.yml'], contains('material: DIAMOND_SWORD'));
      expect(after.files['config.yml'], contains('motd: 欢迎来到服务器，好好玩！'));
      expect(after.files['plugin.yml'], contains('description: 一个小插件，提供 /home'));
      expect(after.files['plugin.yml'], contains('    description: 传送回你的床边'));
      expect(_entryBytes(jar.path, 'com/example/HomePlus.class'), before,
          reason: 'class 条目不能被重压或改动');
    });

    test('没有译文时不碰 jar，也不留备份', () {
      final jar = buildFakePluginJar(tmp);
      final size = jar.lengthSync();
      final moderate = scanServerPluginJar(jar.path).scan.texts;
      final res = applyServerPluginTextsToJar(jar.path, moderate);
      expect(res.changed, isFalse);
      expect(res.backupPath, isNull);
      expect(jar.lengthSync(), size);
      expect(File('${jar.path}.disabled').existsSync(), isFalse);
    });

    test('backupMode=none 时不留备份但仍写回', () {
      final jar = buildFakePluginJar(tmp);
      final texts = scanServerPluginJar(jar.path).scan.texts;
      texts.firstWhere((t) => t.path == 'description').translation = '一个小插件';
      final res = applyServerPluginTextsToJar(
        jar.path,
        texts,
        backupMode: JarBackupMode.none,
      );
      expect(res.changed, isTrue);
      expect(res.backupPath, isNull);
      expect(File('${jar.path}.disabled').existsSync(), isFalse);
    });

    test('压根不像插件（无 plugin.yml、无消息文件）时安全返回空', () {
      final out = Archive();
      final bytes = utf8.encode('not yaml');
      out.addFile(ArchiveFile('data/recipes.json', bytes.length, bytes));
      final f = File('${tmp.path}${Platform.pathSeparator}Random.jar');
      f.writeAsBytesSync(ZipEncoder().encode(out));

      final scan = scanServerPluginJar(f.path);
      expect(scan.looksLikePlugin, isFalse);
      expect(scan.scan.texts, isEmpty);
      expect(applyServerPluginTextsToJar(f.path, scan.scan.texts).changed, isFalse);
    });

    test('BungeeCord：bungee.yml 的 description 能被抽到并写回', () {
      final scan = extractServerPluginTexts({
        'bungee.yml': '''
name: LiteBans
main: litebans.Bungee
version: 2.0
description: A lightweight punishment system for proxies
''',
      });
      expect(scan.texts.length, 1);
      expect(scan.texts.single.path, 'description');
      scan.texts.single.translation = '轻量的代理处罚系统';
      final out = applyServerPluginTranslations(
        {
          'bungee.yml': '''
name: LiteBans
main: litebans.Bungee
version: 2.0
description: A lightweight punishment system for proxies
''',
        },
        scan.texts,
      );
      expect(out['bungee.yml'], contains('description: 轻量的代理处罚系统'));
      expect(out['bungee.yml'], contains('name: LiteBans'));
    });

    test('Velocity：velocity-plugin.json 只翻 description，id/version 不动', () {
      final json = const JsonEncoder.withIndent('  ').convert({
        'id': 'luckperms',
        'name': 'LuckPerms',
        'version': '5.4.0',
        'description': 'A permissions plugin for proxies',
        'authors': ['Luck'],
      });
      final scan = extractServerPluginTexts({'velocity-plugin.json': json});
      expect(scan.texts.length, 1);
      expect(scan.texts.single.json, isTrue);
      scan.texts.single.translation = '代理服务器的权限插件';

      final out = applyServerPluginTranslations(
        {'velocity-plugin.json': json},
        scan.texts,
      );
      final decoded =
          jsonDecode(out['velocity-plugin.json']!) as Map<String, dynamic>;
      expect(decoded['description'], '代理服务器的权限插件');
      expect(decoded['id'], 'luckperms');
      expect(decoded['version'], '5.4.0');
      expect(decoded['authors'], ['Luck']);
    });

    test('jar 里只有 velocity-plugin.json 也算插件', () {
      final out = Archive();
      final text = utf8.encode(const JsonEncoder.withIndent('  ').convert({
        'id': 'demo',
        'name': 'Demo',
        'version': '1.0',
        'description': 'A demo proxy plugin',
      }));
      out.addFile(ArchiveFile('velocity-plugin.json', text.length, text));
      final f = File('${tmp.path}${Platform.pathSeparator}DemoVelocity.jar');
      f.writeAsBytesSync(ZipEncoder().encode(out));

      final scan = scanServerPluginJar(f.path);
      expect(scan.looksLikePlugin, isTrue);
      expect(scan.scan.texts.single.source, 'A demo proxy plugin');
    });
  });
}

List<int> _entryBytes(String jarPath, String entryName) {
  final archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
  final f = archive.files.firstWhere((e) => e.name == entryName);
  return List<int>.from(f.content as List<int>);
}
