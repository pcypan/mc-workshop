/// EasyTier 运行时端口映射：参数拼装、成功/失败回退语义。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_port_forward.dart';

void main() {
  group('buildPortForwardArgs', () {
    test('add 带目标地址，格式与 core CLI 一致', () {
      final args = buildPortForwardArgs(
        add: true,
        bindPort: 35781,
        dstHost: '10.144.144.1',
        dstPort: 25565,
      );
      expect(args, [
        '-p', '127.0.0.1:15888',
        '-o', 'json',
        'port-forward', 'add', 'tcp',
        '0.0.0.0:35781',
        '10.144.144.1:25565',
      ]);
    });

    test('remove 不带目标地址', () {
      final args = buildPortForwardArgs(add: false, bindPort: 35781);
      expect(args, [
        '-p', '127.0.0.1:15888',
        '-o', 'json',
        'port-forward', 'remove', 'tcp',
        '0.0.0.0:35781',
      ]);
      expect(args.length, 8, reason: 'remove 不应携带房主目标地址');
    });

    test('自定义 rpcPortal 生效', () {
      final args = buildPortForwardArgs(
        add: false,
        bindPort: 1,
        rpcPortal: '127.0.0.1:19999',
      );
      expect(args, contains('127.0.0.1:19999'));
    });
  });

  group('EasyTierPortForward', () {
    test('add 成功返回本机端口，并把映射规则传给 CLI', () async {
      List<String>? seen;
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (args) async {
          seen = args;
          return true;
        },
        probe: (_) async => true,
      );
      final port = await pf.add('10.144.144.1', 25565);
      expect(port, isNotNull);
      expect(port! > 0, isTrue);
      expect(seen, isNotNull);
      expect(seen, contains('0.0.0.0:$port'));
      expect(seen, contains('10.144.144.1:25565'));
      expect(seen, contains('add'));
    });

    test('CLI 报成功但本机端口没监听时返回 null 并清理规则', () async {
      final calls = <List<String>>[];
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (args) async {
          calls.add(args);
          return true; // 复现 easytier-cli 在 core 未运行时也返回 0
        },
        probe: (_) async => false,
      );
      expect(await pf.add('10.144.144.1', 25565), isNull);
      expect(calls.where((a) => a.contains('add')).length, 1);
      expect(calls.where((a) => a.contains('remove')).length, 1,
          reason: '假成功后必须移除无效规则，避免 core 里残留端口映射');
    });

    test('CLI 失败返回 null（调用方据此回退内置代理）', () async {
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (_) async => false,
        probe: (_) async => false,
      );
      expect(await pf.add('10.144.144.1', 25565), isNull);
    });

    test('非法目标不调用 CLI', () async {
      var calls = 0;
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (_) async {
          calls++;
          return true;
        },
        probe: (_) async => true,
      );
      expect(await pf.add('', 25565), isNull);
      expect(await pf.add('1.2.3.4', 0), isNull);
      expect(calls, 0);
    });

    test('remove 幂等调用 CLI，失败不抛异常', () async {
      final calls = <List<String>>[];
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (args) async {
          calls.add(args);
          return false;
        },
      );
      await pf.remove(35781);
      await pf.remove(35781);
      expect(calls.length, 2);
      expect(calls.first, contains('0.0.0.0:35781'));
      expect(calls.first, contains('remove'));
    });
  });

  group('PortForwardKeepAlive', () {
    test('端口掉线后用同一端口自动重建映射', () async {
      var listening = false;
      final calls = <List<String>>[];
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (args) async {
          calls.add(args);
          listening = args.contains('add');
          return true;
        },
        probe: (_) async => listening,
      );
      final port = await pf.add('10.144.144.1', 25565);
      expect(port, isNotNull);
      final rebuilt = Completer<void>();
      final keep = pf.startKeepAlive(
        bindPort: port!,
        dstHost: '10.144.144.1',
        dstPort: 25565,
        interval: const Duration(milliseconds: 10),
        retryMax: const Duration(milliseconds: 40),
        onRebuilt: () {
          if (!rebuilt.isCompleted) rebuilt.complete();
        },
      );
      calls.clear();
      // 模拟 EasyTier core 重连后 port-forward 规则丢失：本机端口不再监听。
      listening = false;
      await rebuilt.future.timeout(const Duration(seconds: 2));
      await keep.stop();
      final add = calls.lastWhere((a) => a.contains('add'));
      expect(add, contains('0.0.0.0:$port'),
          reason: '续命必须复用同一个本机端口，LAN 广播钉死了端口号');
      expect(add, contains('10.144.144.1:25565'));
      expect(calls.any((a) => a.contains('remove')), isTrue);
      expect(listening, isTrue);
      expect(keep.isDown, isFalse);
    });

    test('端口一直存活时不重建规则', () async {
      var adds = 0;
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (args) async {
          if (args.contains('add')) adds++;
          return true;
        },
        probe: (_) async => true,
      );
      final keep = pf.startKeepAlive(
        bindPort: 35781,
        dstHost: '10.144.144.1',
        dstPort: 25565,
        interval: const Duration(milliseconds: 10),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await keep.stop();
      expect(adds, 0);
    });

    test('重建失败退避重试，恢复后回调 onRebuilt，stop 后不再动 core', () async {
      var listening = true;
      var allowAdd = false;
      final calls = <List<String>>[];
      var failedCallbacks = 0;
      final rebuilt = Completer<void>();
      final pf = EasyTierPortForward(
        dataDir: 'D:/tmp',
        runner: (args) async {
          calls.add(args);
          if (args.contains('add')) {
            if (allowAdd) listening = true;
          } else {
            listening = false;
          }
          return true;
        },
        probe: (_) async => listening,
      );
      final keep = pf.startKeepAlive(
        bindPort: 35781,
        dstHost: '10.144.144.1',
        dstPort: 25565,
        interval: const Duration(milliseconds: 10),
        retryMax: const Duration(milliseconds: 30),
        onRebuildFailed: () => failedCallbacks++,
        onRebuilt: () {
          if (!rebuilt.isCompleted) rebuilt.complete();
        },
      );
      // 模拟 core 暂时起不来：规则加不上，端口一直不监听。
      listening = false;
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      expect(failedCallbacks, 1, reason: '持续失败只告警一次，不逐次刷屏');
      expect(keep.isDown, isTrue);
      expect(calls.where((a) => a.contains('add')).length,
          greaterThanOrEqualTo(1));
      // core 恢复后下一次重试应成功重建并回调。
      allowAdd = true;
      await rebuilt.future.timeout(const Duration(seconds: 4));
      expect(keep.isDown, isFalse);
      // stop 之后不再有任何重建动作。
      await keep.stop();
      final snapshot = calls.length;
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(calls.length, snapshot);
    });
  });
}
