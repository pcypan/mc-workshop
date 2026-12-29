// ignore_for_file: invalid_use_of_protected_member
part of 'pack_share_tab.dart';

extension _PackShareUiShare on _PackShareTabState {
  Widget _shareCard(McColors c, bool busy, {required bool shrink}) {
    final diff = _shareDiff;
    final incoming = _incomingManifest;
    final zipPath = _incomingZipPath;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: shrink
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _shareBody(c, busy, diff, incoming, zipPath),
                const SizedBox(height: 10),
                _shareFooter(c),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    child: _shareBody(c, busy, diff, incoming, zipPath),
                  ),
                ),
                const SizedBox(height: 10),
                _shareFooter(c),
              ],
            ),
    );
  }

  Widget _shareFooter(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: c.grass.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 15, color: c.grass),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '增量应用只调整 Mods 清单；是否包含 config 由上方对比选项决定。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.text2,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_status.isNotEmpty &&
            !_busy &&
            !_sharingBusy &&
            _lastExportPath.isEmpty &&
            !_lastOk)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _status,
              style: TextStyle(fontSize: 10.5, color: c.red),
            ),
          ),
      ],
    );
  }

  Widget _shareBody(
    McColors c,
    bool busy,
    ShareDiff? diff,
    ShareManifest? incoming,
    String? zipPath,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '分享与增量更新',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: c.text,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '分享包可导出私有清单，接收方只加入新增和变更项，本地独有 Mod 不会被删除。',
          style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _actionButton(
              c,
              icon: Icons.ios_share,
              label: '导出分享包',
              primary: true,
              small: true,
              onTap: busy ? null : _exportShare,
            ),
            _actionButton(
              c,
              icon: Icons.upload_file,
              label: '导出 Modrinth 上传包',
              primary: true,
              small: true,
              onTap: busy ? null : _exportUpload,
            ),
            _actionButton(
              c,
              icon: Icons.compare_arrows,
              label: '对比分享包',
              small: true,
              onTap: busy ? null : _compareShare,
            ),
          ],
        ),
        const SizedBox(height: 14),
        Divider(height: 1, color: c.line2),
        const SizedBox(height: 12),
        if (incoming == null || diff == null || zipPath == null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
            decoration: BoxDecoration(
              color: c.page.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2.withValues(alpha: 0.7)),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.compare_arrows,
                  size: 26,
                  color: c.muted.withValues(alpha: 0.7),
                ),
                const SizedBox(height: 6),
                Text(
                  '还没有选择分享包',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.text2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '点「对比分享包」选择对方发来的 .mrpack / zip，\n这里会列出新增、更新与本地独有 Mod。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.muted,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          )
        else ...[
          Row(
            children: [
              Expanded(
                child: RichText(
                  text: TextSpan(
                    style: TextStyle(
                      fontSize: 12.5,
                      color: c.text,
                      fontWeight: FontWeight.w700,
                    ),
                    children: [
                      const TextSpan(text: '已选择: '),
                      TextSpan(
                        text: _baseName(zipPath),
                        style: TextStyle(color: c.grass),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '仅对比，尚未应用',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              color: c.page.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2.withValues(alpha: 0.7)),
            ),
            child: Column(
              children: [
                _diffRow(c, '新增 Mod', '${diff.added.length} 个', color: c.grass),
                _diffRow(c, '有更新', '${diff.changed.length} 个', color: c.grass),
                _diffRow(
                  c,
                  '本地独有（不会删除）',
                  '${diff.removed.length} 个',
                  color: c.text2,
                ),
                _diffRow(
                  c,
                  '无变化',
                  '${diff.unchanged.length} 个',
                  color: c.text2,
                  last: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _sampleRow(
            c,
            '新增示例',
            diff.added.isEmpty
                ? '无'
                : '${diff.added.take(3).map((f) => f.path.split('/').last).join(' · ')}'
                      '${diff.added.length > 3 ? ' · +${diff.added.length - 3}' : ''}',
          ),
          const SizedBox(height: 7),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 7),
          _sampleRow(
            c,
            '更新示例',
            diff.changed.isEmpty
                ? '无'
                : '${diff.changed.take(3).map((f) => f.path.split('/').last).join(' · ')}'
                      '${diff.changed.length > 3 ? ' · +${diff.changed.length - 3}' : ''}',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _actionButton(
                c,
                icon: Icons.download_done_outlined,
                label: '只应用新增和更新',
                primary: true,
                onTap: (busy || diff.isEmpty) ? null : _applyIncrement,
              ),
              const SizedBox(width: 10),
              TextButton(
                onPressed: busy ? null : _resetCompare,
                style: TextButton.styleFrom(
                  minimumSize: Size.zero,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('重新选择分享包', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _diffRow(
    McColors c,
    String label,
    String value, {
    Color? color,
    bool last = false,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 8),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: c.text2)),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color ?? c.text2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sampleRow(McColors c, String label, String value) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: c.text2,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ),
      ],
    );
  }
}
