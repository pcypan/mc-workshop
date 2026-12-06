import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lan_session_notice.dart';

void main() {
  // 单例跨用例共享，每个用例前后都要清干净，避免相互污染。
  final notice = LanSessionNotice.instance;

  setUp(notice.clear);
  tearDown(notice.clear);

  test('初始没有消息', () {
    expect(notice.message, isNull);
    expect(notice.isError, isTrue);
  });

  test('report 写入消息并通知监听者', () {
    var hits = 0;
    void listener() => hits++;
    notice.addListener(listener);
    addTearDown(() => notice.removeListener(listener));

    notice.report('联机启动失败：boom');

    expect(notice.message, '联机启动失败：boom');
    expect(notice.isError, isTrue);
    expect(hits, 1);
  });

  test('提示级消息 isError 为 false', () {
    notice.report('房主端口暂未开放', isError: false);
    expect(notice.isError, isFalse);
    expect(notice.message, '房主端口暂未开放');
  });

  test('空白消息被忽略，且不触发通知', () {
    notice.report('先有一条');
    var hits = 0;
    void listener() => hits++;
    notice.addListener(listener);
    addTearDown(() => notice.removeListener(listener));

    notice.report('');
    notice.report('   ');

    expect(notice.message, '先有一条');
    expect(hits, 0);
  });

  test('clear 清空消息并通知一次，重复 clear 不再通知', () {
    notice.report('出错了');
    var hits = 0;
    void listener() => hits++;
    notice.addListener(listener);
    addTearDown(() => notice.removeListener(listener));

    notice.clear();
    expect(notice.message, isNull);
    expect(notice.isError, isTrue);
    expect(hits, 1);

    notice.clear();
    expect(hits, 1);
  });

  test('新消息覆盖旧消息', () {
    notice.report('第一条');
    notice.report('第二条', isError: false);
    expect(notice.message, '第二条');
    expect(notice.isError, isFalse);
  });
}
