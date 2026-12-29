part of 'settings_tab.dart';

extension _SettingsModels on _SettingsTabState {
  /// 供应商变了就清空皮肤的两个模型槽，并提示用户重新下拉选择。
  ///
  /// 为什么不是「替用户选新家的默认模型」（早先的做法）：那等于静默改配置，
  /// 用户下次只会看到 404，或者惊讶「我的模型名怎么变了」。而保留旧名更糟 ——
  /// 拿 A 家的模型名请求 B 家是必然 404。所以统一清空 + 明说一句，让选择回到
  /// 用户手里。自定义网关没有下拉清单，清空后就是空着手填框，同样合理。
  ///
  /// 只在真的换家时动手（同一家改地址、补 `/v1` 之类不触发），避免用户连改
  /// 几个字符就把模型清掉。
  void _blankSkinModelsOnProviderSwitch(String newProvider) {
    if (newProvider == _providerShownAtOpen) return;
    // 先把「走之前这家用的是什么」记下来：刚选完的模型可能还在 300ms 防抖里
    // 没落盘，直接清控制器就把它丢了，下次切回来就找不回来。
    widget.cfg.rememberSkinModels(
      _providerShownAtOpen,
      t2i: _imgModelCtl.text.trim(),
      i2i: widget.cfg.imageApiI2iModel,
      expand: _expandModelCtl.text.trim(),
    );
    _providerShownAtOpen = newProvider;
    final label = newProvider.isEmpty
        ? '（接口地址还没填）'
        : (imagePresetById(newProvider)?.label ?? '自定义网关');

    // 这家配过：直接把上次那套填回去。清空的本意只是「别拿 A 家的模型名请求
    // B 家」，而这家自己用过的名字不会 404，让人每次来回切都重选一遍是白折腾。
    final memo = widget.cfg.skinModelMemory[newProvider];
    if (memo != null && !memo.isEmpty) {
      final expandOpts = expandModelOptionsForUi(
        expandProviderForPreset(newProvider),
      );
      final t2iOpts = _imageOptionsFor(newProvider);
      _refreshUi(() {
        _expandModelCtl.text = memo.expand;
        _customExpandModel =
            memo.expand.isNotEmpty &&
            !expandOpts.any((o) => o.model == memo.expand);
        _imgModelCtl.text = memo.t2i;
        _customImgModel =
            memo.t2i.isNotEmpty && !t2iOpts.any((o) => o.model == memo.t2i);
        _imgEnabled = memo.t2i.isNotEmpty;
      });
      if (mounted) {
        final names = <String>[
          if (memo.expand.isNotEmpty) '生成模型 ${memo.expand}',
          if (memo.t2i.isNotEmpty) '图像模型 ${memo.t2i}',
        ];
        final messenger = ScaffoldMessenger.of(context);
        // 连着切两家时，后一句才是用户该看的；默认会排队等前一条播完（最长
        // 6 秒），那时状态早就又变了，等于看一句过期的提示。
        messenger.clearSnackBars();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              '已切换到$label：已恢复上次用的皮肤模型'
              '（${names.join('、')}），要改再下拉。',
            ),
            duration: const Duration(seconds: 5),
          ),
        );
      }
      _schedulePersist();
      return;
    }

    final hadExpand = _expandModelCtl.text.trim().isNotEmpty;
    final hadImg = _imgModelCtl.text.trim().isNotEmpty;
    _refreshUi(() {
      _expandModelCtl.text = '';
      _customExpandModel = false;
      _imgModelCtl.text = '';
      _imgEnabled = false;
      _customImgModel = false;
    });
    if (!mounted) return;
    if (!hadExpand && !hadImg) return;
    // 这家人根本不卖生图（如 DeepSeek 官方）：图像模型槽留空就是终态，不该再
    // 叫人「去下拉里重新选」，那两项里本来就没有可选项。皮肤照常能出 ——
    // 配方由文本模型出 JSON，本地渲染成像素，图像取色只是额外的取色一步。
    final noImageHere =
        imagePresetById(newProvider) != null &&
        _imageOptionsFor(newProvider).isEmpty;
    final message = noImageHere
        ? '已切换到$label：这家不提供生图接口，图像模型已留空；'
              '皮肤仍由配方模型出配方、本地渲染，照常能生成。'
        : '已切换到$label：皮肤生成模型与皮肤图像模型已清空，'
              '请重新在下面两个下拉里选择。';
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 6)),
    );
  }

  /// 模型选择：预设供应商给下拉清单，选「自定义」才出文本框手填。
  ///
  /// 为什么要两态而不是「下拉里塞一个可编辑项」：Flutter 的 DropdownButtonFormField
  /// 没有内置可编辑模式，硬做要自己起 Overlay。宁可显式切成两态，行为更好理解。
  Widget _buildModelPicker() {
    final preset = presetById(_apiPreset);
    final cur = _modelCtl.text.trim();

    // 预设为「自定义」或该预设没有清单：只出手填框。
    if (preset == null || preset.models.isEmpty) {
      return TextField(
        key: const Key('settings_model_custom'),
        controller: _modelCtl,
        onChanged: (_) => _schedulePersist(),
        decoration: const InputDecoration(
          labelText: '模型名称',
          hintText: '自行填写，例如 gpt-4o-mini / deepseek-flash',
          border: OutlineInputBorder(),
        ),
      );
    }

    // 值不在清单里（早先手填的 / 厂商新增型号）时把它插到最前，
    // 否则 DropdownButtonFormField 会因为 initialValue 不在 items 里而断言失败。
    final choices = modelChoicesFor(_apiPreset, cur);
    final selected = _customModel ? _SettingsTabState._kCustomModel : cur;
    final safeSelected = selected.isNotEmpty && selected != _SettingsTabState._kCustomModel
        ? (choices.models.contains(selected) ? selected : choices.models.first)
        : _SettingsTabState._kCustomModel;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const Key('settings_model_choice'),
          isExpanded: true,
          initialValue: safeSelected,
          decoration: const InputDecoration(
            labelText: '模型',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem(
              value: _SettingsTabState._kCustomModel,
              child: Text('自定义（手填）'),
            ),
            for (final m in choices.models)
              DropdownMenuItem(
                value: m,
                child: Text(presetModelLabel(_apiPreset, m)),
              ),
          ],
          onChanged: (v) {
            if (v == null) return;
            _refreshUi(() {
              if (v == _SettingsTabState._kCustomModel) {
                _customModel = true;
                // 进入手填时保留原值作起点，用户可改可删。
              } else {
                _customModel = false;
                _modelCtl.text = v;
              }
            });
            _schedulePersist();
          },
        ),
        if (_customModel) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('settings_model_custom'),
            controller: _modelCtl,
            onChanged: (_) => _schedulePersist(),
            decoration: const InputDecoration(
              labelText: '模型名称',
              hintText: '该供应商支持的任意型号',
              border: OutlineInputBorder(),
            ),
          ),
        ] else if (choices.includesCustom) ...[
          const SizedBox(height: 6),
          Text(
            '当前型号不在预设清单内，已作为选项保留；重新选一项即可覆盖。',
            style: TextStyle(fontSize: 11, color: McColors.of(context).muted),
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                _modelFetchHint,
                style: TextStyle(
                  fontSize: 11,
                  color: _modelFetchState == _ModelFetchState.error
                      ? McColors.of(context).gold
                      : McColors.of(context).muted,
                ),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              key: const Key('settings_refresh_models'),
              onPressed: _fetchingModels ? null : _fetchModels,
              icon: _fetchingModels
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh, size: 15),
              label: const Text('刷新列表', style: TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
          ],
        ),
        if (_remoteModels.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final m in _remoteModels.take(30))
                InkWell(
                  key: Key('settings_remote_model_${m.id}'),
                  onTap: () {
                    _refreshUi(() {
                      _modelCtl.text = m.id;
                      _customModel = false;
                    });
                    _schedulePersist();
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: m.id == _modelCtl.text.trim()
                          ? McColors.of(context).grass.withValues(alpha: 0.18)
                          : McColors.of(context).card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: m.id == _modelCtl.text.trim()
                            ? McColors.of(context).grass
                            : McColors.of(context).line,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          m.id,
                          style: const TextStyle(
                            fontSize: 11,
                            fontFamily: 'monospace',
                          ),
                        ),
                        if (m.priceLabel.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Text(
                            m.priceLabel,
                            style: TextStyle(
                              fontSize: 10,
                              color: McColors.of(context).muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
          ),
          if (_remoteModels.length > 30)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '（只显示最新 30 个，共 ${_remoteModels.length} 个；'
                '已按新→旧排序；价格为 ¥/百万 token 参考值）',
                style: TextStyle(
                  fontSize: 10.5,
                  color: McColors.of(context).muted,
                ),
              ),
            ),
        ],
      ],
    );
  }

  /// 某供应商的文生图模型清单（未知供应商返回空表）。
  List<T2iModelOption> _imageOptionsFor(String provider) =>
      kT2iModelOptions[provider] ?? const <T2iModelOption>[];

  /// 皮肤图像模型（可选）：第二个模型槽，image / 多模态。
  ///
  /// 与上面那个配方模型是两件事：配方模型读文字、出 JSON 配方；图像模型看
  /// 画面、提供配色事实。两个都配了才是「双模型」；只配配方模型就是原来的
  /// 纯文字链路，行为完全不变。
  ///
  /// 供应商不再由这里选：它由翻译接口地址推导（见
  /// `AppConfig.effectiveImageProvider`）。UI 只摊开「跟随的是哪一家」，让人
  /// 一眼知道模型名该填哪一家的货。
  Widget _buildImageModelPicker(McColors c) {
    final provider = widget.cfg.effectiveImageProvider;
    final opts = _imageOptionsFor(provider);
    final ids = opts.map((o) => o.model).toList();
    final cur = _imgModelCtl.text.trim();
    // 认不出的网关没有内置清单，不能凭空填一个别家的模型名（必然 404），
    // 只给空着让用户自己填。
    final fallback = opts.isEmpty ? '' : opts.first.model;
    final effective = cur.isEmpty ? fallback : cur;
    final selected = (_customImgModel || !ids.contains(cur))
        ? _SettingsTabState._kCustomModel
        : cur;
    final providerLabel =
        imagePresetById(provider)?.label.split('（').first ??
        (provider.isEmpty ? '未配置' : '自定义兼容接口');
    // 翻译接口那家根本不提供生图（如 DeepSeek 官方）：开关直接禁用，
    // 而不是让人打开后每次静默跳过。
    final noImageHere = provider.isNotEmpty && opts.isEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const Key('settings_image_model_provider'),
          contentPadding: EdgeInsets.zero,
          value: _imgEnabled && !noImageHere,
          title: const Text('启用图像取色（跟随翻译供应商）'),
          subtitle: Text(
            '供应商：$providerLabel · 地址与 Key 与翻译接口同一份，不能分家',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          onChanged: noImageHere
              ? null
              : (v) {
                  _refreshUi(() {
                    _imgEnabled = v;
                    _customImgModel = false;
                    _imgModelCtl.text = v ? fallback : '';
                  });
                  _schedulePersist();
                },
        ),
        if (noImageHere)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '$providerLabel 不提供生图接口 —— 「图像模型」这一项就留空，'
              '不影响出皮肤：配方由上面的皮肤配方模型（LLM）出 JSON、本地渲染成像素，'
              '图像取色只是额外多一步。真要开它再把翻译接口换到'
              '硅基流动 / 通义万相 / 智谱 / OpenAI 中的任意一家。',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ),
        if (_imgEnabled && !noImageHere) ...[
          const SizedBox(height: 4),
          if (opts.isNotEmpty)
            DropdownButtonFormField<String>(
              key: const Key('settings_image_model_choice'),
              isExpanded: true,
              initialValue: selected,
              decoration: const InputDecoration(
                labelText: '图像模型',
                border: OutlineInputBorder(),
              ),
              items: [
                const DropdownMenuItem(
                  value: _SettingsTabState._kCustomModel,
                  child: Text('自定义（手填）'),
                ),
                for (final o in opts)
                  DropdownMenuItem(value: o.model, child: Text(o.label)),
              ],
              onChanged: (v) {
                if (v == null) return;
                _refreshUi(() {
                  if (v == _SettingsTabState._kCustomModel) {
                    _customImgModel = true;
                  } else {
                    _customImgModel = false;
                    _imgModelCtl.text = v;
                  }
                });
                _schedulePersist();
              },
            ),
          if (_customImgModel || opts.isEmpty) ...[
            const SizedBox(height: 8),
            TextField(
              key: const Key('settings_image_model_custom'),
              controller: _imgModelCtl,
              onChanged: (_) {
                _refreshUi(() {});
                _schedulePersist();
              },
              decoration: InputDecoration(
                labelText: '图像模型名称',
                hintText: '兼容 images 接口的模型 id',
                helperText: '必须是 $providerLabel 这家提供的模型',
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 8),
          _buildImageKeyRow(c),
          if (cur.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '还没填图像模型名 —— 现在不会调用图像接口（链路照常按纯文字配方跑）。',
                style: TextStyle(fontSize: 11, color: c.gold),
              ),
            ),
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.palette, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '开启后会先用它画一张角色立绘，从图里采主色，再把配色作为硬约束交给'
                  '配方模型（治「钢铁侠画成棕色」这类错色）。出图或取色失败会自动跳过，'
                  '不影响生成。每次生成会多一次图像调用（按张计费）。',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
            ],
          ),
          if (opts.any((o) => o.note.isNotEmpty)) ...[
            const SizedBox(height: 4),
            Text(
              opts
                  .firstWhere(
                    (o) => o.model == effective,
                    orElse: () => opts.first,
                  )
                  .note,
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
        ],
      ],
    );
  }

  /// 图像接口的密钥行。
  ///
  /// 全系统只有一把 Key（翻译 / 皮肤设计 / 视觉审查 / 图像取色 / 复核），
  /// 这里不再给输入框，只把「当前这把是谁」摊开给用户看。地址也已经跟着翻译
  /// 接口走，所以不存在「跨供应商发错 Key」这条坑了。
  Widget _buildImageKeyRow(McColors c) {
    final shared = _keyCtl.text.trim();
    final masked = shared.length >= 4
        ? '****${shared.substring(shared.length - 4)}'
        : (shared.isEmpty ? '未填写' : '****');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('settings_image_model_key_shared'),
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
          decoration: BoxDecoration(
            border: Border.all(color: c.muted.withValues(alpha: 0.5)),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              Icon(Icons.key, size: 15, color: c.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '图像接口密钥：复用翻译接口的 Key（$masked），全系统共用这一把',
                  style: TextStyle(fontSize: 13, color: c.muted),
                ),
              ),
            ],
          ),
        ),
        if (shared.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '翻译接口还没填 Key，图像接口调不起来 —— 先在「OpenAI 兼容接口」里把 Key 填上。',
              style: TextStyle(fontSize: 11, color: c.gold),
            ),
          ),
      ],
    );
  }

  /// 皮肤生成模型选择。
  ///
  /// 默认就是**跟随翻译模型**（同一个模型、同一家、同一把 Key），这是「尽量
  /// 保持一致」的落地：不额外配就能跑，出问题时也只有一处可查。
  ///
  /// 为什么还留一个独立槽：汉化追求省钱会用小模型，而小模型（如 Qwen2.5-7B）
  /// 认不出中文 IP 名、同一角色多次生成配色会飘，扩写出配方质量明显更差。
  /// 所以允许单独换一个强模型，并在弱模型上给出明确提醒 —— 但不强制。
  Widget _buildExpandModelPicker(McColors c) {
    final provider = expandProviderForPreset(_apiPreset);
    final opts = expandModelOptionsForUi(provider);
    final ids = opts.map((o) => o.model).toList();
    final cur = _expandModelCtl.text.trim();
    final translationModel = widget.cfg.engine.model.trim();
    // 真正生效的值：留空 = 翻译模型（见 skinDesignModel）。
    final effective = cur.isEmpty ? translationModel : cur;
    final selected = cur.isEmpty
        ? _SettingsTabState._kFollowModel
        : (_customExpandModel || !ids.contains(cur) ? _SettingsTabState._kCustomModel : cur);
    final strength = strengthOfExpandModel(effective);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          key: const Key('settings_expand_model_choice'),
          isExpanded: true,
          initialValue: selected,
          decoration: const InputDecoration(
            labelText: '皮肤配方模型（LLM / 多模态）',
            border: OutlineInputBorder(),
          ),
          items: [
            DropdownMenuItem(
              value: _SettingsTabState._kFollowModel,
              child: Text(
                translationModel.isEmpty
                    ? '跟随翻译模型'
                    : '跟随翻译模型（$translationModel）',
              ),
            ),
            for (final o in opts)
              DropdownMenuItem(
                value: o.model,
                child: Text('${o.valuePick ? '⭐ ' : ''}${o.label}'),
              ),
            const DropdownMenuItem(
              value: _SettingsTabState._kCustomModel,
              child: Text('自定义（手填）'),
            ),
          ],
          onChanged: (v) {
            if (v == null) return;
            _refreshUi(() {
              if (v == _SettingsTabState._kFollowModel) {
                _customExpandModel = false;
                _expandModelCtl.text = '';
              } else if (v == _SettingsTabState._kCustomModel) {
                _customExpandModel = true;
              } else {
                _customExpandModel = false;
                _expandModelCtl.text = v;
              }
            });
            _schedulePersist();
          },
        ),
        if (_customExpandModel) ...[
          const SizedBox(height: 8),
          TextField(
            key: const Key('settings_expand_model_custom'),
            controller: _expandModelCtl,
            onChanged: (_) => _schedulePersist(),
            decoration: const InputDecoration(
              labelText: '皮肤生成模型名称',
              hintText: '兼容 chat 接口的模型 id',
              border: OutlineInputBorder(),
            ),
          ),
        ],
        const SizedBox(height: 6),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              strength == ExpandStrength.weak
                  ? Icons.warning_amber_rounded
                  : Icons.check_circle_outline,
              size: 14,
              color: strength == ExpandStrength.weak ? c.gold : c.grass,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                cur.isEmpty
                    ? '${expandStrengthHint(strength)}（当前跟随翻译模型，'
                          '同一把 Key、同一处配置；要更稳的配色可在上面单挑⭐强模型）'
                    : expandStrengthHint(strength),
                style: TextStyle(
                  fontSize: 11,
                  color: strength == ExpandStrength.weak ? c.gold : c.muted,
                ),
              ),
            ),
          ],
        ),
        if (opts.any((o) => o.priceLabel.isNotEmpty)) ...[
          const SizedBox(height: 4),
          Text(
            '价格为 ¥/百万 token 参考值；汉化模型可以省钱用小模型，皮肤生成建议用⭐强模型锁配色。',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ],
      ],
    );
  }

  String get _modelFetchHint => switch (_modelFetchState) {
    _ModelFetchState.idle => '预设清单是内置的；点「刷新列表」可读取该账号真实可用的型号（按新→旧排序，带价格）。',
    _ModelFetchState.loading => '正在请求模型列表…',
    _ModelFetchState.ok => '已读取 ${_remoteModels.length} 个型号，最新的排在最前，点一下即可切换。',
    _ModelFetchState.error => '拉取失败（该接口可能不提供 /models，或 Key 无权读取）。',
  };

  /// 拉取当前接口的真实模型列表。
  ///
  /// **不消耗推理额度**：`/models` 只是元数据接口，不计 token。
  Future<void> _fetchModels() async {
    final base = _baseCtl.text.trim();
    final key = _keyCtl.text.trim().isEmpty
        ? widget.cfg.engine.apiKey.trim()
        : _keyCtl.text.trim();
    if (base.isEmpty || key.isEmpty) {
      widget.onLog('请先填写 API 地址与密钥，再刷新模型列表。');
      return;
    }
    _refreshUi(() {
      _fetchingModels = true;
      _modelFetchState = _ModelFetchState.loading;
    });
    try {
      final models = await fetchModelList(baseUrl: base, apiKey: key);
      if (!mounted) return;
      _refreshUi(() {
        _remoteModels = models;
        _modelFetchState = _ModelFetchState.ok;
      });
      widget.onLog('已读取 ${models.length} 个可用模型（按新→旧排序）。');
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _modelFetchState = _ModelFetchState.error);
      widget.onLog('拉取模型列表失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _fetchingModels = false);
    }
  }
}

