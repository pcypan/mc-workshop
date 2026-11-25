/// 匿名使用统计：只回答"有多少台设备在用它"，不收集任何身份信息。
///
/// 隐私设计：
/// - 设备 ID 是本机首次运行时随机生成的 UUID（Random.secure），不含硬件/账号信息；
/// - 服务端只保存这些随机 ID 的集合，对外只暴露去重后的数量；
/// - 不记录 IP、时间、IP 归属、访问日志；用户在设置页可一键关闭上报。
///
/// 纯 Dart 实现，联网与文件 IO 均可注入以便单测。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// 统计服务根地址（含平台 sharecode）。仅用于匿名计数，不含用户数据。
const String kUsageStatsBaseUrl =
    'https://mc-workshop-usage.app.workbuddy.host';
const String kUsageStatsShareCode = 'sharecode=3EWA537EEZ';

/// 设备 ID 文件名（放在数据目录，随 userdata 走）。
const String kDeviceIdFileName = 'device_id.txt';

/// 读取或创建匿名设备 ID。文件不存在时用安全随机数生成 UUID v4 并落盘。
/// 传入 dataDir 明确存储位置；注入 [fileFactory] 便于单测。
String getOrCreateDeviceId(
  String dataDir, {
  File Function(String path)? fileFactory,
  Random? random,
}) {
  final makeFile = fileFactory ?? File.new;
  final path = '$dataDir${Platform.pathSeparator}$kDeviceIdFileName';
  final f = makeFile(path);
  try {
    if (f.existsSync()) {
      final existing = f.readAsStringSync().trim();
      if (_isValidId(existing)) return existing;
    }
  } catch (_) {
    // 读失败就重新生成，不影响主流程
  }
  final rnd = random ?? Random.secure();
  final id = _uuidV4(rnd);
  try {
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(id);
  } catch (_) {
    // 写失败仍返回本次生成的 ID（本次会话可用，只是不持久）
  }
  return id;
}

/// 简单校验 ID 形态，防止文件内容损坏导致上报被服务端拒绝。
bool _isValidId(String s) =>
    RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(s);

String _uuidV4(Random rnd) {
  // 32 个十六进制字符，按 8-4-4-4-12 分组；version nibble = 4。
  final hex = '0123456789abcdef';
  final buf = StringBuffer();
  for (var i = 0; i < 32; i++) {
    if (i == 12) {
      buf.write('4');
    } else {
      buf.write(hex[rnd.nextInt(16)]);
    }
  }
  final s = buf.toString();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-'
      '${s.substring(16, 20)}-${s.substring(20)}';
}

/// 底层：GET 一个 JSON 接口，返回解码后的 Map。可注入 [fetch] 便于单测。
Future<Map<String, dynamic>> _getJson(
  String url, {
  Future<String> Function(Uri, Duration)? fetch,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final uri = Uri.parse(url);
  final fetchFn = fetch ?? _httpGet;
  final body = await fetchFn(uri, timeout);
  final data = jsonDecode(body);
  if (data is! Map<String, dynamic>) {
    throw const FormatException('统计接口返回格式不对');
  }
  return data;
}

Future<String> _httpGet(Uri uri, Duration timeout) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    final resp = await req.close().timeout(timeout);
    // Body 读取也必须带超时：服务端连上后挂起不发数据时，
    // 仅靠 getUrl/close 的 timeout 无法让 join() 退出，会永久卡住调用方。
    final body = await utf8.decoder.bind(resp).join().timeout(timeout);
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    return body;
  } finally {
    client.close();
  }
}

/// 上报一个匿名设备。返回服务端去重后的总数；失败抛异常由调用方吞掉。
Future<int> reportDevice(
  String deviceId, {
  Future<String> Function(Uri, Duration)? fetch,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final data = await _getJson(
    '$kUsageStatsBaseUrl/hit?id=$deviceId&$kUsageStatsShareCode',
    fetch: fetch,
    timeout: timeout,
  );
  return (data['count'] as num?)?.toInt() ?? 0;
}

/// 读取当前匿名设备总数。失败抛异常由调用方处理。
Future<int> fetchUsageCount({
  Future<String> Function(Uri, Duration)? fetch,
  Duration timeout = const Duration(seconds: 6),
}) async {
  final data = await _getJson(
    '$kUsageStatsBaseUrl/count?$kUsageStatsShareCode',
    fetch: fetch,
    timeout: timeout,
  );
  return (data['count'] as num?)?.toInt() ?? 0;
}
