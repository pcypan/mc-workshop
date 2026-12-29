part of 'main.dart';

extension _HomeNavBars on _HomePageState {
  /// 汉化区页头：效果图 19–24 共用的标题区 + 任务 / 高级内容 / 术语与规则 /
  /// 翻译服务四页签；旧任务入口（当前实例 / 单文件 / 批量 / 整合包）收进「任务」
  /// 下的对象切换条，原有 key 与页面跳转全部保留。
  Widget _localizeAreaNav(McColors c) {
    const taskTabs = {32, 0, 1, 15};
    final taskActive = taskTabs.contains(_tab);
    Widget tab(
      String label, {
      required bool active,
      Key? key,
      VoidCallback? onTap,
    }) {
      return InkWell(
        key: key,
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? c.grass : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? c.grassDeep : c.text2,
            ),
          ),
        ),
      );
    }

    Widget taskChip(String label, int tab, String key, IconData icon) {
      final active = _tab == tab;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: InkWell(
          key: Key(key),
          borderRadius: BorderRadius.circular(15),
          onTap: () => _goTab(tab),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: active ? c.grassSoft : c.card,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: active
                    ? c.grass.withValues(alpha: 0.45)
                    : c.line2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: active ? c.grassDeep : c.text2,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? c.grassDeep : c.text2,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    const advancedTabs = {18, 19, 20, 26, 27, 28, 6};
    return Container(
      decoration: BoxDecoration(
        color: c.card.withValues(alpha: 0.55),
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '汉化',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '选好对象后直接开始。扫描、预检、质检和手动导出都可以按需展开。',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: c.line2),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 7, color: c.grass),
                    const SizedBox(width: 6),
                    Text(
                      '上次任务已保存，可继续',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.text2,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              tab('任务', active: taskActive, onTap: () => _goTab(1)),
              const SizedBox(width: 22),
              tab(
                '高级内容',
                active: _tab == 30 || advancedTabs.contains(_tab),
                key: const Key('subnav_localize_advanced'),
                onTap: () => _goTab(30),
              ),
              const SizedBox(width: 22),
              tab(
                '术语与规则',
                active: _tab == 2,
                key: const Key('subnav_localize_glossary'),
                onTap: () => _goTab(2),
              ),
              const SizedBox(width: 22),
              tab(
                '翻译服务',
                active: _tab == 31,
                key: const Key('subnav_localize_settings'),
                onTap: () => _goTab(31),
              ),
            ],
          ),
          if (taskActive) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                taskChip(
                  '实例',
                  32,
                  'subnav_localize_instance',
                  Icons.sports_esports_outlined,
                ),
                taskChip(
                  'JAR 文件',
                  0,
                  'subnav_localize_single',
                  Icons.description_outlined,
                ),
                taskChip(
                  '批量 JAR',
                  1,
                  'subnav_localize_batch',
                  Icons.folder_copy_outlined,
                ),
                taskChip(
                  '整合包',
                  15,
                  'subnav_localize_modpack',
                  Icons.inventory_2_outlined,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 四区下的轻量二级导航。高级汉化工具收在一个菜单里，避免再次把 12 个
  /// 专业格式平铺回主导航；每个旧页面仍保留唯一的可达入口。
  Widget _areaNavigation(McColors c) {
    final area = _areaForTab(_tab);
    if (area == 'localize') return _localizeAreaNav(c);
    final items = <Widget>[];
    Widget link(String label, int tab, {String? key}) {
      return _AreaNavButton(
        key: key == null ? null : Key(key),
        label: label,
        active: _tab == tab,
        onTap: () => _goTab(tab),
      );
    }

    if (area == 'download') {
      items.add(link('资源中心', 3, key: 'subnav_resources'));
      items.add(link('安装游戏', 11, key: 'subnav_install_game'));
    } else if (area == 'tools') {
      items.add(link('活动与下载', 23, key: 'subnav_activity'));
      items.add(link('存档与备份', 16, key: 'subnav_saves'));
      items.add(link('打包与分发', 29, key: 'subnav_pack_share'));
      items.add(link('运行与诊断', 21, key: 'subnav_diagnostics'));
      items.add(link('统计', 5, key: 'subnav_stats'));
    } else if (area == 'localize') {
      items.add(link('单文件', 0, key: 'subnav_localize_single'));
      items.add(link('批量', 1, key: 'subnav_localize_batch'));
      items.add(link('整合包', 15, key: 'subnav_localize_modpack'));
      const advancedTabs = {18, 19, 20, 26, 27, 28, 6};
      final advancedActive = advancedTabs.contains(_tab);
      items.add(
        PopupMenuButton<int>(
          key: const Key('subnav_localize_advanced'),
          tooltip: '高级内容',
          onSelected: _goTab,
          itemBuilder: (_) => const [
            PopupMenuItem(value: 18, child: Text('FTB Quests 任务')),
            PopupMenuItem(value: 19, child: Text('Patchouli 手册')),
            PopupMenuItem(value: 20, child: Text('光影语言文件')),
            PopupMenuItem(value: 26, child: Text('服务器插件')),
            PopupMenuItem(value: 27, child: Text('BetterQuesting / HQM 任务书')),
            PopupMenuItem(value: 28, child: Text('KubeJS / CraftTweaker 脚本')),
            PopupMenuItem(value: 6, child: Text('硬编码与元数据')),
          ],
          child: Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 11),
            decoration: BoxDecoration(
              color: advancedActive ? c.grassSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  advancedActive ? '高级内容 · ${_titleFor(_tab)}' : '高级内容',
                  style: TextStyle(
                    color: advancedActive ? c.grassDeep : c.text2,
                    fontSize: 12.5,
                    fontWeight: advancedActive
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 3),
                const Icon(Icons.arrow_drop_down_rounded, size: 18),
              ],
            ),
          ),
        ),
      );
      items.add(const SizedBox(width: 6));
      items.add(link('术语与规则', 2, key: 'subnav_localize_glossary'));
      items.add(link('全局设置', 7, key: 'subnav_localize_settings'));
    }

    return Container(
      height: 43,
      decoration: BoxDecoration(
        color: c.card.withValues(alpha: 0.55),
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(mainAxisSize: MainAxisSize.min, children: items),
        ),
      ),
    );
  }
  // ignore: unused_element
  Widget _titleBar(McColors c) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: 46,
      padding: const EdgeInsets.only(left: 14, right: 8),
      decoration: BoxDecoration(
        color: c.bar,
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          // 左上角抽屉按钮：切换侧栏展开/收起（与侧栏顶部的汉堡按钮同一动作）。
          // 放在拖拽区之外，避免点击被窗口拖动吞掉。
          Tooltip(
            message: _sidebarCollapsed ? '展开侧栏' : '收起侧栏',
            child: InkWell(
              key: const Key('cockpit_drawer_toggle'),
              borderRadius: BorderRadius.circular(6),
              hoverColor: c.grassSoft.withValues(alpha: 0.45),
              onTap: _toggleSidebar,
              child: Container(
                width: 30,
                height: 28,
                alignment: Alignment.center,
                child: Icon(Icons.menu, size: 18, color: c.text2),
              ),
            ),
          ),
          const SizedBox(width: 8),
          // 标题栏主体：可拖拽移动 + 双击最大化/还原。
          // 这部分独占左侧空间，窗口控制按钮不在拖拽区内。
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
              child: Row(
                children: [
                  const McBrandMark(),
                  const SizedBox(width: 9),
                  Text(
                    'MC 汉化启动器',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: c.grassSoft,
                      border: Border.all(color: c.grass.withValues(alpha: 0.4)),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      'v$kAppVersionShort',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: c.grass,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(height: 22, width: 1, color: c.line2),
                  const SizedBox(width: 12),
                  Text(
                    _titleFor(_tab),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.text2,
                    ),
                  ),
                  const Spacer(),
                ],
              ),
            ),
          ),
          _titleButton(
            c,
            icon: isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            tooltip: isDark ? '切换到浅色主题' : '切换到深色主题',
            onPressed: _toggleTheme,
          ),
          const SizedBox(width: 2),
          _titleButton(
            c,
            icon: Icons.folder_open_outlined,
            tooltip: '打开数据目录',
            onPressed: _openDataDir,
          ),
          const SizedBox(width: 4),
          TaskCenterButton(registry: TaskRegistry.instance),
          const SizedBox(width: 4),
          // 标准窗口控制：最小化 / 最大化·还原 / 关闭。
          _WinCtrlBtn(icon: Icons.remove, tooltip: '最小化', onPressed: _minimize),
          _WinCtrlBtn(
            icon: _isMax ? Icons.filter_none : Icons.crop_square,
            tooltip: _isMax ? '向下还原' : '最大化',
            onPressed: _toggleMaximize,
          ),
          _WinCtrlBtn(
            icon: Icons.close,
            tooltip: '关闭',
            onPressed: _close,
            isClose: true,
          ),
        ],
      ),
    );
  }

  Widget _titleButton(
    McColors c, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        hoverColor: c.grassSoft.withValues(alpha: 0.45),
        onTap: onPressed,
        child: Container(
          width: 30,
          height: 28,
          alignment: Alignment.center,
          child: Icon(icon, size: 16, color: c.text2),
        ),
      ),
    );
  }
}
