// ignore_for_file: invalid_use_of_protected_member
part of 'vanilla_download_tab.dart';

extension _VanillaDownloadTabUiInstallCard on _VanillaDownloadTabState {
  Widget _installCard(McColors c, RemoteVersion? picked) {
    final working = _busy || _loaderBusy;
    final kind = _loaderKind;
    final suffix = _optifineSelected
        ? ' · OptiFine'
        : kind != null
        ? ' · ${_loaderLabel(kind)}'
        : '';
    String loaderTitle;
    String loaderSubtitle;
    String? loaderStatus;
    if (_optifineSelected) {
      loaderTitle = 'OptiFine · 本地安装器';
      loaderSubtitle = '安装时选择从 optifine.net 下载的 installer';
    } else if (kind == null) {
      loaderTitle = '纯原版 · 无需加载器';
      loaderSubtitle = '直接下载 Minecraft 原版客户端与资源文件';
    } else {
      final hint = _loaderHints[kind];
      final resolved = _loaderVersion.isNotEmpty
          ? _loaderVersion
          : (hint != null && hint.isNotEmpty && hint != '…' ? hint : '');
      loaderTitle =
          '${_loaderLabel(kind)} Loader ${resolved.isEmpty ? '自动推荐' : resolved}';
      loaderSubtitle = '点击可自选加载器版本，默认自动最新';
      loaderStatus = _loaderStatusText(kind);
    }
    final sourceTitle = _useMirror ? 'BMCLAPI 国内镜像' : 'Mojang 官方源';
    final sourceSubtitle = _useMirror
        ? '官方 Mojang 源可随时切换'
        : 'BMCLAPI 国内镜像可随时切换';
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '安装新游戏',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: c.text,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '选择版本与加载器后一次完成下载。',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '选中的游戏版本',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 3),
                Text(
                  picked == null
                      ? '正在获取版本清单…'
                      : 'Minecraft ${picked.id} · ${_selectedVersionLabel(picked)}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '也可以从左侧选择任意正式版、快照或愚人节版本',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '加载器（可不选）',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: c.text2,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              _loaderChip(
                c,
                'Fabric',
                kind == ModLoaderKind.fabric && !_optifineSelected,
                working ? null : () => _chooseLoader(ModLoaderKind.fabric),
              ),
              _loaderChip(
                c,
                'Forge',
                kind == ModLoaderKind.forge && !_optifineSelected,
                working ? null : () => _chooseLoader(ModLoaderKind.forge),
              ),
              _loaderChip(
                c,
                'NeoForge',
                kind == ModLoaderKind.neoForge && !_optifineSelected,
                working ? null : () => _chooseLoader(ModLoaderKind.neoForge),
              ),
              _loaderChip(
                c,
                'OptiFine',
                _optifineSelected,
                working ? null : _selectOptiFine,
              ),
              _loaderChip(
                c,
                '纯原版',
                kind == null && !_optifineSelected,
                working ? null : _selectPure,
              ),
            ],
          ),
          if (_optifineSelected)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: working ? null : _openOptiFineSite,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                icon: Icon(Icons.open_in_new, size: 13, color: c.diamond),
                label: Text(
                  '打开 OptiFine 官网下载 installer ↗',
                  style: TextStyle(fontSize: 10.5, color: c.diamond),
                ),
              ),
            ),
          const SizedBox(height: 10),
          _infoBox(
            c,
            label: '加载器版本',
            title: loaderTitle,
            subtitle: loaderSubtitle,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (loaderStatus != null)
                  Text(
                    loaderStatus,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: c.grassDeep,
                    ),
                  ),
                if (kind != null && !_optifineSelected) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.expand_more, size: 17, color: c.text2),
                ],
              ],
            ),
            onTap: kind == null || _optifineSelected || working
                ? null
                : () => _pickLoaderVersion(kind),
          ),
          const SizedBox(height: 10),
          _infoBox(
            c,
            label: '下载源',
            title: sourceTitle,
            subtitle: sourceSubtitle,
            trailing: Icon(Icons.swap_horiz, size: 17, color: c.text2),
            onTap: working ? null : () => _toggleMirror(!_useMirror),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 7, 4, 7),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              children: [
                Icon(Icons.folder_outlined, size: 16, color: c.text2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$_mcDir${Platform.pathSeparator}versions',
                    style: TextStyle(fontSize: 11, color: c.text2),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: working ? null : _chooseDir,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('更改', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '游戏会直接登记到版本管理；Java 缺失时安装后会给出下载入口。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.45),
          ),
          const SizedBox(height: 12),
          if (working)
            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    final sess = _activeSession;
                    if (sess != null) {
                      DownloadManager.instance.cancelAll(sess);
                    }
                    setState(() => _cancelRequested = true);
                  },
                  icon: const Icon(Icons.cancel_outlined, size: 15),
                  label: const Text('取消安装'),
                ),
                if (_activeSession != null &&
                    DownloadManager.instance.sessionPausable(_activeSession!))
                  DownloadPauseButton(
                    session: _activeSession!,
                    manager: DownloadManager.instance,
                    fontSize: 12,
                  ),
              ],
            ),
          SizedBox(
            height: 46,
            child: FilledButton.icon(
              onPressed: working || picked == null ? null : _startDownload,
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: Icon(
                working
                    ? Icons.hourglass_top_outlined
                    : Icons.download_outlined,
                size: 18,
              ),
              label: Text(
                working
                    ? '下载中…'
                    : picked == null
                    ? '下载并安装'
                    : '下载并安装 ${picked.id}$suffix',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
