/// Java 环境清单对话框：把后台探测到的所有 Java 一次性摊开给用户看。
///
/// 之前 Java 探测虽在启动/刷新时自动跑，结果却只藏在「安装」页的下拉里，
/// 平时仅显示一行「N 个 Java」，用户很难确认到底有没有扫到、扫到了哪些。
/// 本对话框由游戏中心顶部「扫描 Java 环境」按钮触发：先重新探测，再列出
/// 每个 Java 的版本 / 架构 / 厂商 / 来源 / 路径，并支持选用为默认与打开目录。
library;

import 'package:material_ui/material_ui.dart';

import '../ui/theme.dart';
import 'java_runtime.dart';

/// 展示 Java 环境清单。
///
/// [javas] 已按版本号降序（findJavaRuntimes 保证）。
/// [currentPath] 为当前设默认的 java.exe 绝对路径，空串表示「自动选择」。
/// [requiredMajor] 为当前实例需要的最低 Java 主版本，用于达标标记。
/// [onPick] 传入被选 Java 的 path；传空串表示恢复「自动选择」。
/// [onOpenFolder] 打开该 Java 的安装目录（home）。
class JavaEnvDialog extends StatelessWidget {
  const JavaEnvDialog({
    super.key,
    required this.javas,
    required this.currentPath,
    required this.requiredMajor,
    required this.onPick,
    required this.onOpenFolder,
    this.scanning = false,
  });

  final List<JavaInfo> javas;
  final String currentPath;
  final int requiredMajor;
  final ValueChanged<String> onPick;
  final ValueChanged<String> onOpenFolder;
  final bool scanning;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final usable = javas.where((j) => j.major >= requiredMajor).toList();
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.memory, size: 20, color: c.grass),
          const SizedBox(width: 9),
          const Expanded(child: Text('Java 环境')),
          if (scanning)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 1.6, color: c.grass),
            ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              currentPath.isEmpty
                  ? '已扫描到 ${javas.length} 个 Java，当前为自动选择（${usable.length} 个满足要求）'
                  : '已扫描到 ${javas.length} 个 Java，${usable.length} 个满足要求；黄色星标为当前默认',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 10),
            if (javas.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line),
                ),
                child: Column(
                  children: [
                    Icon(Icons.search_off_outlined, size: 30, color: c.muted),
                    const SizedBox(height: 10),
                    Text(
                      '没有扫描到 Java 运行环境',
                      style: TextStyle(fontSize: 13, color: c.text),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '可到「安装」页下载自带 Java，或在设置里手动指定 java.exe 路径。',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                    ),
                  ],
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: javas.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: c.line2),
                  itemBuilder: (ctx, i) =>
                      _javaRow(ctx, c, javas[i], requiredMajor, currentPath),
                ),
              ),
          ],
        ),
      ),
      actions: [
        if (currentPath.isNotEmpty)
          TextButton(
            onPressed: () {
              onPick('');
              Navigator.of(context).pop();
            },
            child: const Text('恢复自动选择'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
    );
  }

  Widget _javaRow(
    BuildContext context,
    McColors c,
    JavaInfo j,
    int requiredMajor,
    String currentPath,
  ) {
    final isCurrent = j.path == currentPath;
    final ok = j.major >= requiredMajor;
    final archOk = j.arch != 'x86';
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
      decoration: BoxDecoration(
        color: isCurrent ? c.gold.withValues(alpha: 0.08) : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.coffee_outlined,
            size: 20,
            color: isCurrent ? c.gold : (ok ? c.grass : c.muted),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Java ${j.version}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
                          color: c.text,
                        ),
                      ),
                    ),
                    if (isCurrent) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.star_rounded, size: 13, color: c.gold),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 5,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _tag(c, '主版本 ${j.major}', ok ? c.grass : c.gold),
                    if (j.arch.isNotEmpty)
                      _tag(c, j.arch, archOk ? c.diamond : c.muted),
                    if (j.vendor.isNotEmpty) _tag(c, j.vendor, c.muted),
                    _tag(c, j.source, c.text2),
                    if (!ok)
                      _tag(c, '低于所需 Java $requiredMajor', c.red),
                    if (!archOk) _tag(c, '32 位', c.red),
                  ],
                ),
                const SizedBox(height: 4),
                Tooltip(
                  message: j.path,
                  child: Text(
                    j.path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: c.muted),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isCurrent && ok && archOk)
                TextButton(
                  onPressed: () {
                    onPick(j.path);
                    Navigator.of(context).pop();
                  },
                  child: const Text('选用'),
                )
              else if (isCurrent)
                Text('当前', style: TextStyle(fontSize: 10.5, color: c.gold)),
              IconButton(
                tooltip: '打开安装目录',
                icon: Icon(Icons.folder_open_outlined, size: 16, color: c.text2),
                onPressed: () => onOpenFolder(j.home),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tag(McColors c, String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(text, style: TextStyle(fontSize: 9.5, color: color)),
    );
  }
}
