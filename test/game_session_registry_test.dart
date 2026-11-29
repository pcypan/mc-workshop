/// 多开会话注册表纯逻辑测试：id 生成、空状态、停止不存在的会话。
/// 不真正启动进程（GameRunner.launch 会 Process.start，超出纯 Dart 测试范围）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/game_session_registry.dart';

void main() {
  group('GameSessionRegistry 纯逻辑', () {
    test('初始为空，snapshot 返回空列表', () {
      final r = GameSessionRegistry();
      expect(r.isEmpty, isTrue);
      expect(r.count, 0);
      expect(r.snapshot(), isEmpty);
      r.dispose();
    });

    test('nextId 生成 instanceId#N 且递增', () {
      final r = GameSessionRegistry();
      expect(r.nextId('1.20.1-forge'), '1.20.1-forge#1');
      expect(r.nextId('1.20.1-forge'), '1.20.1-forge#2');
      expect(r.nextId('1.21.1-fabric'), '1.21.1-fabric#3');
      r.dispose();
    });

    test('停止不存在的会话静默返回', () async {
      final r = GameSessionRegistry();
      await r.stop('no-such-session');
      await r.stopAll(); // 空注册表不抛异常
      expect(r.isEmpty, isTrue);
      r.dispose();
    });

    test('会话视图携带 phase 标签', () {
      const view = GameSessionView(
        id: 'x#1',
        instanceId: 'x',
        pid: 1234,
        phase: GamePhase.running,
      );
      expect(view.running, isTrue);
      expect(view.phase.label, '运行中');
      expect(view.pid, 1234);
    });

    test('idle 视图不算运行中', () {
      const view = GameSessionView(id: 'x#1', instanceId: 'x');
      expect(view.running, isFalse);
    });
  });
}
