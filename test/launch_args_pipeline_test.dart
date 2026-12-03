/// 启动参数流水线回归测试：参数去重 + Java 推荐叠加特征。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/java_installer.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

void main() {
  group('dedupArgs 参数去重', () {
    test('去掉完全相同的重复项，保留首次', () {
      final r = dedupArgs([
        '-Xmx4G',
        '-Dfoo=1',
        '-Xmx4G',
        '-Dfoo=1',
        '-Dbar=2',
      ]);
      expect(r, ['-Xmx4G', '-Dfoo=1', '-Dbar=2']);
    });

    test('保留 --tweakClass 等合法多值参数', () {
      final r = dedupArgs([
        '--tweakClass',
        'a.Tweaker',
        '--tweakClass',
        'b.Tweaker',
      ]);
      expect(r, ['--tweakClass', 'a.Tweaker', '--tweakClass', 'b.Tweaker']);
    });

    test('带空格的参数按整条比较', () {
      final r = dedupArgs(['-Dfoo="a b"', '-Dfoo="a b"', '-Dfoo="c d"']);
      expect(r, ['-Dfoo="a b"', '-Dfoo="c d"']);
    });

    test('空列表原样返回', () {
      expect(dedupArgs(const []), isEmpty);
    });

    test('认证参数值相同也不去重（离线 uuid == accessToken，MC 26.x 否则 Invalid session）', () {
      const token = '5627dd98e6be3c21b8a8e92344183641';
      final r = dedupArgs([
        '--username', 'Steve',
        '--uuid', token,
        '--accessToken', token,
        '--clientId', '',
        '--xuid', '0',
      ]);
      expect(r, [
        '--username', 'Steve',
        '--uuid', token,
        '--accessToken', token,
        '--clientId', '',
        '--xuid', '0',
      ]);
    });
  });

  group('Java 推荐叠加特征', () {
    test('Intersect 强制 Java 21，即使 MC 版本较老', () {
      final r = recommendJava('1.21.4', features: const JavaFeatures(intersect: true));
      expect(r.preferred, 21);
      expect(r.matches(17), isFalse);
    });

    test('NeoForge 1.21.4+ 自动识别 Intersect', () {
      final r = recommendJava('1.21.4', loader: 'neoforge');
      expect(r.preferred, 21);
      expect(r.reason, contains('Intersect'));
    });

    test('OptiFine 1.16.5（纯 OptiFine）推荐 Java 8–11', () {
      final r = recommendJava('1.16.5', loader: 'optifine');
      expect(r.preferred, 8);
      expect(r.max, 11);
      expect(r.matches(8), isTrue);
      expect(r.matches(17), isFalse);
    });

    test('Forge + OptiFine 1.16.5 仍受 Forge 上限 Java 8 约束', () {
      final r = recommendJava('1.16.5', loader: 'forge,optifine');
      expect(r.preferred, 8);
      expect(r.max, 8);
    });

    test('OptiFine 1.12.2 走老版本默认 Java 8', () {
      final r = recommendJava('1.12.2', loader: 'optifine');
      expect(r.preferred, 8);
    });

    test('JavaFeatures.fromLoader 正确区分 Forge 与 NeoForge', () {
      final f = JavaFeatures.fromLoader('neoforge');
      expect(f.neoForge, isTrue);
      expect(f.forge, isFalse);
      final f2 = JavaFeatures.fromLoader('fabric,optifine');
      expect(f2.fabric, isTrue);
      expect(f2.optifine, isTrue);
    });
  });

  group('模块开放参数去重（Forge 1.17+ 多值 flag）', () {
    // 回归：新式 Forge 的 version json 里 --add-opens / --add-exports
    // 各出现多次且每次带不同的值（模块/包不同）。这些 flag 是「可重复」的，
    // 去重时必须每个 flag 连同它的值一起保留。否则第二个 flag 被当成重复项
    // 删除，它的值变成没有 flag 的孤儿参数，Java 会把该值当成主类名加载，
    // 直接 ClassNotFoundException（等价无尽机械整合包实机崩溃即此因）。
    test('重复的 --add-opens / --add-exports 连同各自的值全部保留', () {
      final r = dedupArgs([
        '--add-modules',
        'ALL-MODULE-PATH',
        '--add-opens',
        'java.base/java.util.jar=cpw.mods.securejarhandler',
        '--add-opens',
        'java.base/java.lang.invoke=cpw.mods.securejarhandler',
        '--add-exports',
        'java.base/sun.security.util=cpw.mods.securejarhandler',
        '--add-exports',
        'jdk.naming.dns/com.sun.jndi.dns=java.naming',
      ]);
      expect(r.where((x) => x == '--add-opens').length, 2,
          reason: '两个 --add-opens 都必须保留，否则第二个值会变成孤儿参数');
      expect(r.where((x) => x == '--add-exports').length, 2,
          reason: '两个 --add-exports 都必须保留');
      // 顺序不能被打乱：每个 flag 后面紧跟自己的值。
      expect(r, [
        '--add-modules',
        'ALL-MODULE-PATH',
        '--add-opens',
        'java.base/java.util.jar=cpw.mods.securejarhandler',
        '--add-opens',
        'java.base/java.lang.invoke=cpw.mods.securejarhandler',
        '--add-exports',
        'java.base/sun.security.util=cpw.mods.securejarhandler',
        '--add-exports',
        'jdk.naming.dns/com.sun.jndi.dns=java.naming',
      ]);
    });

    test('普通重复 flag 仍去重（不误伤 add-opens 之外的参数）', () {
      final r = dedupArgs(['-Dfoo=1', '-Dfoo=1', '--add-opens', 'a=b', '--add-opens', 'c=d']);
      expect(r.where((x) => x == '-Dfoo=1').length, 1);
      expect(r.where((x) => x == '--add-opens').length, 2);
    });
  });
}
