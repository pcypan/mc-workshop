part of 'download_center_panel.dart';

extension _DownloadCenterVersions on _DownloadCenterPanelState {
  Widget _versionPicker(McColors c) {
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.history_toggle_off_outlined, size: 14, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '选择版本 · ${_selected?.title ?? ''}（${_files.length}）',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => _refreshUi(() {
                  _expandedKey = null;
                  _selected = null;
                  _files = const [];
                  _picked = null;
                }),
                child: const Text('收起', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          SizedBox(
            height: 148,
            child: _busy
                ? Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: c.grass,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '正在获取版本列表…',
                          style: TextStyle(fontSize: 11, color: c.muted),
                        ),
                      ],
                    ),
                  )
                : _files.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        _status.isNotEmpty ? _status : '没有可用版本，可稍后重试或换个来源',
                        style: TextStyle(
                          fontSize: 11,
                          color: c.muted,
                          height: 1.4,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 3,
                      ),
                    ),
                  )
                : WheelScrollView(
                    axis: Axis.vertical,
                    child: ListView.builder(
                      primary: false,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _files.length,
                      itemBuilder: (context, i) {
                        final f = _files[i];
                        final picked = _picked == f;
                        final probeKey = '${_selected?.platform}:${f.name}';
                        final probing = _probing.contains(probeKey);
                        final modCount = _kind == CenterKind.modpack
                            ? _probe.cached(probeKey)
                            : null;
                        // 版本行副标题：MC版本 / 加载器 / 大小 / 整合包mod数。
                        final sub = <String>[
                          if (f.gameVersions.isNotEmpty)
                            'MC ${f.gameVersions.take(3).join('/')}',
                          if (f.loaders.isNotEmpty)
                            f.loaders
                                .map(
                                  (l) => l.isEmpty
                                      ? ''
                                      : l[0].toUpperCase() + l.substring(1),
                                )
                                .join('/'),
                          f.size > 0
                              ? '${(f.size / 1048576).toStringAsFixed(1)} MB'
                              : '大小未知',
                          if (_kind == CenterKind.modpack)
                            modCount != null
                                ? '$modCount 个模组'
                                : probing
                                ? '模组数解析中…'
                                : '模组数 —',
                        ].join(' · ');
                        return Material(
                          color: Colors.transparent,
                          child: ListTile(
                            dense: true,
                            selected: picked,
                            selectedTileColor: c.grassSoft,
                            leading: Icon(
                              _releaseIcon(f.releaseType),
                              size: 18,
                              color: picked
                                  ? c.grassDeep
                                  : _releaseColor(f.releaseType, c),
                            ),
                            title: Text(
                              '${f.version}  ·  ${f.releaseType}',
                              style: TextStyle(fontSize: 12, color: c.text),
                            ),
                            subtitle: Text(
                              sub,
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: _busy
                                ? null
                                : () {
                                    _refreshUi(() => _picked = f);
                                    // 整合包：选中即后台探测 mod 数量（带缓存）。
                                    if (_kind == CenterKind.modpack) {
                                      _probeModCount(f);
                                    }
                                  },
                          ),
                        );
                      },
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Text(
            _picked == null
                ? '未选择版本'
                : _kind == CenterKind.modpack
                ? '下载到：$_effectiveModpackDir/${_picked!.name}'
                : '将装到：$_effectiveTargetDir/${_picked!.name}',
            style: TextStyle(fontSize: 11, color: c.muted),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_kind == CenterKind.modpack)
                FilledButton.icon(
                  onPressed: _busy || _picked == null ? null : _downloadModpack,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('下载整合包'),
                )
              else
                FilledButton.icon(
                  onPressed: _busy || _picked == null
                      ? null
                      : () => _download(),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.download, size: 16),
                  label: const Text('下载安装'),
                ),
              // 一键链路入口：仅 Mod 分类、且上层提供回调、且非 MC百科（无直下文件）时出现。
              if (_kind == CenterKind.mod &&
                  widget.onLocalizeAfterDownload != null &&
                  _picked != null &&
                  _selected?.platform != 'mcmod')
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _download(localize: true),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                  ),
                  icon: const Icon(Icons.auto_awesome, size: 16),
                  label: const Text('下载并汉化'),
                ),
              if (_activeSession != null &&
                  DownloadManager.instance.sessionPausable(_activeSession!))
                DownloadPauseButton(
                  session: _activeSession!,
                  manager: DownloadManager.instance,
                  fontSize: 12,
                ),
              if (_canCancel)
                TextButton(
                  onPressed: () {
                    final sess = _activeSession;
                    if (sess != null) {
                      DownloadManager.instance.cancelAll(sess);
                    }
                    _refreshUi(() => _cancelRequested = true);
                  },
                  child: const Text('取消'),
                ),
            ],
          ),
          if (_selected != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () =>
                    openInBrowser(mcmodSearchUrl(_selected!.title)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(
                  Icons.travel_explore_outlined,
                  size: 14,
                  color: c.diamond,
                ),
                label: const Text('在 MC百科查看 ↗', style: TextStyle(fontSize: 11)),
              ),
            ),
        ],
      ),
    );
  }

}
