/// CurseForge Key 池：解析、轮换、失效与限流止损。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/cf_key_pool.dart';

void main() {
  group('parseCfApiKeys', () {
    test('按换行 / 逗号 / 分号 / 空格分隔', () {
      expect(parseCfApiKeys('aaa11111,bbb22222'), ['aaa11111', 'bbb22222']);
      expect(parseCfApiKeys('aaa11111\nbbb22222;ccc33333'), [
        'aaa11111',
        'bbb22222',
        'ccc33333',
      ]);
      expect(
        parseCfApiKeys('aaa11111，bbb22222；ccc33333'),
        ['aaa11111', 'bbb22222', 'ccc33333'],
        reason: '中文逗号分号也要认——用户从聊天记录粘贴时常带',
      );
    });

    test('去重且保持顺序', () {
      expect(parseCfApiKeys('aaa11111\naaa11111\nbbb22222'),
          ['aaa11111', 'bbb22222']);
    });

    test('容忍 KEY= 前缀与引号', () {
      expect(
        parseCfApiKeys(r'CURSEFORGE_API_KEY=$2a$10$abcdefg' '\n' r'"$2a$10$hijklmn"'),
        [r'$2a$10$abcdefg', r'$2a$10$hijklmn'],
      );
    });

    test('过短的碎片直接丢弃，不污染池', () {
      expect(parseCfApiKeys('abc   \n\n  , valid-key-1234'), ['valid-key-1234']);
    });

    test('空串得到空池', () {
      expect(parseCfApiKeys(''), isEmpty);
      expect(parseCfApiKeys('   \n  '), isEmpty);
    });
  });

  group('CfKeyPool 轮换', () {
    test('默认用第一枚，撞限流后换下一枚', () {
      final pool = CfKeyPool(const ['k1', 'k2', 'k3']);
      expect(pool.current(), 'k1');
      pool.markThrottled('k1');
      expect(pool.current(), 'k2');
      pool.markThrottled('k2');
      expect(pool.current(), 'k3');
    });

    test('单枚 Key 限流后仍返回它（否则一限流就彻底不能用）', () {
      final pool = CfKeyPool(const ['only']);
      pool.markThrottled('only');
      expect(pool.current(), 'only');
      expect(pool.allThrottled, isTrue);
    });

    test('全部限流时 allThrottled 为真，返回最早解冻的一枚', () {
      final pool = CfKeyPool(const ['k1', 'k2']);
      pool.markThrottled('k1', cooldown: const Duration(seconds: 30));
      pool.markThrottled('k2', cooldown: const Duration(seconds: 5));
      expect(pool.allThrottled, isTrue);
      expect(pool.coolingCount, 2);
      expect(pool.current(), 'k2', reason: '冷却最早结束的更可能已经解冻');
    });

    test('冷却到期后自动恢复可用', () async {
      final pool = CfKeyPool(const ['k1', 'k2']);
      pool.markThrottled('k1', cooldown: const Duration(milliseconds: 30));
      expect(pool.current(), 'k2');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(pool.coolingCount, 0);
    });

    test('403/401 的角色失效后整场不再使用', () {
      final pool = CfKeyPool(const ['dead', 'good']);
      expect(pool.current(), 'dead');
      pool.markInvalid('dead');
      expect(pool.current(), 'good');
      expect(pool.deadCount, 1);
      pool.markInvalid('good');
      expect(pool.current(), isNull);
      expect(pool.hasUsable, isFalse);
      expect(pool.allThrottled, isTrue);
    });

    test('空池不崩，current 为 null', () {
      final pool = CfKeyPool(const []);
      expect(pool.isEmpty, isTrue);
      expect(pool.current(), isNull);
      expect(pool.hasUsable, isFalse);
    });

    test('构造时去空白与重复', () {
      final pool = CfKeyPool(const [' a ', 'a', '', 'b']);
      expect(pool.keys, ['a', 'b']);
    });

    test('reset 清掉冷却与失效记录', () {
      final pool = CfKeyPool(const ['k1', 'k2']);
      pool.markThrottled('k1');
      pool.markInvalid('k2');
      pool.reset();
      expect(pool.deadCount, 0);
      expect(pool.coolingCount, 0);
      expect(pool.current(), 'k1');
    });

    test('throttle 保证两次请求之间有最小间隔', () async {
      final pool = CfKeyPool(
        const ['k1'],
        minRequestGap: const Duration(milliseconds: 80),
      );
      await pool.throttle();
      final sw = Stopwatch()..start();
      await pool.throttle();
      sw.stop();
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(50),
          reason: '立即再请求应被压到间隔之后');
    });

    test('throttle 并发安全：同时到达的多路请求按时间槽依次排开', () async {
      const gap = Duration(milliseconds: 60);
      final pool = CfKeyPool(const ['k1'], minRequestGap: gap);
      final sw = Stopwatch()..start();
      final stamps = <int>[];
      await Future.wait(List.generate(5, (_) async {
        await pool.throttle();
        stamps.add(sw.elapsedMicroseconds);
      }));
      sw.stop();
      stamps.sort();
      // 5 路并发若同时读到旧时间戳会一起放行（旧实现的 bug）；
      // 预占时间槽后应排成 0/60/120/180/240ms，总耗时至少 4×gap。
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(200),
          reason: '并发调用也必须逐次相隔 minRequestGap，不能打成一次突发');
      for (var i = 1; i < stamps.length; i++) {
        expect(stamps[i] - stamps[i - 1], greaterThanOrEqualTo(45000),
            reason: '相邻放行间隔应接近 minRequestGap（留 15ms 调度余量）');
      }
    });
  });
}
