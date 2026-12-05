/// 离线用户名输入校验：UI 提示「1–16 字符」必须有对应的真实校验。
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher_settings_panel.dart'
    show offlineUsernameFormatters;

/// 模拟输入框把新文本套用所有 formatter 后的结果。
String applyFormatters(String input) {
  var value = TextEditingValue(
    text: input,
    selection: TextSelection.collapsed(offset: input.length),
  );
  for (final f in offlineUsernameFormatters()) {
    value = f.formatEditUpdate(
      TextEditingValue.empty,
      value,
    );
  }
  return value.text;
}

void main() {
  group('离线用户名输入校验', () {
    test('限制到 16 字符', () {
      expect(applyFormatters('1234567890123456'), '1234567890123456');
      expect(applyFormatters('12345678901234567890'), '1234567890123456');
      // 中文按字符计（Dart UTF-16 下每个汉字算 1 个 code unit）
      expect(applyFormatters('玩家名' * 10), '玩家名' * 5 + '玩');
    });

    test('拒绝路径分隔符与控制字符', () {
      expect(applyFormatters('Steve/Alex'), 'SteveAlex');
      expect(applyFormatters('user:name'), 'username');
      expect(applyFormatters('a\\b'), 'ab');
      expect(applyFormatters('bad<name>|x'), 'badnamex');
      expect(applyFormatters('line\nbreak'), 'linebreak');
    });

    test('合法名字不被改动', () {
      for (final name in ['Steve', 'Alex', '玩家名', 'Player_123', 'a']) {
        expect(applyFormatters(name), name);
      }
    });
  });
}
