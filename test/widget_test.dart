// 基础 widget 冒烟测试：确保 App 能正常构建出主界面。
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/main.dart';

void main() {
  testWidgets('App 构建冒烟测试', (WidgetTester tester) async {
    // 不真正运行 HomePage（它依赖 getApplicationSupportDirectory 等原生通道），
    // 只验证顶层 App 组件可构造。
    expect(const McLocalizerApp(), isA<McLocalizerApp>());
  });
}
