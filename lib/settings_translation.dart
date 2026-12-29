part of 'settings_tab.dart';

extension _SettingsTranslation on _SettingsTabState {
  /// 汉化输出方式属于全局通用偏好，不放在外观页。
  Widget _outputModeBlock(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '汉化输出位置',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          '就地替换 JAR：中文版直接占用原文件名（不带 zh_cn），原版自动另存为 xxx.jar.disabled，'
          '点「还原备份」可恢复。标准资源包 ZIP：原 JAR 完全不动、不产生 .disabled，'
          '把 ZIP 放入实例 resourcepacks 即可启用，移除即恢复。',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          key: const Key('settings_output_mode'),
          initialValue: widget.cfg.outputMode,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            labelText: '输出模式',
          ),
          items: const [
            DropdownMenuItem(value: 'inPlace', child: Text('就地替换 JAR（默认）')),
            DropdownMenuItem(
              value: 'resourcePack',
              child: Text('标准资源包 ZIP（非侵入）'),
            ),
          ],
          onChanged: (v) {
            if (v == null) return;
            _refreshUi(() => widget.cfg.outputMode = v);
            _persist();
          },
        ),
      ],
    );
  }

  /// CurseForge API Key（整合包补下）。与翻译无关，从翻译服务页独立出来，
  /// 归到“路径与存储”分类底部，避免挤占翻译配置首屏。
  Widget _cfKeyBlock(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'CurseForge API Key（整合包补下）',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        Text(
          '公益镜像没同步新 Mod 时回退官方 API。默认使用内置公开 Key，无需申请。',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
        const SizedBox(height: 2),
        Text(
          '可以填多枚（每行一枚，或逗号分隔）：CF 的限流按 Key 计，'
          '一枚撞 429 会自动换下一枚继续解析。',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('settings_cf_api_key'),
          controller: _cfKeyCtl,
          enabled: _cfKeyUnlocked,
          minLines: 1,
          maxLines: 4,
          decoration: InputDecoration(
            labelText: 'CurseForge API Key',
            hintText: '一枚起，多枚自动轮换',
            border: const OutlineInputBorder(),
            suffixIcon: Icon(
              _cfKeyUnlocked ? Icons.lock_open : Icons.lock,
              size: 18,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          _cfKeyUnlocked
              ? '编辑中：点「确认」后生效；点「重置默认」恢复为内置公开 Key。'
              : "已锁定：${_cfKeySummary()}，点「编辑」可修改。",
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('settings_cf_key_edit'),
                onPressed: _cfKeyUnlocked ? null : _requestCfKeyEdit,
                icon: const Icon(Icons.edit_outlined, size: 16),
                label: const Text('编辑'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('settings_cf_key_confirm'),
                onPressed: _cfKeyUnlocked ? _confirmCfKey : null,
                icon: const Icon(Icons.check_circle_outline, size: 16),
                label: const Text('确认'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('settings_cf_key_reset'),
                onPressed: _resetCfKey,
                icon: const Icon(Icons.restore, size: 16),
                label: const Text('重置默认'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 翻译服务页的分组卡片：把原来平铺的长列表拆成「翻译连接 / 常用选项 /
  /// 高级设置」三块，视觉上先看重点，再按需展开细节。
  Widget _translationCard(
    BuildContext context, {
    Key? key,
    required String title,
    String? subtitle,
    required List<Widget> children,
  }) {
    final c = McColors.of(context);
    return Padding(
      key: key,
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: c.card2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: c.line2),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Row(
            children: [
              Container(
                width: 3,
                height: 15,
                margin: const EdgeInsets.only(right: 8),
                decoration: BoxDecoration(
                  color: c.grass,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.only(left: 11),
              child: Text(
                subtitle,
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ),
          ],
          const SizedBox(height: 10),
          ...children,
            ],
          ),
        ),
      ),
    );
  }

  /// 统一压缩开关行的高度和说明文字，避免翻译选项区变成一大段说明文。
  Widget _translationSwitch(
    McColors c, {
    Key? key,
    required String title,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      key: key,
      contentPadding: EdgeInsets.zero,
      dense: true,
      visualDensity: const VisualDensity(vertical: -2),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: c.text,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle,
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
      value: value,
      onChanged: onChanged,
    );
  }

  Widget _advancedSubTitle(McColors c, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: c.text2,
      ),
    ),
  );

  /// 翻译服务页：翻译连接 + 常用选项 + 默认折叠的高级设置。
  /// 设置页和汉化区嵌入页共用这一份构建逻辑。
  Widget _translationServiceContent(
    BuildContext context,
    EngineConfig e,
  ) {
    final c = McColors.of(context);
    final advancedOpen = _showTranslationAdvanced;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _translationCard(
          context,
          key: const Key('translation_connection_card'),
          title: '翻译连接',
          subtitle: '选择翻译后端并填写这一家的地址、密钥和模型',
          children: [
            DropdownButtonFormField<BackendKind>(
              key: const Key('settings_backend'),
              initialValue: widget.cfg.backend,
              isDense: true,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: '翻译后端',
              ),
              items: const [
                DropdownMenuItem(
                  value: BackendKind.freeOnline,
                  child: Text('免费聚合（MyMemory→Google）'),
                ),
                DropdownMenuItem(
                  value: BackendKind.openai,
                  child: Text('OpenAI 兼容'),
                ),
                DropdownMenuItem(
                  value: BackendKind.ollama,
                  child: Text('本地 Ollama'),
                ),
                DropdownMenuItem(value: BackendKind.baidu, child: Text('百度翻译')),
                DropdownMenuItem(value: BackendKind.deepl, child: Text('DeepL')),
              ],
              onChanged: (v) {
                if (v == null) return;
                _refreshUi(() => widget.cfg.backend = v);
                _persist();
              },
            ),
            if (widget.cfg.backend == BackendKind.openai) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                key: const Key('settings_api_preset'),
                isExpanded: true,
                isDense: true,
                initialValue: _apiPreset,
                decoration: const InputDecoration(
                  labelText: '服务商预设（一键填入地址与模型）',
                  border: OutlineInputBorder(),
                ),
                items: [
                  ...kApiPresets.map(
                    (p) => DropdownMenuItem(value: p.id, child: Text(p.label)),
                  ),
                  const DropdownMenuItem(
                    value: 'custom',
                    child: Text('自定义（下面手填）'),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  final preset = presetById(v);
                  _refreshUi(() {
                    _apiPreset = v;
                    // 切供应商后汉化模型一律回到「选清单」态：新预设的默认模型确定可用。
                    _customModel = false;
                    if (preset != null) {
                      _baseCtl.text = preset.baseUrl;
                      _modelCtl.text = preset.model;
                    }
                  });
                  // 换了家：皮肤那两个模型槽跟着清空并提示重新选（见函数注释）。
                  // 自定义预设没有地址，按「认不出家门」记为 custom。
                  _blankSkinModelsOnProviderSwitch(
                    preset != null
                        ? AppConfig.imageProviderForBaseUrl(preset.baseUrl)
                        : 'custom',
                  );
                  if (preset != null && preset.note.isNotEmpty) {
                    widget.onLog('${preset.label}：${preset.note}');
                  }
                  _persist();
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _baseCtl,
                focusNode: _baseFocus,
                onChanged: (_) => _schedulePersist(),
                decoration: const InputDecoration(
                  labelText: 'API 地址',
                  hintText: 'https://api.openai.com/v1',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('autosave_api_key'),
                controller: _keyCtl,
                onChanged: (_) => _schedulePersist(),
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'API 密钥',
                  hintText: 'sk-...',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              _buildModelPicker(),
            ],
            if (widget.cfg.backend == BackendKind.ollama) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _ollamaHostCtl,
                      onChanged: (_) => _schedulePersist(),
                      decoration: const InputDecoration(
                        labelText: 'Ollama 地址',
                        hintText: 'http://127.0.0.1:11434',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _ollamaModelCtl,
                      onChanged: (_) => _schedulePersist(),
                      decoration: const InputDecoration(
                        labelText: '模型',
                        hintText: 'qwen2.5:7b',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (widget.cfg.backend == BackendKind.baidu) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _baiduAppidCtl,
                      onChanged: (_) => _schedulePersist(),
                      decoration: const InputDecoration(
                        labelText: '应用 ID',
                        hintText: '百度翻译开放平台',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _baiduSecretCtl,
                      onChanged: (_) => _schedulePersist(),
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: '密钥',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (widget.cfg.backend == BackendKind.deepl) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _deeplKeyCtl,
                onChanged: (_) => _schedulePersist(),
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'DeepL 密钥',
                  hintText: '免费版 / 付费版均可',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('使用 DeepL 免费接口'),
                value: e.deeplFree,
                onChanged: (v) {
                  _refreshUi(() => e.deeplFree = v);
                  _persist();
                },
              ),
            ],
            if (widget.cfg.backend == BackendKind.freeOnline) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('MyMemory（国内稳定，免 Key）'),
                value: e.useMyMemory,
                onChanged: (v) {
                  _refreshUi(() => e.useMyMemory = v);
                  _persist();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('Google 翻译（需可访问谷歌）'),
                value: e.useGoogle,
                onChanged: (v) {
                  _refreshUi(() => e.useGoogle = v);
                  _persist();
                },
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _myMemoryEmailCtl,
                onChanged: (_) => _schedulePersist(),
                decoration: const InputDecoration(
                  labelText: 'MyMemory 邮箱（填写后额度提升 10 倍）',
                  hintText: '任意邮箱即可，如 yourname@example.com',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: const Key('settings_target_language'),
              initialValue: _targetLanguage,
              isDense: true,
              decoration: const InputDecoration(
                labelText: '翻译目标语言',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final lang in kTargetLanguages)
                  DropdownMenuItem(value: lang, child: Text(lang)),
              ],
              onChanged: (v) {
                if (v == null) return;
                _refreshUi(() => _targetLanguage = v);
                _schedulePersist();
              },
            ),
            if (widget.cfg.backend == BackendKind.openai) ...[
              const SizedBox(height: 8),
              Text(
                '支持任意 OpenAI 兼容接口（OpenAI / DeepSeek / 硅基流动 / Moonshot 等）。',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ],
        ),
        _translationCard(
          context,
          key: const Key('translation_common_card'),
          title: '常用选项',
          subtitle: '日常使用只需要关心这几项，其余收在高级设置里',
          children: [
            _translationSwitch(
              c,
              title: '启用内置词库（约 10 万条，含 CFPA 标准词库）',
              subtitle: 'MC 术语优先按内置词库对照',
              value: widget.cfg.useBuiltinGlossary,
              onChanged: (v) {
                _refreshUi(() => widget.cfg.useBuiltinGlossary = v);
                _persist();
              },
            ),
            Row(
              children: [
                Expanded(
                  child: _translationSwitch(
                    c,
                    title: '启用翻译缓存',
                    subtitle: '相同原文直接命中，所有后端生效',
                    value: widget.cfg.useCache,
                    onChanged: (v) {
                      _refreshUi(() => widget.cfg.useCache = v);
                      _persist();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  key: const Key('settings_clear_translate_cache'),
                  onPressed: () {
                    final ok = widget.cfg.clearTranslationCache();
                    widget.onLog(ok ? '已清除当前配置的翻译缓存' : '清除翻译缓存失败');
                  },
                  icon: const Icon(Icons.cleaning_services_outlined, size: 15),
                  label: const Text(
                    '清除当前翻译缓存',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ],
            ),
            _translationSwitch(
              c,
              key: const Key('settings_use_online_dict'),
              title: '在线标准译文',
              subtitle: '先查社区标准词典（dict.vmct.top），命中直接用；离线自动降级',
              value: widget.cfg.useOnlineDict,
              onChanged: (v) {
                _refreshUi(() => widget.cfg.useOnlineDict = v);
                _persist();
              },
            ),
            _translationSwitch(
              c,
              title: '翻译后弹预览确认',
              subtitle: '打包前看原文/译文对比，可逐条修改',
              value: widget.cfg.showPreview,
              onChanged: (v) {
                _refreshUi(() => widget.cfg.showPreview = v);
                _persist();
              },
            ),
          ],
        ),
        _translationCard(
          context,
          key: const Key('settings_translation_advanced_card'),
          title: '高级设置',
          subtitle: advancedOpen
              ? '系统提示词、术语匹配与性能参数'
              : '系统提示词、术语匹配、性能参数（点击展开）',
          children: [
            InkWell(
              key: const Key('settings_translation_advanced_toggle'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => _refreshUi(() {
                _showTranslationAdvanced = !_showTranslationAdvanced;
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Icon(
                      advancedOpen
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: c.muted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      advancedOpen ? '收起高级设置' : '展开高级设置',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.grassDeep,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (advancedOpen)
              Column(
                key: const Key('translation_advanced_body'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  if (widget.cfg.backend == BackendKind.openai) ...[
                    _advancedSubTitle(c, '系统提示词'),
                    TextField(
                      key: const Key('settings_prompt_field'),
                      controller: _promptCtl,
                      enabled: _promptUnlocked,
                      minLines: 3,
                      maxLines: 6,
                      decoration: InputDecoration(
                        labelText: '自定义翻译风格',
                        alignLabelWithHint: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: Icon(
                          _promptUnlocked ? Icons.lock_open : Icons.lock,
                          size: 18,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _promptUnlocked
                          ? '编辑中：点「保存」后生效；点「恢复默认」还原为内置提示词。'
                          : '已锁定：点「编辑」解锁后可修改；修改需点「保存」才会生效。',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('settings_prompt_edit'),
                            onPressed: _promptUnlocked ? null : _requestPromptEdit,
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            label: const Text('编辑'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('settings_prompt_save'),
                            onPressed: _promptUnlocked ? _savePrompt : null,
                            icon: const Icon(Icons.save_outlined, size: 16),
                            label: const Text('保存'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const Key('settings_prompt_reset'),
                            onPressed: _resetPrompt,
                            icon: const Icon(Icons.restore, size: 16),
                            label: const Text('恢复默认'),
                          ),
                        ),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Divider(height: 1),
                    ),
                  ],
                  _advancedSubTitle(c, '术语匹配'),
                  _translationSwitch(
                    c,
                    key: const Key('autosave_use_fuzzy'),
                    title: '模糊匹配术语（子短语替换）',
                    subtitle: '在长句中替换已收录的子短语',
                    value: widget.cfg.useFuzzy,
                    onChanged: (v) {
                      _refreshUi(() => widget.cfg.useFuzzy = v);
                      _persist();
                    },
                  ),
                  _translationSwitch(
                    c,
                    title: '翻译后回填术语表',
                    subtitle: '把本次译文收录进本地术语表',
                    value: widget.cfg.mergeBack,
                    onChanged: (v) {
                      _refreshUi(() => widget.cfg.mergeBack = v);
                      _persist();
                    },
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Divider(height: 1),
                  ),
                  _advancedSubTitle(c, '性能与限流'),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('autosave_temperature'),
                          controller: _tempCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '温度 (0~2)',
                            hintText: '0.3',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _workersCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '并发数 (1~24，建议 8)',
                            hintText: '8',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _timeoutCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '超时秒数',
                            hintText: '120',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _rpmCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '每分钟请求上限 (0=不限)',
                            hintText: '0',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _retriesCtl,
                          onChanged: (_) => _schedulePersist(),
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '429/5xx 重试次数',
                            hintText: '2',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '限流遇 429 会按响应 Retry-After 或指数退避自动重试；0 次重试=遇到限流直接保留原文。',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}
