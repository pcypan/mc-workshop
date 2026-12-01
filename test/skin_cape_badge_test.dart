import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/skin_tab.dart' show SkinTabState;

/// 皮肤管理页「披风」标识的判定回归。
/// 内置皮肤看 `cape` 字段、本地皮肤看 `capeFileName`，空串不显示。
void main() {
  test('披风标识只在附带披风时显示', () {
    expect(SkinTabState.hasCapeBadge('crimson-lancer_cape.png'), isTrue);
    expect(SkinTabState.hasCapeBadge('二郎神_cape.png'), isTrue);
    expect(SkinTabState.hasCapeBadge(''), isFalse);
    expect(SkinTabState.hasCapeBadge(null), isFalse);
  });
}
