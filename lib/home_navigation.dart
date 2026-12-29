part of 'main.dart';

extension _HomeNavigation on _HomePageState {
  /// 统一切页入口：切 tab 时重播淡入动画，给出可见的切换反馈。
  /// 首次访问的目标页在这里登记，下一次 build 才真正创建它的 widget。
  void _goTab(int index) {
    if (index == 22) {
      // 从皮肤库或创作页回到首页时重新读取当前皮肤；不重建 WebView。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _homeKey.currentState?.refreshSkin();
      });
    }
    if (index == _tab) return;
    _refreshUi(() {
      _builtTabs.add(index);
      _tab = index;
    });
    _pageCtrl.forward(from: 0);
  }

  /// 定稿四区主导航的归属。一个旧页面只属于一个一级区，二级入口再负责
  /// 直达；全局设置与帮助由顶栏固定图标进入，不与业务模块争抢层级。
  String? _areaForTab(int tab) {
    // 9 是启动器宿主页：独立联机视图高亮「联机」，其余（首页/工作台）归「启动」。
    if (tab == 9) {
      return (_launcherKey.currentState?.standaloneMultiplayerUi ?? false)
          ? 'multiplayer'
          : 'launch';
    }
    if (const {22, 25}.contains(tab)) return 'launch';
    if (const {3, 4, 12, 13, 14, 11}.contains(tab)) return 'download';
    if (const {
      0,
      1,
      15,
      18,
      19,
      20,
      26,
      27,
      28,
      2,
      6,
      30,
      31,
      32,
    }.contains(tab)) {
      return 'localize';
    }
    if (const {23, 16, 17, 5, 8, 21, 29}.contains(tab)) return 'tools';
    return null;
  }

  void _goArea(String area) {
    switch (area) {
      case 'launch':
        _goTab(22);
      case 'download':
        _goTab(3);
      case 'multiplayer':
        final launcher = _launcherKey.currentState;
        if (launcher == null) {
          _goTab(9);
          return;
        }
        final wasOnLauncher = _tab == 9;
        launcher.enterStandaloneMultiplayerFromHome();
        if (wasOnLauncher) {
          // 已在启动器宿主页（工作台/账户页）时 _goTab 会提前返回，
          // 手动重建外壳让顶栏高亮立即切到「联机」。
          _refreshUi(() {});
          _pageCtrl.forward(from: 0);
        } else {
          _goTab(9);
        }
      case 'localize':
        _goTab(1);
      case 'tools':
        _goTab(23);
    }
  }

  /// 首页「编辑外观 / 皮肤工坊」直接打开既有创作页的对应路径，不复制
  /// 任何生成、换色或手绘逻辑。返回首页后刷新真实 3D 舞台。
  Future<void> _openSkinCraft(SkinCraftStartMode mode) async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => SkinCraftPage(
          cfg: _cfg,
          onLog: _logMsg,
          onWarn: _warnMsg,
          onSaved: () => _homeKey.currentState?.refreshSkin(),
          startMode: mode,
          autoOpenEditor: mode == SkinCraftStartMode.edit,
          onOpenAccount: () {
            _launcherKey.currentState?.showAccountPage();
            _goTab(9);
          },
        ),
      ),
    );
    if (!mounted) return;
    if (result == 'library') {
      _openSkinLibrary();
    }
    await _homeKey.currentState?.refreshSkin();
  }

  void _openSkinLibrary() => _goTab(25);

  LaunchHomeSnapshot _homeSnapshot() {
    final state = _launcherKey.currentState;
    final inst = state?.currentInstance;
    final username = _resourceStore.username.trim();
    if (inst == null) {
      return LaunchHomeSnapshot(
        username: username,
        instanceName: '',
        instanceMeta: '尚未选择游戏实例',
        ready: false,
        running: state?.homeRunning ?? false,
        preparing: state?.homePreparing ?? false,
        preparationMessage: state?.homePreparationMessage ?? '',
      );
    }
    return LaunchHomeSnapshot(
      username: username,
      instanceName: state?.selectedInstanceTitle ?? inst.displayName,
      instanceMeta: state?.selectedInstanceMeta ?? '',
      ready: inst.launchable,
      running: state?.homeRunning ?? false,
      preparing: state?.homePreparing ?? false,
      preparationMessage: state?.homePreparationMessage ?? '',
    );
  }

  /// 驾驶舱侧栏：212px ↔ 56px。
  void _toggleSidebar() =>
      _refreshUi(() => _sidebarCollapsed = !_sidebarCollapsed);

  /// 侧栏分组：点标题单独展开/收起，互不影响。
  // ignore: unused_element
  void _toggleGroup(int group) {
    _refreshUi(() {
      _expandedGroups = _expandedGroups.contains(group)
          ? _expandedGroups.difference({group})
          : {..._expandedGroups, group};
    });
  }
}
