/// CurseForge API Key 池：一枚撞限流就换下一枚，整池耗尽才认输。
///
/// 为什么需要池：CF 官方 API 的速率限制是**按 Key 计**的（同一枚 Key 每分钟
/// 几十次）。整合包一次补下几百个 Mod 时，单枚 Key 必然撞 429，而对同一枚
/// Key 反复重试毫无意义——限流窗口内它就是个废 Key。换成另一枚账号的 Key
/// 才能把这一批跑完，等冷却只是把总耗时拉长。
library;

/// 社区公开 Key（零配置兜底）。
///
/// 官方并不发放"公共 Key"，这些都是开源启动器文档 / 客户端里长期公开的那几枚，
/// 可能随时被 CF 吊销。只作兜底：用户自己填的 Key 永远排在前面优先使用。
const List<String> kCommunityCfApiKeys = <String>[
  r'$2a$10$bL4bIL5pUWqfcO7KQtnMReakwtfHbNKh6v1uTpKlzhwoueEJQnPnm',
];

/// 单枚 Key 撞 429 后的冷却时长。CF 的限流窗口按分钟计，几秒的冷却等于没换。
const Duration kCfKeyCooldown = Duration(seconds: 60);

/// 解析用户填写的 Key：支持换行 / 逗号 / 分号 / 空格分隔，自动去引号、去重。
///
/// 同时容忍整段粘贴的 `CURSEFORGE_API_KEY=xxx` 与带引号的写法——用户从
/// 文档、聊天记录里复制时经常带上这些前缀。
List<String> parseCfApiKeys(String raw) {
  final out = <String>[];
  for (final part in raw.split(RegExp(r'[,;，；\s]+'))) {
    var k = part.trim();
    if (k.isEmpty) continue;
    final eq = k.indexOf('=');
    if (eq >= 0) k = k.substring(eq + 1).trim();
    k = k.replaceAll(RegExp(r'''^["']+|["']+$'''), '').trim();
    if (k.length < 8) continue;
    if (!out.contains(k)) out.add(k);
  }
  return out;
}

/// 可轮换的 Key 池。查询/解析类接口遇到 429 调 [markThrottled]，
/// 429 或 401/403 之外不要把 Key 打进冷宫。
class CfKeyPool {
  CfKeyPool(
    Iterable<String> keys, {
    this.minRequestGap = const Duration(milliseconds: 250),
  }) {
    for (final k in keys) {
      final kk = k.trim();
      if (kk.isNotEmpty && !_keys.contains(kk)) _keys.add(kk);
    }
  }

  final List<String> _keys = <String>[];

  /// 被 CF 判定无效（401 / 403）的 Key，本次进程内不再使用。
  final Set<String> _dead = <String>{};

  /// Key → 冷却结束时间。
  final Map<String, DateTime> _cooldown = <String, DateTime>{};

  /// 官方 API 请求的全局最小间隔：即使多枚 Key 轮换，突发速率也会同时打满，
  /// 拉长一点间隔能显著减少 429 次数。
  final Duration minRequestGap;

  int _cursor = 0;

  /// 下一个可发请求的时间槽。并发调用 [throttle] 时在进入 await 之前就同步
  /// 预占各自的槽位：否则多路同时读到同一个旧时间戳、一起等待又一起发出，
  /// 最小间隔会被击穿成一次突发，反而更容易撞 429。
  DateTime _nextSlot = DateTime.fromMillisecondsSinceEpoch(0);

  List<String> get keys => List.unmodifiable(_keys);
  int get total => _keys.length;
  int get deadCount => _dead.length;
  bool get isEmpty => _keys.isEmpty;

  bool _usable(String k) => !_dead.contains(k);

  /// 是否还有没被吊销的 Key（不管是否在冷却）。
  bool get hasUsable => _keys.any(_usable);

  /// 是否所有未吊销的 Key 都在限流冷却中——批量补下据此提前止损。
  bool get allThrottled {
    if (!hasUsable) return true;
    final alive = _keys.where(_usable).toList();
    return alive.every(_isCooling);
  }

  int get coolingCount => _keys.where((k) => _usable(k) && _isCooling(k)).length;

  /// 当前应使用的 Key。全部吊销时返回 null。
  ///
  /// 优先返回无冷却的 Key（从游标往后找）；全在冷却时返回最早解冻的那枚——
  /// 请求大概率仍然 429，但比直接放弃更接近成功。
  String? current() {
    if (_keys.isEmpty) return null;
    for (var i = 0; i < _keys.length; i++) {
      final idx = (_cursor + i) % _keys.length;
      final k = _keys[idx];
      if (!_usable(k) || _isCooling(k)) continue;
      _cursor = idx;
      return k;
    }
    String? best;
    DateTime? bestAt;
    for (final k in _keys) {
      if (!_usable(k)) continue;
      final at = _cooldown[k] ?? DateTime.fromMillisecondsSinceEpoch(0);
      if (best == null || bestAt == null || at.isBefore(bestAt)) {
        best = k;
        bestAt = at;
      }
    }
    return best;
  }

  /// 标记某枚 Key 撞了 429：进入冷却并把游标推到下一枚。
  void markThrottled(String key, {Duration? cooldown}) {
    final k = key.trim();
    if (k.isEmpty) return;
    _cooldown[k] = DateTime.now().add(cooldown ?? kCfKeyCooldown);
    _advance(k);
  }

  /// 标记某枚 Key 失效（401 / 403，被吊销或格式不对）：整场不再使用。
  void markInvalid(String key) {
    final k = key.trim();
    if (k.isEmpty) return;
    _dead.add(k);
    _advance(k);
  }

  void _advance(String key) {
    final i = _keys.indexOf(key);
    if (i >= 0) _cursor = (i + 1) % _keys.length;
  }

  bool _isCooling(String k) {
    final at = _cooldown[k];
    if (at == null) return false;
    if (DateTime.now().isBefore(at)) return true;
    _cooldown.remove(k);
    return false;
  }

  /// 官方 API 发请求前调用，保证任意两次请求间隔不小于 [minRequestGap]。
  ///
  /// 并发安全：时间槽在第一个 await 之前同步预占，多个并发调用会按进入顺序
  /// 依次排开，而不是同时读完旧时间戳后一起放行。
  Future<void> throttle() async {
    final now = DateTime.now();
    final slot = _nextSlot.isAfter(now) ? _nextSlot : now;
    _nextSlot = slot.add(minRequestGap);
    final wait = slot.difference(now);
    if (wait > Duration.zero) {
      await Future<void>.delayed(wait);
    }
  }

  /// 清空冷却与失效记录（设置页改 Key、用户手动重试时调用）。
  void reset() {
    _dead.clear();
    _cooldown.clear();
    _cursor = 0;
    _nextSlot = DateTime.fromMillisecondsSinceEpoch(0);
  }
}
