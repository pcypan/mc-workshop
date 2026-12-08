/// 版本管理显示：加载器中文化、主标题取版本文件夹名。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart'
    show versionFolderName, zhLoader;

GameScanEntry _entry({
  required String loader,
  required String displayName,
  String id = 'All the Mods 10 - ATM10',
  String mcVersion = '1.21.1',
  int mods = 0,
}) =>
    GameScanEntry(
      key: 'd:/mc|$id',
      root: 'D:/mc',
      id: id,
      displayName: displayName,
      mcVersion: mcVersion,
      loader: loader,
      modsCount: mods,
      launchable: true,
      isStar: false,
    );

void main() {
  group('zhLoader 加载器中文化', () {
    test('常见加载器映射', () {
      expect(zhLoader('vanilla'), '原版');
      expect(zhLoader(''), '原版');
      expect(zhLoader('原版'), '原版');
      expect(zhLoader('neoforge'), '新Forge');
      expect(zhLoader('NeoForge'), '新Forge');
      expect(zhLoader('forge'), 'Forge');
      expect(zhLoader('fabric'), 'Fabric');
      expect(zhLoader('quilt'), 'Quilt');
      expect(zhLoader('optifine'), '优化Mod');
    });

    test('未知加载器保留原名', () {
      expect(zhLoader('MyCustomLoader'), 'MyCustomLoader');
    });
  });

  group('versionFolderName 主标题取版本文件夹名', () {
    test('英文整合包名原样显示', () {
      expect(
        versionFolderName(_entry(
          loader: 'NeoForge',
          displayName: 'NeoForge 21.1.172 · 1.21.1',
          id: 'All the Mods 10 - ATM10',
        )),
        'All the Mods 10 - ATM10',
      );
    });

    test('中文整合包名原样显示', () {
      expect(
        versionFolderName(_entry(
          loader: 'Forge',
          displayName: 'Forge 47.2.0 · 1.20.1',
          id: '等价无尽机械 - ProjectE Avaritia Create',
        )),
        '等价无尽机械 - ProjectE Avaritia Create',
      );
    });

    test('原版数字版本号原样显示', () {
      expect(
        versionFolderName(_entry(
          loader: 'vanilla',
          displayName: '原版 1.20.1',
          id: '1.20.1',
        )),
        '1.20.1',
      );
    });

    test('id 为空时回退 displayName', () {
      expect(
        versionFolderName(_entry(
          loader: 'Fabric',
          displayName: 'Fabric · 1.21.1',
          id: '   ',
        )),
        'Fabric · 1.21.1',
      );
    });

    test('自包含整合包：标题取包名，包内多版本由列表折叠成一行', () {
      final e = _entry(
        loader: 'Fabric',
        displayName: '原版 26.1.1',
        id: '26.1.1',
        mcVersion: '26.1.1',
      ).copyWith(displayFolder: 'the ultimate fps engine');
      // 标题取包名：包内原版底包和加载器版同名也没关系，列表按包根折叠，
      // 只会剩一行（代表优先加载器版）。
      expect(versionFolderName(e), 'the ultimate fps engine');
      expect(e.packLabel, 'the ultimate fps engine');
    });
  });

  group('displayFolder 推断（兼容已安装的整合包）', () {
    GameScanEntry fromStore(Map<String, dynamic> j) =>
        GameScanEntry.fromJson({
          'key': 'k',
          'root': 'D:/mc',
          'id': '1.21.1',
          'displayName': '原版 1.21.1',
          'mcVersion': '1.21.1',
          'loader': 'vanilla',
          'modsCount': 0,
          'launchable': true,
          ...j,
        });

    test('root 末段是整合包文件夹 + id 是纯版本号：包名进副标签', () {
      final e = fromStore({'root': 'D:/MC 汉化启动器/installed/the fps pack'});
      expect(e.displayFolder, 'the fps pack');
      expect(e.packLabel, 'the fps pack');
      // 标题取包名，包内多个版本靠折叠合成一行。
      expect(versionFolderName(e), 'the fps pack');
      expect(e.id, '1.21.1'); // id 不变，启动定位不受影响
    });

    test('常规 .minecraft 游戏根：不推断，保持显示版本号', () {
      final e = fromStore({'root': 'D:/PCL2/.minecraft'});
      expect(e.displayFolder, isEmpty);
      expect(versionFolderName(e), '1.21.1');
    });

    test('已保存 displayFolder 时不会被覆盖', () {
      final e = fromStore({
        'root': 'D:/installed/pack',
        'displayFolder': '自定义名',
      });
      expect(e.displayFolder, '自定义名');
    });

    test('非纯版本号 id（如带 -forge）：不推断', () {
      final e = fromStore({
        'root': 'D:/installed/pack',
        'id': '1.20.1-forge',
      });
      expect(e.displayFolder, isEmpty);
    });
  });
}
