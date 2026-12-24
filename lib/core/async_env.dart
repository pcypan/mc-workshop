import 'dart:io';
import 'dart:isolate';

/// 是否运行在 `flutter test` 环境中：flutter_tools 会给测试进程注入
/// FLUTTER_TEST 环境变量。widget 测试跑在 FakeAsync zone，真实 isolate
/// 的完成消息与异步 IO 回调不会被投递，`await Isolate.run(...)` 会永久
/// 挂起；因此重计算在此环境回退为同步执行——测试数据量小，同步耗时
/// 可接受，行为与 isolate 版本完全等价。
bool get runningInFlutterTest => Platform.environment.containsKey('FLUTTER_TEST');

/// 在后台 isolate 执行重计算；flutter test 环境回退为同步执行。
Future<T> runCpuTask<T>(T Function() task) {
  if (runningInFlutterTest) {
    return Future<T>.value(task());
  }
  return Isolate.run(task);
}
