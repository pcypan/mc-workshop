part of 'main.dart';

extension _HomeSidebar on _HomePageState {
  /// 驾驶舱侧栏分组：覆盖全部 23 个页签（工作台 + 原 22 个功能页）。
  /// 同一入口的同类页面共用一个高亮集合（如资源下载 3/4/12/13/14）。
  // ignore: unused_element
  List<CockpitNavGroup> _cockpitGroups() => [
    CockpitNavGroup(
      label: '开始',
      icon: Icons.grid_view_outlined,
      items: [
        CockpitNavItem(
          label: '工作台',
          tab: 22,
          icon: Icons.dashboard_outlined,
          keywords: ['dashboard', 'home', '首页'],
        ),
        CockpitNavItem(
          label: '游戏中心',
          tab: 9,
          icon: Icons.sports_esports_outlined,
          keywords: ['game', 'instance', '实例'],
        ),
        CockpitNavItem(
          label: '原版游戏',
          tab: 11,
          icon: Icons.terrain_outlined,
          keywords: ['vanilla', 'install', '安装', '版本'],
        ),
        CockpitNavItem(
          label: '资源下载',
          tab: 3,
          icon: Icons.download_outlined,
          activeTabs: const {3, 4, 12, 13, 14},
          keywords: ['download', 'mod', 'resource', '下载'],
        ),
        CockpitNavItem(
          label: '下载管理',
          tab: 23,
          icon: Icons.cloud_download_outlined,
          keywords: ['download', 'task'],
        ),
        CockpitNavItem(
          label: '皮肤管理',
          tab: 25,
          icon: Icons.checkroom_outlined,
          keywords: ['skin'],
        ),
      ],
    ),
    CockpitNavGroup(
      label: '汉化',
      icon: Icons.translate_outlined,
      items: [
        CockpitNavItem(
          label: '汉化工坊',
          tab: 10,
          icon: Icons.construction_outlined,
          keywords: ['workshop', '工坊'],
        ),
        CockpitNavItem(
          label: '单文件',
          tab: 0,
          icon: Icons.description_outlined,
          keywords: ['single', 'jar'],
        ),
        CockpitNavItem(
          label: '批量',
          tab: 1,
          icon: Icons.playlist_play,
          badge: _batchCount,
          keywords: ['batch', 'jars'],
        ),
        CockpitNavItem(
          label: '整合包汉化',
          tab: 15,
          icon: Icons.translate_outlined,
          keywords: ['modpack', 'pack', '整合包'],
        ),
        CockpitNavItem(
          label: 'FTB 任务',
          tab: 18,
          icon: Icons.quiz_outlined,
          keywords: ['ftb', 'quest'],
        ),
        CockpitNavItem(
          label: 'Patchouli 手册',
          tab: 19,
          icon: Icons.menu_book_outlined,
          keywords: ['patchouli', 'book', '手册'],
        ),
        CockpitNavItem(
          label: '光影包汉化',
          tab: 20,
          icon: Icons.auto_awesome_outlined,
          keywords: ['shader', 'iris', 'optifine'],
        ),
        CockpitNavItem(
          label: '服务器插件',
          tab: 26,
          icon: Icons.extension_outlined,
          keywords: ['server', 'plugin', 'bukkit'],
        ),
        CockpitNavItem(
          label: '任务书',
          tab: 27,
          icon: Icons.menu_book_outlined,
          keywords: ['quest', 'hqm', 'bq'],
        ),
        CockpitNavItem(
          label: '脚本',
          tab: 28,
          icon: Icons.code_outlined,
          keywords: ['script', 'kubejs', 'crafttweaker', 'zs'],
        ),
        CockpitNavItem(
          label: '术语表',
          tab: 2,
          icon: Icons.language_outlined,
          keywords: ['glossary', 'term', '词库'],
        ),
        CockpitNavItem(
          label: '硬编码',
          tab: 6,
          icon: Icons.find_in_page_outlined,
          keywords: ['hardcoded', 'hardcode'],
        ),
      ],
    ),
    CockpitNavGroup(
      label: '游戏工具',
      icon: Icons.construction_outlined,
      items: [
        CockpitNavItem(
          label: '存档管理',
          tab: 16,
          icon: Icons.save_outlined,
          keywords: ['save', 'backup', '备份'],
        ),
        CockpitNavItem(
          label: 'Mod 体检',
          tab: 17,
          icon: Icons.health_and_safety_outlined,
          keywords: ['mod', 'check', 'health', '冲突'],
        ),
      ],
    ),
    CockpitNavGroup(
      label: '系统',
      icon: Icons.tune_outlined,
      items: [
        CockpitNavItem(
          label: '设置',
          tab: 7,
          icon: Icons.settings_outlined,
          keywords: ['setting', 'config'],
        ),
        CockpitNavItem(
          label: '统计',
          tab: 5,
          icon: Icons.insights_outlined,
          keywords: ['stats', 'statistics'],
        ),
        CockpitNavItem(
          label: '日志',
          tab: 8,
          icon: Icons.terminal,
          badge: _issues.length,
          keywords: ['log', 'console'],
        ),
        CockpitNavItem(
          label: '失败与诊断',
          tab: 21,
          icon: Icons.bug_report_outlined,
          badge: _failureCount,
          keywords: ['diagnostic', 'error', 'fail', '诊断'],
        ),
        CockpitNavItem(
          label: '帮助中心',
          tab: 24,
          icon: Icons.help_outline,
          keywords: ['help', 'faq', '文档'],
        ),
      ],
    ),
  ];

  /// 标题栏兜底：以后新增页签即使忘了同步 [_titles]，也不会越界灰屏。
  String _titleFor(int index) =>
      index >= 0 && index < _HomePageState._titles.length ? _HomePageState._titles[index] : '工具';
}
