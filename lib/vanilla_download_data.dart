// ignore_for_file: invalid_use_of_protected_member
part of 'vanilla_download_tab.dart';

extension _VanillaDownloadTabData on _VanillaDownloadTabState {
  List<RemoteVersion> _readManifestCache() {
    try {
      final f = File(_manifestCachePath);
      if (!f.existsSync()) return const [];
      final d = jsonDecode(f.readAsStringSync());
      if (d is! Map) return const [];
      final list = d['versions'];
      if (list is! List) return const [];
      final out = <RemoteVersion>[];
      for (final e in list) {
        if (e is! Map) continue;
        final id = '${e['id'] ?? ''}';
        if (id.isEmpty) continue;
        out.add(
          RemoteVersion(
            id,
            '${e['type'] ?? 'release'}',
            '${e['url'] ?? ''}',
            DateTime.tryParse('${e['releaseTime'] ?? ''}'),
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void _writeManifestCache(List<RemoteVersion> list) {
    if (list.isEmpty) return;
    try {
      final data = {
        'savedAt': DateTime.now().toIso8601String(),
        'versions': [
          for (final v in list)
            {
              'id': v.id,
              'type': v.type,
              'url': v.url,
              'releaseTime': v.releaseTime?.toIso8601String(),
            },
        ],
      };
      File(_manifestCachePath).writeAsStringSync(jsonEncode(data));
    } catch (_) {
      // 缓存写失败不影响主流程（下次仍会走网络）。
    }
  }

  /// 拉版本清单。[silent] 为 true 时不弹警告（进页面自动加载失败不该打断
  /// 用户），错误只留在状态条与空态里；[force] 绕过清单缓存。
  Future<void> _loadVersions({bool silent = false, bool force = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _cancelRequested = false;
      _loadError = '';
      // 已有列表时只说「后台刷新」，不要把界面打回加载态。
      _status = _versions.isEmpty
          ? '正在获取版本清单（${_useMirror ? 'BMCLAPI 镜像' : 'Mojang 官方'}）…'
          : '正在后台刷新版本清单…';
    });
    try {
      final f = widget.versionFetcher;
      final list = f != null
          ? await f(_source)
          : await fetchVersionManifest(
              _source,
              cancel: () => _cancelRequested,
              force: force,
              // 自动加载只等 12 秒：离线时宁可快速落到「重试」，也别让空态
              // 转圈一分钟；用户手动点重试仍走默认 30 秒。
              timeoutSeconds: silent ? 12 : 30,
            );
      if (!mounted) return;
      setState(() {
        _versions = list;
        _status = list.isEmpty
            ? '没有取到版本清单，检查网络或切换下载源重试'
            : '已加载 ${list.length} 个版本';
        if (list.isNotEmpty &&
            (_picked == null || !list.any((e) => e.id == _picked!.id))) {
          _picked = latestReleaseAndSnapshot(list).$1 ?? list.first;
        }
      });
      if (list.isNotEmpty && mounted) _ensureProbe(_picked!);
      _writeManifestCache(list);
      widget.onLog('原版版本清单：${list.length} 个');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _status = '获取失败：$e';
        _loadError = '$e';
      });
      if (!silent) widget.onWarn('获取版本清单失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _chooseDir() async {
    try {
      final picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择原版游戏目录（版本会装进其下 versions）',
        initialDirectory: Directory(_mcDir).existsSync() ? _mcDir : null,
      );
      if (picked == null || picked.isEmpty || !mounted) return;
      setState(() {
        _store.vanillaInstallDir = picked;
        _store.save();
      });
      widget.onLog('原版下载目标目录：$picked');
    } catch (e) {
      widget.onWarn('选择目录失败：$e');
    }
  }

  void _toggleMirror(bool value) {
    setState(() {
      _useMirror = value;
      _store.downloadMirror = value ? 'bmclapi' : 'official';
      _store.save();
      _status = value ? '已切换到 BMCLAPI 镜像' : '已切换到 Mojang 官方源';
    });
    // 换源后立刻重拉：旧列表来自另一个源，留着容易让人以为已经切好了。
    if (!_busy) _loadVersions(force: true, silent: true);
  }

  /// 安装完成统一出口：宿主能登记版本时交给它（宿主负责登记 + 刷新，
  /// 装完直接出现在版本管理里），否则退回只刷新的老回调。
  void _notifyInstalled(String dir, String versionId) {
    final hook = widget.onVersionInstalled;
    if (hook != null) {
      hook(dir, versionId);
    } else {
      widget.onInstalled();
    }
  }
}
