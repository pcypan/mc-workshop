/// BetterQuesting 任务书（DefaultQuests.json）文本抽取 / 回写回归。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/bq_quests.dart';

import 'support/temp_cleanup.dart';

const String _sample = '''
{
  "questDatabase:9": {
    "0:10": {
      "properties:10": {
        "betterquesting:10": {
          "name:8": "Getting Started",
          "desc:8": "Craft a wooden pickaxe.\\n§7Then dig down.",
          "icon:10": { "id:8": "minecraft:wooden_pickaxe" }
        }
      },
      "tasks:9": {
        "0:10": {
          "properties:10": {
            "betterquesting:10": { "name:8": "Wooden Pickaxe" }
          }
        }
      }
    },
    "1:10": {
      "properties:10": {
        "betterquesting:10": {
          "name:8": "已经汉化的任务",
          "desc:8": "This one is already translated? no, only name is"
        }
      }
    }
  },
  "format:8": "1.0",
  "build:8": "1.12.2"
}
''';

void main() {
  group('抽取', () {
    test('抓到任务名、描述与子任务名，路径正确', () {
      final texts = extractBqQuestTextsFromString(_sample);
      final sources = texts.map((t) => t.source).toList();
      expect(sources, contains('Getting Started'));
      expect(sources, contains('Craft a wooden pickaxe.\n§7Then dig down.'));
      expect(sources, contains('Wooden Pickaxe'));

      final desc = texts.firstWhere((t) => t.key == 'desc:8' && t.source.startsWith('Craft'));
      expect(desc.path, ['questDatabase:9', '0:10', 'properties:10', 'betterquesting:10']);
      expect(desc.displayPath, contains('desc:8'));
    });

    test('已含中文的 name 不重复提取，desc 仍会提', () {
      final texts = extractBqQuestTextsFromString(_sample);
      expect(texts.any((t) => t.source == '已经汉化的任务'), isFalse);
      expect(
        texts.any((t) => t.source == 'This one is already translated? no, only name is'),
        isTrue,
      );
    });

    test('技术值不进来：资源 id、格式号、纯符号', () {
      final texts = extractBqQuestTextsFromString(_sample);
      final sources = texts.map((t) => t.source).toList();
      expect(sources, isNot(contains('minecraft:wooden_pickaxe')));
      expect(sources, isNot(contains('1.0')));
      expect(sources, isNot(contains('1.12.2')));
    });

    test('非文案键（icon/tasks 里的数字等）不提取', () {
      final texts = extractBqQuestTextsFromString(_sample);
      expect(texts.every((t) => t.key.endsWith(':8') || t.key.contains(':')), isTrue);
      expect(texts.length, 4);
    });
  });

  group('回写', () {
    test('只改目标值，其余结构与顺序保持不变', () {
      final texts = extractBqQuestTextsFromString(_sample);
      for (final t in texts) {
        if (t.source == 'Getting Started') t.translation = '入门';
      }
      final out = applyBqQuestTextsToString(_sample, texts);
      final map = jsonDecode(out) as Map<String, dynamic>;
      final q = (map['questDatabase:9'] as Map)['0:10'] as Map;
      final props = (q['properties:10'] as Map)['betterquesting:10'] as Map;
      expect(props['name:8'], '入门');
      expect(props['desc:8'], 'Craft a wooden pickaxe.\n§7Then dig down.');
      expect((props['icon:10'] as Map)['id:8'], 'minecraft:wooden_pickaxe');
      expect(map['format:8'], '1.0');
      // 缩进 2 空格，便于 review
      expect(out.contains('\n  "questDatabase:9"'), isTrue);
    });

    test('原对象不被修改（apply 返回新树）', () {
      final original = jsonDecode(_sample) as Map<String, dynamic>;
      final texts = extractBqQuestTexts(original);
      texts.firstWhere((t) => t.source == 'Getting Started').translation = '入门';
      final updated = applyBqQuestTexts(original, texts);
      expect(
        ((original['questDatabase:9'] as Map)['0:10'] as Map)['properties:10'],
        isA<Map>(),
      );
      final before = ((((original['questDatabase:9'] as Map)['0:10'] as Map)['properties:10']
          as Map)['betterquesting:10'] as Map)['name:8'];
      expect(before, 'Getting Started');
      final after = ((((updated['questDatabase:9'] as Map)['0:10'] as Map)['properties:10']
          as Map)['betterquesting:10'] as Map)['name:8'];
      expect(after, '入门');
    });

    test('占位符不一致的译文被丢弃并给出原因', () {
      final texts = extractBqQuestTextsFromString(
        '{"q:9":{"properties:10":{"betterquesting:10":{"desc:8":"Kill %s mobs"}}}}',
      );
      texts.single.translation = '击杀生物';
      final skipped = <String>[];
      final out = applyBqQuestTextsToString(
        '{"q:9":{"properties:10":{"betterquesting:10":{"desc:8":"Kill %s mobs"}}}}',
        texts,
        onSkip: skipped.add,
      );
      expect(out, contains('Kill %s mobs'));
      expect(skipped.single, contains('占位符不一致'));
    });

    test('译文不含中文时丢弃；空译文不产生改动', () {
      final texts = extractBqQuestTextsFromString(
        '{"q:9":{"properties:10":{"betterquesting:10":{"name:8":"Welcome"}}}}',
      );
      final skipped = <String>[];
      texts.single.translation = 'Hello';
      final out = applyBqQuestTextsToString(
        '{"q:9":{"properties:10":{"betterquesting:10":{"name:8":"Welcome"}}}}',
        texts,
        onSkip: skipped.add,
      );
      expect(out, contains('Welcome'));
      expect(skipped.single, contains('不含中文'));

      texts.single.translation = '';
      final same = applyBqQuestTextsToString(
        '{"q:9":{"properties:10":{"betterquesting:10":{"name:8":"Welcome"}}}}',
        texts,
      );
      expect(same, contains('Welcome'));
    });

    test('数组形态的文本（列表里的字符串）不会崩', () {
      const src = '{"a:9":[{"name:8":"First"},{"name:8":"Second"}]}';
      final texts = extractBqQuestTextsFromString(src);
      expect(texts.length, 2);
      for (final t in texts) {
        t.translation = t.source == 'First' ? '第一' : '第二';
      }
      final out = applyBqQuestTextsToString(src, texts);
      expect(out, contains('第一'));
      expect(out, contains('第二'));
    });

    test('非 JSON 对象（顶层是数组/标量）安全返回原文', () {
      expect(applyBqQuestTextsToString('[1,2,3]', const []), '[1,2,3]');
      expect(extractBqQuestTextsFromString('[1,2,3]'), isEmpty);
    });
  });

  group('文件级', () {
    test('扫描 → 写回 → 备份 → 还原', () {
      final dir = Directory.systemTemp.createTempSync('bq_file_');
      addTearDown(() => deleteTempDirQuietly(dir));
      final file = File('${dir.path}${Platform.pathSeparator}DefaultQuests.json')
        ..writeAsStringSync(_sample);

      final scan = scanBqQuestsFile(file.path);
      expect(scan.texts.length, 4);
      expect(scan.looksLikeQuests, isTrue);
      expect(scan.pendingTexts, 4);

      final t = scan.texts.firstWhere((x) => x.source == 'Getting Started');
      t.translation = '入门';
      final res = applyBqQuestTextsToFile(file.path, [t]);
      expect(res.changed, isTrue);
      expect(res.textsWritten, 1);
      expect(res.backupPath, endsWith('DefaultQuests.json.bak'));
      expect(file.readAsStringSync(), contains('入门'));

      // 二次写回不覆盖第一份备份
      final bakBefore = File('${file.path}.bak').readAsStringSync();
      applyBqQuestTextsToFile(file.path, [t]);
      expect(File('${file.path}.bak').readAsStringSync(), bakBefore);

      final (ok, msg) = restoreBqQuestsBackup(file.path);
      expect(ok, isTrue, reason: msg);
      expect(file.readAsStringSync(), contains('Getting Started'));
      expect(file.readAsStringSync(), isNot(contains('入门')));
    });

    test('无备份时还原给出失败原因', () {
      final dir = Directory.systemTemp.createTempSync('bq_restore_');
      addTearDown(() => deleteTempDirQuietly(dir));
      final file = File('${dir.path}${Platform.pathSeparator}q.json')
        ..writeAsStringSync('{}');
      final (ok, msg) = restoreBqQuestsBackup(file.path);
      expect(ok, isFalse);
      expect(msg, contains('.bak'));
    });

    test('非法 JSON 抛 FormatException，交给 UI 提示', () {
      final dir = Directory.systemTemp.createTempSync('bq_bad_');
      addTearDown(() => deleteTempDirQuietly(dir));
      final file = File('${dir.path}${Platform.pathSeparator}DefaultQuests.json')
        ..writeAsStringSync('{ not json');
      expect(() => scanBqQuestsFile(file.path), throwsFormatException);
    });
  });
}
