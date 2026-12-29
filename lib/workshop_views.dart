part of 'workshop_tab.dart';

extension _WorkshopViews on WorkshopTabState {
  List<WorkshopEntry> get _visibleEntries {
    return switch (_filter) {
      'pending' =>
        _entries.where((e) => e.status == WorkshopEntryStatus.scanned).toList(),
      'done' =>
        _entries.where((e) => e.status == WorkshopEntryStatus.done).toList(),
      'failed' => _entries.where((e) => e.failedKeys.isNotEmpty).toList(),
      'qc' => _entries.where((e) => e.qcActionable > 0).toList(),
      _ => _entries,
    };
  }

  /// 由当前阶段文案与条目状态推断步骤条位置：0 选目录 → 1 扫描 → 2 翻译 → 3 导出 → 4 应用。
  int _currentStepIndex() {
    final p = _phase;
    if (p.contains('应用') || p.contains('移除汉化')) return 4;
    if (p.contains('资源包') || p.contains('导出')) return 3;
    if (p.contains('翻译')) return 2;
    if (p.contains('扫描')) return 1;
    // 无阶段文案时按已有数据推断，让用户一进来就看到进度位置。
    if (_entries.isNotEmpty) return 2;
    if (_dirCtl.text.trim().isNotEmpty) return 1;
    return 0;
  }

  /// 效果图 19：未扫描前的当前实例任务页。左侧是对象选择、运行方式与开始按钮，
  /// 右侧是任务摘要；扫描后切回原有的分步工作台。
  Widget _buildSetupView(McColors c, bool uiBusy) {
    final rawDir = _dirCtl.text.trim();
    final dirName = rawDir.isEmpty
        ? '尚未选择目录'
        : rawDir.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).last;
    final modeText = switch (_mode) {
      WorkshopTranslateMode.append => '增量翻译 · 只处理未译内容',
      WorkshopTranslateMode.skipCovered => '跳过已覆盖 · 保留已有译文',
      WorkshopTranslateMode.force => '强制重译 · 覆盖已有译文',
      WorkshopTranslateMode.retryFailed => '仅重试失败 · 补齐遗留条目',
    };
    Widget selectorCard({
      required IconData icon,
      required String title,
      required String subtitle,
      required bool active,
      VoidCallback? onTap,
    }) {
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.only(right: 10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: uiBusy ? null : onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: active ? const Color(0xFFF2F7FF) : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: active
                      ? const Color(0xFF4C8EDB)
                      : const Color(0xFFD8E3EE),
                  width: active ? 1.5 : 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    icon,
                    size: 20,
                    color: active
                        ? const Color(0xFF246FBD)
                        : const Color(0xFF6D8194),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: active
                                ? const Color(0xFF1E5FA8)
                                : const Color(0xFF31475B),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF788B9C),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget sectionTitle(String n, String text) => Row(
      children: [
        Container(
          width: 21,
          height: 21,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: Color(0xFF3F86D6),
            shape: BoxShape.circle,
          ),
          child: Text(
            n,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: Color(0xFF2A4055),
          ),
        ),
      ],
    );

