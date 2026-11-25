/// Java 运行时探测：isolate 包装函数在 Flutter binding 下必须可用。
///
/// 回归背景：Isolate.run 的闭包若内联写在 State 的 async 方法里，会捕获 this
/// （间接持有不可发送的 WidgetsFlutterBinding），运行期报 "object is unsendable"，
/// 表现为「探测 Java 失败」、Java 清单为空。顶层包装函数只捕获纯数据。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';

void main() {
  test('findJavaRuntimesInIsolate：从 extraRoots 找到 Java 且不抛 unsendable', () async {
    final tmp = Directory.systemTemp.createTempSync('java_iso');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    final home = Directory('${tmp.path}${sep}fakejdk')..createSync();
    Directory('${home.path}${sep}bin').createSync();
    File('${home.path}${sep}bin${sep}java.exe').writeAsStringSync('stub');
    File('${home.path}${sep}release').writeAsStringSync(
      'JAVA_VERSION="21.0.5"\nOS_ARCH="x86_64"\nIMPLEMENTOR="Test"\n',
    );

    // 在 flutter_test 的 binding 环境里调用——与真实应用一致。
    final all = await findJavaRuntimesInIsolate(extraRoots: [tmp.path]);
    final fake = all.where((j) => j.version == '21.0.5').toList();
    expect(fake, isNotEmpty);
    expect(fake.first.major, 21);
    expect(fake.first.arch, 'x86_64');
    expect(fake.first.source, '软件内置');
  });

  test('javaMajorOf 正确解析版本号', () {
    expect(javaMajorOf('1.8.0_451'), 8);
    expect(javaMajorOf('17.0.6'), 17);
    expect(javaMajorOf('21.0.5'), 21);
    expect(javaMajorOf(''), 0);
  });
}
