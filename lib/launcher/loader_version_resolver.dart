/// 按 MC 版本自动解析「最新可用加载器版本」。
///
/// Fabric / Quilt 由 `installFabricLike` 自己查 meta，无需本模块；
/// Forge / NeoForge 的安装器必须指定版本号，这里从官方元数据取推荐版。
/// 解析函数均为纯函数，便于单测；网络失败返回 null，由调用方给出提示。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'loader_missing_check.dart' show ModLoaderKind;

const Map<String, String> _ua = {'User-Agent': 'MCWorkshop/1.7.17'};

/// 从 Minecraft 版本推算 NeoForge 版本号前缀。
///
/// NeoForge 的版本号与 MC 版本是错位映射：MC 1.21.1 → 21.1.x，
/// MC 1.20.6 → 20.6.x，MC 1.21.4 → 21.4.x。
/// 即「去掉 MC 版本的第一段 1，取后两段」，只有两段时取次段。
String? neoForgeVersionPrefix(String mcVersion) {
  final parts = mcVersion.trim().split('.');
  if (parts.length < 2) return null;
  final minor = int.tryParse(parts[1]);
  if (minor == null) return null;
  if (parts.length >= 3) {
    final patch = int.tryParse(parts[2]);
    if (patch == null) return null;
    return '$minor.$patch.';
  }
  return '$minor.';
}

/// 从 NeoForge 的 maven-metadata.xml 里抽出全部版本号。
List<String> parseNeoForgeVersions(String xml) {
  return RegExp(r'<version>([^<]+)</version>')
      .allMatches(xml)
      .map((m) => m.group(1)!.trim())
      .where((v) => v.isNotEmpty)
      .toList();
}

/// 从 Forge 官方 promotions_slim.json 里取该 MC 版本的推荐/最新加载器版本。
String? parseForgeRecommended(String body, String mcVersion) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    final promos = decoded['promos'];
    if (promos is! Map) return null;
    final v = mcVersion.trim();
    for (final key in ['$v-recommended', '$v-latest', '$v-preferred']) {
      final value = promos[key];
      if (value is String && value.isNotEmpty && value != '-') return value;
    }
  } catch (_) {}
  return null;
}

/// 从 Forge 的 maven-metadata.xml 里抽出适配 [mcVersion] 的加载器版本。
///
/// Forge maven 的版本形如 `1.20.1-47.4.0`，这里去掉 MC 前缀只保留
/// `47.4.0`，与安装器参数口径一致。
List<String> parseForgeVersions(String xml, String mcVersion) {
  final prefix = '${mcVersion.trim()}-';
  if (prefix == '-') return const [];
  return parseNeoForgeVersions(xml)
      .where((v) => v.startsWith(prefix) && v.length > prefix.length)
      .map((v) => v.substring(prefix.length))
      .toList();
}

/// 从 Fabric / Quilt meta 的 loader 列表 JSON 里抽出全部加载器版本。
List<String> parseFabricLikeLoaderVersions(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! List) return const [];
    final out = <String>[];
    for (final item in decoded) {
      if (item is! Map) continue;
      final loader = item['loader'];
      if (loader is! Map) continue;
      final version = '${loader['version'] ?? ''}'.trim();
      if (version.isNotEmpty) out.add(version);
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// 版本号按数字段倒序排序：最新版排最前，便于直接作为候选项展示。
List<String> sortLoaderVersionsNewestFirst(Iterable<String> versions) {
  final list = versions.where((v) => v.trim().isNotEmpty).toSet().toList();
  int cmpPart(String a, String b) {
    final na = int.tryParse(a);
    final nb = int.tryParse(b);
    if (na != null && nb != null) return na.compareTo(nb);
    if (na != null) return 1;
    if (nb != null) return -1;
    return a.compareTo(b);
  }

  int cmpVersion(String a, String b) {
    final pa = a.split(RegExp(r'[.+\-_]'));
    final pb = b.split(RegExp(r'[.+\-_]'));
    final n = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < n; i++) {
      final x = i < pa.length ? pa[i] : '0';
      final y = i < pb.length ? pb[i] : '0';
      final c = cmpPart(x, y);
      if (c != 0) return c;
    }
    return a.compareTo(b);
  }

  list.sort((a, b) => cmpVersion(b, a));
  return list;
}

