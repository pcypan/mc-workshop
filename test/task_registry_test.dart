// 全局任务中心核心逻辑单测（纯 Dart，不启动 UI）。
import 'package:mc_localizer_flutter/core/task_registry.dart';
import 'package:test/test.dart';

void main() {
  final reg = TaskRegistry.instance;
  setUp(() => reg.clearForTest());

  test('登记后进入活跃列表，带取消入口', () {
    var cancelled = false;
    final id = reg.register(label: '翻译 10 个 jar', cancel: () => cancelled = true);
    expect(reg.activeCount, 1);
    expect(reg.active.single.label, '翻译 10 个 jar');
    expect(reg.active.single.isRunning, isTrue);
    expect(reg.active.single.cancel, isNotNull);
    expect(reg.cancelOne(id), isTrue);
    expect(cancelled, isTrue);
  });

  test('不可取消的任务 cancelOne 返回 false，不误触发', () {
    final id = reg.register(label: '不可取消');
    expect(reg.active.single.cancel, isNull);
    expect(reg.cancelOne(id), isFalse);
  });

  test('进度更新：确定/不确定进度都能正确记录', () {
    final id = reg.register(label: '扫描', progress: 0.2);
    expect(reg.active.single.percent, 20);
    reg.updateProgress(id, 0.735);
    expect(reg.active.single.percent, 74);
    // 诚实进度：传 null 回到不确定，不伪造百分比。
    reg.updateProgress(id, null);
    expect(reg.active.single.percent, isNull);
    // 越界钳制到 0~100。
    reg.updateProgress(id, 1.9);
    expect(reg.active.single.percent, 100);
    reg.updateProgress(id, -0.5);
    expect(reg.active.single.percent, 0);
  });

  test('finish 写入历史并移出活跃列表', () {
    final id = reg.register(label: '备份存档');
    reg.finish(id, status: TaskStatus.done);
    expect(reg.activeCount, 0);
    expect(reg.history.single.label, '备份存档');
    expect(reg.history.single.status, TaskStatus.done);
    expect(reg.history.single.cancel, isNull);
  });

  test('取消/失败状态分别记录', () {
    final a = reg.register(label: 'A');
    final b = reg.register(label: 'B');
    reg.finish(a, status: TaskStatus.cancelled);
    reg.finish(b, status: TaskStatus.error);
    expect(reg.history.map((e) => e.status).toList(),
        [TaskStatus.error, TaskStatus.cancelled]);
  });

  test('重复 finish / 未知 id 静默忽略', () {
    final id = reg.register(label: 'X');
    reg.finish(id);
    reg.finish(id, status: TaskStatus.error);
    reg.unregister(id);
    reg.updateProgress(id, 0.9);
    expect(reg.history.length, 1);
    expect(reg.history.single.status, TaskStatus.done);
  });

  test('cancelAll 只取消可取消的任务，返回实际条数', () {
    final cancels = <String>[];
    reg.register(label: '可取消 1', cancel: () => cancels.add('1'));
    reg.register(label: '不可取消');
    reg.register(label: '可取消 2', cancel: () => cancels.add('2'));
    expect(reg.cancelAll(), 2);
    expect(cancels, ['1', '2']);
    // 不直接改状态——由各页面取消回调走 finish 写历史。
    expect(reg.activeCount, 3);
  });

  test('cancelAll 的回调同步 finish 时不会漏项', () {
    late final String id1;
    late final String id2;
    id1 = reg.register(label: 'A', cancel: () => reg.finish(id1));
    id2 = reg.register(label: 'B', cancel: () => reg.finish(id2));
    expect(reg.cancelAll(), 2);
    expect(reg.activeCount, 0);
    expect(reg.history.length, 2);
  });

  test('历史最多保留 12 条，最新在前', () {
    for (var i = 0; i < 20; i++) {
      final id = reg.register(label: '任务 $i');
      reg.finish(id);
    }
    expect(reg.history.length, TaskRegistry.maxHistory);
    expect(reg.history.first.label, '任务 19');
    expect(reg.history.last.label, '任务 8');
  });

  test('监听器在登记/更新/结束时收到通知，移除后不再收到', () {
    var notifications = 0;
    void listener() => notifications++;
    reg.addListener(listener);
    final id = reg.register(label: 'L');
    reg.updateProgress(id, 0.5);
    reg.finish(id);
    expect(notifications, 3);
    reg.removeListener(listener);
    reg.register(label: '不再通知');
    expect(notifications, 3);
  });

  test('取消回调里再次注册不会漏掉原有任务', () {
    reg.register(label: '原始', cancel: () {
      reg.register(label: '新增');
    });
    expect(reg.cancelAll(), 1);
    expect(reg.active.map((e) => e.label), containsAll(['原始', '新增']));
  });
}
