// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 SkinTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_tab.dart';

extension _SkinTabHeaderUi on SkinTabState {
  Widget _skinPageHeader(McColors c) {
    final current = _lib.current;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 22, 4),
          child: Row(
            children: [
              TextButton.icon(
                key: const Key('skin_back_home'),
                onPressed: widget.onBack,
                icon: const Icon(Icons.chevron_left_rounded, size: 18),
                label: const Text('返回启动页'),
                style: TextButton.styleFrom(
                  foregroundColor: c.text2,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '角色与皮肤',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  '查看、导入、下载和启用角色外观',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
              if (_status.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: c.grass.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _status,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: c.grassDeep,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              _pageTab(c, '账户', false,
                  widget.onOpenAccount ?? () => widget.onWarn('请从启动页右上角进入账户页')),
              _pageTab(c, '皮肤库', true, null),
              _pageTab(c, '编辑外观', false,
                  widget.onOpenEdit ?? () => unawaited(_openCraftPage())),
              _pageTab(c, '皮肤工坊', false,
                  widget.onOpenCraft ?? () => unawaited(_openCraftPage())),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: c.line),
        if (current == null && _lib.entries.isEmpty) const SizedBox.shrink(),
      ],
    );
  }

  Widget _pageTab(
    McColors c,
    String label,
    bool active,
    VoidCallback? onTap,
  ) {
    final color = active ? c.grassDeep : c.text2;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? c.grass : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: color,
          ),
        ),
      ),
    );
  }

  Widget _stageCard(McColors c) {
    final current = _lib.current;
    final name = current?.name ?? '琥珀冠军';
    final modelLabel = current?.model.label ?? '经典 4 格';
    final cape = current != null &&
        current.capeFileName.isNotEmpty &&
        SkinTabState.hasCapeBadge(current.capeFileName);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF8FBFF), Color(0xFFEAF4FF), Color(0xFFD3E8FC)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white, width: 1.2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14355E8A),
            blurRadius: 22,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 14, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '当前角色',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF6B859E),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1F3850),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _stageTag(modelLabel),
                          if (cape) ...[
                            const SizedBox(width: 5),
                            _stageTag('披风', color: const Color(0xFFF5B73B)),
                          ],
                          const SizedBox(width: 5),
                          _stageTag('已启用', color: const Color(0xFF2F9E62)),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  key: const Key('skin_current_3d'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.82),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.white),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.threed_rotation,
                          size: 13, color: Color(0xFF2F7CF6)),
                      SizedBox(width: 5),
                      Text(
                        '3D 可拖动旋转',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF2F5F96),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: KeyedSubtree(
              key: const Key('skin_current_preview'),
              child: SkinLiveStage(
                key: const ValueKey('skin_live_stage'),
                cfg: widget.cfg,
                reloadToken: _stageToken,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stageTag(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: (color ?? const Color(0xFF4B8DDB)).withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: color ?? const Color(0xFF2F6DB5),
          ),
        ),
      );

}
