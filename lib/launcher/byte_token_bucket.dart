/// 下载限速：字节令牌桶（纯 Dart，可单测，不依赖真实时钟外部注入）。
///
/// 原理：桶以 [refillPerSec] 字节/秒的速率补充令牌，容量 [capacity] 决定了
/// 允许的瞬时突发量。每次消费 [take] 字节时，若令牌不足则等待到补齐为止。
/// 并发下载共用同一个桶即可实现「全局限速」。
library;

import 'dart:async';

class ByteTokenBucket {
  ByteTokenBucket({
    required this.capacity,
    required this.refillPerSec,
    Stopwatch Function()? clock,
  })  : assert(capacity > 0),
        assert(refillPerSec > 0),
        _now = clock != null ? clock() : (Stopwatch()..start()) {
    _tokens = capacity.toDouble();
    _last = 0;
  }

  /// 桶容量（字节）：允许的瞬时突发上限。
  final int capacity;
  /// 每秒补充的字节数（= 限速值，bytes/s）。
  final int refillPerSec;

  final Stopwatch _now;
  late double _tokens;
  late double _last;

  double get _seconds => _now.elapsedMicroseconds / 1000000.0;

  void _refill() {
    final now = _seconds;
    final dt = now - _last;
    if (dt <= 0) return;
    _last = now;
    _tokens = (_tokens + dt * refillPerSec).clamp(0, capacity).toDouble();
  }

  /// 消费 [bytes] 字节，令牌不足时异步等待到够用。
  /// bytes <= 0 直接返回。
  Future<void> take(int bytes) async {
    if (bytes <= 0) return;
    _refill();
    if (_tokens >= bytes) {
      _tokens -= bytes;
      return;
    }
    // 计算需要等多久：缺口 / 速率，向上取整到毫秒避免忙等。
    final need = (bytes - _tokens) / refillPerSec;
    final ms = (need * 1000).ceil();
    await Future<void>.delayed(Duration(milliseconds: ms < 1 ? 1 : ms));
    _refill();
    // 延迟期间可能有其他消费者拿走令牌；循环补齐直到真正取到。
    while (_tokens < bytes) {
      final more = ((bytes - _tokens) / refillPerSec * 1000).ceil();
      await Future<void>.delayed(
        Duration(milliseconds: more < 1 ? 1 : more),
      );
      _refill();
    }
    _tokens -= bytes;
  }

  /// 当前可用令牌（字节），测试/UI 展示用。
  int get availableTokens {
    _refill();
    return _tokens.floor();
  }
}

/// 全局下载限速器：把 Kbps 设置翻译成一个共享令牌桶。
/// 所有下载任务共用 [instance]，即可实现「全局速度上限」。
/// limitKbps <= 0 表示不限速（[take] 直接返回）。
class DownloadLimiter {
  DownloadLimiter._();
  static final DownloadLimiter instance = DownloadLimiter._();

  int _limitKbps = 0;
  ByteTokenBucket? _bucket;

  int get limitKbps => _limitKbps;
  bool get enabled => _limitKbps > 0;

  /// 设置限速（KB/s）；<= 0 关闭限速。桶容量 = 1 秒的流量。
  void setLimitKbps(int kbps) {
    _limitKbps = kbps < 0 ? 0 : kbps;
    _bucket = _limitKbps > 0
        ? ByteTokenBucket(
            capacity: _limitKbps * 1024,
            refillPerSec: _limitKbps * 1024,
          )
        : null;
  }

  /// 写入 [bytes] 字节前调用：限速时等待令牌。
  Future<void> take(int bytes) async {
    final b = _bucket;
    if (b == null) return;
    await b.take(bytes);
  }
}
