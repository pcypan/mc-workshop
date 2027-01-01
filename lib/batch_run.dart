// ignore_for_file: invalid_use_of_protected_member
part of 'batch_tab.dart';

extension _BatchRun on BatchTabState {
  Future<void> _startBatch() async {
    final statsStore = StatsStore(
      '${widget.cfg.dataDir}${Platform.pathSeparator}stats.json',
    );
    final stopwatch = Stopwatch()..start();
    var mods = 0;
    var keys = 0;
    var translated = 0;
    var glossaryHit = 0;
    setState(() {
      _running = true;
      _cancelled = false;
      _done = 0;
      _phase = '';
      _progress = null;
      _lastSummary = null;
    });

    // 登记到全局任务中心：Esc / 任务中心的取消入口等价于按本页「取消」按钮。
    // 只登记取消入口，不接管本页既有的 _cancelled 协作式取消逻辑。
    TaskRegistry.instance.register(
      id: 'batch_tab_translate',
      label: '批量汉化',
      cancel: () {
        // 暂停中被取消：先 resume 让挂起的 worker 醒来检查取消标志。
        _pauseGate.resume();
        if (mounted) setState(() => _cancelled = true);
      },
    );

    // 外层 try/finally：任何未捕获异常都必须复位 _running 并结束任务中心条目，
    // 否则「开始汉化」永久禁用、任务中心永久挂一个运行中任务，只能重启软件。
    // 内层（阶段2/3）的单模失败 catch 继续生效，这里是最后的兜底。
    var settled = false; // 正常路径已收尾时置 true，避免 finally 重复收尾
    try {
      final pending = <_JarItem>[
        for (final it in _items)
          if (it.status != '完成' && it.status != '处理中') it,
      ];
      final byPath = <String, _JarItem>{for (final it in pending) it.path: it};

      void resetPending() {
        if (!mounted) return;
        setState(() {
          for (final it in pending) {
            if (it.status == '处理中') {
              it.status = '待处理';
              it.detail = '已取消（未完成，可重新开始）';
            }
          }
        });
      }

      // 有效词库全程复用同一实例：
      // ① 命中启动预热/上次合并的缓存，不在主线程再合并一次；
      // ② 命中模糊索引缓存（按词库实例 identity），否则阶段 3 重算会再建一次索引。
      final effectiveGlossary = await widget.cfg.effectiveGlossaryAsync();

      // —— 阶段 1：一次性解析全部 jar（本地、单项失败隔离）——
      final prepared = await prepareBatchJars(
        [for (final it in pending) it.path],
        glossary: effectiveGlossary,
        useFuzzy: widget.cfg.useFuzzy,
        termTypes: widget.cfg.fuzzyTermTypes,
        isCancelled: () => _cancelled,
        onPhase: (path, phase) {
          final it = byPath[path];
          if (it != null && mounted) {
            setState(() {
              it.status = '处理中';
              it.detail = phase;
            });
          }
        },
      );
      for (final e in prepared.errors.entries) {
        final it = byPath[e.key];
        if (it != null && mounted) {
          setState(() {
            it.status = '失败';
            it.detail = e.value;
          });
        }
        widget.onWarn(
          '批量解析失败 ${e.key.split(Platform.pathSeparator).last}：${e.value}',
        );
        _recordFailure(
          e.key.split(RegExp(r'[\\/]')).last,
          '',
          e.value,
          'parse',
          jarPath: e.key,
        );
      }
      for (final w in prepared.warnings) {
        widget.onWarn('批量解析提示：$w');
      }

      // —— 阶段 1.5（翻译前）：对原版 jar 锁定项目身份并落表 ——
      // 此刻 jar 尚未改写、哈希与官方一致，是唯一能靠哈希反查项目的窗口。
      // 失败静默（只影响映射表完整度），绝不阻断翻译；大量 mod 时也只多几次
      // 网络请求，且全部在后台、不逐条 setState。
      if (prepared.ok.isNotEmpty && !_cancelled) {
        try {
          // 翻译前哈希锁定写动态表，静态对照表保持固定不变。
          final tablePath =
              '${widget.cfg.dataDir}${Platform.pathSeparator}$kModsNameFileName';
          final captured = await captureModIdentitiesBeforeTranslation([
            for (final p in prepared.ok) p.jarPath,
          ], tablePath: tablePath);
          if (captured.identified > 0) {
            widget.onLog('已锁定 mod 身份：$captured（翻译后按文件名显示中文）');
          }
        } catch (_) {
          // 身份锁定是增强项，失败不影响翻译。
        }
      }

      // —— 阶段 2：跨 mod 合批翻译（后端只调一次，批次能装满）——
      var batchTr = <String, Map<String, Map<String, String>>>{};
      var translationReady = false;
      if (prepared.ok.isNotEmpty && !_cancelled) {
        // 引擎与缓存只建一次，跨 jar 复用（豆包 B2）
        final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
        final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
        // 免费引擎的进度是每 5 条回调一次，合批后一次调用可能触发上千次；
        // 只做 200ms 节流刷新，避免整页 setState 把 UI 拖卡。
        DateTime? lastPhaseUpdate;
        final backend = engineToBackend(
          engine,
          widget.cfg.engine,
          cache: cache,
          useCache: widget.cfg.useCache,
          progressCb: (done, total) {
            // 取消下推到批次循环内：停止派发新批次，不用等整轮跑完
            if (_cancelled) throw const BatchCancelled();
            final now = DateTime.now();
            if (lastPhaseUpdate == null ||
                now.difference(lastPhaseUpdate!).inMilliseconds >= 200) {
              lastPhaseUpdate = now;
              if (mounted) {
                setState(() {
                  _phase = '合批翻译 $done/$total';
                  _progress = total <= 0
                      ? null
                      : (done / total).clamp(0.0, 1.0);
                });
              }
              TaskRegistry.instance.updateProgress(
                'batch_tab_translate',
                total <= 0 ? null : (done / total).clamp(0.0, 1.0),
              );
            }
          },
          // 暂停门闸：每批翻译前 await，暂停时挂起、恢复后继续。
          waitBeforeNext: _pauseGate.wait,
          onFailure: (key, source, reason, kind) =>
              _recordFailure(key, source, reason, kind),
        );
        try {
          if (mounted) setState(() => _phase = '合批翻译中…');
          final tr = await translateBatchJars(prepared.ok, backend: backend);
          batchTr = tr.byJar;
          translationReady = true;
          for (final w in tr.warnings) {
            widget.onWarn(w);
          }
          widget.onLog(
            '合批翻译完成：${tr.originalTexts} 条待译 → 去重后 ${tr.uniqueTexts} 条'
            '（少发 ${tr.savedRequests} 条）'
            '${tr.calledBackend ? '' : '，全部命中本地词库/缓存'}',
          );
        } on BatchCancelled {
          resetPending();
          widget.onLog('已取消批量处理（翻译阶段）');
        } catch (e) {
          widget.onWarn('批量翻译失败：$e');
          _recordFailure('batch', '', '批量翻译失败：$e', 'batch');
          if (mounted) {
            setState(() {
              for (final p in prepared.ok) {
                final it = byPath[p.jarPath];
                if (it != null) {
                  it.status = '失败';
                  it.detail = '批量翻译失败：$e';
                }
              }
            });
          }
        }
      } else if (_cancelled) {
        resetPending();
        widget.onLog('已取消批量处理');
      }

      // —— 阶段 3：逐 mod 打包 / 汇总导出资源包 ——
      final resourceItems = <ResourcePackExportItem>[];
      final resourceWarnings = <String>[];

      /// 手册类的附加资源包条目（Patchouli zh_cn JSON），随批量包一起导出。
      final ltExtraEntries = <String, List<int>>{};
      var ltTexts = 0;
      final ltCache = _withLongTail
          ? await TranslateCache.loadAsync(widget.cfg.cachePath)
          : null;
      final ltBackend = _withLongTail
          ? engineToBackend(
              buildEngine(widget.cfg.backend, widget.cfg.engine),
              widget.cfg.engine,
              cache: ltCache!,
              useCache: widget.cfg.useCache,
            )
          : null;
      if (translationReady && !_cancelled) {
        var done = 0;
        for (final p in prepared.ok) {
          if (_cancelled) {
            widget.onLog('已取消批量处理（已完成 $done 个）');
            break;
          }
          final it = byPath[p.jarPath]!;
          if (mounted) setState(() => it.detail = '打包中…');
          try {
            // 手册类（本 jar 内的 Patchouli 手册 / 服务器插件文案）：与语言文件
            // 共用同一引擎与术语表；资源包模式下手册条目并入批量包，插件就地写回。
            if (ltBackend != null) {
              final ltJarPath = p.jarPath;
              final ltScan = await _scanJarLongTailForBatch(ltJarPath);
              if (!ltScan.isEmpty) {
                if (ltScan.hasPending) {
                  if (mounted) setState(() => it.detail = '手册类汉化中…');
                  final lt = await translateJarLongTail(
                    ltScan,
                    ltBackend,
                    glossary: effectiveGlossary,
                    useFuzzy: widget.cfg.useFuzzy,
                    termTypes: widget.cfg.fuzzyTermTypes,
                  );
                  final writePatchouliIntoJar =
                      !widget.cfg.useResourcePackOutput;
                  final backupMode = widget.cfg.jarBackupMode;
                  final applied = await _applyJarLongTailForBatch(
                    ltScan,
                    writePatchouliIntoJar: writePatchouliIntoJar,
                    backupMode: backupMode,
                  );
                  ltExtraEntries.addAll(applied.patchouliEntries);
                  ltTexts += lt.appliedTexts;
                  resourceWarnings.addAll(lt.warnings);
                  resourceWarnings.addAll(applied.warnings);
                  // 插件文案装不进资源包：写了就等于改了原 jar，必须如实记一笔。
                  if (widget.cfg.useResourcePackOutput &&
                      applied.pluginTextsWritten > 0) {
                    resourceWarnings.add(
                      '服务器插件文案无法走资源包，已就地写回 ${ltScan.jarName}'
                      '（${applied.pluginTextsWritten} 条，原版见 .disabled 备份）',
                    );
                  }
                  widget.onLog(
                    '手册类：${ltScan.jarName} · ${ltScan.label} · '
                    '${lt.appliedTexts} 条',
                  );
                } else {
                  widget.onLog('手册类：${ltScan.jarName} ${ltScan.skipReason}');
                }
              }
            }
            final mergedByPrep = [
              for (final prep in p.preps)
                mergedTranslationsForPrep(
                  prep,
                  batchTr[p.jarPath]?[prep.sourceEntry],
                ),
            ];
            if (widget.cfg.useResourcePackOutput) {
              // 资源包模式：本阶段只收集条目，循环结束后一次性导出一个 ZIP。
              // 多命名空间 JAR 的每个语言目标各算一个条目（各自生成 zh_cn）。
              var itemTotal = 0;
              var itemTranslated = 0;
              var itemPrefilled = 0;
              final untranslated = <UntranslatedEntry>[];
              for (var i = 0; i < p.preps.length; i++) {
                final prep = p.preps[i];
                final merged = mergedByPrep[i];
                resourceItems.add(
                  ResourcePackExportItem(
                    jarPath: p.jarPath,
                    prep: prep,
                    translations: merged,
                  ),
                );
                itemTotal += prep.baseFlat.length;
                itemPrefilled += prep.prefilled.length;
                itemTranslated += countTranslatedKeys(
                  merged,
                  prep.baseTranslations,
                  prep.prefilled,
                );
                untranslated.addAll(
                  findUntranslatedKeys(prep.baseFlat, merged),
                );
              }
              mods++;
              keys += itemTotal;
              translated += itemTranslated;
              glossaryHit += itemPrefilled;
              it.untranslated = untranslated;
              if (mounted) {
                setState(() {
                  it.status = '完成';
                  it.total = itemTotal;
                  it.translated = itemTranslated;
                  it.detail = '$itemTotal 条，翻译 $itemTranslated 条 · 已纳入资源包';
                });
              }
              if (untranslated.isNotEmpty) {
                widget.onLog('⚠ ${untranslated.length} 个键仍是英文/为空（可在列表右侧查看）');
                for (final u in untranslated) {
                  _recordFailure(
                    u.key,
                    u.source,
                    '资源包导出后仍未翻译，保留原文',
                    'general',
                    jarPath: p.jarPath,
                  );
                }
              }
              widget.onLog(
                '已纳入资源包：${p.jarPath.split(Platform.pathSeparator).last}'
                '${p.preps.length > 1 ? '（${p.preps.length} 个语言目标）' : ''}',
              );
            } else {
              final result = await packLocalizationTargets(
                p.jarPath,
                p.preps,
                mergedByPrep,
                glossary: effectiveGlossary,
                mergeBackToGlossary: widget.cfg.mergeBack,
                backupMode: widget.cfg.jarBackupMode,
                // 就地模式：汉化产物占用原文件名，原版另存 .disabled。
                inPlace: true,
              );
              mods++;
              keys += result.totalKeys;
              glossaryHit += result.prefilledKeys;
              if (result.signedSkipped) {
                // 签名 jar 不写回：不能算「已完成/已翻译」，否则 UI 会显示一条
                // 「翻译 N 条 → （空路径）」的假成功。跳过时不计入 translated，
                // 状态明确写「跳过」并提示改走资源包；词库仍可回填（译文没白翻）。
                widget.onWarn(
                  '${p.jarPath.split(Platform.pathSeparator).last}：'
                  'jar 带签名，已跳过就地改写（避免 Forge 指纹校验崩溃），请改用资源包模式导出',
                );
                if (result.mergedGlossary != null) {
                  final added = widget.cfg.mergeBackGlossary(
                    result.mergedGlossary!,
                  );
                  if (added > 0) {
                    unawaited(
                      widget.cfg.persistGlossaryInBackground().catchError((
                        Object e,
                      ) {
                        widget.onLog('词库后台保存失败：$e');
                      }),
                    );
                  }
                }
                it.untranslated = result.untranslated;
                if (mounted) {
                  setState(() {
                    it.status = '跳过';
                    it.outPath = '';
                    it.total = result.totalKeys;
                    it.translated = 0;
                    it.detail =
                        '带签名，未写回（原 jar 未改动）；请改用资源包模式导出'
                        '（${result.totalKeys} 条已翻译，可导出为资源包）';
                  });
                }
                widget.onLog(
                  '批量跳过：${p.jarPath.split(Platform.pathSeparator).last}'
                  '（带签名，未写回；共 ${result.totalKeys} 条译文可改走资源包）',
                );
              } else {
                translated += result.translatedKeys;
                if (result.mergedGlossary != null) {
                  // 只把「本次新学到的词条」增量并入「我的词库」，
                  // 绝不整体替换、绝不覆盖用户手改词条（修复词库被重置）。
                  final added = widget.cfg.mergeBackGlossary(
                    result.mergedGlossary!,
                  );
                  if (added > 0) {
                    unawaited(
                      widget.cfg.persistGlossaryInBackground().catchError((
                        Object e,
                      ) {
                        widget.onLog('词库后台保存失败：$e');
                      }),
                    );
                  }
                }
                final untranslated = result.untranslated;
                it.untranslated = untranslated;
                if (mounted) {
                  setState(() {
                    it.status = '完成';
                    it.outPath = result.outPath;
                    it.total = result.totalKeys;
                    it.translated = result.translatedKeys;
                    it.detail =
                        '${result.totalKeys} 条，翻译 ${result.translatedKeys} 条'
                        '${untranslated.isNotEmpty ? '，${untranslated.length} 键未翻译' : ''} → ${result.outPath}';
                  });
                }
                if (untranslated.isNotEmpty) {
                  widget.onLog('⚠ ${untranslated.length} 个键仍是英文/为空（可在列表右侧查看）');
                  for (final u in untranslated) {
                    _recordFailure(
                      u.key,
                      u.source,
                      '打包后仍未翻译，保留原文',
                      'general',
                      jarPath: p.jarPath,
                    );
                  }
                }
                widget.onLog(
                  '批量完成：${p.jarPath.split(Platform.pathSeparator).last}'
                  '（${result.totalKeys} 条，术语表命中 ${result.prefilledKeys}，翻译 ${result.translatedKeys}）',
                );
              }
              // 合批 warnings 已在阶段 2 统一报过，这里只剩备份告警
              for (final w in result.warnings1) {
                widget.onWarn(w);
              }
            }
          } catch (e) {
            if (e is BatchCancelled) {
              resetPending();
              widget.onLog(
                '已取消：${p.jarPath.split(Platform.pathSeparator).last}',
              );
              break;
            }
            if (mounted) {
              setState(() {
                it.status = '失败';
                it.detail = '$e';
              });
            }
            widget.onWarn(
              '批量失败 ${p.jarPath.split(Platform.pathSeparator).last}：$e',
            );
            _recordFailure(
              p.jarPath.split(RegExp(r'[\\/]')).last,
              '',
              '$e',
              'pack',
              jarPath: p.jarPath,
            );
          }
          done++;
          if (mounted) setState(() => _done = done);
        }
        if (resourceItems.isNotEmpty && !_cancelled) {
          try {
            final outcome = await exportTranslationResourcePack(
              resourceItems,
              defaultBatchPackPath(widget.cfg.dataDir),
              packFormat: workshopPackFormatForVersion(
                widget.cfg.workshopMcVersion,
              ),
              glossary: effectiveGlossary,
              mergeBackToGlossary: widget.cfg.mergeBack,
              extraEntries: ltExtraEntries,
            );
            resourceWarnings.addAll(outcome.warnings);
            if (outcome.mergedGlossary != null) {
              final added = widget.cfg.mergeBackGlossary(
                outcome.mergedGlossary!,
              );
              if (added > 0) {
                unawaited(
                  widget.cfg.persistGlossaryInBackground().catchError((
                    Object e,
                  ) {
                    widget.onLog('词库后台保存失败：$e');
                  }),
                );
              }
            }
            final byJarPath = {for (final it in _items) it.path: it};
            // 同一 JAR 的多个语言目标会生成多条 resourceItems：只更新一次 UI。
            final notifiedJars = <String>{};
            for (final item in resourceItems) {
              if (!notifiedJars.add(item.jarPath)) continue;
              final it = byJarPath[item.jarPath];
              if (it == null) continue;
              if (mounted) {
                setState(() {
                  it.outPath = outcome.path;
                  it.detail = '${it.detail} → ${outcome.path}';
                });
              }
            }
            widget.onLog(
              '资源包导出完成：${outcome.entryCount} 个 Mod / '
              '${outcome.fileCount} 个语言文件 → ${outcome.path}',
            );
          } catch (e) {
            widget.onWarn('资源包导出失败：$e');
            _recordFailure('resource_pack', '', '资源包导出失败：$e', 'pack');
            final notifiedFailed = <String>{};
            for (final item in resourceItems) {
              final it = byPath[item.jarPath];
              if (it == null || !notifiedFailed.add(item.jarPath)) continue;
              if (mounted) {
                setState(() {
                  it.status = '失败';
                  it.detail = '资源包导出失败：$e';
                });
              }
            }
          }
        }
      }
      if (ltTexts > 0) {
        widget.onLog(
          '手册类共处理 $ltTexts 条'
          '${ltExtraEntries.isNotEmpty ? '（${ltExtraEntries.length} 个手册条目并入资源包）' : ''}',
        );
      }
      for (final w in resourceWarnings) {
        widget.onWarn(w);
      }
      resetPending(); // 取消时把仍停在「处理中」的条目恢复为可重新开始
      // 无论正常结束还是取消，只要处理过模组就记录统计
      stopwatch.stop();
      if (mods > 0) {
        statsStore.record(
          StatsEntry(
            time: DateTime.now(),
            mods: mods,
            keys: keys,
            translated: translated,
            glossaryHit: glossaryHit,
            durationMs: stopwatch.elapsedMilliseconds,
            source: 'batch',
          ),
        );
      }
      final failed = _items.where((e) => e.status == '失败').toList();
      final elapsed = stopwatch.elapsedMilliseconds;
      final seconds = (elapsed / 1000).toStringAsFixed(1);
      // 成功补详细汇总 + 耗时；失败就地持久可见（不再只靠瞬时 SnackBar）。
      final cancelled = _cancelled;
      _pauseGate.resume(); // 清掉可能残留的暂停态
      TaskRegistry.instance.finish(
        'batch_tab_translate',
        status: cancelled ? TaskStatus.cancelled : TaskStatus.done,
      );
      final summaryOk =
          !cancelled &&
          failed.isEmpty &&
          _done == _items.length &&
          _items.isNotEmpty;
      final summary = cancelled
          ? '批量处理已取消：$_done/${_items.length} 完成 · 耗时 $seconds 秒'
          : '批量处理完成：$_done/${_items.length} 成功 · '
                '已译 $translated 条 · 耗时 $seconds 秒'
                '${failed.isEmpty ? '' : ' · ${failed.length} 个失败'}';
      if (mounted) {
        setState(() {
          _running = false;
          _phase = '';
          _progress = null;
          _lastSummary = summary;
          _lastSummaryOk = summaryOk;
          _lastSummaryFailed = failed.length;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(summary),
            action: failed.isEmpty
                ? null
                : SnackBarAction(label: '复制失败清单', onPressed: _copyFailedList),
          ),
        );
      }
      settled = true; // 正常路径已完整收尾
    } catch (e) {
      widget.onWarn('批量汉化异常中止：$e');
      if (mounted) {
        setState(() {
          _lastSummary = '批量汉化异常中止：$e';
          _lastSummaryOk = false;
        });
      }
    } finally {
      // 异常路径没走到上面的正常收尾：这里兜底复位，杜绝按钮/任务永久锁死。
      _pauseGate.resume();
      if (!settled) {
        TaskRegistry.instance.finish(
          'batch_tab_translate',
          status: _cancelled ? TaskStatus.cancelled : TaskStatus.error,
        );
        if (mounted) {
          setState(() {
            _running = false;
            _phase = '';
            _progress = null;
          });
        }
      }
    }
  }
}
