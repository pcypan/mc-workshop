/// MC百科检索解析单测：用真实页面 HTML 片段验证解析正确性。
library;

import 'dart:io';

import 'package:mc_localizer_flutter/core/data_source.dart';
import 'package:mc_localizer_flutter/launcher/center_zh_names.dart';
import 'package:mc_localizer_flutter/launcher/mcmod_center.dart';
import 'package:test/test.dart';

void main() {
  group('HTML 实体与标记清理', () {
    test('常见实体解码与标记去除', () {
      expect(decodeHtmlEntities('A&amp;B&nbsp;C&#39;D'), 'A&B C\'D');
      final cleaned = stripMarkup(
        '[h1=概述]<em>JEI</em> 是一个用于查看&nbsp;物品 [mark:title_menu]的模组',
      );
      expect(cleaned, contains('JEI'));
      expect(cleaned, contains('物品'));
      expect(cleaned, isNot(contains('<')));
      expect(cleaned, isNot(contains('[h1=')));
      expect(cleaned, isNot(contains('[mark:')));
    });
  });

  group('搜索页解析（真实 HTML fixture）', () {
    late String html;
    setUpAll(() {
      html = File('test/fixtures/mcmod_search.html').readAsStringSync();
    });

    test('解析出多个结果，含 JEI，类型识别为 Mod', () {
      final hits = parseMcmodSearchHtml(html);
      expect(hits.length, greaterThan(5));
      final jei = hits.firstWhere((h) => h.title.contains('JEI物品管理器'));
      expect(jei.type, McmodType.mod);
      expect(jei.id, '459');
      expect(jei.url, 'https://www.mcmod.cn/class/459.html');
      expect(jei.pageUrl, 'https://www.mcmod.cn/class/459.html');
      expect(jei.downloadUrl, 'https://www.mcmod.cn/download/459.html');
      expect(jei.description, contains('物品'));
      expect(jei.description, isNot(contains('[h1=')));
      expect(jei.description, isNot(contains('<')));
    });

    test('标题里没有残留 <em> 高亮标签', () {
      final hits = parseMcmodSearchHtml(html);
      for (final h in hits) {
        expect(h.title, isNot(contains('<')));
        expect(h.title, isNot(contains('em>')));
      }
    });

    test('结果都带详情 URL 与非空标题', () {
      final hits = parseMcmodSearchHtml(html);
      for (final h in hits) {
        expect(h.id, isNotEmpty);
        expect(h.title, isNotEmpty);
        expect(h.url, matches(r'mcmod\.cn/(class|modpack)/\d+\.html'));
      }
    });

    test('空 HTML 返回空列表', () {
      expect(parseMcmodSearchHtml(''), isEmpty);
    });
  });

  group('下载结果中文名对照', () {
    late String html;
    setUpAll(() {
      html = File('test/fixtures/mcmod_search.html').readAsStringSync();
    });

    test('从 JEI 搜索结果里挑出中文名', () {
      expect(pickZhNameFromHtml(html, 'JEI'), contains('JEI物品管理器'));
    });

    test('无中文标题或无命中时不显示对照', () {
      expect(pickZhNameFromHtml('<html></html>', 'JEI'), isNull);
      expect(pickZhNameFromHtml(html, ''), isNull);
    });

    test('中文标题提取英文资源名（支持中文检索）', () {
      expect(extractEnglishName('[JEI] JEI物品管理器')?.$1, 'JEI');
      expect(extractEnglishName('[Jade] 翡翠渲染')?.$1, 'Jade');
      expect(extractEnglishName('Just Enough Items 物品管理器')?.$1,
          'Just'); // 无方括号时取首个英文 token
      expect(extractEnglishName('物品管理器'), isNull);
    });

    test('英文提取：缩写≥3直接用作关键词，短缩写退回完整英文名', () {
      // 缩写≥3 通常就是 slug，命中率最高。
      expect(extractEnglishName('[JEI] 物品管理器 (Just Enough Items)')?.$1,
          'JEI');
      expect(extractEnglishName('[AoA3] 虚无世界3 (Advent of Ascension 3)')?.$1,
          'AoA3');
      expect(extractEnglishName('[TC4] 神秘时代4 (Thaumcraft 4)')?.$1, 'TC4');
      // 缩写≤2（TF/IE）搜出来全是无关结果，退回圆括号完整英文名。
      expect(extractEnglishName('[TF] 暮色森林 (The Twilight Forest)')?.$1,
          'The Twilight Forest');
      expect(extractEnglishName('[IE] 沉浸工程 (Immersive Engineering)')?.$1,
          'Immersive Engineering');
    });

    test('中文检索词判定', () {
      expect(needsChineseResolution('物品管理器'), isTrue);
      expect(needsChineseResolution('[JEI] 物品管理器'), isTrue);
      expect(needsChineseResolution('jei'), isFalse);
    });

    test('整合包中文检索：从 MC百科 Mod 候选里投票出英文关键词', () {
      // 回归：MC百科搜索整合包时只返回 /class/ 条目，之前按 kind=modpack
      // 过滤后候选为空，导致「中文检索解析失败」。现统一从 Mod 候选解析。
      final keyword = pickEnglishKeyword([
        '[AoA3] 虚无世界3 (Advent of Ascension 3)',
        '[AoA2] 虚无世界2 (Nevermine 2: Advent of Ascension)',
        '[AoA3] 虚无世界3 整合包',
      ]);
      expect(keyword.toLowerCase(), 'aoa3');
    });

    test('中文检索解析稳定：结果顺序抖动不影响选词', () {
      const titles = [
        '[TF] 暮色森林 (The Twilight Forest)',
        '暮色风味乐事 (Twilight Delight)',
        '暮色月光 (Slashblade-TwilightTsuki)',
      ];
      final a = pickEnglishKeyword(titles);
      final b = pickEnglishKeyword(titles.reversed);
      // 同一批候选项，顺序颠倒后仍选出同一关键词。
      expect(a, b);
    });

    test('暮色森林选完整英文名而非 TF 缩写（避免海外搜出无关结果）', () {
      expect(
        pickEnglishKeyword(['[TF] 暮色森林 (The Twilight Forest)']),
        'The Twilight Forest',
      );
    });

    test('无英文候选时返回空串，调用方退回原词', () {
      expect(pickEnglishKeyword(['物品管理器', '翡翠渲染']), isEmpty);
      expect(pickEnglishKeyword(const []), isEmpty);
    });

    test('查询词相关性：JEI 不会被 JECh/JER 等附属缩写抢走', () {
      // 回归：三者都是 3 分，旧版按词典序选了 jech，海外搜出一堆无关结果。
      final keyword = pickEnglishKeyword([
        '[JEI] JEI物品管理器 (Just Enough Items)',
        '[JECh] 通用拼音搜索 (Just Enough Characters)',
        '[JER] Just Enough Resources',
        'JEI扩展 (JEI Integration)',
      ], query: 'JEI');
      expect(keyword.toLowerCase(), 'jei');
    });

    test('查询词相关性：机械动力选 Create 而非附属 CBC', () {
      // 回归：CBC 缩写（Create Big Cannons）在多条附属命中里累加，
      // 旧版压过本体 Create，导致搜出一堆大炮模组。
      final keyword = pickEnglishKeyword([
        '机械动力 (Create)',
        '[CBC] 机械动力：大炮 (Create Big Cannons)',
        '[CC&A] 机械动力：创想附加 (Create Crafts & Additions)',
        '机械动力：物品附加 (Create Stuff & Additions)',
      ], query: '机械动力');
      expect(keyword.toLowerCase(), 'create');
    });

    test('传入查询词不改变既有稳定性（无查询词时行为一致）', () {
      const titles = [
        '[TF] 暮色森林 (The Twilight Forest)',
        '暮色风味乐事 (Twilight Delight)',
      ];
      expect(pickEnglishKeyword(titles, query: '暮色森林'),
          pickEnglishKeyword(titles));
      expect(pickEnglishKeyword(titles, query: '暮色森林'),
          'The Twilight Forest');
    });
  });

  group('MC百科限流页识别', () {
    test('识别 HTTP 200 的限流提示页', () {
      expect(isMcmodRateLimited('<p class="warning">搜索太频繁，请稍后再试。</p>'),
          isTrue);
      expect(isMcmodRateLimited('<div>操作过于频繁</div>'), isTrue);
      expect(isMcmodRateLimited(''), isFalse);
      expect(
        isMcmodRateLimited(File('test/fixtures/mcmod_search.html')
            .readAsStringSync()),
        isFalse,
      );
    });

    test('限流异常给出可操作的 UI 提示', () {
      const e = DataSourceParseException(
        SourceId.mcmod,
        '搜索太频繁',
        messageOverride: '请稍后再搜或切换来源',
      );
      expect(e.uiMessage, contains('稍后再搜'));
      expect(e.toString(), contains('MC百科'));
    });

    test('MC百科跳转地址带编码关键词', () {
      final url = mcmodSearchUrl('JEI 物品');
      expect(url, contains('search.mcmod.cn/s?key=JEI'));
      expect(url, contains('%E7%89%A9%E5%93%81'));
    });
  });

  group('下载页版本表解析（真实 HTML fixture）', () {
    late String html;
    setUpAll(() {
      html = File('test/fixtures/mcmod_download.html').readAsStringSync();
    });

    test('解析出版本记录，含加载器/校验值', () {
      final files = parseMcmodDownloadHtml(html);
      expect(files.length, greaterThan(5));
      final first = files.first;
      expect(first.fileId, isNotEmpty);
      expect(first.name, endsWith('.jar'));
      expect(first.version, isNotEmpty);
      expect(first.md5, matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(first.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(first.downloadUrl, contains('/download/'));
    });

    test('至少有一条 NeoForge 或 Forge 加载器记录', () {
      final files = parseMcmodDownloadHtml(html);
      expect(
        files.any((f) => f.loader.toLowerCase().contains('forge')),
        isTrue,
      );
    });

    test('转成 CenterFile 时 sha1 留空（MC百科不提供 SHA1）', () {
      final files = parseMcmodDownloadHtml(html);
      for (final f in files) {
        final cf = mcmodFileToCenterFile(f);
        expect(cf.sha1, isNull);
        expect(cf.name, f.name);
        expect(cf.url, f.downloadUrl);
      }
    });
  });
}
