part of 'settings_tab.dart';

extension _SettingsAbout on _SettingsTabState {
  Future<void> _copyLink(String url, String label) async {
    if (url.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$label已复制到剪贴板')),
    );
  }

  Future<void> _openUrl(String url) async {
    if (!isHttpUrl(url)) {
      widget.onLog('打开链接失败：不是有效的 http(s) 地址');
      return;
    }
    await openWebUrl(url);
  }

  Future<void> _checkUpdate() async {
    // 用户没填时用内置默认地址（开箱即用）。
    var url = _updateUrlCtl.text.trim();
    if (url.isEmpty) url = kDefaultUpdateUrl;
    if (url.isEmpty) {
      _refreshUi(
        () => _updateResult =
            '尚未配置更新地址。可填一个返回纯 JSON 的直链，'
            '例如自己 GitHub 公开仓库的 raw 链接；'
            'version.json 格式见本页说明。或直接从上方「下载安装包」获取最新版。',
      );
      return;
    }
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      _refreshUi(() => _updateResult = '地址需以 http:// 或 https:// 开头');
      return;
    }
    // 地址随设置一起持久化，避免每次重新输入。
    widget.cfg.updateUrl = url;
    widget.cfg.saveConfig();
    _refreshUi(() {
      _checkingUpdate = true;
      _updateResult = '正在检查更新…';
    });
    try {
      final info = await checkForUpdateWithFallback(url, kAppVersionShort);
      if (!mounted) return;
      _refreshUi(() {
        _officialSha256 = info?.sha256 ?? '';
        _lastShaCheck = null;
        _updateResult = info == null
            ? '✅ 已是最新版本（v$kAppVersionShort）'
            : '🆕 发现新版本 v${info.version}'
                  '${info.notes.isNotEmpty ? '\n${info.notes}' : ''}'
                  '${info.url.isNotEmpty ? '\n下载地址：${info.url}' : ''}'
                  '${info.sha256.isNotEmpty ? '\n官方 SHA256：${info.sha256}\n（下载后可用下方「校验安装包」核对完整性）' : ''}';
        // 发现新版本且 version.json 提供了下载地址时，自动填入下载页输入框，
        // 让「打开下载页」一键可用，无需用户手动复制 URL。
        if (info != null && info.url.isNotEmpty) {
          _downloadUrlCtl.text = info.url;
          widget.cfg.downloadUrl = info.url;
          widget.cfg.saveConfig();
        }
        // version.json 可单独指定便携版下载页；没有就用内置常量。
        if (info != null && info.portableUrl.isNotEmpty) {
          _portableUrl = info.portableUrl;
        }
      });
      widget.onLog(info == null ? '检查更新：已是最新' : '检查更新：发现 v${info.version}');
      // 发现新版且有直链时直接下载安装，不再只停在「提示 + 手动打开下载页」。
      // 不 await：让「检查中」状态立刻结束，后续进度由 _autoUpdateStatus 接管。
      if (info != null) _autoUpdate(info);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      _refreshUi(() => _updateResult = '检查失败：$msg\n（请确认地址可访问且返回 version.json）');
      widget.onLog('检查更新失败：$msg');
    } finally {
      if (mounted) _refreshUi(() => _checkingUpdate = false);
    }
  }

  /// 发现新版后自动下载安装包、校验官方哈希并启动安装程序。
  ///
  /// 没有直链（例如自建更新源只给了分享页）时只写状态，不打断手动下载入口。
  Future<void> _autoUpdate(UpdateInfo info) async {
    if (info.installerDownloadUrl.isEmpty) {
      if (!mounted) return;
      _refreshUi(() => _autoUpdateStatus = '新版本未提供安装包直链，请点「下载安装包」手动安装。');
      widget.onLog('自动更新：无安装包直链，转手动下载');
      return;
    }
    if (!mounted) return;
    _refreshUi(() {
      _autoUpdating = true;
      _autoUpdateProgress = 0;
      _autoUpdateStatus = '正在准备下载 v${info.version}…';
    });

    final saveDir = '${widget.cfg.dataDir}${Platform.pathSeparator}updates';
    const updater = AutoUpdater();
    final result = await updater.run(
      info: info,
      saveDir: saveDir,
      onProgress: (step, downloaded, total) {
        if (!mounted) return;
        _refreshUi(() {
          switch (step) {
            case AutoUpdateStep.preparing:
              _autoUpdateStatus = '正在准备下载 v${info.version}…';
            case AutoUpdateStep.downloading:
              _autoUpdateProgress = total > 0
                  ? (downloaded / total).clamp(0.0, 1.0).toDouble()
                  : 0;
              _autoUpdateStatus = total > 0
                  ? '正在下载 v${info.version}：'
                        '${(_autoUpdateProgress * 100).toStringAsFixed(0)}%'
                  : '正在下载 v${info.version}：'
                        '${(downloaded / 1024 / 1024).toStringAsFixed(1)} MB';
            case AutoUpdateStep.verifying:
              _autoUpdateStatus = '正在校验安装包…';
            case AutoUpdateStep.launching:
              _autoUpdateStatus = '正在启动安装程序…';
            case AutoUpdateStep.done:
            case AutoUpdateStep.failed:
              break;
          }
        });
      },
    );
    if (!mounted) return;
    _refreshUi(() {
      _autoUpdating = false;
      _autoUpdateStatus = result.message;
      if (result.ok) _autoUpdateProgress = 1;
    });
    widget.onLog('自动更新：${result.step.name} · ${result.message}');
  }

  /// 选择本地安装包并与 version.json 提供的官方 SHA256 比对。
  Future<void> _verifyInstaller() async {
    if (_officialSha256.isEmpty) {
      _refreshUi(
        () => _updateResult =
            '尚未获取官方 SHA256。请先点「检查更新」，确认 version.json 含 sha256 字段后再校验。',
      );
      return;
    }
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['exe'],
      dialogTitle: '选择已下载的安装包',
    );
    final path = result?.files.single.path;
    if (path == null) return;
    _refreshUi(() {
      _verifyingInstaller = true;
      _updateResult = '正在计算安装包 SHA256…';
    });
    try {
      final check = await verifyInstallerSha256(path, _officialSha256);
      if (!mounted) return;
      final name = result!.files.single.name;
      _refreshUi(() {
        _lastShaCheck = check;
        _updateResult = formatSha256CheckMessage(
          check,
          fileName: name,
          officialSha256: _officialSha256,
          downloadUrl: _downloadUrlCtl.text.trim().isEmpty
              ? kDefaultDownloadUrl
              : _downloadUrlCtl.text.trim(),
        );
      });
      widget.onLog('安装包校验：${check.name} · $name');
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _updateResult = '校验失败：$e');
      widget.onLog('安装包校验失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _verifyingInstaller = false);
    }
  }

  /// 「关于」区块：品牌 + 一站式定位 + 版本 + 活跃维护信号 + 更新日志入口。
  Widget _aboutUpdateBlock(BuildContext context) {
    final c = McColors.of(context);
    final glossaryCounts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _brandCard(context),
        const SizedBox(height: 10),
        _updateCard(c),
      ],
    );
    final right = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _helpCard(c),
        const SizedBox(height: 10),
        _licenseCard(c),
        const SizedBox(height: 10),
        _changelogCard(c, glossaryCounts),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 820) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [left, const SizedBox(height: 10), right],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 6, child: left),
            const SizedBox(width: 12),
            Expanded(flex: 5, child: right),
          ],
        );
      },
    );
  }

  Widget _brandCard(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      decoration: BoxDecoration(
        color: c.grassSoft.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.grass.withValues(alpha: 0.18)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          const McBrandMark(size: 50),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'MC 汉化启动器',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '版本 v$kAppVersionShort · Windows 10 / 11 · x64',
                  style: TextStyle(fontSize: 11, color: c.text2),
                ),
                const SizedBox(height: 2),
                Text(
                  '启动、下载、整合包、汉化与配套工具 · 一站式',
                  style: TextStyle(fontSize: 11, color: c.text2),
                ),
                const SizedBox(height: 5),
                Wrap(
                  spacing: 12,
                  runSpacing: 2,
                  children: [
                    Text(
                      '最后更新 $kLastUpdated',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                    Text(
                      '持续维护中 · 意见反馈 QQ 1329915479',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _cardBox(
    McColors c, {
    required Widget child,
    EdgeInsetsGeometry? padding,
  }) {
    return Container(
      padding: padding ?? const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: child,
    );
  }

  Widget _cardTitle(McColors c, String text) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w700,
        color: c.text,
      ),
    );
  }

  Widget _updateCard(McColors c) {
    final downloadUrl = _downloadUrlCtl.text.trim().isEmpty
        ? kDefaultDownloadUrl
        : _downloadUrlCtl.text.trim();
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(c, '检查更新'),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '启动时自动检查',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '仅发现新版本时提示',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              Transform.scale(
                scale: 0.82,
                child: Switch(
                  value: widget.cfg.autoCheckUpdate,
                  onChanged: _toggleAutoCheckUpdate,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const Key('settings_check_update'),
                onPressed: _checkingUpdate ? null : _checkUpdate,
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                icon: _checkingUpdate
                    ? const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.system_update_alt, size: 15),
                label: Text(
                  _checkingUpdate ? '检查中' : '检查更新',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('settings_download_installer'),
                onPressed: () {
                  final u = _downloadUrlCtl.text.trim();
                  if (u.isEmpty) {
                    _refreshUi(() => _updateResult = '请先填写下载页地址');
                    return;
                  }
                  widget.cfg.downloadUrl = u;
                  widget.cfg.saveConfig();
                  _openUrl(u);
                },
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.cloud_download_outlined, size: 15),
                label: const Text('下载安装包', style: TextStyle(fontSize: 11.5)),
              ),
              OutlinedButton.icon(
                key: const Key('settings_download_portable'),
                onPressed: () => _openUrl(_portableUrl),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.archive_outlined, size: 15),
                label: const Text('下载便携版', style: TextStyle(fontSize: 11.5)),
              ),
              TextButton(
                onPressed: _verifyingInstaller ? null : _verifyInstaller,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  _verifyingInstaller ? '校验中…' : '校验安装包',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '已内置官方更新地址；下载完成后会依据官方 SHA256 校验值检查完整性。',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
          const SizedBox(height: 6),
          Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              children: [
                Icon(Icons.lock_outline, size: 13, color: c.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Tooltip(
                    message: downloadUrl,
                    child: Text(
                      downloadUrl,
                      key: const Key('settings_download_url_text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.text2),
                    ),
                  ),
                ),
                Tooltip(
                  message: '复制 GitHub 下载直链',
                  child: InkWell(
                    key: const Key('settings_copy_download_url'),
                    onTap: () => _copyLink(downloadUrl, '下载链接'),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        '复制链接',
                        style: TextStyle(fontSize: 10, color: c.diamond),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              children: [
                Icon(Icons.cloud_outlined, size: 13, color: c.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Tooltip(
                    message: kBackupDownloadUrl,
                    child: Text(
                      kBackupDownloadUrl,
                      key: const Key('settings_backup_download_url'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.text2),
                    ),
                  ),
                ),
                Tooltip(
                  message: '复制夸克备用链接',
                  child: InkWell(
                    key: const Key('settings_copy_backup_url'),
                    onTap: () => _copyLink(kBackupDownloadUrl, '备用链接'),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      child: Text(
                        '复制',
                        style: TextStyle(fontSize: 10, color: c.diamond),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_updateResult.isNotEmpty || _autoUpdateStatus.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: c.card2,
                border: Border.all(color: c.line2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_updateResult.isNotEmpty)
                    Text(
                      _updateResult,
                      style: TextStyle(fontSize: 11, color: c.text2),
                    ),
                  if (_autoUpdateStatus.isNotEmpty) ...[
                    const SizedBox(height: 5),
                    Text(
                      _autoUpdateStatus,
                      key: const Key('settings_auto_update_status'),
                      style: TextStyle(
                        fontSize: 11,
                        color: _autoUpdating ? c.gold : c.text2,
                        fontWeight: _autoUpdating ? FontWeight.w600 : null,
                      ),
                    ),
                  ],
                  if (_autoUpdating) ...[
                    const SizedBox(height: 6),
                    LinearProgressIndicator(
                      key: const Key('settings_auto_update_progress'),
                      value: _autoUpdateProgress > 0
                          ? _autoUpdateProgress
                          : null,
                      minHeight: 4,
                    ),
                  ],
                  if (_lastShaCheck == Sha256CheckResult.mismatch ||
                      _lastShaCheck == Sha256CheckResult.noBaseline) ...[
                    const SizedBox(height: 6),
                    OutlinedButton.icon(
                      key: const Key('settings_verify_redownload'),
                      onPressed: () {
                        final u = _downloadUrlCtl.text.trim().isEmpty
                            ? kDefaultDownloadUrl
                            : _downloadUrlCtl.text.trim();
                        _openUrl(u);
                      },
                      icon: const Icon(Icons.cloud_download_outlined, size: 14),
                      label: const Text(
                        '重新下载安装包',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _helpCard(McColors c) {
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _cardTitle(c, '帮助与反馈'),
          const SizedBox(height: 10),
          Row(
            children: [
              Text(
                '帮助中心',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                '分类、搜索、常见问题 · F1',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: widget.onOpenHelp,
                style: OutlinedButton.styleFrom(
                  backgroundColor: c.grassSoft.withValues(alpha: 0.45),
                  foregroundColor: c.grassDeep,
                  side: BorderSide(color: c.grass.withValues(alpha: 0.2)),
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.help_outline, size: 15),
                label: const Text('打开帮助中心', style: TextStyle(fontSize: 11.5)),
              ),
              OutlinedButton.icon(
                onPressed: _packDiagnostic,
                style: OutlinedButton.styleFrom(
                  backgroundColor: c.grassSoft.withValues(alpha: 0.45),
                  foregroundColor: c.grassDeep,
                  side: BorderSide(color: c.grass.withValues(alpha: 0.2)),
                  minimumSize: const Size(0, 34),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                icon: const Icon(Icons.archive_outlined, size: 15),
                label: const Text('打包诊断包', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 12,
            runSpacing: 2,
            children: [
              TextButton.icon(
                onPressed: _openCrashLogs,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                icon: const Icon(Icons.folder_open, size: 14),
                label: const Text('打开日志目录'),
              ),
              TextButton.icon(
                onPressed: _exportCrashLog,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  textStyle: const TextStyle(fontSize: 11),
                ),
                icon: const Icon(Icons.ios_share, size: 14),
                label: const Text('导出当前日志'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _licenseCard(McColors c) {
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(c, '许可与第三方声明'),
          const SizedBox(height: 6),
          Text(
            '软件本体免费使用，不允许商业用途；内置词库与皮肤素材保留各自署名和许可。Minecraft 是 Mojang AB 的商标，本工具为非官方第三方项目。',
            style: TextStyle(fontSize: 10.5, color: c.text2, height: 1.55),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: _showChangelog,
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(
              '查看完整声明与第三方组件',
              style: TextStyle(fontSize: 10.5, color: c.diamond),
            ),
          ),
        ],
      ),
    );
  }

  Widget _changelogCard(McColors c, GlossarySourceCounts glossaryCounts) {
    final latest = kChangelog.isNotEmpty ? kChangelog.first : null;
    return _cardBox(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _cardTitle(c, '更新日志'),
          const SizedBox(height: 6),
          Text(
            latest == null
                ? '当前版本 v$kAppVersionShort'
                : 'v${latest.version} · ${latest.date}：${latest.notes}',
            style: TextStyle(fontSize: 10.5, color: c.text2, height: 1.5),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 3),
          Text(
            '当前词库生效 ${glossaryCounts.effective} 条 · 完整历史与第三方组件清单可随时离线查看。',
            style: TextStyle(fontSize: 10, color: c.muted, height: 1.4),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _showChangelog,
            style: OutlinedButton.styleFrom(
              backgroundColor: c.grassSoft.withValues(alpha: 0.4),
              foregroundColor: c.grassDeep,
              side: BorderSide(color: c.grass.withValues(alpha: 0.18)),
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            child: const Text('查看关于与更新日志', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  /// 关于区的一条法务语句：`标签：正文`，标签用强调色便于扫读。
  Widget _legalLine(BuildContext context, String tag, String body) {
    final c = McColors.of(context);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$tag：',
            style: TextStyle(
              fontSize: 10.5,
              color: c.text2,
              fontWeight: FontWeight.w600,
              height: 1.5,
            ),
          ),
          TextSpan(
            text: body,
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5),
          ),
        ],
      ),
    );
  }

  /// 使用教程：可折叠分组，覆盖各模块及推荐的汉化工作流。
  /// 默认收起，避免把设置页撑得过长。
  Widget _guideBlock(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest
            .withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Theme.of(context).dividerColor.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
            onTap: () => _refreshUi(() => _showGuide = !_showGuide),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
              child: Row(
                children: [
                  Icon(
                    Icons.school_outlined,
                    size: 19,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      '使用教程',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text(
                    _showGuide ? '收起' : '展开',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: McColors.of(context).text2,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    _showGuide ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: McColors.of(context).text2,
                  ),
                ],
              ),
            ),
          ),
          if (_showGuide) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final e in kHelpEntries.where(
                    (e) => e.category != HelpCategory.faq,
                  )) ...[
                    _guideTip(
                      icon: _helpIcon(e.icon),
                      title: e.title,
                      body: e.body,
                      highlight: e.highlight,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (widget.onOpenHelp != null) ...[
                    const SizedBox(height: 2),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: widget.onOpenHelp,
                        icon: const Icon(Icons.open_in_new, size: 14),
                        label: const Text('打开帮助中心（可搜索 / 常见问题）'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  IconData _helpIcon(String name) => switch (name) {
    'bolt' => Icons.bolt,
    'construction' => Icons.construction_outlined,
    'quiz' => Icons.quiz_outlined,
    'menu_book' => Icons.menu_book_outlined,
    'download' => Icons.download_outlined,
    'health' => Icons.health_and_safety_outlined,
    'keyboard' => Icons.keyboard_outlined,
    _ => Icons.help_outline,
  };

  Widget _guideTip({
    required IconData icon,
    required String title,
    required String body,
    bool highlight = false,
  }) {
    final primary = Theme.of(context).colorScheme.primary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: highlight
            ? primary.withValues(alpha: 0.07)
            : Theme.of(context).colorScheme.surface.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlight
              ? primary.withValues(alpha: 0.3)
              : Theme.of(context).dividerColor.withValues(alpha: 0.4),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.65,
                    color: McColors.of(context).text2,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 内置「关于与更新日志」弹窗（离线可看）。
  ///
  /// 上半部是授权 / 素材 / 非官方声明，下半部是更新日志。合成一屏而不是
  /// 分开两个入口：用户点「更新日志」时通常就是想确认「这软件能不能用、
  /// 里面装的是谁的东西」，这两件事本就该在同一处回答。
  /// 不放进设置页正文，是因为正文纵向高度被几处 UI 测试按滚动命中位置依赖。
  void _showChangelog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('关于与更新日志'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 授权 / 素材 / 非官方声明放在更新日志顶部：这里是「关于本软件」
                // 的集中入口，用户打开就想知道能怎么用、装了什么。
                // 不放进设置页正文，是因为正文纵向高度被几处 UI 测试依赖。
                for (final line in <(String, String)>[
                  ('授权', kLicenseNotice),
                  ('素材', kThirdPartyAssetNotice),
                  ('声明', kDisclaimerNotice),
                ]) ...[
                  _legalLine(ctx, line.$1, line.$2),
                  const SizedBox(height: 5),
                ],
                _legalLine(
                  ctx,
                  '详情',
                  '完整声明见安装目录 THIRD_PARTY_DATA.md 与 assets/builtin_skins/SOURCE.md。',
                ),
                const SizedBox(height: 6),
                _legalLine(ctx, '组件', kComponentCredits),
                const Divider(height: 22),
                for (final entry in kChangelog) ...[
                  Text(
                    'v${entry.version} · ${entry.date}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    entry.notes,
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 14),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }
}
