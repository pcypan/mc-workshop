// 按 MC 版本自动解析 Forge/NeoForge 加载器版本的纯函数单测。
import 'package:mc_localizer_flutter/launcher/loader_version_resolver.dart';
import 'package:test/test.dart';

void main() {
  group('neoForgeVersionPrefix', () {
    test('1.21.1 → 21.1.', () {
      expect(neoForgeVersionPrefix('1.21.1'), '21.1.');
    });

    test('1.20.6 / 1.21.4 → 20.6. / 21.4.', () {
      expect(neoForgeVersionPrefix('1.20.6'), '20.6.');
      expect(neoForgeVersionPrefix('1.21.4'), '21.4.');
    });

    test('只有两段时取次段', () {
      expect(neoForgeVersionPrefix('1.21'), '21.');
    });

    test('非法版本返回 null', () {
      expect(neoForgeVersionPrefix(''), isNull);
      expect(neoForgeVersionPrefix('x'), isNull);
      expect(neoForgeVersionPrefix('1.x.1'), isNull);
    });
  });

  group('parseNeoForgeVersions', () {
    test('从 maven-metadata 抽版本号，忽略其他标签', () {
      const xml = '''
<metadata>
  <versioning>
    <latest>21.1.172</latest>
    <versions>
      <version>21.1.170</version>
      <version>21.1.172</version>
      <version>21.2.1-beta</version>
    </versions>
  </versioning>
</metadata>
''';
      expect(parseNeoForgeVersions(xml), [
        '21.1.170',
        '21.1.172',
        '21.2.1-beta',
      ]);
    });
  });

  group('parseForgeRecommended', () {
    test('推荐版优先于 latest', () {
      const body = '''
{"promos":{"1.20.1-recommended":"47.2.0","1.20.1-latest":"48.0.1"}}
''';
      expect(parseForgeRecommended(body, '1.20.1'), '47.2.0');
    });

    test('没有推荐版时回退 latest，跳过占位符 -', () {
      const body = '''
{"promos":{"1.21.1-recommended":"-","1.21.1-latest":"53.0.1"}}
''';
      expect(parseForgeRecommended(body, '1.21.1'), '53.0.1');
    });

    test('没有适配版本返回 null', () {
      expect(parseForgeRecommended('{"promos":{}}', '1.21.1'), isNull);
      expect(parseForgeRecommended('not json', '1.21.1'), isNull);
    });
  });
}
