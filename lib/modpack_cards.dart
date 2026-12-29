part of 'modpack_tab.dart';

extension _ModpackCards on _ModpackTabState {
  /// 缺失资源提醒卡：把缺失分成「必要依赖」与「Mod 文件」两类展示。
  /// 选中包但尚未分析时给出中性提示；无缺失时不打扰。
  Widget _missingResourcesCard(
    McColors c,
    ModpackResourceReport? res,
    bool hasPack,
  ) {
    if (!hasPack || res == null) {
      return const SizedBox.shrink();
    }
    final deps = res.dependencies;
    final mods = res.mods;
    final hasAny = res.hasAnyMissing;
    final borderColor = hasAny ? c.gold : c.grass;
    final bg = c.card2;
    final icon = hasAny
        ? Icons.report_problem_outlined
        : Icons.check_circle_outline;

    String depText;
    if (deps.isEmpty) {
      depText = '未声明运行环境';
    } else if (!res.hasMissingDependency) {
      depText = '${deps.map((d) => d.label).join(' · ')}（已安装）';
    } else {
      depText = res.missingDependencies.map((d) => d.label).join(' · ');
    }

    String modText;
    if (!res.hasMissingMod) {
      // 完整包在解包前 localModCount=0，但不能误导成「本地已齐（0）」。
      modText = res.declaredModCount > 0 && res.localModCount == 0
          ? '包内自带（${res.declaredModCount}），无需补下'
          : '本地已齐（${res.localModCount}）';
    } else {
      final extra = res.needResolveCount > 0
          ? '，其中 ${res.needResolveCount} 个需联网解析直链'
          : '';
      modText =
          '缺 ${mods.length} 个（清单声明 ${res.declaredModCount}'
          ' · 本地 ${res.localModCount}）$extra';
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: borderColor),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: borderColor),
              const SizedBox(width: 6),
              Text(
                hasAny ? '检测到缺失资源（一键汉化将自动补下）' : '资源检查结果',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 68,
                child: Text(
                  '必要依赖',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
              Expanded(
                child: Text(
                  depText,
                  style: TextStyle(
                    fontSize: 11,
                    color: res.hasMissingDependency ? c.text2 : c.muted,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 68,
                child: Text(
                  'Mod 文件',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
              Expanded(
                child: Text(
                  modText,
                  style: TextStyle(
                    fontSize: 11,
                    color: res.hasMissingMod ? c.text2 : c.muted,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
          if (res.optionalMods.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 68,
                    child: Text(
                      '可选 Mod',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      onTap: () => _refreshUi(
                        () => _includeOptionalMods = !_includeOptionalMods,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _includeOptionalMods
                                ? Icons.check_box
                                : Icons.check_box_outline_blank,
                            size: 15,
                            color: _includeOptionalMods ? c.grass : c.muted,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              '${res.optionalMods.length} 个'
                              '${_includeOptionalMods ? '（一并补下）' : '（不装，点击勾选）'}',
                              style: TextStyle(
                                fontSize: 11,
                                color: _includeOptionalMods ? c.text2 : c.muted,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (hasAny)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Text(
                '一键汉化将按 PCL 逻辑自动补下缺失依赖与 Mod，'
                '并为每项资源单独显示进度。',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ),
          if (_modFetchFailures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: c.card,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: c.red),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '补下失败 ${_modFetchFailures.length} 个（可重试）',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.red,
                      ),
                    ),
                    const SizedBox(height: 3),
                    // 一条一行：带上失败原因（限流 / 404 / 无下载地址）后，
                    // 用顿号串成一整段会难以阅读。
                    for (final f in _modFetchFailures)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          '· $f',
                          style: TextStyle(
                            fontSize: 10.5,
                            color: c.text2,
                            height: 1.4,
                          ),
                        ),
                      ),
                    const SizedBox(height: 5),
                    GestureDetector(
                      onTap: _pipelineRunning ? null : _oneClickPipeline,
                      child: Text(
                        '点此重跑一键汉化，自动重试这些 Mod',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: _pipelineRunning ? c.muted : c.gold,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 一键汉化的三步流程卡：每步一个圆圈序号 + 标题 + 说明 + 独立进度条。
  /// 状态用颜色与图标区分：等待=灰、进行中=草绿+转圈、完成=勾、失败=红叉。
  /// 「补充为完整包」专用进度卡：只有一条总进度，不套四步汉化流程。
  ///
  /// 复用汉化流水线解包 + 补下两段，但不出汉化包，所以步骤卡的「扫描并汉化」
  /// 「重打包」文案会对不上，改为一条简明进度 + 当前动作。
  Widget _bundleProgressCard(McColors c) {
    final pct = ((_pipelineProgress ?? 0) * 100).round();
    final done =
        !_pipelineRunning && !_pipelineFailed && _completePackPath != null;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.inventory_2_outlined, size: 15, color: c.muted),
              const SizedBox(width: 6),
              Text(
                '补充为完整包',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                _pipelineRunning
                    ? '$pct%'
                    : _pipelineFailed
                    ? '失败'
                    : done
                    ? '已保存'
                    : '',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: _pipelineRunning
                  ? (_pipelineProgress ?? 0)
                  : (done ? 1 : 0),
              minHeight: 5,
              color: c.grass,
              backgroundColor: c.line2,
            ),
          ),
          if (_pipelineRunning && _pipelineDetail.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _pipelineDetail,
              style: TextStyle(fontSize: 11, color: c.muted),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }

  Widget _pipelineStepsCard(McColors c) {
    final finished = _repackedPackPath != null && !_pipelineRunning;
    final failedPhase = _pipelineFailed ? _pipelinePhase : null;
    final headline = _pipelineRunning
        ? '${((_pipelineProgress ?? 0) * 100).round()}%'
        : finished
        ? '全部完成'
        : _cancelRequested
        ? '已取消'
        : _pipelineFailed
        ? '失败'
        : '';
    final views = buildPackStepViews(
      current: _pipelinePhase,
      phaseProgress: _phaseProgress,
      detail: _pipelineDetail,
      finished: finished,
      cancelled: _cancelRequested,
      failedPhase: failedPhase,
    );
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.account_tree_outlined, size: 15, color: c.muted),
              const SizedBox(width: 6),
              Text(
                '一键汉化进度',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(headline, style: TextStyle(fontSize: 11, color: c.muted)),
            ],
          ),
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: _pipelineProgress ?? 0,
              minHeight: 5,
              color: c.grass,
              backgroundColor: c.line2,
            ),
          ),
          const SizedBox(height: 10),
          for (final v in views) ...[
            _pipelineStepRow(c, v, index: v.phase.index + 1),
            if (v.phase != PackPipelinePhase.repack) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _pipelineStepRow(McColors c, PackStepView v, {required int index}) {
    final Color iconBg;
    final Color iconFg;
    IconData icon;
    switch (v.state) {
      case PackStepState.done:
        iconBg = c.grassSoft;
        iconFg = c.grass;
        icon = Icons.check;
      case PackStepState.running:
        iconBg = c.grassSoft;
        iconFg = c.grass;
        icon = Icons.play_arrow;
      case PackStepState.failed:
        iconBg = c.red.withValues(alpha: 0.15);
        iconFg = c.red;
        icon = Icons.close;
      case PackStepState.pending:
        iconBg = c.line2;
        iconFg = c.muted;
        icon = Icons.radio_button_unchecked;
    }
    final titleColor = v.state == PackStepState.pending
        ? c.muted
        : v.state == PackStepState.failed
        ? c.red
        : c.text;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
          child: v.state == PackStepState.running
              ? Padding(
                  padding: const EdgeInsets.all(5),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(iconFg),
                  ),
                )
              : Icon(icon, size: 14, color: iconFg),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '$index. ${v.title}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: titleColor,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(switch (v.state) {
                    PackStepState.done => '完成',
                    PackStepState.running => '${(v.progress * 100).round()}%',
                    PackStepState.failed => '失败',
                    PackStepState.pending => '等待',
                  }, style: TextStyle(fontSize: 10.5, color: iconFg)),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                v.detail.isNotEmpty ? v.detail : v.hint,
                style: TextStyle(
                  fontSize: 10.5,
                  color: v.detail.isNotEmpty ? c.text2 : c.muted,
                  height: 1.3,
                ),
              ),
              // 每步不再各画一条进度条：卡片顶部已有一条流水线总进度，
              // 步骤行只保留状态圆点 + 百分比文字，避免点一次刷出一片进度条。
            ],
          ),
        ),
      ],
    );
  }

  /// 是否有可展示的细分进度（下载依赖/Mod、翻译 Mod/手册）。
  bool get _hasSubProgressLine =>
      _depProgress != null ||
      _modProgress != null ||
      _translateModProgress != null ||
      _translateManualProgress != null;

  /// 细分进度的一行摘要：不再为每类进度单独画条，页面只保留一条主进度。
  ///
  /// 例：`补下 Mod 62%（下载 Mod 12/30） · 翻译 Mod 22% · 手册 8%（3 本）`。
  Widget _progressSummaryLine(McColors c) {
    String pct(double? v) => v == null ? '' : '${(v * 100).round()}%';
    String withStage(String value, String stage) {
      final s = stage.trim();
      return s.isEmpty ? value : '$value（$s）';
    }

    final parts = <String>[];
    if (_depProgress != null) {
      parts.add(withStage('必要依赖 ${pct(_depProgress)}', _depStage));
    }
    if (_modProgress != null) {
      parts.add(withStage('缺失 Mod ${pct(_modProgress)}', _modStage));
    }
    if (_translateModProgress != null) {
      parts.add(
        withStage('翻译 Mod ${pct(_translateModProgress)}', _translateModStage),
      );
    }
    if (_translateManualProgress != null) {
      final books = _manualBookCount > 0 ? '，$_manualBookCount 本' : '';
      final quests = _manualFtbFiles + _manualBqFiles;
      final ftb = quests > 0
          ? '，$quests 任务文件'
                '（FTB $_manualFtbFiles · BQ $_manualBqFiles）'
          : '';
      final shaders = _manualShaders > 0 ? '，光影 $_manualShaders 个' : '';
      final scripts = _manualScripts > 0 ? '，脚本 $_manualScripts 个' : '';
      final plugins = _manualPlugins > 0 ? '，插件 $_manualPlugins 个' : '';
      final texts = _manualTextCount > 0 ? '，$_manualTextCount 条' : '';
      parts.add(
        withStage(
          '手册 ${pct(_translateManualProgress)}$books$ftb$shaders$scripts$plugins$texts',
          _translateManualStage,
        ),
      );
    }
    final downloading = _resourceDownloading.isNotEmpty;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          downloading ? Icons.downloading : Icons.translate,
          size: 13,
          color: c.muted,
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            parts.join(' · '),
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
        ),
      ],
    );
  }
}
