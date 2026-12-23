import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/localizer.dart';
import '../ui/theme.dart';

/// 弹出「未翻译键报告」对话框：列出汉化后仍是英文/为空的键，
/// 支持鼠标选中复制任意词条 / 复制清单 / 导出 TXT。
Future<void> showUntranslatedReportDialog(
  BuildContext context, {
  required String title,
  required List<UntranslatedEntry> entries,
  required String jarName,
}) async {
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.translate, size: 22),
          SizedBox(width: 8),
          Expanded(child: Text('未翻译键报告')),
        ],
      ),
      content: SizedBox(
        width: 560,
        height: 480,
        // SelectionArea 让子树里的 Text 都能被鼠标拖选、跨行选择，
        // 并支持右键菜单 / Ctrl+C 复制（配合全局中文本地化菜单为中文）。
        child: SelectionArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '「$title」共 ${entries.length} 个键仍是英文/为空。',
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 4),
              Text(
                '可用鼠标选中词条复制（Ctrl+C），也可对照清单补充术语表后重新汉化。',
                style: TextStyle(fontSize: 12, color: McColors.of(context).muted),
              ),
              const SizedBox(height: 12),
              if (entries.isEmpty)
                const Expanded(child: Center(child: Text('全部键已翻译 ✓')))
              else
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.grey.shade400),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: ListView.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, i) {
                        final e = entries[i];
                        // 不再用 ListTile 的 maxLines:1 / ellipsis 截断，
                        // 键名与「当前译文 / 原文」完整显示，选中复制不会漏内容。
                        return Container(
                          decoration: BoxDecoration(
                            border: Border(
                              bottom: BorderSide(
                                color: Theme.of(context).dividerColor,
                                width: 0.5,
                              ),
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                e.key,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontFamily: 'monospace',
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '当前：${e.isEmpty ? '(空)' : e.translation}'
                                '    原文：${e.source}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: McColors.of(context).text2,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (entries.isNotEmpty) ...[
          TextButton.icon(
            onPressed: () {
              final text = _toText(entries, jarName);
              Clipboard.setData(ClipboardData(text: text));
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('已复制清单到剪贴板')));
            },
            icon: const Icon(Icons.copy_all, size: 18),
            label: const Text('复制清单'),
          ),
          TextButton.icon(
            onPressed: () async {
              final path = await FilePicker.platform.saveFile(
                dialogTitle: '导出未翻译键清单',
                fileName: 'untranslated_${jarName.replaceAll('.jar', '')}.txt',
                type: FileType.custom,
                allowedExtensions: ['txt'],
              );
              if (path == null) return;
              try {
                File(path).writeAsStringSync(_toText(entries, jarName));
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text('已导出：$path')));
                }
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text('导出失败：$e')));
                }
              }
            },
            icon: const Icon(Icons.save_alt, size: 18),
            label: const Text('导出'),
          ),
        ],
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

String _toText(List<UntranslatedEntry> entries, String jarName) {
  final buf = StringBuffer()
    ..writeln('# 未翻译键报告 - $jarName - ${DateTime.now().toIso8601String()}')
    ..writeln('# 格式: 键 = 当前译文   (原文: 英文原文)');
  for (final e in entries) {
    buf.writeln(
      '${e.key} = ${e.isEmpty ? '(空)' : e.translation}  (原文: ${e.source})',
    );
  }
  return buf.toString();
}
