part of 'main.dart';

extension _HomeChrome on _HomePageState {
  /// 壁纸层：直接铺图，不做高斯模糊（毛玻璃已移除）。
  /// 文字对比度由上层遮罩的透明度控制，壁纸不再被模糊成色块。
  Widget _wallpaperLayer() => Image.file(
    File(_cfg.wallpaperPath),
    fit: BoxFit.cover,
    gaplessPlayback: true,
  );
  bool _areaNeedsSecondaryNav(int tab) {
    final area = _areaForTab(tab);
    return area == 'download' || area == 'localize' || area == 'tools';
  }

  /// 定稿主外壳：蓝色顶栏只保留启动、下载、汉化、工具四区，设置与帮助
  /// 固定在右侧。旧侧栏不再常驻，也不再出现两个折叠按钮或两个主题按钮。
  Widget _modernTitleBar(McColors c) {
    final area = _areaForTab(_tab);
    Widget areaButton(String id, IconData icon, String label) {
      final active = area == id;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: TextButton.icon(
          key: Key('top_area_$id'),
          onPressed: () => _goArea(id),
          icon: Icon(icon, size: 21),
          label: Text(label),
          style: TextButton.styleFrom(
            foregroundColor: active ? c.topBarEnd : c.onTopBar,
            backgroundColor: active ? c.onTopBar : Colors.transparent,
            minimumSize: const Size(0, 42),
            padding: const EdgeInsets.symmetric(horizontal: 18),
            shape: const StadiumBorder(),
            textStyle: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }

    return Container(
      height: 64,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [c.topBarStart, c.topBarEnd],
        ),
      ),
      child: Row(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => windowManager.startDragging(),
            onDoubleTap: _toggleMaximize,
            child: Padding(
              padding: const EdgeInsets.only(left: 24, right: 20),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.asset(
                      'assets/brand.png',
                      width: 37,
                      height: 37,
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'MC 汉化启动器',
                        style: TextStyle(
                          color: c.onTopBar,
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          letterSpacing: .2,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        'v$kAppVersionShort',
                        key: const Key('top_brand_version'),
                        style: TextStyle(
                          color: c.onTopBar.withValues(alpha: 0.78),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          letterSpacing: .3,
                          height: 1.1,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 38),
          areaButton('launch', Icons.play_arrow_rounded, '启动'),
          areaButton('multiplayer', Icons.groups_rounded, '联机'),
          areaButton('download', Icons.download_rounded, '下载'),
          areaButton('localize', Icons.translate_rounded, '汉化'),
          areaButton('tools', Icons.tune_rounded, '工具'),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              onDoubleTap: _toggleMaximize,
              child: const SizedBox.expand(),
            ),
          ),
          Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: c.onTopBar.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Center(
              child: TaskCenterButton(
                registry: TaskRegistry.instance,
                compact: true,
                foregroundColor: c.onTopBar,
                badgeBackgroundColor: c.onTopBar,
                badgeForegroundColor: c.topBarEnd,
              ),
            ),
          ),
          const SizedBox(width: 4),
          _TopBarIconButton(
            key: const Key('top_settings'),
            icon: Icons.settings_outlined,
            tooltip: '应用设置',
            active: _tab == 7,
            onTap: () => _goTab(7),
          ),
          _TopBarIconButton(
            key: const Key('top_help'),
            icon: Icons.help_outline_rounded,
            tooltip: '帮助中心（F1）',
            active: _tab == 24,
            onTap: () => _goTab(24),
          ),
          const SizedBox(width: 3),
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
}
