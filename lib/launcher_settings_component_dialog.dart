part of 'launcher_settings_panel.dart';

class ComponentManagerDialog extends StatefulWidget {
  const ComponentManagerDialog({
    super.key,
    required this.c,
    required this.jsonPath,
    required this.onChanged,
    this.onRepair,
  });

  final McColors c;
  final String jsonPath;
  final VoidCallback onChanged;
  final VoidCallback? onRepair;

  @override
  State<ComponentManagerDialog> createState() => _ComponentManagerDialogState();
}

class _ComponentManagerDialogState extends State<ComponentManagerDialog> {
  List<ComponentEntry> _entries = const [];
  String? _message;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    try {
      final list = listComponents(widget.jsonPath);
      if (mounted) setState(() => _entries = list);
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = '读取组件失败：$e';
          _isError = true;
        });
      }
    }
  }

  void _notify(String msg, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = msg;
      _isError = error;
    });
  }

  void _apply(ComponentEditResult Function() op) {
    final r = op();
    _notify(r.message, error: !r.ok);
    if (!r.ok) return;
    _reload();
    widget.onChanged();
  }

  Future<void> _add() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加组件', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '输入 Maven 坐标 group:artifact:version，例如 org.example:modid:1.0。'
                '\n添加后 jar 不会自动下载，请用「补全文件」下载。',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'org.example:modid:1.0',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final coord = ctrl.text.trim();
    if (coord.isEmpty) return;
    _apply(() => addLibraryComponent(widget.jsonPath, {'name': coord}));
  }

  String? _latestBackup() {
    final dir = Directory(File(widget.jsonPath).parent.path);
    if (!dir.existsSync()) return null;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.startsWith('${widget.jsonPath}.components.bak.'))
        .toList();
    if (files.isEmpty) return null;
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files.first.path;
  }

  Future<void> _restore() async {
    final backup = _latestBackup();
    if (backup == null) {
      _notify('没有可用备份', error: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复备份', style: TextStyle(fontSize: 15)),
        content: Text(
          '将用 ${shortPath(backup)} 覆盖当前版本 json。当前内容会先自动备份。',
          style: const TextStyle(fontSize: 12, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final success = restoreVersionJsonBackup(widget.jsonPath, backup);
    _notify(success ? '已从备份恢复' : '恢复失败，请检查备份文件', error: !success);
    if (success) {
      _reload();
      widget.onChanged();
    }
  }

  Widget _row(ComponentEntry e, McColors c) {
    final denied = e.status == ComponentStatus.denied;
    final statusText = switch (e.status) {
      ComponentStatus.enabled => '启用',
      ComponentStatus.denied => '已屏蔽',
      ComponentStatus.otherPlatform => '其他平台',
    };
    final statusColor = denied
        ? c.muted
        : (e.status == ComponentStatus.enabled ? c.grass : c.muted);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Row(
        children: [
          Icon(
            denied ? Icons.block_outlined : Icons.extension_outlined,
            size: 16,
            color: denied ? c.muted : c.diamond,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.name,
                  style: TextStyle(
                    fontSize: 12,
                    color: denied ? c.muted : c.text,
                    decoration: denied ? TextDecoration.lineThrough : null,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  '${e.version.isEmpty ? '—' : e.version} · '
                  '${e.inherited ? '继承' : '本版本'} · $statusText'
                  '${e.relativePath == null ? '' : ' · ${shortPath(e.relativePath!, keep: 2)}'}',
                  style: TextStyle(fontSize: 10.5, color: statusColor),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          smallBtn(
            context,
            label: denied ? '恢复' : '移除',
            icon: denied ? Icons.restore_outlined : Icons.delete_outline,
            danger: !denied,
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(
                    denied ? '恢复组件' : '移除组件',
                    style: const TextStyle(fontSize: 15),
                  ),
                  content: Text(
                    denied
                        ? '将删除 ${e.name} 的屏蔽规则，父版本中的库会重新生效。'
                        : '将从当前版本 json 中移除 ${e.name}。若该库来自父版本，'
                              '会写入屏蔽规则而不改动父版本（屏蔽对同坐标的所有版本生效，'
                              '包括平台规则互斥的版本）。操作前自动备份。',
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(denied ? '恢复' : '移除'),
                    ),
                  ],
                ),
              );
              if (ok != true || !mounted) return;
              _apply(
                () => removeLibraryComponent(
                  widget.jsonPath,
                  e.key,
                  name: e.name,
                  unblock: denied,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.account_tree_outlined, size: 18, color: c.grass),
          const SizedBox(width: 8),
          const Text('版本组件管理', style: TextStyle(fontSize: 15)),
        ],
      ),
      content: SizedBox(
        width: 620,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '直接修改 ${shortPath(widget.jsonPath)}；移除继承库只写屏蔽规则，'
              '不改父版本。每次改动都会自动备份。',
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
            ),
            if (_message != null) ...[
              const SizedBox(height: 6),
              Text(
                _message!,
                style: TextStyle(
                  fontSize: 11.5,
                  color: _isError ? c.red : c.grass,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: c.line),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: _entries.isEmpty
                    ? const Center(
                        child: Text('没有组件', style: TextStyle(fontSize: 12)),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        itemCount: _entries.length,
                        itemBuilder: (_, i) => _row(_entries[i], c),
                      ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        smallBtn(context, label: '添加组件', icon: Icons.add, onTap: () => _add()),
        smallBtn(
          context,
          label: '补全文件',
          icon: Icons.download_outlined,
          onTap: widget.onRepair,
        ),
        smallBtn(
          context,
          label: '恢复备份',
          icon: Icons.history,
          onTap: () => _restore(),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
