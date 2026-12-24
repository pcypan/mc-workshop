// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherMods on LauncherTabState {
  /// 与 listMods 一致的排序：启用的在前，再按展示名排序。
  /// 局部更新后手动重排，避免整表 _loadMods 重建导致滚动位置跳回顶部。
  List<ModEntry> _sortedMods(List<ModEntry> mods) {
    final out = List<ModEntry>.from(mods);
    out.sort((a, b) {
      if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
      return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
    return out;
  }

  /// 同步单条或一批条目的「文件改名」结果到内存列表。
  /// [renamed] 里是「原条目 path → 新 path」；新 path 与原来不同表示文件名变了。
  void _applyModRenames(Map<String, String> renamed) {
    if (renamed.isEmpty || !mounted) return;
    setState(() {
      _mods = _sortedMods(_mods.map((m) {
        final newPath = renamed[m.path];
        if (newPath == null || newPath == m.path) return m;
        return m.copyWith(
          fileName: newPath.split(Platform.pathSeparator).last,
          path: newPath,
          enabled: !m.enabled,
        );
      }).toList());
    });
  }

  Future<void> _toggleMod(ModEntry m) async {
    try {
      final newPath = setModEnabled(m, !m.enabled);
      widget.onLog('${m.enabled ? '禁用' : '启用'}模组：${m.fileName}');
      _applyModRenames({m.path: newPath});
    } catch (e) {
      widget.onWarn('操作失败：$e');
    }
  }

  /// 批量启用/禁用：[enable] 为 true 时把选中的禁用项启用，反之禁用启用项。
  /// 逐条处理，单条失败不影响其它；最后一次性局部刷新（不跳页头）。
  Future<void> _batchSetModsEnabled(List<ModEntry> mods, bool enable) async {
    final renamed = <String, String>{};
    var changed = 0;
    for (final m in mods) {
      if (m.enabled == enable) continue; // 已是目标状态，跳过
      try {
        renamed[m.path] = setModEnabled(m, enable);
        changed++;
      } catch (e) {
        widget.onWarn('${m.fileName} 操作失败：$e');
      }
    }
    _applyModRenames(renamed);
    if (changed > 0) {
      widget.onLog('批量${enable ? '启用' : '禁用'} $changed 个模组');
    }
  }

  /// 批量移除：确认后逐条移到 .trash/，一次性从内存列表移除（不跳页头）。
  Future<void> _batchTrashMods(List<ModEntry> mods) async {
    if (mods.isEmpty) return;
    final ok = await _confirm(
      '批量移除模组',
      '把选中的 ${mods.length} 个模组移到 mods/.trash/？\n（不直接删除，可手动找回）',
    );
    if (!ok) return;
    final moved = <String>{};
    var changed = 0;
    for (final m in mods) {
      try {
        trashMod(m);
        moved.add(m.path);
        changed++;
      } catch (e) {
        widget.onWarn('${m.fileName} 移除失败：$e');
      }
    }
    if (moved.isNotEmpty && mounted) {
      setState(() => _mods = _mods.where((m) => !moved.contains(m.path)).toList());
    }
    if (changed > 0) widget.onLog('批量移除 $changed 个模组');
  }

  Future<void> _trashMod(ModEntry m) async {
    final ok = await _confirm(
      '移除模组',
      '把 ${m.fileName} 移到 mods/.trash/？\n（不直接删除，可手动找回）',
    );
    if (!ok) return;
    try {
      final dst = trashMod(m);
      widget.onLog('已移到回收目录：$dst');
      if (mounted) {
        setState(() => _mods = _mods.where((x) => x.path != m.path).toList());
      }
    } catch (e) {
      widget.onWarn('移除失败：$e');
    }
  }

  /// 模组回收站：列出 .trash/ 里的文件，支持还原 / 彻底删除 / 清空。
  /// 还原后刷新模组列表；彻底删除前二次确认（误操作不可恢复）。
  Future<void> _openModTrash() async {
    if (_modsDir.isEmpty) {
      widget.onWarn('当前实例没有 mods 目录');
      return;
    }
    // 用不可变的本地列表驱动对话框；内部 setState 刷新该列表。
    var entries = listTrash(_modsDir);
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final c = McColors.of(ctx);
          void refresh() => setDlg(() => entries = listTrash(_modsDir));
          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.delete_outline, size: 18, color: c.grass),
                const SizedBox(width: 8),
                Text('模组回收站', style: const TextStyle(fontSize: 15)),
                const SizedBox(width: 8),
                Text(
                  '${entries.length} 项',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ],
            ),
            content: SizedBox(
              width: 520,
              height: 360,
              child: entries.isEmpty
                  ? Center(
                      child: Text(
                        '回收站是空的\n移除的模组会先放到这里，可随时还原',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12, color: c.muted),
                      ),
                    )
                  : ListView.separated(
                      itemCount: entries.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: c.line2),
                      itemBuilder: (_, i) {
                        final e = entries[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            e.keepDisabled
                                ? Icons.extension_off
                                : Icons.extension,
                            size: 17,
                            color: e.keepDisabled ? c.muted : c.grass,
                          ),
                          title: Text(
                            e.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          subtitle: Text(
                            '${(e.sizeBytes / 1024).toStringAsFixed(0)} KB'
                            '${e.keepDisabled ? ' · 禁用态' : ''}',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              smallBtn(
                                ctx,
                                label: '还原',
                                primary: true,
                                onTap: () async {
                                  try {
                                    final dst = restoreTrash(_modsDir, e);
                                    widget.onLog('已还原：$dst');
                                    refresh();
                                    if (mounted) await _loadMods();
                                  } catch (err) {
                                    if (ctx.mounted) {
                                      ScaffoldMessenger.of(ctx).showSnackBar(
                                        SnackBar(
                                          content: Text('还原失败：$err',
                                              style: const TextStyle(
                                                  fontSize: 12)),
                                        ),
                                      );
                                    }
                                  }
                                },
                              ),
                              const SizedBox(width: 6),
                              smallBtn(
                                ctx,
                                label: '彻底删除',
                                danger: true,
                                onTap: () async {
                                  final sure = await _confirm(
                                    '彻底删除',
                                    '确定彻底删除「${e.displayName}」吗？\n此操作不可恢复。',
                                  );
                                  if (!sure) return;
                                  try {
                                    if (deleteTrashEntry(e)) {
                                      widget.onLog('已彻底删除：${e.displayName}');
                                    } else {
                                      widget.onWarn(
                                        '「${e.displayName}」删不掉：删除请求被系统'
                                        '静默拦截（通常是安全软件的文件保护）。'
                                        '已改名隔离，重启后可手动清理。',
                                      );
                                    }
                                    refresh();
                                  } catch (err) {
                                    widget.onWarn('删除失败：$err');
                                  }
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              if (entries.isNotEmpty)
                TextButton(
                  onPressed: () async {
                    final sure = await _confirm(
                      '清空回收站',
                      '确定清空回收站里的 ${entries.length} 个文件吗？\n此操作不可恢复。',
                    );
                    if (!sure) return;
                    try {
                      final n = clearTrash(_modsDir);
                      widget.onLog('已清空回收站（$n 项）');
                      refresh();
                    } catch (err) {
                      widget.onWarn('清空失败：$err');
                    }
                  },
                  child: const Text('清空回收站',
                      style: TextStyle(fontSize: 12.5, color: Colors.red)),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 手动检查当前实例 mods 的在线更新。
  ///
  /// 检查只读取身份表 + 网络，不做任何文件写入；结果按路径回填到 UI。
  /// 汉化 mod 会被标记「需重译」而非可更新，避免静默覆盖中文成果。
  Future<void> _checkModUpdates() async {
    if (_checkingModUpdates || _mods.isEmpty) return;
    final inst = _instance;
    if (inst == null) {
      widget.onWarn('请先选择一个实例再检查更新');
      return;
    }
    setState(() => _checkingModUpdates = true);
    try {
      final identityPath =
          '${widget.cfg.dataDir}${Platform.pathSeparator}$kModsNameFileName';
      final views = _mods
          .map((m) => ModView(
                path: m.path,
                fileName: m.fileName,
                modId: m.modId,
                modVersion: m.modVersion,
              ))
          .toList();
      final results = await checkModUpdates(
        views,
        identityTablePath: identityPath,
        gameVersion: inst.mcVersion,
        loader: inst.loader.toLowerCase(),
      );
      final infos = <String, ModUpdateInfo>{
        for (final r in results) r.filePath: r,
      };
      if (mounted) setState(() => _modUpdateInfos = infos);

      final updatable = results.where((r) => r.canUpdate).length;
      final retrans = results
          .where((r) => r.status == ModUpdateStatus.localizedNeedRetranslate)
          .length;
      widget.onLog('更新检查完成：可更新 $updatable · 汉化需重译 $retrans');
    } catch (e) {
      widget.onWarn('检查更新失败：$e');
    } finally {
      if (mounted) setState(() => _checkingModUpdates = false);
    }
  }

  /// 更新一个 mod：下载新版覆盖 + 旧版移入回收站（可回滚）。
  ///
  /// 已汉化的 mod 走「更新并重译」：旧汉化版先入回收站，新原版下载后立刻
  /// 重跑一遍单文件汉化，避免「更新完中文全没了」。
  Future<void> _updateMod(ModEntry m, ModUpdateInfo info) async {
    final retrans = info.needsRetranslate || info.localized;
    if (!retrans && !info.canUpdate) return;
    if (info.latest == null) return;
    final target = info.latest!;
    final inst = _instance;
    final mc = inst?.mcVersion ?? '';
    final ld = inst?.loader.toLowerCase() ?? '';
    final ok = await _confirm(
      retrans ? '更新并重新汉化？' : '更新这个模组？',
      '${m.fileName}\n'
      '${info.currentVersion.isEmpty ? '' : 'v${info.currentVersion} → '}'
      'v${target.version}（${target.name}）\n\n'
      '【兼容范围】只在适配 $mc${ld.isEmpty ? '' : ' / $ld'} 的文件里更新；'
      '远端没有适配版本会直接跳过，不会跨版本安装。\n\n'
      '【风险】\n'
      '· 有前置依赖的 mod（Fabric API、GeckoLib 等）可能需要一起升级，'
      '否则启动会报缺依赖\n'
      '· 大版本更新可能改动存档/配置文件格式，重要存档建议先备份\n'
      '· 同名旧版会先移入 mods/.trash/ 回收站，出问题可还原\n'
      '${retrans ? '\n【重译】该 mod 已汉化，更新后会自动重新汉化'
          '（新版原版留 .disabled 备份）；需联网，词条多时要等几十秒' : ''}',
    );
    if (!ok) return;
    final err = await _doUpdateMod(m, info, retranslate: retrans);
    if (err != null) {
      widget.onWarn('更新失败：$err');
    } else if (retrans) {
      widget.onLog('已更新并重译：${m.fileName}');
    }
    await _loadMods();
  }

  /// 执行单个 mod 的实际下载与旧版回收，不做确认、不刷新列表。
  /// 返回 null = 成功，否则为错误信息。
  /// 批量更新复用它，避免两条代码路径行为漂移。
  ///
  /// [retranslate] 为 true 时（已汉化的 mod）：先把旧汉化版移入回收站，
  /// 下载新版原版后立刻重跑单文件汉化，再重载列表。
  Future<String?> _doUpdateMod(
    ModEntry m,
    ModUpdateInfo info, {
    bool retranslate = false,
  }) async {
    if (info.latest == null) {
      return '没有可用更新';
    }
    if (!retranslate && !info.canUpdate) {
      return '没有可用更新';
    }
    // 第二道兼容闸：检查结果可能因切换实例而过期，下载前再核对一次
    // MC 版本与加载器。宁可报错也不把错版本的 jar 塞进 mods。
    final inst = _instance;
    final mc = inst?.mcVersion ?? '';
    final ld = inst?.loader.toLowerCase() ?? '';
    if (!isFileCompatible(info.latest!, gameVersion: mc, loader: ld)) {
      return '目标版本 v${info.latest!.version} 不适配当前实例'
          '（MC $mc${ld.isEmpty ? '' : ' / $ld'}），已阻止更新';
    }
    final target = m.path;
    final dir = File(target).parent.path;
    final dstName = info.latest!.name.split(RegExp(r'[\\/]')).last;
    final dst = '$dir${Platform.pathSeparator}$dstName';
    try {
      widget.onLog('正在下载 ${m.fileName} → ${info.latest!.version}…');
      if (retranslate && File(target).existsSync()) {
        // 必须先移走旧汉化版：同名的下载会直接覆盖它，中文成果就没了。
        final trashed = trashMod(m);
        widget.onLog('旧汉化版已移入回收站：$trashed');
      }
      await downloadCenterFile(
        info.latest!,
        dir,
        manager: DownloadManager.instance,
      );
      // 普通更新：下载成功后旧版才移入回收站；文件名可能变化。
      if (!retranslate &&
          File(target).existsSync() &&
          File(target).path.toLowerCase() != dst.toLowerCase()) {
        final trashed = trashMod(m);
        widget.onLog('旧版已移入回收站：$trashed');
      }
      if (retranslate) {
        final err = await _relocalizeUpdatedJar(dst);
        if (err != null) {
          if (mounted) {
            setState(() {
              _mods = _mods.where((x) => x.path != target).toList();
              _modUpdateInfos = Map.of(_modUpdateInfos)..remove(target);
            });
          }
          return '新版已下载为原版（$dstName），但重译失败：$err\n'
              '可到「批量汉化」页单独汉化这个文件';
        }
      }
      if (mounted) {
        setState(() {
          _mods = _mods.where((x) => x.path != target).toList();
          _modUpdateInfos = Map.of(_modUpdateInfos)..remove(target);
        });
      }
      return null;
    } catch (e) {
      return '$e';
    }
  }

  /// 对刚下载的新版 jar 重跑单文件汉化（就地写回，原版留 .disabled 备份）。
  ///
  /// 顺序有讲究：**先**把新原版的 sha1 记进身份表，再汉化。否则下次检查更新
  /// 拿到的是汉化后哈希，与 originalSha1 对不上，会把汉化版误判成「用户改过」。
  /// 返回 null = 成功，否则为错误信息。
  Future<String?> _relocalizeUpdatedJar(String jarPath) async {
    if (!File(jarPath).existsSync()) return '新版文件不存在：$jarPath';
    try {
      widget.onLog('正在为新版重新汉化：${jarPath.split(Platform.pathSeparator).last}…');
      final tablePath =
          '${widget.cfg.dataDir}${Platform.pathSeparator}$kModsNameFileName';
      try {
        await captureModIdentitiesBeforeTranslation(
          [jarPath],
          tablePath: tablePath,
        );
      } catch (_) {
        // 身份表锁定失败不阻断汉化本身，只是下次判「是否已汉化」会退化。
      }
      final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
      final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
      final backend = engineToBackend(
        engine,
        widget.cfg.engine,
        cache: cache,
        useCache: widget.cfg.useCache,
      );
      final result = await localizeSingleJar(
        jarPath,
        backend: backend,
        glossary: await widget.cfg.effectiveGlossaryAsync(),
        mergeBackToGlossary: widget.cfg.mergeBack,
        backupMode: widget.cfg.jarBackupMode,
        inPlace: true,
        useOnlineDict: widget.cfg.useOnlineDict,
      );
      if (result.signedSkipped) {
        // 签名 jar：没写进 jar（否则 Forge 指纹校验会让 1.12 的 Ding NPE 崩服），
        // 直接告诉用户改走资源包，而不是假装成功。
        widget.onWarn('该模组 jar 带签名，已跳过就地改写（避免 Forge 指纹校验崩溃）；'
            '请用「资源包」模式导出，运行期同样生效');
        return null;
      }
      if (result.mergedGlossary != null) {
        final added = widget.cfg.mergeBackGlossary(result.mergedGlossary!);
        if (added > 0) {
          final onLog = widget.onLog;
          unawaited(
            widget.cfg.persistGlossaryInBackground().catchError((Object e) {
              onLog('词库后台保存失败：$e');
            }),
          );
        }
      }
      widget.onLog('重译完成：${result.totalKeys} 条词目，'
          '新译 ${result.translatedKeys} 条'
          '${result.untranslated.isNotEmpty ? '，${result.untranslated.length} 条仍为原文' : ''}');
      return null;
    } catch (e) {
      return '$e';
    }
  }

  /// 批量更新：对传入的 mod 逐个下载，汉化 mod 更新后自动重译。
  ///
  /// 两个入口共用：多选工具条的「批量更新」传勾选项，「一键更新」传全部
  /// 有更新的项。结果汇总成一条日志，避免逐个弹确认打断流程。
  Future<void> _batchUpdateMods(List<ModEntry> picked) async {
    final updatable = picked.where((m) {
      final info = _modUpdateInfos[m.path];
      return info != null &&
          info.latest != null &&
          (info.canUpdate || info.needsRetranslate || info.localized);
    }).toList();
    final retransCount =
        updatable.where((m) => _modUpdateInfos[m.path]!.localized).length;
    if (updatable.isEmpty) {
      widget.onWarn('没有可更新的 mod（选中的项都已是最新，或远端无适配版本）');
      return;
    }
    final inst = _instance;
    final mc = inst?.mcVersion ?? '';
    final ld = inst?.loader.toLowerCase() ?? '';
    final ok = await _confirm(
      '更新 ${updatable.length} 个模组',
      '${updatable.take(5).map((m) => '· ${m.fileName}').join('\n')}'
      '${updatable.length > 5 ? '\n…共 ${updatable.length} 个' : ''}\n\n'
      '【兼容范围】只在适配 $mc${ld.isEmpty ? '' : ' / $ld'} 的文件里更新，'
      '远端没有适配版本会逐个跳过，不会跨版本安装。\n\n'
      '【风险】\n'
      '· 有前置依赖的 mod（Fabric API、GeckoLib 等）可能需要一起升级\n'
      '· 大版本更新可能改动存档/配置格式，重要存档建议先备份\n'
      '· 同名旧版会先移入回收站，出问题可逐个还原'
      '${retransCount > 0 ? '\n· $retransCount 个已汉化，更新后会自动重新汉化（需联网）' : ''}',
    );
    if (!ok) return;

    var done = 0;
    var retransDone = 0;
    final failures = <String>[];
    for (final m in updatable) {
      final info = _modUpdateInfos[m.path];
      if (info == null) continue;
      final retrans = info.localized || info.needsRetranslate;
      final err =
          await _doUpdateMod(m, info, retranslate: retrans);
      if (err == null) {
        done++;
        if (retrans) retransDone++;
      } else {
        failures.add('${m.fileName}: $err');
      }
    }
    await _loadMods();
    final msg = '批量更新完成：成功 $done / ${updatable.length}'
        '${retransDone > 0 ? '（含重译 $retransDone 个）' : ''}';
    if (failures.isEmpty) {
      widget.onLog(msg);
    } else {
      widget.onWarn('$msg；失败：${failures.take(3).join('；')}');
    }
  }


}
