// PCL 风格中文模糊搜索回归测试：相似度公式、完全匹配优先、误命中防护、集成。
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/pcl_fuzzy_search.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';
import 'package:mc_localizer_flutter/launcher/center_zh_names.dart';
import 'package:test/test.dart';

PclSearchEntry<ModNameRecord> _entry(
  String key,
  String chinese,
  String english,
  String slug,
) =>
    PclSearchEntry<ModNameRecord>(
      ModNameRecord(chinese: chinese, english: english, slug: slug),
      [('$chinese $slug $english', 1.0)],
    );

void main() {
  group('searchSimilarity（PCL 公式）', () {
    test('完全相同最高，无公共子串为 0', () {
      final same = searchSimilarity('jei物品管理器', 'jei物品管理器');
      final partial = searchSimilarity('jei物品管理器', '物品管理器');
      final none = searchSimilarity('jei物品管理器', 'xyz不相关');
      expect(same, greaterThan(partial));
      expect(partial, greaterThan(0));
      expect(none, 0);
    });

    test('大小写与空格不敏感', () {
      expect(
        searchSimilarity('Just Enough Items', 'just enoughitems'),
        searchSimilarity('justenoughitems', 'justenoughitems'),
      );
    });

    test('重复匹配段不重复计分（匹配过的字符被挖空）', () {
      // query 里 "ab" 出现两次，源只有一个 "ab"，第二次匹配应得 0 分。
      final once = searchSimilarity('ab', 'ab');
      final twice = searchSimilarity('ab', 'abab');
      expect(twice, lessThan(once * 2));
    });
  });

  group('pclSearch（完全匹配优先 + 相似度排序）', () {
    test('完全匹配项排在更相似的模糊项前面', () {
      final entries = [
        _entry('partial', '物品管理器高级版', 'Advanced Items', 'adv-items'),
        _entry('exact', '物品管理器', 'Just Enough Items', 'jei'),
      ];
      final results = pclSearch(entries, '物品管理器');
      expect(results.first.item.slug, 'jei');
      expect(results.first.absoluteRight, isTrue);
    });

    test('模糊结果受最低相似度与最大条数限制', () {
      // 查询「钠镁之光」不完整包含于任何条目，全部走模糊分支。
      final entries = [
        _entry('a', '钠之光', 'Sodium', 'sodium'),
        _entry('b', '镁之光', 'Magnesium', 'magnesium'),
        _entry('c', '钾之光', 'Potassium', 'potassium'),
        _entry('d', '钙之光', 'Calcium', 'calcium'),
      ];
      final results = pclSearch(entries, '钠镁之光', maxBlurCount: 2);
      expect(results.length, 2);
      expect(results.every((r) => !r.absoluteRight), isTrue);
      // 相似度降序：逐对比较。
      for (var i = 1; i < results.length; i++) {
        expect(results[i - 1].similarity,
            greaterThanOrEqualTo(results[i].similarity));
      }
    });

    test('空查询返回空结果', () {
      expect(pclSearch([_entry('a', '钠', 'Sodium', 'sodium')], '  '), isEmpty);
    });
  });

  group('pclBuildEnglishKeyword（多结果拼词）', () {
    test('拼 slug 与英文名，去停用词与版本号', () {
      final results = pclSearch(
        [
          _entry('jei', '物品管理器', 'Just Enough Items 1.20.1', 'jei'),
        ],
        '物品管理器',
      );
      final kw = pclBuildEnglishKeyword(results);
      expect(kw, contains('jei'));
      expect(kw, contains('just'));
      expect(kw, isNot(contains('1.20.1')));
    });

    test('最多拼 3 条模糊结果（完全匹配不受此限）', () {
      // PCL 原版：只有非绝对匹配项才受「最多拼 3 条」限制，
      // 全部是完全匹配时会拼满 5 条。这里构造 4 条模糊项验证上限。
      final entries = [
        _entry('a', '钠之光', 'Sodium Light', 'sodium-light'),
        _entry('b', '镁之光', 'Magnesium Light', 'magnesium-light'),
        _entry('c', '钾之光', 'Potassium Light', 'potassium-light'),
        _entry('d', '钙之光', 'Calcium Light', 'calcium-light'),
      ];
      final results = pclSearch(entries, '钠镁之光', maxBlurCount: 5);
      expect(results.every((r) => !r.absoluteRight), isTrue);
      // PCL 的 cutoff = min(maxBlurResults, count-1)，只拼索引 < cutoff 的项。
      final kw2 = pclBuildEnglishKeyword(results, maxBlurResults: 2);
      final kw3 = pclBuildEnglishKeyword(results, maxBlurResults: 3);
      final projects = ['sodium', 'magnesium', 'potassium', 'calcium'];
      int distinct(String kw) =>
          projects.where((p) => kw.contains(p)).length;
      expect(distinct(kw2), 2);
      expect(distinct(kw3), 3);
      expect(distinct(kw2), lessThan(distinct(kw3)));
    });
  });

  group('resolveChineseFuzzy / resolveChineseQuery 集成', () {
    late Directory tmp;
    late String staticPath;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('pcl_fuzzy_test');
      staticPath = '${tmp.path}${Platform.pathSeparator}resource_names.json';
    });

    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('模糊命中本地译名库，零请求返回英文词', () async {
      final store = ZhNameStore(staticPath);
      // 精确反查查不到的写法（多一个后缀字），但模糊相似度够高。
      final resolved = await resolveChineseQuery('JEI物品管理器pro',
          store: store);
      expect(resolved.fromLocal, isTrue);
      expect(resolved.english.toLowerCase(), contains('jei'));
    });

    test('完全不相关中文不误命中，走联网（此处返回空）', () async {
      final store = ZhNameStore(staticPath);
      final resolved = await resolveChineseQuery('zzz不存在的模组qqq',
          store: store);
      expect(resolved.fromLocal, isFalse);
      expect(resolved.english, isEmpty);
    });

    test('繁体输入归一化后模糊命中', () {
      final store = ZhNameStore(staticPath);
      final kw = resolveChineseFuzzy('工業時代', [store]);
      expect(kw.toLowerCase(), contains('industrial'));
    });

    test('空 store 返回空串', () {
      expect(resolveChineseFuzzy('任意词', [null]), isEmpty);
    });

    test('搜索项缓存复用，写入后失效并命中新记录', () {
      final store = ZhNameStore(staticPath, seedBuiltin: false);
      expect(store.searchEntries, isEmpty);
      // 首次构建后再次读取应是同一份缓存对象。
      final first = store.searchEntries;
      expect(identical(first, store.searchEntries), isTrue);
      expect(resolveChineseFuzzy('虚构模组xyz', [store]), isEmpty);

      // 写入新记录后缓存必须失效，重新构建才能命中。
      store.putRecord(
        'fake-xyz.jar',
        ModNameRecord(
          chinese: '虚构模组xyz',
          english: 'Fake Xyz',
          slug: 'fake-xyz',
          source: kModNameSourceUser,
        ),
      );
      expect(identical(first, store.searchEntries), isFalse);
      expect(resolveChineseFuzzy('虚构模组xyz', [store]).toLowerCase(),
          contains('fake'));
    });
  });
}