/// 解析 [kind] 对应、适配 [mcVersion] 的最新加载器版本。
///
/// Fabric / Quilt 返回 null 表示「无需指定，安装函数会自动选最新」；
/// 网络失败或没有适配版本也返回 null，由 UI 提示用户手动选择。
Future<String?> resolveLoaderVersion(
  ModLoaderKind kind,
  String mcVersion, {
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  try {
    if (kind == ModLoaderKind.forge) {
      final r = await c
          .get(
            Uri.parse(
              'https://files.minecraftforge.net/net/minecraftforge/forge/'
              'promotions_slim.json',
            ),
            headers: _ua,
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) return null;
      return parseForgeRecommended(utf8.decode(r.bodyBytes), mcVersion);
    }
    if (kind == ModLoaderKind.neoForge) {
      final prefix = neoForgeVersionPrefix(mcVersion);
      if (prefix == null) return null;
      // 官方 maven 在部分网络下不可达，BMCLAPI 镜像与安装函数同源，优先回退。
      for (final base in const [
        'https://maven.neoforged.net/releases',
        'https://bmclapi2.bangbang93.com/maven',
      ]) {
        try {
          final r = await c
              .get(
                Uri.parse('$base/net/neoforged/neoforge/maven-metadata.xml'),
                headers: _ua,
              )
              .timeout(const Duration(seconds: 20));
          if (r.statusCode != 200) continue;
          final versions = parseNeoForgeVersions(utf8.decode(r.bodyBytes))
              .where((v) => v.startsWith(prefix) && !v.contains('-'))
              .toList();
          if (versions.isNotEmpty) return versions.last;
        } catch (_) {
          // 换下一个源继续试。
        }
      }
      return null;
    }
    return null;
  } catch (_) {
    return null;
  } finally {
    if (client == null) c.close();
  }
}

/// 列出 [kind] 对应、适配 [mcVersion] 的全部加载器版本（最新在前）。
///
/// 网络失败或没有可用版本返回空列表，由 UI 给出重试提示。
Future<List<String>> listLoaderVersions(
  ModLoaderKind kind,
  String mcVersion, {
  http.Client? client,
}) async {
  final c = client ?? http.Client();
  try {
    if (kind == ModLoaderKind.forge) {
      for (final base in const [
        'https://maven.minecraftforge.net',
        'https://bmclapi2.bangbang93.com/maven',
      ]) {
        try {
          final r = await c
              .get(
                Uri.parse('$base/net/minecraftforge/forge/maven-metadata.xml'),
                headers: _ua,
              )
              .timeout(const Duration(seconds: 20));
          if (r.statusCode != 200) continue;
          final versions = parseForgeVersions(
            utf8.decode(r.bodyBytes),
            mcVersion,
          );
          if (versions.isNotEmpty) {
            return sortLoaderVersionsNewestFirst(versions);
          }
        } catch (_) {
          // 换下一个源继续试。
        }
      }
      return const [];
    }
    if (kind == ModLoaderKind.neoForge) {
      final prefix = neoForgeVersionPrefix(mcVersion);
      if (prefix == null) return const [];
      for (final base in const [
        'https://maven.neoforged.net/releases',
        'https://bmclapi2.bangbang93.com/maven',
      ]) {
        try {
          final r = await c
              .get(
                Uri.parse('$base/net/neoforged/neoforge/maven-metadata.xml'),
                headers: _ua,
              )
              .timeout(const Duration(seconds: 20));
          if (r.statusCode != 200) continue;
          final versions = parseNeoForgeVersions(utf8.decode(r.bodyBytes))
              .where((v) => v.startsWith(prefix) && !v.contains('-'))
              .toList();
          if (versions.isNotEmpty) {
            return sortLoaderVersionsNewestFirst(versions);
          }
        } catch (_) {
          // 换下一个源继续试。
        }
      }
      return const [];
    }
    if (kind == ModLoaderKind.fabric || kind == ModLoaderKind.quilt) {
      final metaBase = kind == ModLoaderKind.quilt
          ? 'https://meta.quiltmc.org/v3'
          : 'https://meta.fabricmc.net/v2';
      final r = await c
          .get(
            Uri.parse('$metaBase/versions/loader/${mcVersion.trim()}'),
            headers: _ua,
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) return const [];
      final versions = parseFabricLikeLoaderVersions(utf8.decode(r.bodyBytes));
      return sortLoaderVersionsNewestFirst(versions);
    }
    return const [];
  } catch (_) {
    return const [];
  } finally {
    if (client == null) c.close();
  }
}
