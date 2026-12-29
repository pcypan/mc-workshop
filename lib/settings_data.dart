part of 'settings_tab.dart';

extension _SettingsData on _SettingsTabState {
  Widget _actionTile(
    McColors c, {
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    Widget? trailing,
  }) {
    return Material(
      color: c.card,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            children: [
              Icon(icon, size: 17, color: c.text2),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }

  Widget _dataSectionHeader(McColors c, String title, String right) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Row(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const Spacer(),
          Text(right, style: TextStyle(fontSize: 10.5, color: c.muted)),
        ],
      ),
    );
  }

  Widget _snapshotStatCard(
    McColors c, {
    required String label,
    required String value,
    required String caption,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: c.page.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.line2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: c.text,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              caption,
              style: TextStyle(fontSize: 9.5, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  /// 数据与备份（效果图 32）。
  Widget _dataBackupBlock() {
    final c = McColors.of(context);
    final usage = _snapshotUsage();
    final keepRolling = kSnapshotRules[0].keep;
    final keepFix = kSnapshotRules[1].keep;
    final keepConfig = kSnapshotRules[2].keep;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dataSectionHeader(c, '应用配置备份', '可跨设备恢复'),
        Row(
          children: [
            Expanded(
              child: _actionTile(
                c,
                icon: Icons.save_outlined,
                title: '备份配置',
                subtitle: '生成脱敏 zip：配置、用户词库、皮肤元数据',
                onTap: _backupConfig,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _actionTile(
                c,
                icon: Icons.settings_backup_restore,
                title: '导入配置备份',
                subtitle: '先预览覆盖清单，覆盖前自动保留旧文件',
                onTap: _importConfig,
              ),
            ),
          ],
        ),
        if (_configBackupResult.isNotEmpty) ...[
          const SizedBox(height: 8),
          _configResultCard(),
        ],
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: c.gold.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(Icons.verified_user_outlined, size: 15, color: c.gold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '配置备份不包含明文 API Key、密码和邮箱凭据。换机恢复后，需要在“翻译服务”和“账户”中重新填写。',
                  style: TextStyle(fontSize: 11, color: c.gold),
                ),
              ),
            ],
          ),
        ),
        _dataSectionHeader(c, '词库与配置快照', '自动保留策略'),
        Row(
          children: [
            _snapshotStatCard(
              c,
              label: '词库滚动快照',
              value: '最近 $keepRolling 份',
              caption: '自动回收超额文件',
            ),
            const SizedBox(width: 8),
            _snapshotStatCard(
              c,
              label: '词库修复备份',
              value: '$keepFix 份',
              caption: '审计与自动修复前',
            ),
            const SizedBox(width: 8),
            _snapshotStatCard(
              c,
              label: '配置备份',
              value: '$keepConfig 份',
              caption: 'config.before_*',
            ),
            const SizedBox(width: 8),
            _snapshotStatCard(
              c,
              label: '固定回退点',
              value: '1 份',
              caption: 'glossary.backup.json',
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _actionTile(
                c,
                icon: Icons.folder_open_outlined,
                title: '查看快照占用',
                subtitle:
                    '当前共 ${usage.total} 份 · 约 ${formatSnapshotBytes(usage.bytes)}',
                onTap: () => _openFolder(widget.cfg.dataDir),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _actionTile(
                c,
                icon: _cleaning
                    ? Icons.hourglass_top_outlined
                    : Icons.cleaning_services_outlined,
                title: _cleaning ? '清理中…' : '立即清理超出策略的备份',
                subtitle: _snapPlan.isEmpty
                    ? '备份数量都在保留范围内；固定回退点永不自动删除'
                    : '可清理 ${_snapPlan.toDelete.length} 个 · 释放 ${formatSnapshotBytes(_snapPlan.freedBytes)}',
                onTap: _cleaning || _snapPlan.isEmpty ? null : _cleanSnapshots,
                trailing: _cleaning
                    ? TextButton(
                        onPressed: () {
                          _cleanTask?.cancel();
                          if (mounted) _refreshUi(() => _snapResult = '正在取消…');
                        },
                        child: const Text('取消'),
                      )
                    : null,
              ),
            ),
          ],
        ),
        if (_snapResult.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            _snapResult,
            style: TextStyle(
              fontSize: 11.5,
              color: _snapPlan.isEmpty ? c.muted : Colors.orange.shade700,
            ),
          ),
        ],
        _dataSectionHeader(c, '使用统计与隐私', '仅统计设备数'),
        Container(
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '匿名使用统计',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: c.text,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _usageResult.isNotEmpty
                                ? _usageResult
                                : _usageCount == null
                                ? (_usageLoading ? '正在读取…' : '尚未读取')
                                : '累计 $_usageCount 台设备 · 不含账号、IP、路径',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: widget.cfg.usageStatsEnabled,
                      onChanged: _toggleUsageStats,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: c.line2),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '手动刷新统计数字',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c.text2,
                        ),
                      ),
                    ),
                    Text(
                      '需要联网',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: _usageLoading ? null : _refreshUsageCount,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 30),
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                      ),
                      child: Text(
                        _usageLoading ? '刷新中…' : '刷新',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: c.grassSoft.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(Icons.shield_outlined, size: 15, color: c.grassDeep),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '关闭后不再上报。随机设备 ID 只用于服务端去重计数，不写访问日志。',
                  style: TextStyle(fontSize: 11, color: c.grassDeep),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
