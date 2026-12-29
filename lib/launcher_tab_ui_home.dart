// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherUiHome on LauncherTabState {
  /// 当前实例大卡：全 App 唯一的启动入口就在这里。
  /// 草绿左边条强调主角地位，状态/标签/信息分层排布。
  Widget _launchCard(McColors c, InstanceInfo? inst) {
    final javaOk = _javas.any((j) => j.major >= _requiredJava);
    final ready = inst != null && javaOk && inst.hasClientJar && !_preparing;
    // 与启动层保持一致：实例单独设置的最大内存优先于全局值。
    final memoryMb =
        (inst != null
            ? _store.peekOverride(inst.id, root: inst.gameRoot)?.maxMemoryMb
            : null) ??
        _store.maxMemoryMb;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Stack(
          children: [
            // 草绿左边条：用 Stack 叠放并撑满高度，避免 stretch 在无界约束下崩溃。
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 3, color: c.grass),
            ),
            Row(
              children: [
                const SizedBox(width: 17),
                // 信息列：当前实例 / 状态 / 名称 / 标签 / 概要
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '当前实例',
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                            const SizedBox(width: 8),
                            if (_preparing)
                              SizedBox(
                                width: 11,
                                height: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  color: c.diamond,
                                ),
                              )
                            else if (_running)
                              _statusPill(c, '运行中', c.diamond)
                            else if (ready)
                              Tooltip(
                                message:
                                    '已就绪 = 有实例、Java 匹配、客户端 jar 齐全。'
                                    '依赖库是否齐全在启动时体检，缺文件会自动提示补全。',
                                child: _statusPill(c, '已就绪', c.grass),
                              )
                            else
                              _statusPill(c, '待配置', c.gold),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _preparing ? _prepMsg : inst?.id ?? '未选择实例',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.text,
                                ),
                              ),
                            ),
                            if (_preparing)
                              ActiveDownloadPauseButton(
                                manager: DownloadManager.instance,
                                fontSize: 12,
                              ),
                          ],
                        ),
                        if (inst != null) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            children: [
                              if (inst.loader != 'vanilla')
                                _miniTag(c, inst.loader, c.gold),
                              _miniTag(c, inst.mcVersion, c.diamond),
                              _miniTag(
                                c,
                                'Java ${inst.javaMajor > 0 ? inst.javaMajor : '?'}',
                                c.muted,
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 9),
                        Text(
                          inst == null
                              ? '先在左侧选一个实例'
                              : '${inst.modsEnabled} 个模组 · 分配 $memoryMb MB · '
                                    '${_store.minecraftDir.isEmpty ? '未设置目录' : _store.minecraftDir}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // 唯一的大启动按钮
                Center(child: _bigLaunchBtn(c, inst)),
                const SizedBox(width: 16),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusPill(McColors c, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 10.5, color: color)),
        ],
      ),
    );
  }

  /// 三张指标卡：模组数 / 内存 / Java，关键状态一眼可读。
  Widget _metricCards(McColors c, InstanceInfo? inst) {
    final javaOk = _javas.any((j) => j.major >= _requiredJava);
    // 与启动层保持一致：实例单独设置的最大内存优先于全局值。
    final memoryMb =
        (inst != null
            ? _store.peekOverride(inst.id, root: inst.gameRoot)?.maxMemoryMb
            : null) ??
        _store.maxMemoryMb;
    // 区分"本机一个 Java 都没有"和"有 Java 但都低于当前实例要求"，
    // 避免用户明明装了 Java 却看到"缺/未安装"，误以为扫描失败。
    final javaValue = javaOk
        ? '$_requiredJava'
        : (_javas.isEmpty ? '未找到' : _javas.first.major.toString());
    final javaNote = javaOk
        ? '可用'
        : (_javas.isEmpty ? '未安装' : '偏低需 $_requiredJava');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: _metricCard(
              c,
              label: '已装模组',
              value: '${inst?.modsEnabled ?? 0}',
              note: '个已启用',
              valueColor: c.grass,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _metricCard(
              c,
              label: '内存分配',
              value: '$memoryMb',
              note: 'MB',
              valueColor: c.diamond,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _metricCard(
              c,
              label: 'Java 版本',
              value: javaValue,
              note: javaNote,
              // Java 可用时用中性主文本色，避免三张卡全绿导致重点模糊。
              valueColor: javaOk ? c.text : c.gold,
              // 扫把按钮紧贴 Java 版本：一键重新扫描并查看本机所有 Java 清单。
              trailing: InkWell(
                onTap: _scanJavaAndShow,
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: _probingJava
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: c.grass,
                          ),
                        )
                      : Icon(
                          Icons.cleaning_services_outlined,
                          size: 15,
                          color: c.grass,
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricCard(
    McColors c, {
    required String label,
    required String value,
    required String note,
    Color? valueColor,
    bool warn = false,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: valueColor ?? (warn ? c.gold : c.grass),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  note,
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 4), trailing],
            ],
          ),
        ],
      ),
    );
  }

  Widget _bigLaunchBtn(McColors c, InstanceInfo? inst) {
    return _PrimaryActionButton(
      c: c,
      // 游戏运行中即使暂时读不到实例，也必须能点「结束游戏」，否则会卡死。
      disabled: (inst == null || _preparing) && !_running,
      busy: _preparing && !_running,
      isStop: _running,
      onTap: () => _running ? _stopGame() : quickLaunch(),
    );
  }
}
