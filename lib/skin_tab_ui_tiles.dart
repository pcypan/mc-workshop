// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 SkinTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_tab.dart';

extension _SkinTabTilesUi on SkinTabState {
  Widget _filterSegment(McColors c, String label, String value) {
    final active = _sourceFilter == value;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _sourceFilter = value),
        borderRadius: BorderRadius.circular(7),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.card : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: active ? Border.all(color: c.line2.withValues(alpha: 0.6)) : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? c.grassDeep : c.text2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelAction(
    McColors c,
    String label,
    VoidCallback? onTap, {
    bool primary = false,
    bool danger = false,
  }) {
    final fg = danger ? c.red : (primary ? c.grassDeep : c.text2);
    return Expanded(
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: fg,
          backgroundColor: primary
              ? c.grass.withValues(alpha: 0.12)
              : Colors.transparent,
          textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        ),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _compactLocalTile(SkinEntry e, McColors c) {
    final inUse = _lib.currentId == e.id;
    final selected = _selectedId == e.id;
    final cape = SkinTabState.hasCapeBadge(e.capeFileName);
    return _SkinTile(
      child: (hover) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _busy
            ? null
            : () {
                if (inUse) {
                  setState(() => _selectedId = e.id);
                } else {
                  setState(() => _selectedId = e.id);
                  unawaited(_install(e));
                }
              },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
          decoration: BoxDecoration(
            color: hover || selected
                ? const Color(0xFFF2F8FF)
                : c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: inUse
                  ? c.grass
                  : (selected
                      ? c.grass.withValues(alpha: 0.55)
                      : (hover ? c.grass.withValues(alpha: 0.45) : c.line2)),
              width: inUse ? 1.4 : 1,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF4F8FD),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: _SkinFaceThumb.file(_skinPath(e), size: 46),
                    ),
                    if (inUse)
                      Positioned(
                        left: 3,
                        top: 3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: c.grass,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (hover)
                      Positioned(
                        top: -2,
                        right: -2,
                        child: _iconPill(c, [
                          _cardIcon(
                            c,
                            Icons.visibility_outlined,
                            '预览正反面',
                            () => showSkinPreviewDialog(
                              context: context,
                              name: e.name,
                              model: e.model,
                              filePath: _skinPath(e),
                            ),
                          ),
                          _cardIcon(
                            c,
                            Icons.view_in_ar_outlined,
                            '3D 预览',
                            () => _openLocal3d(e),
                            highlight: true,
                          ),
                        ]),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                e.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                inUse ? '当前使用' : '${e.model.label}${cape ? ' · 披风' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w500,
                  color: inUse ? c.grassDeep : c.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _compactBuiltinTile(BuiltinSkin skin, McColors c) {
    final currentName = _lib.current?.name;
    final inUse = currentName != null && currentName == skin.name;
    final cape = SkinTabState.hasCapeBadge(skin.cape);
    return _SkinTile(
      child: (hover) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _busy ? null : () => _installBuiltin(skin),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
          decoration: BoxDecoration(
            color: hover ? const Color(0xFFF2F8FF) : c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: inUse
                  ? c.grass
                  : (hover ? c.grass.withValues(alpha: 0.45) : c.line2),
              width: inUse ? 1.4 : 1,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF4F8FD),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: _SkinFaceThumb.asset(skin.assetPath, size: 46),
                    ),
                    if (inUse)
                      Positioned(
                        left: 3,
                        top: 3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: c.grass,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (hover)
                      Positioned(
                        top: -2,
                        right: -2,
                        child: _iconPill(c, [
                          _cardIcon(
                            c,
                            Icons.visibility_outlined,
                            '预览正反面',
                            () => showSkinPreviewDialog(
                              context: context,
                              name: skin.name,
                              model: skin.skinModel,
                              assetPath: skin.assetPath,
                            ),
                          ),
                          _cardIcon(
                            c,
                            Icons.view_in_ar_outlined,
                            '3D 预览',
                            () => _openBuiltin3d(skin),
                            highlight: true,
                          ),
                        ]),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                skin.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                '${skin.skinModel.label}${cape ? ' · 披风' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w500,
                  color: c.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
  String _skinPath(SkinEntry e) =>
      '${_lib.rootDir}${Platform.pathSeparator}${e.fileName}';

  /// 右上角操作组：两个图标收进一枚半透明药丸，避免裸图标浮在预览上。
  Widget _iconPill(McColors c, List<Widget> buttons) => Container(
    margin: const EdgeInsets.all(4),
    padding: const EdgeInsets.symmetric(horizontal: 1),
    decoration: BoxDecoration(
      color: c.card.withValues(alpha: 0.8),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: c.line2.withValues(alpha: 0.7)),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
  );

  /// 图标按钮：用 InkWell + 固定尺寸的 SizedBox，而不是 IconButton——
  /// IconButton 在 Material3 下自带 40×40 的最小尺寸，两枚并排会宽到压住角色头部。
  Widget _cardIcon(
    McColors c,
    IconData icon,
    String tip,
    VoidCallback onTap, {
    bool highlight = false,
  }) => Tooltip(
    message: tip,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 24,
        height: 24,
        decoration: highlight
            ? BoxDecoration(
                // 3D 入口用主题色底突出：一排灰图标里一眼能认出它。
                color: c.grass.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.grass.withValues(alpha: 0.45)),
              )
            : null,
        child: Icon(icon, size: 14, color: highlight ? c.grass : c.muted),
      ),
    ),
  );
}
