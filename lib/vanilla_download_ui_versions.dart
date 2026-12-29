// ignore_for_file: invalid_use_of_protected_member
part of 'vanilla_download_tab.dart';

extension _VanillaDownloadTabUiVersions on _VanillaDownloadTabState {
  Widget _miniTag(McColors c, String text, {bool primary = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: primary ? c.grassSoft : c.card2,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: primary ? c.grassDeep : c.text2,
        ),
        maxLines: 1,
        softWrap: false,
      ),
    );
  }

  Widget _versionRow(McColors c, RemoteVersion v, String tag) {
    final selected = _picked?.id == v.id;
    final primary = tag == '最新发布' || tag == '热门';
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? c.grassSoft.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: Key('vanilla_version_row_${v.id}'),
          borderRadius: BorderRadius.circular(8),
          onTap: _busy || _loaderBusy ? null : () => _selectVersion(v),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    v.id,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: c.text,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (formatReleaseDate(v.releaseTime).isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      formatReleaseDate(v.releaseTime),
                      style: TextStyle(fontSize: 9.5, color: c.muted),
                    ),
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 58,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _miniTag(c, tag, primary: primary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _infoBox(
    McColors c, {
    required String label,
    required String title,
    required String subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final content = Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
                const SizedBox(height: 3),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing],
        ],
      ),
    );
    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: content,
      ),
    );
  }

  Widget _loaderChip(
    McColors c,
    String label,
    bool selected,
    VoidCallback? onTap,
  ) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.grassSoft : c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.grass : c.line2),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? c.grassDeep : c.text2,
          ),
        ),
      ),
    );
  }

  String _versionTypeLabel(RemoteVersion v) {
    final g = vanillaGroupOf(v);
    if (g == VanillaGroup.release) return '正式版';
    if (g == VanillaGroup.aprilFools) return '愚人节版';
    if (g == VanillaGroup.ancient) return '经典版本';
    return (v.id.contains('pre') || v.id.contains('rc')) ? '预览版' : '快照';
  }

  String _selectedVersionLabel(RemoteVersion v) {
    final latest = latestReleaseAndSnapshot(_versions).$1;
    if (latest != null && latest.id == v.id) return '最新正式版';
    return _versionTypeLabel(v);
  }
}
