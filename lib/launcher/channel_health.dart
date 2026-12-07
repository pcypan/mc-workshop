/// 批次级通道健康与探测。
///
/// 背景：单个文件的重试策略（镜像 → 官方 → 原址）在批量补下时会被放大成
/// 「每个文件都把每一层超时等满」——300 个 Mod × 两分钟上限，看起来就是
/// 卡死。正确做法是在**批次**层面先确定哪条通道活着，然后整批照着走，
/// 某层连续失败就整批禁用该层，不再让后续文件白等。
///
/// 本类只记状态、不做重试决策；是否跳过由 [NetFile] 的源循环读取
/// [isDisabled] 决定。
library;

import 'dart:async';

import '../core/http_client.dart' show newHttpClient;

/// 一条下载通道的连续失败计数与禁用标记。
class ChannelHealth {
  ChannelHealth({this.maxConsecutive = 3});

  /// 连续失败多少次就整批禁用该通道。
  final int maxConsecutive;

  final Map<String, int> _consecutive = {};
  final Map<String, int> _success = {};
  final Set<String> _disabled = {};

  /// 把 URL 归到一个通道名。同一通道内的 URL 共享失败计数。
  static String channelOf(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('bmclapi') || lower.contains('bangbang93')) {
      return 'bmclapi';
    }
    if (lower.contains('forgecdn.net')) return 'forgecdn';
    if (lower.contains('curseforge.com')) return 'cf-api';
    if (lower.contains('maven.')) return 'maven';
    if (lower.contains('minecraft.net') ||
        lower.contains('mojang.com')) {
      return 'mojang';
    }
    try {
      final host = Uri.parse(url).host;
      return host.isEmpty ? 'other' : host;
    } catch (_) {
      return 'other';
    }
  }

  bool isDisabled(String url) => _disabled.contains(channelOf(url));

  Set<String> get disabledChannels => Set.unmodifiable(_disabled);

  Map<String, int> get consecutiveFailures => Map.unmodifiable(_consecutive);

  Map<String, int> get successes => Map.unmodifiable(_success);

  void ok(String url) {
    final c = channelOf(url);
    _consecutive[c] = 0;
    _success[c] = (_success[c] ?? 0) + 1;
  }

  void fail(String url, [Object? error]) {
    final c = channelOf(url);
    final n = (_consecutive[c] ?? 0) + 1;
    _consecutive[c] = n;
    if (n >= maxConsecutive) _disabled.add(c);
  }

  /// 探测一组 URL：HEAD + 短超时，成功的通道记 ok，失败的累加一次。
  ///
  /// 服务端不支持 HEAD（405/501）也算「通」——能收到响应就说明链路没断，
  /// 真正慢的是后面的下载。
  Future<void> probe(
    Iterable<String> urls, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final client = newHttpClient();
    try {
      await Future.wait(urls.map((url) async {
        try {
          final resp = await client.head(Uri.parse(url)).timeout(timeout);
          final code = resp.statusCode;
          if ((code >= 200 && code < 400) || code == 405 || code == 501) {
            ok(url);
          } else {
            fail(url);
          }
        } catch (e) {
          fail(url, e);
        }
      }));
    } finally {
      client.close();
    }
  }

  /// 人类可读摘要，供进度文案展示（例如「镜像无响应，已走原址」）。
  String describe() {
    final dead = disabledChannels.toList()..sort();
    if (dead.isEmpty) return '通道正常';
    return '已切换：${dead.join('、')} 无响应';
  }
}
