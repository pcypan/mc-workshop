part of 'download_center_panel.dart';

extension _DownloadCenterDownloads on _DownloadCenterPanelState {
  /// 用系统默认浏览器打开网页。
  ///
  /// 统一走 core/web_launcher：Windows 上 `explorer <url>` 遇到查询串时
  /// 可能误判为本地路径弹出文件夹，`cmd /c start "" <url>` 才是可靠写法。
  Future<void> openInBrowser(String url) => openWebUrl(url);

  Future<void> _select(CenterItem item) async {
    _refreshUi(() {
      _selected = item;
      _files = const [];
      _picked = null;
    });
    _resetDetailScroll();
    if (item.platform == 'mcmod') {
      // MC百科是资料站，拉不到可直下的版本列表。这里只展开说明面板，
      // 由面板里的「打开 MC百科下载」按钮跳转，避免点下载就意外打开网页。
      _refreshUi(() => _status = 'MC百科资源需在网页下载，展开后点下方按钮打开');
      return;
    }
    _refreshUi(() {
      _busy = true;
      _status = '获取 ${item.title} 的版本列表…';
      _deps = const ModDependencyResult();
      _depsLoading = item.platform != 'mcmod';
    });
    // 依赖查询与版本列表并行，且不阻塞版本列表：失败只影响依赖区。
    if (item.platform != 'mcmod') {
      fetchModDependencies(item)
          .then((d) {
            if (!mounted || _selected?.id != item.id) return;
            _refreshUi(() {
              _deps = d;
              _depsLoading = false;
            });
          })
          .catchError((_) {
            if (!mounted) return;
            _refreshUi(() => _depsLoading = false);
          });
    } else {
      _depsLoading = false;
    }
    try {
      final files = await fetchCenterFiles(item);
      if (!mounted) return;
      final picked = pickCenterFile(
        files,
        gameVersion: _effectiveVersion,
        loader: _effectiveLoader,
      );
      _refreshUi(() {
        _files = files;
        _picked = picked;
        _status = files.isEmpty
            ? '没有可用版本'
            : '已选 ${picked?.version ?? ''}（${picked?.releaseType ?? ''}）'
                  '${_compatible(picked) ? '' : ' · ⚠ 未匹配当前版本/加载器，请确认兼容性'}';
      });
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _status = '版本列表获取失败：$e');
      widget.onWarn('版本列表获取失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _busy = false);
    }
  }

  String _itemKey(CenterItem item) => '${item.platform}:${item.id}';

