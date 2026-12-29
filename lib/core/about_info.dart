/// 品牌与「关于」信息：全站统一口径，供标题栏 / 设置页 / 测试共用。
///
/// 与同名纯汉化产品拉开认知：强调「启动 · 下载 · 整合包 · 汉化」一站式。
library;

part 'about_brand.dart';
part 'about_changelog_1.dart';
part 'about_changelog_2.dart';
part 'about_changelog_3.dart';
part 'about_changelog_4.dart';
part 'about_changelog_5.dart';

/// 一条更新记录。
class ChangeEntry {
  final String version;
  final String date;
  final String notes;

  const ChangeEntry({
    required this.version,
    required this.date,
    required this.notes,
  });
}

/// 近期更新日志（内置，离线可看，体现持续维护）。
const List<ChangeEntry> kChangelog = [
  ..._kChangelog1,
  ..._kChangelog2,
  ..._kChangelog3,
  ..._kChangelog4,
  ..._kChangelog5,
];
