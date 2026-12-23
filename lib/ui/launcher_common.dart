/// 启动器面板公共 helper（跨文件复用）。
library;

import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../launcher/instance.dart';
import '../launcher/launcher_store.dart';
import 'theme.dart';

/// 路径只显示末尾几段，避免 java.exe 的超长路径把窄窗口撑破。
/// 完整路径放在 Tooltip 里。
String shortPath(String p, {int keep = 3}) {
  final sep = Platform.pathSeparator;
  final parts = p.split(RegExp(r'[\\/]'));
  if (parts.length <= keep) return p;
  return '…$sep${parts.sublist(parts.length - keep).join(sep)}';
}

/// 统一的「标签 + 控件」行。
Widget kvLine(
  McColors c,
  String label,
  Widget child, {
  double labelWidth = 96,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: labelWidth,
          child: Text(label, style: TextStyle(fontSize: 12, color: c.muted)),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

Widget smallBtn(
  BuildContext context, {
  required String label,
  IconData? icon,
  VoidCallback? onTap,
  bool primary = false,
  bool danger = false,
}) {
  final c = McColors.of(context);
  final color = danger ? c.red : (primary ? c.grass : c.text2);
  return InkWell(
    borderRadius: BorderRadius.circular(5),
    onTap: onTap,
    child: Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 11),
      decoration: BoxDecoration(
        color: primary ? c.grassSoft : Colors.transparent,
        border: Border.all(color: primary ? c.grassDeep : c.line),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 6),
          ],
          Text(label, style: TextStyle(fontSize: 11.5, color: color)),
        ],
      ),
    ),
  );
}

/// 文本输入每敲一键就写 launcher.json 会造成明显卡顿；这里做 500ms 合并写盘。
final Map<String, Timer> _settingsSaveTimers = <String, Timer>{};

void saveSettingsSoon(LauncherStore store, String key) {
  _settingsSaveTimers[key]?.cancel();
  _settingsSaveTimers[key] = Timer(const Duration(milliseconds: 500), store.save);
}

const Map<int, String> kIsolationLabels = {
  kIsolationAuto: '默认（同 PCL：仅可装 Mod 的版本隔离）',
  kIsolationOff: '关闭隔离（全部放 .minecraft）',
  kIsolationModded: '仅可装 Mod 的版本',
  kIsolationSnapshot: '仅快照 / 非正式版',
  kIsolationBoth: '可装 Mod + 非正式版',
  kIsolationAll: '隔离所有版本',
};

/// [value] 为 null 时显示「继承全局」，选中后写回实际模式。
Widget isolationField(
  int? value,
  ValueChanged<int?> onChanged, {
  bool inherit = false,
}) {
  return DropdownButtonFormField<int>(
    initialValue: value,
    isExpanded: true,
    decoration: const InputDecoration(
      isDense: true,
      border: OutlineInputBorder(),
    ),
    items: [
      if (inherit)
        const DropdownMenuItem<int>(
          value: null,
          child: Text('继承全局', style: TextStyle(fontSize: 12)),
        ),
      for (final mode in kIsolationModes)
        DropdownMenuItem<int>(
          value: mode,
          child: Text(
            kIsolationLabels[mode] ?? '模式 $mode',
            style: const TextStyle(fontSize: 12),
          ),
        ),
    ],
    onChanged: onChanged,
  );
}

Widget assetIndexField(int value, ValueChanged<int?> onChanged) {
  const labels = <int, String>{
    kAssetIndexNever: '只在缺失时下载',
    kAssetIndexDaily: '后台每天更新一次（推荐）',
    kAssetIndexAlways: '每次启动都检查更新',
  };
  return DropdownButtonFormField<int>(
    initialValue: value,
    isExpanded: true,
    decoration: const InputDecoration(
      isDense: true,
      border: OutlineInputBorder(),
    ),
    items: [
      for (final mode in labels.keys)
        DropdownMenuItem<int>(
          value: mode,
          child: Text(labels[mode]!, style: const TextStyle(fontSize: 12)),
        ),
    ],
    onChanged: onChanged,
  );
}
