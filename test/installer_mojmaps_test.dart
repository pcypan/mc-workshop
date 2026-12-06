import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';

/// 造一个只含 install_profile.json 的假 installer jar。
File _fakeInstaller(Map<String, dynamic> profile) {
  final dir = Directory.systemTemp.createTempSync('fake_installer');
  addTearDown(() => dir.deleteSync(recursive: true));
  final archive = Archive()
    ..addFile(
      ArchiveFile.bytes(
        'install_profile.json',
        utf8.encode(jsonEncode(profile)),
      ),
    );
  final f = File('${dir.path}${Platform.pathSeparator}installer.jar');
  f.writeAsBytesSync(ZipEncoder().encode(archive));
  return f;
}

void main() {
  group('mavenRelativePath', () {
    test('标准坐标转仓库路径', () {
      expect(
        mavenRelativePath(
          'net.minecraft:client:1.20.1-20230612.114412:mappings@txt',
        ),
        'net/minecraft/client/1.20.1-20230612.114412/'
        'client-1.20.1-20230612.114412-mappings.txt',
      );
    });

    test('带方括号的 data 写法也能解析', () {
      expect(
        mavenRelativePath('[net.minecraftforge:forge:1.20.1-47.4.28]'),
        'net/minecraftforge/forge/1.20.1-47.4.28/forge-1.20.1-47.4.28.jar',
      );
    });

    test('没有 classifier 时文件名不带多余横杠', () {
      expect(
        mavenRelativePath('org.ow2.asm:asm:9.6'),
        'org/ow2/asm/asm/9.6/asm-9.6.jar',
      );
    });

    test('非法坐标返回空串', () {
      expect(mavenRelativePath(''), '');
      expect(mavenRelativePath('not-a-coord'), '');
    });
  });

  group('mojmapsCoordFromProfile', () {
    test('取 client 侧坐标', () {
      final coord = mojmapsCoordFromProfile({
        'data': {
          'MOJMAPS': {
            'client': '[net.minecraft:client:1.20.1-20230612.114412:mappings@txt]',
            'server': '[net.minecraft:server:1.20.1-20230612.114412:mappings@txt]',
          },
        },
      }, 'client');
      expect(coord, 'net.minecraft:client:1.20.1-20230612.114412:mappings@txt');
    });

    test('结构缺失时返回 null', () {
      expect(mojmapsCoordFromProfile({}, 'client'), isNull);
      expect(mojmapsCoordFromProfile({'data': {}}, 'client'), isNull);
      expect(
        mojmapsCoordFromProfile({
          'data': {
            'MOJMAPS': {'server': 'x'},
          },
        }, 'client'),
        isNull,
      );
    });
  });

  group('prepareInstallerMojmaps 的早退路径', () {
    test('不是 zip 时返回 false，不抛异常', () async {
      final dir = Directory.systemTemp.createTempSync('bad_jar');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File('${dir.path}${Platform.pathSeparator}bad.jar')
        ..writeAsBytesSync(const [1, 2, 3, 4]);

      expect(
        await prepareInstallerMojmaps(
          f.path,
          dir.path,
          '1.20.1',
          source: const DownloadSource(),
        ),
        isFalse,
      );
    });

    test('profile 里没有 MOJMAPS 时返回 false（不触网）', () async {
      final f = _fakeInstaller({
        'spec': 1,
        'processors': [
          {
            'args': ['--task', 'DOWNLOAD_MOJMAPS'],
          },
        ],
      });
      expect(
        await prepareInstallerMojmaps(
          f.path,
          f.parent.path,
          '1.20.1',
          source: const DownloadSource(),
        ),
        isFalse,
      );
    });
  });

  group('签名 jar 不被改写', () {
    test('installerJarWasPatched 认出旧的 --skipIfExists 补丁', () {
      final f = _fakeInstaller({
        'processors': [
          {
            'args': [
              '--task',
              'DOWNLOAD_MOJMAPS',
              '--skipIfExists',
            ],
          },
        ],
      });
      expect(installerJarWasPatched(f.path), isTrue);
    });

    test('原始 installer 不被误判', () {
      final f = _fakeInstaller({
        'processors': [
          {
            'args': ['--task', 'DOWNLOAD_MOJMAPS'],
          },
        ],
      });
      expect(installerJarWasPatched(f.path), isFalse);
    });

    test('文件不存在或坏 zip 时静默返回 false', () {
      final dir = Directory.systemTemp.createTempSync('bad_installer');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(installerJarWasPatched('${dir.path}${Platform.pathSeparator}none.jar'),
          isFalse);
      final bad = File('${dir.path}${Platform.pathSeparator}bad.jar')
        ..writeAsStringSync('not a zip');
      expect(installerJarWasPatched(bad.path), isFalse);
    });
  });
}