extension _SettingsSkinModel on _SettingsTabState {
  /// 皮肤模型页：皮肤工坊专用的配方模型与图像取色设置。
  /// 接口地址与密钥仍复用「翻译服务」，这里只负责模型和对应提示。
  Widget _skinModelContent(BuildContext context) {
    final c = McColors.of(context);
    final backendLabel = switch (widget.cfg.backend) {
      BackendKind.freeOnline => '免费聚合（MyMemory→Google）',
      BackendKind.openai => 'OpenAI 兼容',
      BackendKind.ollama => '本地 Ollama',
      BackendKind.baidu => '百度翻译',
      BackendKind.deepl => 'DeepL',
    };
    final isOpenAi = widget.cfg.backend == BackendKind.openai;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('skin_model_api_hint'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          decoration: BoxDecoration(
            color: c.card2,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Icons.link_rounded, size: 16, color: c.grass),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '皮肤工坊与汉化共用同一套接口',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'API 地址与密钥在「翻译服务」中修改；这里只配置皮肤配方模型、图像取色和皮肤工坊使用的模型提示。',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.muted,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                key: const Key('skin_model_open_translation'),
                onPressed: () => _refreshUi(
                  () => _settingsSection = SettingsSection.translation,
                ),
                icon: const Icon(Icons.arrow_forward_rounded, size: 15),
                label: const Text('去翻译服务'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
            ],
          ),
        ),
        if (!isOpenAi)
          Container(
            key: const Key('skin_model_backend_hint'),
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
            decoration: BoxDecoration(
              color: c.gold.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.gold.withValues(alpha: 0.35)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: c.gold),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '皮肤模型需要 OpenAI 兼容接口；当前翻译后端是「$backendLabel」。'
                    '下方选项仍会保存，请先在「翻译服务」切换为 OpenAI 兼容后生效。',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: c.text2,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        _translationCard(
          context,
          key: const Key('translation_skin_card'),
          title: '皮肤模型',
          subtitle: '不设置时默认跟随翻译模型和翻译接口；修改后立即保存',
          children: [
            _buildExpandModelPicker(c),
            const SizedBox(height: 12),
            _buildImageModelPicker(c),
          ],
        ),
      ],
    );
  }
}
