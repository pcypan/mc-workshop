/// 原版版本清单的分组规则（对齐 PCL 下载栏）。
///
/// Mojang version_manifest_v2 的 type 字段只有：
/// release / snapshot / old_release / old_snapshot / old_beta / old_alpha。
/// 愚人节版本（如 20w14infinite、24w14potato、25w14craftmine）type 仍是
/// snapshot 或 release，靠 id 白名单 + 特征识别，PCL 也用类似规则。
library;

import 'downloader.dart' show RemoteVersion;

/// PCL 下载栏的四个分组。
enum VanillaGroup { release, snapshot, ancient, aprilFools }

extension VanillaGroupX on VanillaGroup {
  String get label => switch (this) {
        VanillaGroup.release => '正式版',
        VanillaGroup.snapshot => '预览版',
        VanillaGroup.ancient => '远古版',
        VanillaGroup.aprilFools => '愚人节版',
      };
}

/// 已知的愚人节 / 特殊版本 id（PCL 口径）。
const Set<String> kAprilFoolsIds = {
  '2.0',
  '1.RV-Pre1',
  '3D Shareware v1.34',
  '20w14infinite',
  '22w13oneBlockAtATime',
  '23w13a_or_b',
  '24w14potato',
  '25w14craftmine',
};

/// 愚人节版识别：白名单 + 常见 id 特征（兼容未来新版本）。
bool isAprilFoolsVersion(String id) {
  if (kAprilFoolsIds.contains(id)) return true;
  final lower = id.toLowerCase();
  // PCL 惯例：带 infinite / potato / craftmine / oneblock / a_or_b 的快照。
  return lower.contains('infinite') ||
      lower.contains('potato') ||
      lower.contains('craftmine') ||
      lower.contains('oneblock') ||
      lower.contains('a_or_b');
}

/// 按 PCL 口径给一条版本归类。
VanillaGroup vanillaGroupOf(RemoteVersion v) {
  if (isAprilFoolsVersion(v.id)) return VanillaGroup.aprilFools;
  final t = v.type.toLowerCase();
  if (t == 'release') return VanillaGroup.release;
  if (t == 'snapshot') return VanillaGroup.snapshot;
  // old_release / old_snapshot / old_beta / old_alpha 及未知类型都归远古版，
  // 避免 manifest 新增类型时把版本丢掉。
  return VanillaGroup.ancient;
}

/// 把清单按四组归类（保持清单原有顺序，每组内由新到旧）。
Map<VanillaGroup, List<RemoteVersion>> groupVanillaVersions(
  Iterable<RemoteVersion> versions,
) {
  final out = <VanillaGroup, List<RemoteVersion>>{
    for (final g in VanillaGroup.values) g: <RemoteVersion>[],
  };
  for (final v in versions) {
    out[vanillaGroupOf(v)]!.add(v);
  }
  return out;
}

/// 最新正式版 / 最新快照：清单本身已按新到旧排序，取每组第一条。
(RemoteVersion?, RemoteVersion?) latestReleaseAndSnapshot(
  Iterable<RemoteVersion> versions,
) {
  RemoteVersion? release;
  RemoteVersion? snapshot;
  for (final v in versions) {
    final g = vanillaGroupOf(v);
    if (g == VanillaGroup.release) {
      release ??= v;
    } else if (g == VanillaGroup.snapshot) {
      snapshot ??= v;
    }
    if (release != null && snapshot != null) break;
  }
  return (release, snapshot);
}

/// 格式化发布日期为 yyyy-MM-dd，缺失返回空串。
String formatReleaseDate(DateTime? t) {
  if (t == null) return '';
  return '${t.year}-${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';
}
