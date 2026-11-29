/// 工作台（驾驶舱）主页布局：卡片显隐 / 顺序 / 命名预设。
///
/// 纯 Dart，随 AppConfig 一起存进 config.json，天然纳入配置备份白名单。
/// 只读容错：未知卡片 id 会被忽略，缺字段回退默认布局。
library;

/// 全部可布局卡片 id 与默认顺序。
const List<String> kDashboardCardIds = [
  'metric_builtin',
  'metric_mine',
  'metric_tasks',
  'metric_java',
  'quick_start',
  'panel_tasks',
  'panel_games',
];

const Map<String, String> kDashboardCardLabels = {
  'metric_builtin': '内置词条指标',
  'metric_mine': '我的词条指标',
  'metric_tasks': '后台任务指标',
  'metric_java': 'Java 环境指标',
  'quick_start': '快速开始入口',
  'panel_tasks': '最近任务面板',
  'panel_games': '游戏实例面板',
};

/// 一套卡片布局。[order] 是完整卡片顺序，[hidden] 是要隐藏的卡片。
class DashboardLayout {
  DashboardLayout({
    List<String>? order,
    List<String>? hidden,
  })  : order = _normalizeOrder(order),
        hidden = _normalizeHidden(hidden);

  final List<String> order;
  final List<String> hidden;

  static List<String> _normalizeOrder(List<String>? input) {
    if (input == null || input.isEmpty) return List<String>.from(kDashboardCardIds);
    final seen = <String>{};
    final out = <String>[];
    for (final id in input) {
      if (kDashboardCardIds.contains(id) && seen.add(id)) out.add(id);
    }
    // 新版本增加的卡片补到末尾，避免旧配置永久看不到。
    for (final id in kDashboardCardIds) {
      if (seen.add(id)) out.add(id);
    }
    return out;
  }

  static List<String> _normalizeHidden(List<String>? input) {
    if (input == null || input.isEmpty) return const <String>[];
    return input.where(kDashboardCardIds.contains).toSet().toList();
  }

  factory DashboardLayout.defaults() => DashboardLayout();

  bool isVisible(String id) => !hidden.contains(id);

  /// 按当前顺序返回可见卡片 id。
  List<String> get visibleCards =>
      order.where(isVisible).toList(growable: false);

  DashboardLayout copyWith({
    List<String>? order,
    List<String>? hidden,
  }) =>
      DashboardLayout(
        order: order ?? this.order,
        hidden: hidden ?? this.hidden,
      );

  DashboardLayout toggle(String id) {
    if (!kDashboardCardIds.contains(id)) return this;
    final next = hidden.contains(id)
        ? hidden.where((e) => e != id).toList()
        : [...hidden, id];
    return copyWith(hidden: next);
  }

  DashboardLayout move(String id, int delta) {
    final i = order.indexOf(id);
    if (i < 0) return this;
    final j = (i + delta).clamp(0, order.length - 1);
    if (i == j) return this;
    final next = List<String>.from(order);
    next.removeAt(i);
    next.insert(j, id);
    return copyWith(order: next);
  }

  Map<String, dynamic> toJson() => {
        'order': order,
        'hidden': hidden,
      };

  factory DashboardLayout.fromJson(Map<String, dynamic> json) => DashboardLayout(
        order: (json['order'] as List?)?.whereType<String>().toList(),
        hidden: (json['hidden'] as List?)?.whereType<String>().toList(),
      );
}

/// 一个命名布局预设。
class DashboardPreset {
  const DashboardPreset({
    required this.name,
    required this.layout,
  });

  final String name;
  final DashboardLayout layout;

  Map<String, dynamic> toJson() => {
        'name': name,
        'layout': layout.toJson(),
      };

  factory DashboardPreset.fromJson(Map<String, dynamic> json) => DashboardPreset(
        name: (json['name'] as String?) ?? '未命名',
        layout: json['layout'] is Map
            ? DashboardLayout.fromJson(Map<String, dynamic>.from(json['layout'] as Map))
            : DashboardLayout.defaults(),
      );
}

/// 三套内置预设：全览 / 汉化优先 / 游戏优先。
List<DashboardPreset> builtinDashboardPresets() => [
      DashboardPreset(
        name: '全览',
        layout: DashboardLayout.defaults(),
      ),
      DashboardPreset(
        name: '汉化优先',
        layout: DashboardLayout(
          order: [
            'quick_start',
            'metric_builtin',
            'metric_mine',
            'metric_tasks',
            'panel_tasks',
            'metric_java',
            'panel_games',
          ],
          hidden: const ['panel_games'],
        ),
      ),
      DashboardPreset(
        name: '游戏优先',
        layout: DashboardLayout(
          order: [
            'quick_start',
            'panel_games',
            'metric_java',
            'metric_tasks',
            'panel_tasks',
            'metric_builtin',
            'metric_mine',
          ],
          hidden: const ['metric_builtin', 'metric_mine'],
        ),
      ),
    ];
