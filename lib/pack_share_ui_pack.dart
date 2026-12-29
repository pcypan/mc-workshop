// ignore_for_file: invalid_use_of_protected_member
part of 'pack_share_tab.dart';

extension _PackShareUiPack on _PackShareTabState {
  Widget _packCard(McColors c, bool busy) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '打包当前实例',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _initialized
                  ? '来源实例: ${_instanceName.isEmpty ? '未选择' : _instanceName} · $_modCount 个 Mod · 不修改原始实例文件'
                  : '正在读取当前实例…',
              style: TextStyle(fontSize: 11, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 14),
            Text(
              '选择打包用途',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: c.text2,
              ),
            ),
            const SizedBox(height: 8),
            _modeOption(
              c,
              selected: _packMode == 'standard',
              title: '标准 mrpack',
              desc: '只含 Mod、配置和可选目录；游戏本体由安装器下载，体积小，适合分享。',
              onTap: () => _switchMode('standard'),
            ),
            const SizedBox(height: 8),
            _modeOption(
              c,
              selected: _packMode == 'full',
              title: '完整包',
              desc: '包含 libraries、versions、assets 与必需运行文件，解压或导入即可运行。',
              onTap: () => _switchMode('full'),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  '可选内容',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: c.text2,
                  ),
                ),
                const Spacer(),
                Text(
                  '必需目录会自动包含',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'config 配置',
                    value: _includeConfig,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeConfig = v),
                  ),
                ),
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'resourcepacks',
                    value: _includeResourcepacks,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeResourcepacks = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'shaderpacks',
                    value: _includeShaderpacks,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeShaderpacks = v),
                  ),
                ),
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'saves 存档',
                    value: _includeSaves,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeSaves = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
              decoration: BoxDecoration(
                color: c.page.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2.withValues(alpha: 0.7)),
              ),
              child: Row(
                children: [
                  Text('保存到', style: TextStyle(fontSize: 10.5, color: c.muted)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _exportPath.isEmpty ? '尚未设置保存位置' : _exportPath,
                      style: TextStyle(
                        fontSize: 11,
                        color: c.text2,
                        fontFamily: 'Consolas',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: busy ? null : _pickExportPath,
                    style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('更改', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _actionButton(
                  c,
                  icon: Icons.inventory_2_outlined,
                  label: '导出标准 mrpack',
                  primary: true,
                  onTap: busy ? null : () => _exportPack(full: false),
                ),
                const SizedBox(width: 10),
                _actionButton(
                  c,
                  icon: Icons.archive_outlined,
                  label: '导出完整包',
                  onTap: busy ? null : () => _exportPack(full: true),
                ),
              ],
            ),
            if (_busy) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: _progress,
                        minHeight: 5,
                        backgroundColor: c.line2,
                        color: c.grass,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _status,
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ],
              ),
            ] else if (_status.isNotEmpty && _lastExportPath.isNotEmpty) ...[
              const SizedBox(height: 12),
              _resultBar(c),
            ],
          ],
        ),
      ),
    );
  }

  Widget _resultBar(McColors c) {
    final col = _lastOk ? c.grass : c.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: col.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Icon(
            _lastOk ? Icons.check_circle_outline : Icons.error_outline,
            size: 15,
            color: col,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              _status,
              style: TextStyle(fontSize: 11, color: col),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () => _openPath(File(_lastExportPath).parent.path),
            style: TextButton.styleFrom(
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('打开目录', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }
}
