/// 下载中心「依赖 / 前置」预览面板。
///
/// 从 download_center_panel.dart 提取的纯展示组件：只读 deps/loading/busy，
/// 安装动作通过回调交回父 State。原内联版本的 item 参数是死参数，此处移除。
library;

import 'package:material_ui/material_ui.dart';

import '../core/mod_dependencies.dart' show ModDependency, ModDependencyResult;
import 'theme.dart' show McColors;

class DependenciesPreviewPanel extends StatelessWidget {
  const DependenciesPreviewPanel({
    super.key,
    required this.c,
    required this.loading,
    required this.deps,
    required this.busy,
    required this.onInstallDependency,
    required this.onInstallAll,
  });

  final McColors c;
  final bool loading;
  final ModDependencyResult deps;
  final bool busy;
  final void Function(ModDependency d) onInstallDependency;
  final VoidCallback onInstallAll;

  @override
  Widget build(BuildContext context) {
    final notes = <Widget>[];
    if (loading) {
      notes.add(const Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text('正在查询依赖…', style: TextStyle(fontSize: 10.5)),
          ],
        ),
      ));
    } else if (deps.items.isEmpty) {
      notes.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          deps.note.isEmpty ? '无额外前置依赖' : '依赖：${deps.note}',
          style: TextStyle(fontSize: 10.5, color: c.muted),
        ),
      ));
    } else {
      for (final d in deps.items) {
        notes.add(Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            children: [
              Icon(
                d.isIncompatible
                    ? Icons.block
                    : (d.isRequired ? Icons.link : Icons.extension_outlined),
                size: 12,
                color: d.isIncompatible ? c.red : c.grass,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  '${d.typeLabel}：${d.title}',
                  style: TextStyle(fontSize: 10.5, color: c.text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (d.isRequired)
                TextButton(
                  onPressed: busy ? null : () => onInstallDependency(d),
                  child: const Text('安装', style: TextStyle(fontSize: 10.5)),
                ),
            ],
          ),
        ));
      }
      if (deps.required.isNotEmpty) {
        notes.add(Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: busy ? null : onInstallAll,
            icon: const Icon(Icons.download_outlined, size: 13),
            label: const Text('一键补齐前置',
                style: TextStyle(fontSize: 10.5)),
          ),
        ));
      }
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.account_tree_outlined, size: 14, color: c.diamond),
              const SizedBox(width: 6),
              Text('依赖 / 前置',
                  style: TextStyle(fontSize: 11.5, color: c.text2)),
            ],
          ),
          ...notes,
        ],
      ),
    );
  }
}
