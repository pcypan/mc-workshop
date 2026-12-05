import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

/// Forge 的 -DignoreList 用 ${version_name}.jar 忽略客户端 jar；整合包装进
/// versions/<包名> 后，实际 jar 仍叫 1.20.1.jar，占位符对不上就会把原版
/// jar 当自动模块，和 minecraft 模块抢同一个包（ResolutionException）。
void main() {
  const prefix = '-DignoreList=bootstraplauncher,securejarhandler,client-extra,';

  test('占位符展开成包名、真实 jar 是 1.20.1 时补进 ignoreList', () {
    final jvm = [
      '${prefix}DeceasedCraft_Beta.jar',
      '-DlibraryDirectory=D:/MC/libraries',
    ];
    final out = ensureClientJarIgnored(jvm, '1.20.1');
    expect(
      out.first,
      '${prefix}DeceasedCraft_Beta.jar,1.20.1.jar',
    );
    expect(out[1], '-DlibraryDirectory=D:/MC/libraries');
  });

  test('已经包含真实 jar 名时不重复追加（大小写不敏感）', () {
    final jvm = ['${prefix}1.20.1.JAR'];
    final out = ensureClientJarIgnored(jvm, '1.20.1');
    expect(out, same(jvm));
    expect(out.first, '${prefix}1.20.1.JAR');
  });

  test('逗号分段精确匹配：1.20.11.jar 不算已含 1.20.1.jar', () {
    final jvm = ['${prefix}1.20.11.jar'];
    final out = ensureClientJarIgnored(jvm, '1.20.1');
    expect(out.first, '${prefix}1.20.11.jar,1.20.1.jar');
  });

  test('没有 ignoreList（原版 / Fabric）时原样返回', () {
    final jvm = ['-Xmx4G', '-Djava.library.path=natives'];
    final out = ensureClientJarIgnored(jvm, '1.20.1');
    expect(out, same(jvm));
  });

  test('jarId 为空时不动参数', () {
    final jvm = ['${prefix}x.jar'];
    final out = ensureClientJarIgnored(jvm, '');
    expect(out, same(jvm));
  });

  test('PCL 风格实例（版本名与 jar 同名）保持原样', () {
    final jvm = ['${prefix}1.jar'];
    final out = ensureClientJarIgnored(jvm, '1');
    expect(out, same(jvm));
    expect(out.first, '${prefix}1.jar');
  });

  group('老版 BootstrapLauncher（< 0.1.17）子串匹配防误伤', () {
    const clientJar = r'D:/games/asm/versions/1.20.1/1.20.1.jar';
    final classpath = <String>[
      clientJar,
      r'D:/games/asm/libraries/org/ow2/asm/asm/9.5/asm-9.5.jar',
      r'D:/games/asm/libraries/com/example/food/1.0/food-1.0.jar',
      r'D:/games/asm/libraries/net/minecraftforge/securejarhandler/1.0/securejarhandler-1.0.jar',
    ];

    test('模糊 token 展开成精确文件，路径同名的无关库不被误伤', () {
      final jvm = [
        '-DignoreList=asm,securejarhandler,${'1.20.1-forge-47.4.28.jar'}',
      ];
      final out = rewriteSubstringIgnoreList(
        jvm,
        classpath: classpath,
        clientJar: clientJar,
      );
      final value = out.first.substring('-DignoreList='.length);
      final entries = value.split(',');
      // 主 jar 与两个真正命中的库保留
      expect(entries, contains(clientJar));
      expect(entries.any((e) => e.endsWith('asm-9.5.jar')), isTrue);
      expect(entries.any((e) => e.endsWith('securejarhandler-1.0.jar')), isTrue);
      // 只是路径里含 asm 的无关库不能进去
      expect(entries.any((e) => e.contains('food-1.0.jar')), isFalse);
      // 裸 token 必须消失，否则老 BSL 仍会子串误伤
      expect(entries, isNot(contains('asm')));
      expect(entries.any((e) => e == 'securejarhandler'), isFalse);
    });

    test('没有 ignoreList 时原样返回', () {
      final jvm = <String>['-Xmx4G'];
      final out = rewriteSubstringIgnoreList(
        jvm,
        classpath: classpath,
        clientJar: clientJar,
      );
      expect(out, same(jvm));
    });

    test('classpath 里重复出现主 jar 时只留一份', () {
      final jvm = ['-DignoreList=asm'];
      final out = rewriteSubstringIgnoreList(
        jvm,
        classpath: [...classpath, clientJar],
        clientJar: clientJar,
      );
      final entries = out.first.substring('-DignoreList='.length).split(',');
      expect(entries.where((e) => e == clientJar).length, 1);
    });

    test('版本号比较用于判定走哪条分支', () {
      expect(compareVersionStrings('0.1.16', '0.1.17'), lessThan(0));
      expect(compareVersionStrings('0.1.17', '0.1.17'), 0);
      expect(compareVersionStrings('1.1.2', '0.1.17'), greaterThan(0));
      expect(compareVersionStrings('0.1.17.1', '0.1.17'), greaterThan(0));
    });
  });
}