  /// 下载量/关注数格式化：>=1万显示 x.x万，>=1亿显示 x.x亿。
  String formatCount(int n) {
    if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(1)}亿';
    if (n >= 10000) return '${(n / 10000).toStringAsFixed(1)}万';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }

  /// 结果行的关键信息：游戏类别(科技/魔法/冒险) + MC版本 + 加载器 + 下载量。
  /// 全部来自搜索 API，零额外网络请求。
  String metaLine(CenterItem item) {
    final parts = <String>[];
    // 游戏类别放最前：用户搜整合包时最关心的「类型」。
    if (item.gameCategories.isNotEmpty) {
      parts.add('【${item.gameCategories.take(3).join('/')}】');
    }
    final vers = item.gameVersions;
    if (vers.isNotEmpty) {
      // 版本按从新到旧截取 3 个展示（API 一般已按时间排，取前几个）。
      final shown = vers.take(3).join('/');
      parts.add('MC $shown${vers.length > 3 ? '…' : ''}');
    }
    if (item.loaders.isNotEmpty) {
      parts.add(
        item.loaders
            .map((l) => l.isEmpty ? '' : l[0].toUpperCase() + l.substring(1))
            .join('/'),
      );
    }
    if (item.downloads > 0) parts.add('${formatCount(item.downloads)}次下载');
    if (item.follows > 0) parts.add('${formatCount(item.follows)}关注');
    return parts.join(' · ');
  }

  /// 整合包：异步探测该版本的 mod 数量（下载 mrpack 解析索引，带缓存）。
  void _probeModCount(CenterFile f) {
    if (_kind != CenterKind.modpack) return;
    final key = '${_selected?.platform}:${f.name}';
    if (_probe.has(key)) return;
    if (_probing.contains(key)) return;
    _probing.add(key);
    _probe.probe(key, f.url).then((_) {
      if (!mounted) return;
      _refreshUi(() => _probing.remove(key));
    });
  }

  /// 结果行上的「下载」按钮：再次点击收起，首次点击拉取并展开版本列表。
  Future<void> _toggleExpand(CenterItem item) async {
    final key = _itemKey(item);
    if (_expandedKey == key) {
      _refreshUi(() {
        _expandedKey = null;
        _selected = null;
        _files = const [];
        _picked = null;
        _status = '';
      });
      return;
    }
    // 关键：先同步展开面板并标记忙碌，再异步拉版本。
    // 之前是 await 网络请求后才展开，国内访问 Modrinth/CurseForge 卡住时
    // 用户会看到"点下载没反应"；现在面板立即出现并显示加载转圈。
    _refreshUi(() {
      _selected = item;
      _expandedKey = key;
      _files = const [];
      _picked = null;
      _status = '获取 ${item.title} 的版本列表…';
      if (item.platform != 'mcmod') _busy = true;
    });
    await _select(item);
  }

  Future<void> _download({bool localize = false}) async {
    final f = _picked;
    if (f == null) return;
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    // 目标目录（尤其 mods/）可能还没创建，自动建好再下载，避免按钮看似失效。
    if (!Directory(target).existsSync()) {
      try {
        Directory(target).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建下载目录：$target · $e');
        return;
      }
    }
    _refreshUi(() {
      _busy = true;
      _cancelRequested = false;
      _canCancel = true;
      _status = '下载 ${f.name}…';
    });
    try {
      final out = await downloadCenterFile(
        f,
        target,
        onProgress: (p) {
          if (mounted) _refreshUi(() => _progress = p);
        },
        cancel: () => _cancelRequested,
        manager: DownloadManager.instance,
        onSessionReady: (s) {
          if (mounted) _refreshUi(() => _activeSession = s);
        },
      );
      if (!mounted) return;
      widget.onLog('已下载：${File(out).lengthSync()} 字节 → $out');
      _recordStats(f.name);
      // 同名文件此前失败过，现在成功就清掉对应失败记录。
      _refreshUi(() {
        _status = '已安装：${f.name}';
        _failures.removeWhere(
          (x) => x.file.name == f.name && x.target == target,
        );
      });
      widget.onInstalled();
      // 「下载并汉化」：把落盘的 JAR 交给上层，串起汉化→应用实例→进游戏链路。
      if (localize && widget.onLocalizeAfterDownload != null) {
        widget.onLocalizeAfterDownload!(out);
      }
    } catch (e) {
      if (!mounted) return;
      final failure = classifyDownloadError(e);
      _refreshUi(() {
        if (failure.kind == DownloadFailureKind.cancelled) {
          _status = '已取消下载';
        } else {
          _status = '下载失败：${failure.reason}';
          _failures.removeWhere(
            (x) => x.file.name == f.name && x.target == target,
          );
          _failures.add(_FailedItem(f, target, failure));
        }
      });
      if (failure.kind != DownloadFailureKind.cancelled) {
        widget.onWarn('下载失败：${failure.reason} · ${failure.suggestion}');
      }
    } finally {
      if (mounted) {
        _refreshUi(() {
          _busy = false;
          _canCancel = false;
          _activeSession = null;
          _progress = null;
        });
      }
    }
  }

  /// 切换购物车：勾选加入、再点移除。MC百科网页资料站不可加入。
  void _toggleCart(CenterItem item) {
    if (item.platform == 'mcmod') return;
    final key = _itemKey(item);
    _refreshUi(() {
      if (_cart.containsKey(key)) {
        _cart.remove(key);
      } else {
        _cart[key] = item;
      }
    });
  }

  /// 一键批量安装购物车里的所有 Mod。
  /// 逐项：拉版本列表 → 自动选兼容版本 → 下载，复用单文件下载的
  /// 取消/校验/失败归类逻辑；单项失败不中断整批，最后汇总成功/失败数。
  Future<void> _downloadCart() async {
    if (_cart.isEmpty || _busy) return;
    final target = _effectiveTargetDir;
    if (target.isEmpty) {
      widget.onWarn(_emptyTargetHint);
      return;
    }
    if (!Directory(target).existsSync()) {
      try {
        Directory(target).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建下载目录：$target · $e');
        return;
      }
    }
    final items = _cart.values.toList(growable: false);
    _refreshUi(() {
      _busy = true;
      _cancelRequested = false;
      _canCancel = true;
      _status = '批量安装 ${items.length} 个 Mod…';
    });
    var ok = 0;
    var fail = 0;
    var cancelled = false;
    final succeeded = <CenterItem>[];
    for (var i = 0; i < items.length; i++) {
      if (_cancelRequested) {
        cancelled = true;
        break;
      }
      final item = items[i];
      _refreshUi(() {
        _status = '批量安装 ${i + 1}/${items.length}：${item.title}';
      });
      try {
        final files = await fetchCenterFiles(item);
        if (_cancelRequested) {
          cancelled = true;
          break;
        }
        final picked = pickCenterFile(
          files,
          gameVersion: _effectiveVersion,
          loader: _effectiveLoader,
        );
        if (picked == null) throw Exception('没有匹配当前版本的可用文件');
        final out = await downloadCenterFile(
          picked,
          target,
          onProgress: (p) {
            if (mounted) _refreshUi(() => _progress = p);
          },
          cancel: () => _cancelRequested,
          manager: DownloadManager.instance,
          onSessionReady: (s) {
            if (mounted) _refreshUi(() => _activeSession = s);
          },
        );
        if (!mounted) return;
        widget.onLog('批量安装：${File(out).lengthSync()} 字节 → $out');
        _recordStats(picked.name);
        ok++;
        succeeded.add(item);
      } catch (e) {
        if (!mounted) return;
        final failure = classifyDownloadError(e);
        if (failure.kind == DownloadFailureKind.cancelled) {
          cancelled = true;
          break;
        }
        fail++;
        widget.onWarn('${item.title} 安装失败：${failure.reason}');
      }
    }
    if (!mounted) return;
    _refreshUi(() {
      _status = cancelled
          ? '批量安装已取消：成功 $ok，失败 $fail'
          : '批量安装完成：成功 $ok，失败 $fail';
      _busy = false;
      _canCancel = false;
      _activeSession = null;
      _progress = null;
      // 成功的项从购物车移除，失败的保留方便重试。
      for (final item in succeeded) {
        _cart.remove(_itemKey(item));
      }
    });
    if (ok > 0) widget.onInstalled();
  }

  /// 整合包独立下载：只把 .mrpack / .zip 落到本地目录，不自动解包安装。
  /// 安装仍由整合包中心负责，避免下载中心与安装流程重复。
  Future<void> _downloadModpack() async {
    final f = _picked;
    if (f == null) return;
    final target = _effectiveModpackDir;
    if (target.isEmpty) {
      widget.onWarn('请先选择整合包下载目录');
      return;
    }
    if (!Directory(target).existsSync()) {
      // 用户指定的目录不存在则尝试创建（游戏目录已存在时不会走到这里）。
      try {
        Directory(target).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建下载目录：$target · $e');
        return;
      }
    }
    _refreshUi(() {
      _busy = true;
      _cancelRequested = false;
      _canCancel = true;
      _status = '下载整合包 ${f.name}…';
    });
    try {
      final out = await downloadCenterFile(
        f,
        target,
        onProgress: (p) {
          if (mounted) _refreshUi(() => _progress = p);
        },
        cancel: () => _cancelRequested,
        manager: DownloadManager.instance,
        onSessionReady: (s) {
          if (mounted) _refreshUi(() => _activeSession = s);
        },
      );
      if (!mounted) return;
      widget.onLog('整合包已下载：${File(out).lengthSync()} 字节 → $out');
      _recordStats(f.name);
      _refreshUi(() {
        _status = '已下载整合包：${f.name} → $target';
        _failures.removeWhere(
          (x) => x.file.name == f.name && x.target == target,
        );
      });
      // 判断包内是否真实含 mods 文件夹：清单型 mrpack 只有一份 json，
      // 必须先在游戏中心安装、把 mod 拉下来才能汉化；自带 mod 的包可直接汉化。
      final (hasMods, _) = modpackContentProbe(_readBytesSafe(out));
      if (widget.onModpackDownloaded != null ||
          widget.onModpackInstallRequested != null) {
        final go = await showGoLocalizeAfterDownloadDialog(
          context,
          fileName: f.name,
          path: out,
          hasModsFolder: hasMods,
        );
        if (go != true || !mounted) return;
        if (hasMods) {
          widget.onModpackDownloaded?.call(out);
        } else {
          if (widget.onModpackInstallRequested != null) {
            widget.onModpackInstallRequested!(out);
          } else {
            // 宿主未提供「去安装」回调时退回汉化页（仍会提示先安装）。
            widget.onModpackDownloaded?.call(out);
          }
        }
      } else if (widget.onOpenModpackCenter != null) {
        widget.onWarn('整合包已下载，可到「汉化工具 → 整合包汉化」安装 / 汉化');
      }
    } catch (e) {
      if (!mounted) return;
      final failure = classifyDownloadError(e);
      _refreshUi(() {
        if (failure.kind == DownloadFailureKind.cancelled) {
          _status = '已取消下载';
        } else {
          _status = '下载失败：${failure.reason}';
          _failures.removeWhere(
            (x) => x.file.name == f.name && x.target == target,
          );
          _failures.add(_FailedItem(f, target, failure));
        }
      });
      if (failure.kind != DownloadFailureKind.cancelled) {
        widget.onWarn('下载失败：${failure.reason} · ${failure.suggestion}');
      }
    } finally {
      if (mounted) {
        _refreshUi(() {
          _busy = false;
          _canCancel = false;
          _activeSession = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _pickModpackDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择整合包下载目录',
    );
    if (dir == null || !mounted) return;
    _refreshUi(() => _modpackDownloadDir = dir);
    _persistViewPrefs();
  }

  /// 仅重试失败项：逐条重下，成功的移除记录，失败的更新原因。
  Future<void> _retryFailures() async {
    if (_busy || _failures.isEmpty) return;
    // 只重试「值得重试」的；404 之类重试也没用，直接跳过。
    final pending = _failures
        .where((x) => x.failure.worthRetry)
        .map((x) => _FailedItem(x.file, x.target, x.failure))
        .toList();
    if (pending.isEmpty) {
      widget.onWarn('失败项里没有可重试的（多为资源不存在）');
      return;
    }
    _refreshUi(() {
      _busy = true;
      _retrying = true;
      _canCancel = true;
      _cancelRequested = false;
      _status = '重试 ${pending.length} 个失败项…';
    });
    var ok = 0;
    var fail = 0;
    try {
      for (final item in pending) {
        if (_cancelRequested) break;
        if (!mounted) return;
        _refreshUi(() => _status = '重试 ${item.file.name}…');
        try {
          await downloadCenterFile(
            item.file,
            item.target,
            cancel: () => _cancelRequested,
            manager: DownloadManager.instance,
            onSessionReady: (s) {
              if (mounted) _refreshUi(() => _activeSession = s);
            },
          );
          ok++;
          if (mounted) {
            _refreshUi(
              () => _failures.removeWhere(
                (x) => x.file.name == item.file.name && x.target == item.target,
              ),
            );
          }
        } catch (e) {
          fail++;
          final f = classifyDownloadError(e);
          if (mounted) {
            _refreshUi(() {
              final idx = _failures.indexWhere(
                (x) => x.file.name == item.file.name && x.target == item.target,
              );
              if (idx >= 0) {
                _failures[idx] = _FailedItem(item.file, item.target, f);
              }
            });
          }
        }
      }
      if (!mounted) return;
      _refreshUi(() => _status = '重试完成：成功 $ok，仍失败 $fail');
      if (ok > 0) widget.onInstalled();
    } finally {
      if (mounted) {
        _refreshUi(() {
          _busy = false;
          _retrying = false;
          _canCancel = false;
          _activeSession = null;
        });
      }
    }
  }

  /// 版本列表里是否找到与当前游戏版本/加载器兼容的文件。
  bool _compatible(CenterFile? f) {
    if (f == null) return false;
    final gv = widget.gameVersion;
    if (gv.isNotEmpty && !f.gameVersions.contains(gv)) return false;
    if (_kind == CenterKind.mod && widget.loader.isNotEmpty) {
      final l = widget.loader.toLowerCase();
      if (!f.loaders.any((x) => x.toLowerCase() == l) &&
          !f.gameVersions.any((x) => x.toLowerCase() == l)) {
        return false;
      }
    }
    return true;
  }

  /// 状态图标：成功 / 失败 / 取消 / 下载中 / 搜索中 / 普通信息。
  IconData get _statusIcon {
    final s = _status;
    if (s.startsWith('已安装') || s.startsWith('重试完成') || s.startsWith('已下载')) {
      return Icons.check_circle_outline;
    }
    if (s.contains('失败') || s.contains('不存在') || s.contains('未匹配')) {
      return Icons.error_outline;
    }
    if (s.contains('取消')) return Icons.cancel_outlined;
    if (s.contains('下载') || s.contains('重试')) return Icons.downloading_outlined;
    if (s.contains('搜索') || s.contains('获取') || s.contains('列表')) {
      return Icons.search;
    }
    return Icons.info_outline;
  }

  Color _statusColor(McColors c) {
    final s = _status;
    if (s.startsWith('已安装') || s.startsWith('重试完成') || s.startsWith('已下载')) {
      return c.grass;
    }
    if (s.contains('失败') || s.contains('不存在') || s.contains('未匹配')) {
      return c.red;
    }
    if (s.contains('正在') || s.contains('加载') || s.contains('搜索')) {
      return c.grass;
    }
    return c.muted;
  }

  /// 分类图标：与顶部 tab 保持一致。
  IconData _kindIcon(CenterKind kind) {
    return switch (kind) {
      CenterKind.mod => Icons.extension_outlined,
      CenterKind.resourcepack => Icons.wallpaper_outlined,
      CenterKind.shader => Icons.brightness_7_outlined,
      CenterKind.datapack => Icons.data_object_outlined,
      CenterKind.modpack => Icons.inventory_2_outlined,
    };
  }

  /// 版本发布类型图标：正式版 / beta / alpha / 快照。
  IconData _releaseIcon(String releaseType) {
    final r = releaseType.toLowerCase();
    if (r == 'release') return Icons.verified_outlined;
    if (r == 'beta') return Icons.science_outlined;
    if (r == 'alpha') return Icons.bug_report_outlined;
    return Icons.hourglass_empty;
  }

  Color _releaseColor(String releaseType, McColors c) {
    final r = releaseType.toLowerCase();
    if (r == 'release') return c.grass;
    if (r == 'beta') return c.diamond;
    if (r == 'alpha') return c.gold;
    return c.muted;
  }

  /// 失败原因图标：让不同类型一眼可辨。
  IconData _failureIcon(DownloadFailureKind kind) {
    return switch (kind) {
      DownloadFailureKind.notFound => Icons.link_off,
      DownloadFailureKind.checksum => Icons.verified_outlined,
      DownloadFailureKind.timeout => Icons.schedule,
      DownloadFailureKind.network => Icons.wifi_off,
      DownloadFailureKind.cancelled => Icons.cancel_outlined,
      DownloadFailureKind.noSource => Icons.cloud_off_outlined,
      DownloadFailureKind.quota => Icons.speed,
      DownloadFailureKind.other => Icons.error_outline,
    };
  }
}
