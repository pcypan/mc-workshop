/// 用文件 SHA1 反查 Modrinth 项目身份。
///
/// 用途：翻译前原版 jar 的哈希与官方一致，此时查一次拿到 project id / 项目
/// 英文名并写入 resource_names.json；翻译后哈希失效也不影响，因为后续改按文件名/
/// modId 查表。网络失败、查不到、非 Modrinth 托管的 mod 一律静默跳过。
///
/// HTTP client 走 [newHttpClient]，测试可经 setHttpClientFactoryForTesting 注入。
library;

import 'dart:convert';

import 'http_client.dart' show newHttpClient;

const String _kApi = 'https://api.modrinth.com/v2';

/// 一次哈希查询的结果。
class ModrinthIdentity {
  final String projectId; // 项目 id（base62）
  final String english; // 项目 title（英文名）
  final String slug; // 项目 slug
  const ModrinthIdentity({
    required this.projectId,
    this.english = '',
    this.slug = '',
  });
}

/// 批量版本查询：POST /version_files，body 为 {hashes, algorithm}，
/// 返回 `sha1(小写) → ModrinthIdentity`。单次请求完成整批，失败时返回空 map。
///
/// [projectTitles] 为 true 时会再按 project id 拉一次 /project/{id} 取 title；
/// 默认 false 只拿 project id（省一次请求）。调用方可视需要开启。
Future<Map<String, ModrinthIdentity>> lookupModrinthVersions(
  Iterable<String> sha1s, {
  bool fetchTitles = true,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final hashes = sha1s
      .map((s) => s.trim().toLowerCase())
      .where((s) => RegExp(r'^[0-9a-f]{40}$').hasMatch(s))
      .toSet()
      .toList();
  if (hashes.isEmpty) return const {};

  try {
    final r = await newHttpClient()
        .post(
          Uri.parse('$_kApi/version_files'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'hashes': hashes, 'algorithm': 'sha1'}),
        )
        .timeout(timeout);
    if (r.statusCode != 200) return const {};
    final decoded = jsonDecode(r.body);
    if (decoded is! Map) return const {};

    final out = <String, ModrinthIdentity>{};
    final projectIds = <String>{};
    decoded.forEach((key, value) {
      if (value is! Map) return;
      final pid = '${value['project_id'] ?? ''}';
      if (pid.isEmpty) return;
      final h = '$key'.toLowerCase();
      out[h] = ModrinthIdentity(projectId: pid);
      projectIds.add(pid);
    });
    if (out.isEmpty) return const {};

    if (fetchTitles && projectIds.isNotEmpty) {
      await _fillTitles(out, projectIds, timeout: timeout);
    }
    return out;
  } catch (_) {
    return const {};
  }
}

Future<void> _fillTitles(
  Map<String, ModrinthIdentity> out,
  Set<String> projectIds, {
  required Duration timeout,
}) async {
  // 串行 + 限量，避免对公开 API 造成压力；拿不到 title 不影响 project id 留存。
  var n = 0;
  for (final pid in projectIds) {
    if (n++ >= 24) break;
    try {
      final r = await newHttpClient()
          .get(Uri.parse('$_kApi/project/$pid'))
          .timeout(timeout);
      if (r.statusCode != 200) continue;
      final decoded = jsonDecode(r.body);
      if (decoded is! Map) continue;
      final title = '${decoded['title'] ?? ''}';
      final slug = '${decoded['slug'] ?? ''}';
      // ModrinthIdentity 字段 final：同 projectId 的条目用带 title 的新对象替换。
      for (final k in out.keys.where((k) => out[k]!.projectId == pid).toList()) {
        out[k] = ModrinthIdentity(projectId: pid, english: title, slug: slug);
      }
    } catch (_) {
      // 单个项目 title 失败不影响其余。
    }
  }
}
