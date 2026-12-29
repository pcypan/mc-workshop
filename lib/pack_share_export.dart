// ignore_for_file: invalid_use_of_protected_member
part of 'pack_share_tab.dart';

extension _PackShareExport on _PackShareTabState {
  void _switchMode(String mode) {
    if (_packMode == mode || _busy) return;
    setState(() {
      _packMode = mode;
      if (_exportPath.isNotEmpty) {
        final dir = File(_exportPath).parent.path;
        final safe = _sanitize(_instanceName);
        _exportPath = mode == 'full'
            ? _join(dir, '$safe-完整包.zip')
            : _join(dir, '$safe-1.0.0.mrpack');
      }
    });
  }

  Future<void> _pickExportPath() async {
    final isFull = _packMode == 'full';
    final out = await FilePicker.platform.saveFile(
      dialogTitle: isFull ? '保存完整包（解压即玩）' : '保存整合包',
      fileName: _baseName(_exportPath).isEmpty
          ? '${_sanitize(_instanceName)}${isFull ? '-完整包.zip' : '.mrpack'}'
          : _baseName(_exportPath),
      type: FileType.custom,
      allowedExtensions: isFull ? const ['zip'] : const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty) return;
    setState(() => _exportPath = out);
  }

  Future<void> _exportPack({bool? full}) async {
    final isFull = full ?? _packMode == 'full';
    final problem = _validDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = _exportPath.trim().isEmpty
        ? _join(
            _join(File(widget.cfg.dataDir).parent.path, 'exports'),
            '${_sanitize(_instanceName)}${isFull ? '-完整包.zip' : '-1.0.0.mrpack'}',
          )
        : _exportPath.trim();
    setState(() {
      _busy = true;
      _status = '正在准备打包…';
      _progress = 0;
      _lastExportPath = '';
    });
    InstancePackResult res;
    if (isFull) {
      res = await exportFullInstancePack(
        instanceRoot: _mcDir,
        outputPath: out,
        name: _instanceName,
        includeSaves: _includeSaves,
        readmeText:
            'MC 汉化启动器 · 完整整合包（解压即玩）\n'
            '================================\n'
            '实例：$_instanceName\n'
            'Minecraft $_mcVersion · $_loader\n\n'
            '使用方法：\n'
            '1. 把整个压缩包解压到任意目录（路径建议不含特殊符号）。\n'
            '2. 用 PCL / HMCL / MC 汉化启动器，把「游戏目录」指向解压出来的文件夹。\n'
            '3. 直接启动即可，Mod 与配置都已就位。\n\n'
            '说明：已自动排除日志、崩溃报告、截图、账号凭据与启动器私有配置。\n'
            '${_includeSaves ? '已包含存档（saves）。' : '未包含存档（saves）。'}',
        progressCb: (done, total, phase) {
          if (!mounted) return;
          setState(() {
            _status = '$phase（$done / $total）';
            _progress = total <= 0 ? null : done / total;
          });
        },
      );
    } else {
      final extraDirs = <String, String>{};
      for (final sub in kInstancePackAutoDirs) {
        final p = _resolveDir(sub);
        if (_dirExists(p)) extraDirs[sub] = p;
      }
      res = await exportGameInstancePack(
        modsDir: _resolveDir('mods'),
        outputPath: out,
        name: _instanceName,
        packVersion: '1.0.0',
        mcVersion: _mcVersion,
        loader: _loader,
        loaderVersion: _loaderVersion,
        configDir: _resolveDir('config'),
        resourcePacksDir: _resolveDir('resourcepacks'),
        shaderPacksDir: _resolveDir('shaderpacks'),
        savesDir: _resolveDir('saves'),
        extraDirs: extraDirs,
        options: InstancePackOptions(
          includeConfig: _includeConfig,
          includeResourcePacks: _includeResourcepacks,
          includeShaderPacks: _includeShaderpacks,
          includeSaves: _includeSaves,
        ),
        progressCb: (done, total, phase) {
          if (!mounted) return;
          setState(() {
            _status = '$phase（$done / $total）';
            _progress = total <= 0 ? null : done / total;
          });
        },
      );
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = null;
      _lastOk = res.ok;
      _lastExportPath = res.ok ? res.path : '';
      _status = res.ok
          ? '已导出：${_baseName(res.path)} · ${res.message}'
          : res.message;
    });
    if (res.ok) {
      widget.onLog('整合包已导出：${res.path}（${res.message}）');
    } else {
      widget.onWarn(res.message);
    }
  }

  Future<void> _exportShare() async {
    final problem = _validDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出整合包分享文件',
      fileName: 'shared_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty) return;
    setState(() => _sharingBusy = true);
    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _instanceName.isEmpty ? '共享整合包' : _instanceName,
        packVersion: '1.0.0',
        mcVersion: _mcVersion,
        loader: _loader,
        mode: ModpackExportMode.share,
        includeConfig: _includeConfig,
      ),
    );
    if (!mounted) return;
    setState(() {
      _sharingBusy = false;
      _lastOk = res.ok;
      _status = res.ok
          ? '已导出分享包：${_baseName(res.path)} · ${res.message}'
          : res.message;
      if (res.ok) _lastExportPath = res.path;
    });
    if (res.ok) {
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  Future<void> _exportUpload() async {
    final problem = _validDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出 Modrinth 上传包',
      fileName: 'upload_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack'],
    );
    if (out == null || out.isEmpty) return;
    setState(() {
      _sharingBusy = true;
      _status = '正在反查 Modrinth 托管信息…';
      _lastOk = true;
    });
    final localSha1 = <String, String>{};
    final modsDir = _modsDir;
    if (_dirExists(modsDir)) {
      for (final e in Directory(modsDir).listSync(recursive: true)) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled')) {
          continue;
        }
        final rel = e.path
            .substring(modsDir.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/'), '');
        try {
          localSha1[rel] = sha1.convert(e.readAsBytesSync()).toString();
        } catch (_) {}
      }
    }
    final identities = await lookupModrinthVersions(
      localSha1.values,
      fetchTitles: false,
    );
    final hosted = buildHostedMap(localSha1: localSha1, identities: identities);
    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _instanceName.isEmpty ? '整合包' : _instanceName,
        packVersion: '1.0.0',
        mcVersion: _mcVersion,
        loader: _loader,
        mode: ModpackExportMode.modrinth,
        includeConfig: _includeConfig,
        hosted: hosted,
        description: '由 MC 汉化启动器导出的 Modrinth 整合包',
      ),
    );
    if (!mounted) return;
    setState(() {
      _sharingBusy = false;
      _lastOk = res.ok;
      _status = res.ok
          ? '已导出上传包：${_baseName(res.path)} · ${res.message}'
          : res.message;
      if (res.ok) _lastExportPath = res.path;
    });
    if (res.ok) {
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }
}
