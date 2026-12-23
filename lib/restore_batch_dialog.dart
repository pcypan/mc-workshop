/// 批量还原备份确认对话框。
library;

import 'package:material_ui/material_ui.dart';

import 'ui/theme.dart';

/// 批量还原前让用户确认影响范围。
/// 返回 true=确认还原，false/null=取消。
Future<bool?> showRestoreBatchDialog(
  BuildContext context, {
  required int restorableCount,
  required int noBackupCount,
}) {
  final total = restorableCount + noBackupCount;
  final c = McColors.of(context);
  return showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('批量还原备份'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('共 $total 个文件，其中 $restorableCount 个可还原，'
                '$noBackupCount 个没有备份。'),
            const SizedBox(height: 8),
            Text('还原会把 .disabled 备份直接移回原文件名，备份本身不再保留；'
                '没有备份的项目会跳过。',
                style: TextStyle(fontSize: 11.5, color: c.text2)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('确认还原'),
        ),
      ],
    ),
  );
}
