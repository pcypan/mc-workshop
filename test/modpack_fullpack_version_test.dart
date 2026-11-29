// 回归：PCL/HMCL「完整包」没有清单文件，MC 版本/加载器藏在
// .minecraft/versions/<name>/<name>.json 里。旧逻辑当普通 zip 处理时
// mcVersion 为空，一键汉化会报「未声明 Minecraft 版本」并跳过依赖补下。
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  group('parseFullPackVersionText 完整包版本提取', () {
    test('从 forge 版本 json 提取 MC 版本与 forge 版本', () {
      const text = '''
      {
        "id": "Immersive Fight 4.1",
        "type": "release",
        "libraries": [
          {"name": "net.minecraftforge:forge:1.20.1-47.4.6"},
          {"name": "net.minecraft:client:1.20.1"}
        ],
        "mainClass": "cpw.mods.bootstraplauncher.BootstrapLauncher"
      }
      ''';
      final meta = parseFullPackVersionText(text);
      expect(meta, isNotNull);
      expect(meta!.mcVersion, '1.20.1');
      expect(meta.loader, startsWith('forge-'));
      expect(meta.loader, contains('47'));
    });

    test('无 1.x.x 版本时返回 null', () {
      expect(parseFullPackVersionText('{"id": "custom", "type": "release"}'),
          isNull);
    });

    test('forge- 版本串不重复前缀', () {
      const text = '{"libraries": [{"name": "forge-47.2.0"}], '
          '"note": "minecraft 1.20.1"}';
      final meta = parseFullPackVersionText(text);
      expect(meta, isNotNull);
      expect(meta!.loader, 'forge-47.2.0');
      expect(meta.loader, isNot(contains('forge-forge')));
    });
  });
}
