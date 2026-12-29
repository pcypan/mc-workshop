part of 'download_center_panel.dart';

extension _DownloadCenterActionsUi on _DownloadCenterPanelState {
  Widget _cartBar(McColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.grass),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.shopping_cart_outlined, size: 16, color: c.grass),
              const SizedBox(width: 6),
              Text(
                '购物车 · ${_cart.length} 个 Mod',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _busy ? null : () => _refreshUi(_cart.clear),
                child: const Text('清空', style: TextStyle(fontSize: 11)),
              ),
              FilledButton.icon(
                onPressed: _busy ? null : _downloadCart,
                icon: const Icon(Icons.file_download_outlined, size: 15),
                label: const Text('一键安装全部', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final item in _cart.values)
                McPill(item.title, tone: McTone.ok),
            ],
          ),
        ],
      ),
    );
  }

  /// 结果区底部说明：只有当前分类确实相关时才显示。
  /// 整合包目录卡仅在整合包分类出现，避免资源包/光影/数据包页残留旧入口。
  Widget _footerPanels(McColors c) {
    if (_kind != CenterKind.modpack && _kind != CenterKind.mod) {
      return const SizedBox.shrink();
    }
    final children = <Widget>[];
    if (_kind == CenterKind.modpack) {
      children.addAll([
        const SizedBox(height: 12),
        McPanel(
          key: const Key('download_modpack_footer'),
          title: '整合包目录',
          note: widget.onOpenModpackCenter == null
              ? 'Modrinth .mrpack / CurseForge .zip → 下载后可直接安装'
              : '识别 / 解包 / 补下 Mod / 安装 / 重打包 已合并',
          icon: Icons.folder_zip_outlined,
          child: widget.onOpenModpackCenter == null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '这里只把整合包文件（.mrpack / CurseForge .zip）下载到下方目录，'
                      '下载完成后可在弹出的安装窗里继续安装。可点「更改」自选下载目录。',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(Icons.folder_outlined, size: 15, color: c.text2),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '下载目录：$_effectiveModpackDir',
                            style: TextStyle(fontSize: 11, color: c.text),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : _pickModpackDir,
                          icon: const Icon(
                            Icons.folder_open_outlined,
                            size: 14,
                          ),
                          label: const Text(
                            '更改',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '搜索整合包并选中版本后点「下载整合包」保存到本地；'
                      '再到「汉化工具 → 整合包汉化」安装（解包、翻译、补下缺失 Mod、重打包也在那里）。',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(Icons.folder_outlined, size: 15, color: c.text2),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '下载目录：$_effectiveModpackDir',
                            style: TextStyle(fontSize: 11, color: c.text),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : _pickModpackDir,
                          icon: const Icon(
                            Icons.folder_open_outlined,
                            size: 14,
                          ),
                          label: const Text(
                            '更改',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        onPressed: widget.onOpenModpackCenter,
                        icon: const Icon(Icons.inventory_2_outlined, size: 16),
                        label: const Text('前往整合包汉化'),
                      ),
                    ),
                  ],
                ),
        ),
      ]);
    }
    children.addAll([
      const SizedBox(height: 8),
      McNote(
        _kind == CenterKind.modpack
            ? '整合包走 PCL 的多源镜像 + SHA1 校验；单个文件超过 256 KB 会自动分块并发，'
                  '中断后可从 .part 续传。CurseForge 使用国内镜像，无需 API Key。'
            : 'Mod 走 PCL 的多源镜像 + SHA1 校验；单个文件超过 256 KB 会自动分块并发，'
                  '中断后可从 .part 续传。CurseForge 使用国内镜像，无需 API Key。',
      ),
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  /// 展开面板分流：MC百科没有直下版本，显示网页下载入口；其余显示版本列表。
  Widget _expandedPanel(McColors c, CenterItem item) {
    if (item.platform == 'mcmod') return _mcmodPanel(c, item);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_versionPicker(c), _dependenciesPanel(c, item)],
    );
  }

  /// 依赖预览：展示必需前置，支持一键补齐（复用下载中心链路）。
  Widget _dependenciesPanel(McColors c, CenterItem item) {
    return DependenciesPreviewPanel(
      c: c,
      loading: _depsLoading,
      deps: _deps,
      busy: _busy,
      onInstallDependency: _installDependency,
      onInstallAll: _installAllDependencies,
    );
  }

  Future<void> _installDependency(ModDependency d) async {
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    _refreshUi(() {
      _busy = true;
      _status = '安装前置 ${d.title}…';
    });
    try {
      await installDependency(
        d,
        targetDir: target,
        kind: _kind,
        gameVersion: _effectiveVersion,
        loader: _effectiveLoader,
        onLog: widget.onLog,
        manager: DownloadManager.instance,
        onSessionReady: (s) {
          if (mounted) _refreshUi(() => _activeSession = s);
        },
      );
      if (!mounted) return;
      _recordStats(d.title);
      _refreshUi(() => _status = '前置已安装：${d.title}');
      widget.onInstalled();
    } catch (e) {
      if (!mounted) return;
      widget.onWarn('前置 ${d.title} 安装失败：$e');
      _refreshUi(() => _status = '前置安装失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  Future<void> _installAllDependencies() async {
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    final required = _deps.required;
    _refreshUi(() {
      _busy = true;
      _status = '安装 ${required.length} 个前置…';
    });
    var ok = 0;
    for (final d in required) {
      _refreshUi(() => _status = '安装前置：${d.title}');
      try {
        await installDependency(
          d,
          targetDir: target,
          kind: _kind,
          gameVersion: _effectiveVersion,
          loader: _effectiveLoader,
          onLog: widget.onLog,
          manager: DownloadManager.instance,
          onSessionReady: (s) {
            if (mounted) _refreshUi(() => _activeSession = s);
          },
        );
        ok++;
      } catch (e) {
        widget.onWarn('前置 ${d.title} 安装失败：$e');
      }
    }
    if (!mounted) return;
    _refreshUi(() => _status = '前置安装完成：$ok/${required.length}');
    if (ok > 0) widget.onInstalled();
    _activeSession = null;
    if (mounted) _refreshUi(() => _busy = false);
  }

  /// MC百科资源展开面板：只提供网页下载入口，不自动跳转。
  Widget _mcmodPanel(McColors c, CenterItem item) {
    return McmodDownloadPanel(
      c: c,
      item: item,
      onCollapse: () => _refreshUi(() {
        _expandedKey = null;
        _selected = null;
      }),
      onOpenBrowser: openInBrowser,
    );
  }
}
