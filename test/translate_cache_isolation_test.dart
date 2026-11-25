import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory('build/cache_isolation_test_${DateTime.now().microsecondsSinceEpoch}')
      ..createSync(recursive: true);
  });
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  AppConfig cfg() => AppConfig(dataDir: dir.path);

  group('翻译缓存配置隔离', () {
    test('切换目标语言/模型/后端会换缓存文件，旧译文不再命中', () {
      final c1 = cfg();
      final pathZh = c1.cachePath;
      expect(pathZh, contains('translate_cache_'));

      c1.engine.targetLanguage = '日本語';
      final pathJp = c1.cachePath;
      expect(pathJp, isNot(pathZh), reason: '换目标语言必须换缓存文件');

      c1.engine.model = 'gpt-4o';
      expect(c1.cachePath, isNot(pathJp), reason: '换模型必须换缓存文件');

      c1.backend = BackendKind.deepl;
      final pathDeel = c1.cachePath;
      expect(pathDeel, isNot(pathZh));

      // 同一配置反复取值应稳定（指纹是纯函数）
      expect(c1.cachePath, pathDeel);
    });

    test('改 API Key 不影响缓存分区（不该让已译文重翻）', () {
      final c = cfg();
      final before = c.cachePath;
      c.engine.apiKey = 'sk-new-key';
      expect(c.cachePath, before);
    });

    test('清除缓存删除当前分区文件且不影响其它分区', () {
      final c = cfg();
      final cache = TranslateCache(c.cachePath);
      cache.put('Iron Ingot', '铁锭');
      cache.save();
      expect(File(c.cachePath).existsSync(), isTrue);

      final otherPath = c.cachePath;
      c.engine.targetLanguage = 'English';
      final enPath = c.cachePath;
      final enCache = TranslateCache(enPath);
      enCache.put('Iron Ingot', 'Iron Ingot');
      enCache.save();

      c.engine.targetLanguage = '简体中文';
      expect(c.cachePath, otherPath);
      expect(c.clearTranslationCache(), isTrue);
      expect(File(otherPath).existsSync(), isFalse);
      expect(File(enPath).existsSync(), isTrue);
    });

    test('缓存条目有上限，超出按 FIFO 裁剪', () {
      final cache = TranslateCache('${dir.path}/bounded_cache.json');
      for (var i = 0; i < TranslateCache.maxEntries + 100; i++) {
        cache.put('src-$i', '译-$i');
      }
      cache.save(); // 落盘时裁剪（写盘是容量控制点）
      expect(cache.length, TranslateCache.maxEntries);
      expect(cache.get('src-0'), isNull, reason: '最旧的应被裁剪');
      expect(cache.get('src-${TranslateCache.maxEntries + 99}'), '译-${TranslateCache.maxEntries + 99}');
    });

    test('缓存写盘使用原子替换，无 .tmp 残留', () {
      final cache = TranslateCache('${dir.path}/atomic_cache.json');
      cache.put('a', '甲');
      cache.save();
      expect(File('${dir.path}/atomic_cache.json').existsSync(), isTrue);
      expect(File('${dir.path}/atomic_cache.json.tmp').existsSync(), isFalse);
    });
  });
}
