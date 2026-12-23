/// 下载中心「MC百科结果」展开面板。
///
/// 从 download_center_panel.dart 提取的纯展示组件：所有状态写操作通过
/// [onCollapse] 回调交回父 State，此处只负责渲染，行为与原内联版本一致。
library;

import 'package:material_ui/material_ui.dart';

import '../launcher/mod_center.dart' show CenterItem;
import 'theme.dart' show McColors;

class McmodDownloadPanel extends StatelessWidget {
  const McmodDownloadPanel({
    super.key,
    required this.c,
    required this.item,
    required this.onCollapse,
    required this.onOpenBrowser,
  });

  final McColors c;
  final CenterItem item;
  final VoidCallback onCollapse;
  final void Function(String url) onOpenBrowser;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.fromLTRB(6, 0, 6, 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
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
              Icon(Icons.travel_explore_outlined, size: 14, color: c.diamond),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'MC百科 · ${item.title}',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: onCollapse,
                child: const Text('收起', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            'MC百科是中文资料站，下载需在其网页通过验证码；'
            '点下方按钮打开详情页，选择对应版本下载后放入游戏目录。',
            style: TextStyle(fontSize: 10.5, height: 1.4),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: () => onOpenBrowser(item.pageUrl),
              icon: const Icon(Icons.open_in_new, size: 15),
              label: const Text('打开 MC百科下载 ↗',
                  style: TextStyle(fontSize: 11)),
            ),
          ),
        ],
      ),
    );
  }
}
