part of 'modpack_tab.dart';

extension _ModpackPanels on _ModpackTabState {
  /// 放入即一键汉化：解包 → 自动补下依赖与 Mod → 汉化 → 重打包。
  /// 支持任意格式（mrpack / zip / 目录），不再要求先手动解包、手选保存路径。
  Widget _quickPipelinePanel(McColors c) {
    final hasPack = _packPath != null && _info?.ok == true;
    final res = _resources;
    return McPanel(
      title: '一键汉化',
      note: '放入整合包后点一次：解包 → 自动补下依赖与 Mod → 汉化 → 重打包',
      icon: Icons.auto_awesome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '支持 .mrpack / .zip / 已解包目录，无需区分格式。'
            '后台扫描 mods 并翻译，产物自带中文资源包，可直接安装或分享。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
          ),
          const SizedBox(height: 8),
          _missingResourcesCard(c, res, hasPack),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                // 已「仅补下」过就直接复用工作目录：否则再点主按钮会走完整
                // 分支重解包，把刚补好的文件又删一遍，用户会以为补下白做了。
                onPressed: (_busy || !hasPack)
                    ? null
                    : () => _oneClickPipeline(
                        resumeLocalize: _fetchDoneAwaitingLocalize,
                      ),
                icon: _pipelineRunning
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.bolt, size: 17),
                label: Text(_repackedPackPath != null ? '再次一键汉化' : '一键汉化并打包'),
              ),
              // 「仅补下」只把文件放进工作目录；这个是额外打成一个可直接导入、
              // 无需再联网下载的完整 zip —— 汉化失败或换机时不必重下几百个 Mod。
              if (!_pipelineRunning && hasPack)
                Tooltip(
                  message:
                      '按整合包清单补齐全 Mod 与 Minecraft / 加载器依赖，'
                      '另存为「原名_完整包.zip」，可直接导入启动器；'
                      '不翻译、不出汉化包。\n'
                      '下次要复用它：把这个 _完整包.zip 拖进整合包框当输入，'
                      '补下会全部跳过、直接进汉化。',
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _oneClickPipeline(buildCompleteOnly: true),
                    icon: const Icon(Icons.inventory_2_outlined, size: 16),
                    label: const Text('补充为完整包'),
                  ),
                ),
              // 解包缓存清理：每个包会在 modpack_work/ 留一份完整解包目录，
              // 长期使用能累积几十 GB，用户完全无感知，给一个显式出口。
              if (!_pipelineRunning)
                Tooltip(
                  message:
                      '删除 modpack_work 下其它整合包的解包目录（当前包保留）。'
                      '只删中间态，已生成的汉化包 / 完整包不受影响。',
                  child: TextButton.icon(
                    onPressed: _busy ? null : _cleanWorkCache,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                    label: const Text('清理解包缓存'),
                  ),
                ),
              // 解耦：先把 Mod 补下到工作目录（慢），停在那里；之后再单独汉化（快）。
              // 下载中断不会丢进度——重跑补下会跳过已存在文件 + 命中直链缓存。
              if (!_pipelineRunning && hasPack)
                Tooltip(
                  // 语义写清楚：它补齐的是「依赖 + Mod」，不是只补 Mod；
                  // 也不会翻译或重打包。已解包过的目录直接复用，不重新解压。
                  message:
                      '解包到工作目录并补齐 Minecraft / 加载器与缺失 Mod；'
                      '不翻译、不重打包。已补下过的目录会直接复用，只下缺的文件。',
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _oneClickPipeline(fetchOnly: true),
                    icon: const Icon(Icons.download_done, size: 16),
                    label: const Text('仅补下（不汉化）'),
                  ),
                ),
              if (_fetchDoneAwaitingLocalize && !_pipelineRunning)
                FilledButton.tonalIcon(
                  onPressed: _busy
                      ? null
                      : () => _oneClickPipeline(resumeLocalize: true),
                  icon: const Icon(Icons.auto_awesome, size: 16),
                  label: const Text('继续汉化（复用已补下目录）'),
                ),
              // 打包完整包不可中断（packModpack 无取消点），不显示无效的取消；
              // 汉化模式进入压缩阶段后同理，直接把「不可中断」写在按钮位置，
              // 免得用户点了没反应以为卡死。
              if (_pipelineRunning && _cancelRequested == false && !_bundleMode)
                _pipelinePhase == PackPipelinePhase.repack
                    ? const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 8),
                        child: Text('压缩中，无法中断', style: TextStyle(fontSize: 12)),
                      )
                    : TextButton(
                        onPressed: () {
                          // 只取消本流水线自己登记的会话；置 _cancelRequested
                          // 让 installVanilla / installForgeLike / runNetTask
                          // 的 cancel 回调在下一个检查点退出。
                          for (final s in List.of(_pipelineSessions)) {
                            DownloadManager.instance.cancelAll(s);
                          }
                          _refreshUi(() => _cancelRequested = true);
                        },
                        child: const Text('取消'),
                      ),
              if (_repackedPackPath != null && !_pipelineRunning) ...[
                Icon(Icons.check_circle, size: 18, color: c.grass),
                // 汉化完成后界面残留的进度卡与产物行可一键手动清除，
                // 不清已选整合包与安装目录，清完可立即再次汉化。
                OutlinedButton.icon(
                  onPressed: _busy ? null : _clearPipelineResult,
                  icon: const Icon(Icons.clear_outlined, size: 15),
                  label: const Text('清除'),
                ),
              ],
            ],
          ),
          if (_bundleMode) ...[
            if (_pipelineRunning ||
                _pipelineFailed ||
                _completePackPath != null) ...[
              const SizedBox(height: 10),
              _bundleProgressCard(c),
            ],
          ] else if (_pipelineRunning ||
              _pipelinePhase != null ||
              _repackedPackPath != null) ...[
            const SizedBox(height: 10),
            _pipelineStepsCard(c),
          ],
          // 细分进度（翻译 Mod/手册、依赖/Mod 下载）不再各占一条进度条，
          // 收敛成一行文字摘要，页面始终只有顶部一条主进度 + 一张会话卡。
          if (_hasSubProgressLine &&
              (_pipelineRunning || _repackedPackPath != null)) ...[
            const SizedBox(height: 6),
            _progressSummaryLine(c),
          ],
          // 会话卡默认折叠逐文件列表：批量补下几十个 Mod 时不会一下刷出
          // 几十条小进度条；需要细节可点「展开」，完整视图仍在「下载管理」页。
          const SizedBox(height: 8),
          DownloadSessionCards(
            labelContains: '整合包',
            limit: 2,
            collapseItems: true,
            title: '下载会话（逐文件详情见「下载管理」）',
          ),
          if (_repackedPackPath != null && !_pipelineRunning) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '产物：${_repackedPackPath!.split(Platform.pathSeparator).last}',
                    style: TextStyle(fontSize: 11, color: c.muted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _goInstallInLauncher,
                  icon: const Icon(Icons.sports_esports_outlined, size: 15),
                  label: const Text('安装整合包'),
                ),
              ],
            ),
          ],
          // 完整包产物单独一行：文件名可能很长，Tooltip 里给全路径。
          if (_completePackPath != null && !_pipelineRunning) ...[
            const SizedBox(height: 8),
            Tooltip(
              message: _completePackPath!,
              child: Row(
                children: [
                  Icon(Icons.inventory_2_outlined, size: 14, color: c.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '完整包：${_completePackPath!.split(Platform.pathSeparator).last}'
                      '${_completePackFromFailure ? '（失败留存，汉化成功后会清掉）' : ''}',
                      style: TextStyle(fontSize: 11, color: c.muted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 效果图 21：整合包任务摘要条（放在对象选择之后，说明产物与自动流程）。
  Widget _buildPackSummary(McColors c, {bool compact = false}) {
    final info = _info;
    final name = info?.name ?? _packPath?.split(RegExp(r'[\\/]')).last ?? '';
    final meta = info == null
        ? '尚未选择整合包 · 支持 .mrpack / manifest.zip / 普通 zip / 已解包目录'
        : '${[info.mcVersion, info.loader].where((e) => e.isNotEmpty).join(' · ')}'
              '${info.modCount > 0 ? ' · ${info.modCount} 个声明 Mod' : ''}';
    Widget step(String n, String text) => Row(
      children: [
        Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: Color(0xFFE3F0FE),
            shape: BoxShape.circle,
          ),
          child: Text(
            n,
            style: const TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF246FBD),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 12, color: Color(0xFF38536B)),
          ),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD7E7FA)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Text(
                '整合包汉化',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF246FBD),
                ),
              ),
              SizedBox(width: 8),
              Text(
                '· 产物与交付',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF4B7FB5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            name.isEmpty ? '放入整合包，一条流程完成解包、补齐、汉化与重打包' : name,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Color(0xFF20384E),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            meta,
            style: const TextStyle(fontSize: 11.5, color: Color(0xFF6D8499)),
          ),
          const SizedBox(height: 12),
          if (!compact && MediaQuery.of(context).size.width >= 980)
            Row(
              children: [
                Expanded(child: step('1', '解包到工作目录，复用已有校验结果')),
                const SizedBox(width: 10),
                Expanded(child: step('2', '补齐加载器、依赖与缺失 Mod')),
                const SizedBox(width: 10),
                Expanded(child: step('3', '翻译 Mod、手册、任务书与脚本')),
                const SizedBox(width: 10),
                Expanded(child: step('4', '重打包并内置中文资源包')),
              ],
            )
          else
            Column(
              children: [
                step('1', '解包到工作目录，复用已有校验结果'),
                const SizedBox(height: 6),
                step('2', '补齐加载器、依赖与缺失 Mod'),
                const SizedBox(height: 6),
                step('3', '翻译 Mod、手册、任务书与脚本'),
                const SizedBox(height: 6),
                step('4', '重打包并内置中文资源包'),
              ],
            ),
          if (_repackedPackPath != null) ...[
            const SizedBox(height: 10),
            Text(
              '已生成：${_repackedPackPath!.split(RegExp(r'[\\/]')).last}',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFF246FBD),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
