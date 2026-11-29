/// Java 多发行版管理：版本推荐特例 + 各发行版 API 解析（纯逻辑，不联网）。
library;

import 'dart:convert';

import 'package:mc_localizer_flutter/launcher/java_installer.dart';
import 'package:test/test.dart';

void main() {
  group('Java 版本推荐（PCL 特例表）', () {
    test('现代版本按 MC 版本推 major', () {
      expect(recommendJava('1.21.1').preferred, 21);
      expect(recommendJava('1.20.5').preferred, 21);
      expect(recommendJava('1.20.4').preferred, 17);
      expect(recommendJava('1.18.2').preferred, 17);
      expect(recommendJava('1.17.1').preferred, 17);
      expect(recommendJava('1.16.5').preferred, 16);
      expect(recommendJava('1.12.2').preferred, 8);
    });

    test('新式版本号 26.x（MC 1.26+）推荐 Java 25', () {
      // Mojang 从 1.26 起版本 id 写成 26.1.1，json 声明 javaVersion.major=25，
      // 带 --sun-misc-unsafe-memory-access=allow（Java 24+ 专属）。
      // 旧规则 ge(1,21) 会把它误判成 Java 21，导致启动即退出码 1 且无日志。
      expect(recommendJava('26.1.1').preferred, 25);
      expect(recommendJava('26.1.1').min, 25);
    });

    test('老 Forge 特例：1.7.2 必须 Java 7，1.14~1.16 Forge 上限 Java 8', () {
      final r1 = recommendJava('1.7.2', loader: 'forge');
      expect(r1.preferred, 7);
      expect(r1.matches(8), isFalse);
      expect(r1.matches(7), isTrue);

      final r2 = recommendJava('1.16.5', loader: 'forge');
      expect(r2.preferred, 8);
      expect(r2.matches(8), isTrue);
      expect(r2.matches(11), isFalse);
    });

    test('无加载器时 1.7.2 走老版本默认规则', () {
      expect(recommendJava('1.7.2').preferred, 8);
    });

    test('forge,neoforge 组合串互斥：不误触 Forge 的 Java8 上限', () {
      final f = JavaFeatures.fromLoader('forge,neoforge');
      expect(f.forge, isFalse);
      expect(f.neoForge, isTrue);

      // 若 forge 误判为 true，1.16.5 会命中 Forge 34.x~36.x 的 Java8 上限。
      final r = recommendJava('1.16.5', loader: 'forge,neoforge');
      expect(r.preferred, 16); // 走 1.16 通用规则，而非 Forge 的 Java 8 上限
      expect(r.matches(11), isTrue); // 若误触 Forge 上限，11 会被判为不匹配
    });

    test('单独 neoforge 不被子串 forge 误命中', () {
      final f = JavaFeatures.fromLoader('neoforge');
      expect(f.forge, isFalse);
      expect(f.neoForge, isTrue);
    });
  });

  group('发行版 API 解析', () {
    test('Adoptium / Microsoft 共用结构', () {
      final json = jsonDecode('''[{
        "version": {"semver": "21.0.5+11"},
        "binary": {"package": {
          "link": "https://github.com/x/jdk-21.zip",
          "name": "OpenJDK21U-jdk_x64_windows_hotspot_21.0.5_11.zip",
          "size": 200000000
        }}
      }]''');
      final a = parseAdoptiumAsset(json, JavaVendor.temurin);
      expect(a.link, contains('github.com'));
      expect(a.version, '21.0.5+11');
      expect(a.size, 200000000);
      final m = parseAdoptiumAsset(json, JavaVendor.microsoft);
      expect(m.vendor, JavaVendor.microsoft);
    });

    test('Zulu API', () {
      final json = jsonDecode('''[{
        "download_url": "https://cdn.azul.com/zulu/bin/zulu21.zip",
        "name": "zulu21.zip", "size": 190000000, "java_version": ["21", "0", "5"]
      }]''');
      final a = parseZuluAsset(json);
      expect(a.vendor, JavaVendor.zulu);
      expect(a.link, contains('azul.com'));
      expect(a.size, 190000000);
    });

    test('Mojang runtime 清单', () {
      final json = jsonDecode('''{
        "windows-x64": {
          "java.21": {
            "runtime": [
              {"url": "https://piston-data.mojang.com/jre-21.zip", "size": 180000000}
            ]
          }
        }
      }''');
      final a = parseMojangAsset(json, 21);
      expect(a.vendor, JavaVendor.mojang);
      expect(a.name, 'jre-21.zip');
      expect(a.size, 180000000);
    });

    test('空结果给出明确异常', () {
      expect(() => parseAdoptiumAsset(<dynamic>[], JavaVendor.temurin),
          throwsA(isA<Exception>()));
      expect(() => parseZuluAsset(<dynamic>[]), throwsA(isA<Exception>()));
    });
  });

  group('发行版偏好序列化', () {
    test('往返一致且老配置默认 Temurin JDK', () {
      final f = JavaFlavor(vendor: JavaVendor.zulu, jre: true, arch: 'x64');
      final back = JavaFlavor.fromJson(f.toJson());
      expect(back.vendor, JavaVendor.zulu);
      expect(back.jre, isTrue);
      expect(JavaVendor.fromId('unknown'), JavaVendor.temurin);
      expect(JavaFlavor.fromJson({}).vendor, JavaVendor.temurin);
      expect(JavaFlavor.fromJson({}).jre, isFalse);
    });
  });
}
