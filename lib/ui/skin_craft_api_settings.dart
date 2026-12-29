part of 'skin_craft_page.dart';

extension _SkinCraftApiSettings on _SkinCraftPageState {
  /// 接口配置：**只读展示**翻译接口的实际生效值。
  ///
  /// 这里原本是一整块可编辑的「皮肤独立 API 设置」（供应商 Chip 组、Key、
  /// 地址、备用生图模型、扩写模型下拉、保存按钮）。全部删掉了，原因：
  /// 皮肤生成与汉化本来就该用同一套接口，维护两套只会制造错配。
  /// 现在这块只负责「告诉你正在用什么」+「刷新可用模型」。
  Widget _buildApiSettings(McColors c) {
    final engine = widget.cfg.engine;
    final configured =
        engine.baseUrl.trim().isNotEmpty && engine.apiKey.trim().isNotEmpty;
    return ExpansionTile(
      key: const Key('skin_ai_settings'),
      initiallyExpanded: !configured,
      leading: Icon(Icons.settings_outlined, size: 18, color: c.grass),
      title: Text(
        '接口配置 · 跟随翻译 · $provider',
        style: TextStyle(fontSize: 13, color: c.text),
      ),
      subtitle: Text(
        configured ? '已配置（与汉化共用）' : '未配置，请先去设置页填翻译接口',
        style:
            TextStyle(fontSize: 11, color: configured ? c.grass : c.gold),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.grass.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line2),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.link_rounded, size: 15, color: c.grass),
                        const SizedBox(width: 6),
                        Text(
                          '与汉化共用同一套接口',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _kvRow(c, '接口地址', engine.baseUrl.trim().isEmpty
                        ? '未填写'
                        : engine.baseUrl.trim()),
                    _kvRow(c, '模型',
                        engine.model.trim().isEmpty ? '未填写' : engine.model.trim()),
                    _kvRow(c, 'API Key',
                        engine.apiKey.trim().isEmpty ? '未填写' : '已配置（存系统凭据库）'),
                    const SizedBox(height: 6),
                    Text(
                      '要改接口地址与 Key 请到「设置 → 翻译服务」；配方模型与图像取色在「设置 → 皮肤模型」。'
                      '皮肤生成不再单独维护 Key，避免了「Key 是 A 家、地址是 B 家」的错配。',
                      style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '生成方式',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '文本模型输出配色/零件配方 → 本地按 UV 精确绘制硬边像素皮肤。'
                '不调用生图模型：图生图那条路出来的图是「概念图硬拆到 64×64」，'
                '质感差一个档次，已经整条移除。配方失败会直接报错，不再静默兜底。'
                '传了参考图时，只会多一次「看图」调用（视觉模型），配方与绘制完全不变。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 12),
              Text(
                '视觉模型（参考图用）',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '只有上传参考图时才会调用这一步。地址与 Key 仍复用上面的翻译接口，'
                '这里只单独挑「看图」的模型——看图要的是多模态，出配方要的是长文本，'
                '两类模型各干各的才不会互相打折（实测让多模态模型直接出配方：93.9 秒、'
                '两万输入 token，配色还退化成纯红纯蓝）。留空时按三档回落：这家供应商的'
                '默认视觉模型 → 翻译模型本身（若它是多模态）→ 都没有则跳过并在日志里说明原因，'
                '不会一声不响。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('skin_ai_vision_model'),
                      controller: _visionModelCtrl,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: widget.cfg.effectiveSkinVisionModel.isEmpty
                            ? '例如 Qwen/Qwen3-VL-32B-Instruct'
                            : '留空 = ${widget.cfg.effectiveSkinVisionModel}',
                        helperText: widget.cfg.effectiveSkinVisionModel.isEmpty
                            ? '当前没有可用视觉模型：${widget.cfg.skinVisionModelGapHint}'
                            : '当前生效：${widget.cfg.effectiveSkinVisionModel}',
                        border: const OutlineInputBorder(),
                      ),
                      style: const TextStyle(fontSize: 12),
                      onChanged: (v) => widget.cfg.skinVisionModel = v.trim(),
                      onSubmitted: (_) => _saveVisionModel(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const Key('skin_ai_vision_model_save'),
                    onPressed: _saveVisionModel,
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: const Text('保存'),
                  ),
                ],
              ),
              if (_remoteModels.where((m) => _looksLikeVisionModel(m.id)).isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '从列表里挑一个多模态型号（点即生效）',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _remoteModels
                        .where((m) => _looksLikeVisionModel(m.id))
                        .take(12))
                      InkWell(
                        key: Key('skin_ai_vision_pick_${m.id}'),
                        onTap: _busy || _analyzingRef
                            ? null
                            : () => _applyVisionModel(m.id),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: m.id == widget.cfg.effectiveSkinVisionModel
                                ? c.grass.withValues(alpha: 0.18)
                                : c.card,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: m.id == widget.cfg.effectiveSkinVisionModel
                                  ? c.grass
                                  : c.line,
                            ),
                          ),
                          child: Text(
                            m.id,
                            style: TextStyle(
                              fontSize: 11,
                              color: c.text,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(
                    '可用模型',
                    style: TextStyle(fontSize: 12, color: c.text2),
                  ),
                  const SizedBox(width: 8),
                  if (_modelRefreshState == _ModelRefreshState.loading)
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  const Spacer(),
                  OutlinedButton.icon(
                    key: const Key('skin_ai_refresh_models'),
                    onPressed: _busy || _refreshingModels
                        ? null
                        : _refreshModels,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('刷新模型列表'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _modelRefreshHint,
                style: TextStyle(
                  fontSize: 11,
                  color: _modelRefreshState == _ModelRefreshState.error
                      ? c.gold
                      : c.muted,
                  height: 1.5,
                ),
              ),
              if (_remoteModels.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  '接口返回 ${_remoteModels.length} 个型号（新→旧，点一下直接选用）',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final m in _remoteModels.take(40))
                      InkWell(
                        key: Key('skin_ai_remote_model_${m.id}'),
                        onTap:
                            _busy ? null : () => _applyRemoteModel(m.id),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: m.id == widget.cfg.engine.model
                                ? c.grass.withValues(alpha: 0.18)
                                : c.card,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: m.id == widget.cfg.engine.model
                                  ? c.grass
                                  : c.line,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                m.id,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: c.text,
                                  fontFamily: 'monospace',
                                ),
                              ),
                              if (m.priceLabel.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Text(
                                  m.priceLabel,
                                  style: TextStyle(fontSize: 10, color: c.muted),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
                if (_remoteModels.length > 40)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '（只显示最新 40 个，共 ${_remoteModels.length} 个；'
                      '价格为 ¥/百万 token 参考值，仅用于比较量级）',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _kvRow(McColors c, String k, String v) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 62,
              child: Text(
                k,
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ),
            Expanded(
              child: Text(
                v,
                style: TextStyle(
                  fontSize: 11,
                  color: c.text,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
      );
}