    final left = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE0E9F2)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A1D3855),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          sectionTitle('1', '选择要汉化的对象'),
          const SizedBox(height: 10),
          Row(
            children: [
              selectorCard(
                icon: Icons.view_in_ar_outlined,
                title: '当前实例',
                subtitle: '翻译整个 Mods 目录',
                active: true,
                onTap: _pickInputDir,
              ),
              selectorCard(
                icon: Icons.description_outlined,
                title: 'JAR 文件',
                subtitle: '一个或多个文件',
                active: false,
                onTap: widget.onOpenJar ?? () => _pickInputDir(),
              ),
              selectorCard(
                icon: Icons.inventory_2_outlined,
                title: '整合包',
                subtitle: '解包、汉化并重打包',
                active: false,
                onTap: widget.onOpenModpack ?? _pickInputDir,
              ),
            ],
          ),
          const SizedBox(height: 12),
          DropTarget(
            enable: !uiBusy,
            onDragEntered: (_) => _refreshUi(() => _dirDragOver = true),
            onDragExited: (_) => _refreshUi(() => _dirDragOver = false),
            onDragDone: (details) {
              _refreshUi(() => _dirDragOver = false);
              _handleDirDrop(details.files.map((f) => f.path).toList());
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _dirDragOver
                    ? const Color(0xFFEAF4FF)
                    : const Color(0xFFF6F9FC),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: _dirDragOver
                      ? const Color(0xFF4C8EDB)
                      : const Color(0xFFDCE6F0),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFF3F7FCA),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      Icons.folder_open_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          dirName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF243B50),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          rawDir.isEmpty
                              ? '选择 .minecraft / mods / 整合包目录'
                              : '${_entries.length} 个对象 · $rawDir',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Color(0xFF718596),
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: uiBusy ? null : _pickInputDir,
                    child: const Text('切换对象'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _dirCtl,
            enabled: !uiBusy,
            onChanged: (_) => _refreshUi(() {}),
            onSubmitted: (_) {
              _persist();
              _scan();
            },
            decoration: InputDecoration(
              isDense: true,
              labelText: _dirDragOver
                  ? '松开鼠标载入此目录'
                  : '扫描目录（.minecraft / mods / 整合包目录，可拖入）',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          sectionTitle('2', '确认本次运行方式'),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FBFE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFDCE6F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '翻译服务',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8194A5),
                        ),
                      ),
                      const SizedBox(height: 5),
                      const Text(
                        '翻译后端',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8194A5),
                        ),
                      ),
                      Text(
                        _backend == BackendKind.freeOnline
                            ? '免费在线后端'
                            : _backend == BackendKind.openai
                            ? 'OpenAI 兼容接口'
                            : _backend == BackendKind.ollama
                            ? '本地 Ollama'
                            : _backend == BackendKind.baidu
                            ? '百度翻译'
                            : 'DeepL',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF2B4257),
                        ),
                      ),
                      const SizedBox(height: 6),
                      _buildModelPicker(c, !uiBusy),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  constraints: const BoxConstraints(minHeight: 64),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FBFE),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFDCE6F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '翻译模式',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8194A5),
                        ),
                      ),
                      const SizedBox(height: 7),
                      Text(
                        modeText,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF2B4257),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: uiBusy ? null : _openPreflight,
              child: const Text('展开高级设置：输出位置、模型、并发、质检与双模型复核。'),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              FilledButton.icon(
                key: const Key('workshop_start_localize'),
                onPressed: uiBusy ? null : _oneClickLocalize,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF2E7DD1),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 14,
                  ),
                ),
                icon: McBusyIcon(
                  busy: _oneClickRunning,
                  icon: Icons.play_arrow,
                ),
                label: const Text('开始汉化'),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: uiBusy ? null : _oneClickLocalize,
                child: const Text('一键汉化'),
              ),
              const SizedBox(width: 4),
              TextButton(
                onPressed: uiBusy ? null : _openPreflight,
                child: const Text('先运行翻译预检'),
              ),
            ],
          ),
          const Divider(height: 24),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: uiBusy ? null : _scan,
                icon: const Icon(Icons.manage_search, size: 16),
                label: const Text('扫描 Mod'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _translate,
                icon: const Icon(Icons.auto_awesome, size: 16),
                label: const Text('开始翻译'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _retryFailed,
                icon: const Icon(Icons.replay_outlined, size: 16),
                label: const Text('重试失败'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _openQcReview,
                icon: const Icon(Icons.fact_check_outlined, size: 16),
                label: const Text('质检校对'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _export,
                icon: const Icon(Icons.inventory_2_outlined, size: 16),
                label: const Text('导出资源包'),
              ),
              TextButton.icon(
                onPressed: uiBusy ? null : _applyToInstance,
                icon: const Icon(Icons.sports_esports_outlined, size: 16),
                label: const Text('应用到实例'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            '游戏实例目录（.minecraft / 版本目录）',
            style: TextStyle(fontSize: 11.5, color: Color(0xFF718596)),
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _instanceCtl,
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    );

    Widget summaryItem(String label, String value, String note) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(fontSize: 11, color: Color(0xFF8194A5)),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: Color(0xFF20384E),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            note,
            style: const TextStyle(fontSize: 11.5, color: Color(0xFF74889A)),
          ),
        ],
      ),
    );

    final right = Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFD7E7FA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '任务摘要',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFF4B7FB5),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            '开始前，确认这三件事',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Color(0xFF20384E),
            ),
          ),
          const Text(
            '其余选项会在需要时展开。',
            style: TextStyle(fontSize: 12, color: Color(0xFF718596)),
          ),
          const Divider(height: 28),
          summaryItem('结果如何交付', '资源包 → 应用到实例', '导出后可一键装进当前游戏实例'),
          summaryItem('运行中可控制', '暂停 · 恢复 · 取消', '进度会保留在活动中心，切页不丢'),
          summaryItem('完成后可继续', '预览 · 质检 · 重试失败 · 还原', '先看未翻译报告，再决定是否应用'),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFD7E7FA)),
            ),
            child: const Text(
              '开始后可以切换到其他页面，进度会保留在活动中心。完成后先预览，再决定是否应用到实例。',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: Color(0xFF4C657D),
              ),
            ),
          ),
        ],
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        if (!wide) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [left, const SizedBox(height: 12), right],
            ),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 7, child: left),
              const SizedBox(width: 14),
              Expanded(
                flex: 3,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 540),
                  child: IntrinsicHeight(child: right),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
