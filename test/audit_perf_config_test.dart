// 本轮审计修复的等价性与配置测试：TM 索引、词库计数、目标语言、zip 路径、
// 更新校验文案、游戏扫描定点探测。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart';
import 'package:mc_localizer_flutter/core/target_language.dart';
import 'package:mc_localizer_flutter/core/translation_memory.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart';
import 'package:mc_localizer_flutter/core/zip_path_guard.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';

void main() {
  group('翻译记忆索引等价性', () {
    test('索引版 findSimilar 与全表暴力计算逐题一致', () {
      final raw = <String, String>{
        'Open the menu': '打开菜单',
        'Open the menu.': '打开菜单',
        'Open  the menu': '打开菜单',
        'Close the menu': '关闭菜单',
        'You got %d items': '你获得了 %d 个物品',
        'You lost %d items': '你失去了 %d 个物品',
        'Stone': '石头',
        'Stones': '石头（复）',
        'aaa': '三a',
        'aa': '双a',
      };
      final mem = TranslationMemory()..rememberAll(raw);
      final queries = [
        'Open the menu',
        'open the menu!',
        'Open the men u',
        'You got %d items',
        'You got %s items',
        'Close the menu',
        'Stone',
        'Stones',
        'aaa',
        'aa',
        '完全不相干的一段文本',
      ];

      TmMatch? brute(String q, {String? exclude}) {
        TmMatch? best;
        for (final e in raw.entries) {
          if (exclude != null && e.key == exclude) continue;
          final score = tmSimilarity(q, e.key);
          if (score < kTmDefaultThreshold) continue;
          if (best == null || score > best.score) {
            best = TmMatch(source: e.key, translation: e.value, score: score);
          }
        }
        return best;
      }

      for (final q in queries) {
        final fast = mem.findSimilar(q);
        final slow = brute(q);
        expect(fast?.source, slow?.source, reason: '查询：$q');
        expect(fast?.score, slow?.score, reason: '查询：$q');
      }
      // 新增/删除后索引必须失效，且与暴力计算逐题一致。
      raw['Open the menu!'] = '打开菜单（新）';
      mem.remember('Open the menu!', '打开菜单（新）');
      expect(
        mem.findSimilar('open the menu!')?.source,
        brute('open the menu!')?.source,
      );
      raw.remove('Open the menu!');
      mem.remove('Open the menu!');
      expect(
        mem.findSimilar('open the menu!')?.source,
        brute('open the menu!')?.source,
      );
    });
  });

  group('词库计数常量', () {
    test('编译期条数与实际合并结果一致', () {
      expect(kBuiltinEffectiveGlossaryCount, getEffectiveGlossary(const {}).length);
      // 计数路径不应依赖合并 Map 的内容变化而漂移。
      expect(effectiveGlossaryCount(const {}), kBuiltinEffectiveGlossaryCount);
    });
  });

  group('目标语言', () {
    test('默认简中保持老配置行为，映射覆盖四个引擎', () {
      expect(normalizeTargetLanguage(''), kDefaultTargetLanguage);
      expect(normalizeTargetLanguage('Français'), kDefaultTargetLanguage);
      expect(baiduTargetCode('繁體中文'), 'cht');
      expect(deeplTargetCode('日本語'), 'JA');
      expect(edgeTargetCode('English'), 'en');
      expect(googleTargetCode('简体中文'), 'zh-CN');
      expect(myMemoryTargetCode('繁體中文'), 'zh-TW');
    });

    test('OpenAI 配置往返保留目标语言，简中提示词逐字不变', () {
      final cfg = OpenAiConfig(targetLanguage: '日本語');
      final restored = OpenAiConfig.fromJson(cfg.toJson());
      expect(restored.targetLanguage, '日本語');
      expect(
        localizeSystemPrompt(defaultSystemPrompt, '简体中文'),
        defaultSystemPrompt,
      );
      expect(
        localizeSystemPrompt(defaultSystemPrompt, '日本語'),
        contains('翻译成日本語'),
      );
    });
  });

  group('zip 路径校验', () {
    test('统一原语拒绝穿越、绝对路径与子目录', () {
      final allowed = {'config.json'};
      expect(safeZipEntryName('config/config.json',
          prefix: 'config/', allowedNames: allowed), 'config.json');
      expect(safeZipEntryName(r'config\..\evil.json',
          prefix: 'config/', allowedNames: allowed), isNull);
      expect(safeZipEntryName('config/sub/config.json',
          prefix: 'config/', allowedNames: allowed), isNull);
      expect(safeZipEntryName('/config/config.json',
          prefix: 'config/', allowedNames: allowed), isNull);
      expect(isSafeRelativeZipPath(r'overrides\..\x.jar'), isFalse);
      expect(isSafeRelativeZipPath('overrides/mods/a.jar'), isTrue);
    });
  });

  group('更新校验文案', () {
    test('失败时给出官方哈希与重新下载入口', () {
      final mismatch = formatSha256CheckMessage(
        Sha256CheckResult.mismatch,
        fileName: 'setup.exe',
        officialSha256: 'abc123',
        downloadUrl: 'https://example.com/dl',
      );
      expect(mismatch, contains('不要安装'));
      expect(mismatch, contains('abc123'));
      expect(mismatch, contains('打开下载页'));
      // 声明哈希与 Release 资产同源（CI 产出的真值），不符就是真不符，
      // 不能再出现「GitHub 包哈希不一致属正常」这类放行文案。
      expect(mismatch, isNot(contains('属正常现象')));
      expect(mismatch, isNot(contains('放心安装')));
      expect(mismatch, isNot(contains('夸克网盘')));
      final noBaseline = formatSha256CheckMessage(
        Sha256CheckResult.noBaseline,
        fileName: 'setup.exe',
        officialSha256: '',
        downloadUrl: '',
      );
      expect(noBaseline, contains('无法验证'));
    });
  });

  group('游戏扫描定点探测', () {
    test('只有 launcher_profiles.json 的目录也被识别为游戏根', () {
      final tmp = Directory.systemTemp.createTempSync('game_scan_probe');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final root = Directory('${tmp.path}${Platform.pathSeparator}MyGame')
        ..createSync(recursive: true);
      File('${root.path}${Platform.pathSeparator}launcher_profiles.json')
        .writeAsStringSync('{}');

      final found = findGameRoots(tmp.path,
          maxDepth: 2, skipDirNames: const {});

      expect(found, contains(root.path));
    });
  });
}
