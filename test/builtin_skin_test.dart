import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/builtin_skin_service.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => BuiltinSkinCatalog.resetCacheForTesting());

  test('英文名搜索大小写不敏感且空词匹配全部', () {
    expect(skinNameMatches('Maple Hoodie', 'maple'), isTrue);
    expect(skinNameMatches('Maple Hoodie', 'MAPLE HOODIE'), isTrue);
    expect(skinNameMatches('Maple Hoodie', ' hoodie '), isTrue);
    expect(skinNameMatches('Maple Hoodie', 'knight'), isFalse);
    expect(skinNameMatches('Maple Hoodie', ''), isTrue);
    expect(skinNameMatches('Maple Hoodie', '   '), isTrue);
  });

  test('内置皮肤清单可读取且模型解析正确', () async {
    final list = await BuiltinSkinCatalog.load();
    expect(list.length, 58);
    expect(list.any((s) => s.file == 'maple-hoodie.png'), isTrue);
    expect(
      list.firstWhere((s) => s.file == 'rainy-day.png').skinModel,
      SkinModel.slim,
    );
    expect(
      list.every((s) => s.source == 'MC Seed Maps'),
      isTrue,
    );
  });

  test('内置皮肤可导入皮肤库且重复导入不产生副本', () async {
    final dir = await Directory.systemTemp.createTemp('builtin_skin_test_');
    addTearDown(() => dir.delete(recursive: true));

    final lib = SkinLibrary('${dir.path}${Platform.pathSeparator}skins');
    await lib.load();
    final list = await BuiltinSkinCatalog.load();
    final skin = list.firstWhere((s) => s.file == 'maple-hoodie.png');

    final first = await BuiltinSkinCatalog.importInto(lib, skin);
    expect(first.source, 'builtin');
    expect(first.model, SkinModel.classic);
    expect(lib.entries.length, 1);

    final again = await BuiltinSkinCatalog.importInto(lib, skin);
    expect(again.id, first.id);
    expect(lib.entries.length, 1);
  });
}
