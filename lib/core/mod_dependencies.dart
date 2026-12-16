/// 模组依赖解析：安装前展示某个 Mod 需要的前置，并支持一键补齐。
///
/// - Modrinth：项目详情 `/v2/project/{id}` 带 `dependencies` 数组，
///   每项含 `project_id` / `dependency_type`；再用 `/v2/projects?ids=[...]`
///   批量换标题（一次请求，不逐个打）。免 API key。
/// - CurseForge：官方依赖端点需要 API key，本项目走免 key 镜像，
///   镜像不提供依赖数据，因此返回空并给出说明，UI 明确提示用户自行核对前置。
library;

import 'dart:convert';

import 'http_client.dart' show newHttpClient;
import '../launcher/download_manager.dart' show DownloadManager;
import '../launcher/download_registry.dart' show DownloadSession;
import '../launcher/mod_center.dart'
    show CenterItem, CenterKind, fetchCenterFiles, downloadCenterFile, pickCenterFile;

const _mrApi = 'https://api.modrinth.com/v2';
const _ua = {
  'User-Agent': 'MCModLocalizer/4.0 (dependency check)',
  'Accept': 'application/json',
};

/// 一条依赖关系。
class ModDependency {
  final String id;
  final String title;

  /// required / optional / incompatible / embedded（Modrinth dependency_type）。
  final String type;
  final String platform;

  const ModDependency({
    required this.id,
    required this.title,
    required this.type,
    required this.platform,
  });

  bool get isRequired => type == 'required';
  bool get isIncompatible => type == 'incompatible';

  String get typeLabel => switch (type) {
        'required' => '必需前置',
        'optional' => '可选',
        'incompatible' => '冲突',
        'embedded' => '已内嵌',
        _ => type,
      };
}

/// 依赖查询结果。[note] 用于向用户说明为何某些平台没有依赖数据。
class ModDependencyResult {
  final List<ModDependency> items;
  final String note;

  const ModDependencyResult({this.items = const [], this.note = ''});

  List<ModDependency> get required =>
      items.where((d) => d.isRequired).toList();
}

/// 纯函数：解析 Modrinth 项目详情里的 dependencies 数组为 (id, type) 列表。
/// 过滤掉空 id 和 incompatible 之外的未知类型也保留，交给 UI 用 typeLabel 兜底。
List<(String, String)> parseModrinthDependencies(dynamic raw) {
  if (raw is! List) return const [];
  final out = <(String, String)>[];
  for (final d in raw.whereType<Map<String, dynamic>>()) {
    final id = '${d['project_id'] ?? ''}';
    if (id.isEmpty) continue;
    final type = '${d['dependency_type'] ?? 'required'}';
    // 同一个 id 可能因版本不同出现多次，去重保留首次。
    if (out.any((x) => x.$1 == id)) continue;
    out.add((id, type));
  }
  return out;
}

Future<dynamic> _getJson(String url) async {
  final client = newHttpClient();
  try {
    final r = await client
        .get(Uri.parse(url), headers: _ua)
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    return jsonDecode(utf8.decode(r.bodyBytes));
  } finally {
    client.close();
  }
}

/// 拉取一个 Mod 的依赖清单。
/// Modrinth 走详情 + 批量标题；其他平台返回说明性的 note。
Future<ModDependencyResult> fetchModDependencies(CenterItem item) async {
  if (item.platform == 'mcmod') {
    return const ModDependencyResult(
        note: 'MC百科为资料站，依赖信息请到其网页查看');
  }
  if (item.platform != 'modrinth' || item.id.isEmpty) {
    return const ModDependencyResult(
        note: 'CurseForge 免 key 镜像不提供依赖数据，请自行核对前置 Mod');
  }
  try {
    final detail = await _getJson('$_mrApi/project/${item.id}');
    final pairs = parseModrinthDependencies(
        detail is Map ? detail['dependencies'] : null);
    if (pairs.isEmpty) return const ModDependencyResult();

    final ids = pairs.map((p) => p.$1).toList();
    final titles = <String, String>{};
    // Modrinth /projects?ids=["a","b"] 一次批量换标题。
    final idsJson = jsonEncode(ids);
    try {
      final projects = await _getJson(
          '$_mrApi/projects?ids=${Uri.encodeQueryComponent(idsJson)}');
      if (projects is List) {
        for (final p in projects.whereType<Map<String, dynamic>>()) {
          final pid = '${p['id'] ?? ''}';
          if (pid.isEmpty) continue;
          titles[pid] = '${p['title'] ?? pid}';
        }
      }
    } catch (_) {
      // 批量标题失败不影响依赖本身，用 id 兜底显示。
    }
    return ModDependencyResult(
      items: [
        for (final (id, type) in pairs)
          ModDependency(
            id: id,
            title: titles[id] ?? id,
            type: type,
            platform: 'modrinth',
          ),
      ],
    );
  } catch (e) {
    return ModDependencyResult(note: '依赖查询失败：$e');
  }
}

/// 把一个依赖 Mod 安装到目标目录：拉版本列表 → 选兼容版本 → 下载。
/// 复用下载中心的同一套链路（镜像 + SHA1 校验），不重复实现。
Future<String> installDependency(
  ModDependency dep, {
  required String targetDir,
  required CenterKind kind,
  String gameVersion = '',
  String loader = '',
  void Function(String)? onLog,
  DownloadManager? manager,
  void Function(DownloadSession session)? onSessionReady,
}) async {
  final probe = CenterItem(
    platform: 'modrinth',
    id: dep.id,
    title: dep.title,
    projectType: switch (kind) {
      CenterKind.modpack => 'modpack',
      CenterKind.resourcepack => 'resourcepack',
      CenterKind.shader => 'shader',
      CenterKind.datapack => 'datapack',
      _ => 'mod',
    },
  );
  final files = await fetchCenterFiles(probe);
  final picked = pickCenterFile(files,
      gameVersion: gameVersion, loader: loader);
  if (picked == null) throw Exception('${dep.title} 没有可用版本');
  final out = await downloadCenterFile(
    picked,
    targetDir,
    manager: manager,
    onSessionReady: onSessionReady,
  );
  onLog?.call('前置已安装：${dep.title} → $out');
  return out;
}
