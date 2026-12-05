/// split file
library;

import 'package:flutter/material.dart';

import 'launcher/crash_analyzer.dart';
import 'launcher/prereq_components.dart';
import 'ui/launcher_common.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

class CrashPanel extends StatelessWidget {
  final McColors c;
  final CrashDiagnosis? diag;
  final VoidCallback onOpenReport;
  final VoidCallback onRerun;
  final VoidCallback onCopyDiagnostic;

  /// 用系统浏览器打开前置组件下载页。
  final void Function(String url) onOpenUrl;

  /// 带关键词跳到资源下载页（缺失的前置 mod 用）。
  final void Function(String query)? onSearchMod;

  /// 点击「可操作建议」按钮（调内存 / 切 Java / 定位 Mod / 补全文件）。
  final void Function(CrashAction action)? onAction;

  /// 从本地日志文件或 zip 导入崩溃分析。
  final VoidCallback? onImportLog;

  const CrashPanel({
    super.key,
    required this.c,
    required this.diag,
    required this.onOpenReport,
    required this.onRerun,
    required this.onCopyDiagnostic,
    required this.onOpenUrl,
    this.onSearchMod,
    this.onAction,
    this.onImportLog,
  });

  @override
  Widget build(BuildContext context) {
    final d = diag;
    if (d == null) {
      return McEmpty(
        '还没有崩溃记录\n启动一次游戏后，这里会自动分析崩溃报告并给出可能原因',
        icon: Icons.healing_outlined,
      );
    }
    if (!d.crashed) {
      return McEmpty(
        d.headline,
        icon: Icons.check_circle_outline,
        child: smallBtn(
          context,
          label: '再启动一次',
          icon: Icons.play_arrow,
          primary: true,
          onTap: onRerun,
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        McNote(d.headline, icon: Icons.warning_amber_outlined),
        const SizedBox(height: 10),
        if (d.prereq != null) _prereqCard(context, d.prereq!, c),
        if (d.prereq != null) const SizedBox(height: 10),
        if (d.missingModIds.isNotEmpty) ...[
          _missingModsCard(context, d.missingModIds, c),
          const SizedBox(height: 10),
        ],
        for (final cause in d.causes) ...[
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cause.title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  cause.detail,
                  style: McColors.mono.copyWith(
                    fontSize: 11,
                    color: c.muted,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  cause.suggestion,
                  style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.7),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (d.actions.isNotEmpty) ...[
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const McSectionLabel('处理建议'),
                const SizedBox(height: 4),
                Text(
                  '部分按钮只跳转到对应设置页并给出提示，需你手动调整；'
                  '「定位可疑 Mod」「补全游戏文件」会直接执行。',
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final a in d.actions)
                      smallBtn(
                        context,
                        label: a.label,
                        icon: switch (a.kind) {
                          CrashActionKind.raiseMemory => Icons.memory_outlined,
                          CrashActionKind.switchJava => Icons.code_outlined,
                          CrashActionKind.locateMod => Icons.extension_outlined,
                          CrashActionKind.repairFiles => Icons.download_outlined,
                        },
                        primary: true,
                        onTap: onAction == null ? null : () => onAction!(a),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (d.keyLines.isNotEmpty)
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const McSectionLabel('关键日志行'),
                const SizedBox(height: 8),
                for (final l in d.keyLines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      l,
                      style: McColors.mono.copyWith(
                        fontSize: 11,
                        color: c.text2,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            smallBtn(
              context,
              label: '复制诊断信息',
              icon: Icons.copy_all_outlined,
              onTap: onCopyDiagnostic,
            ),
            smallBtn(
              context,
              label: '打开崩溃报告',
              icon: Icons.description_outlined,
              onTap: onOpenReport,
            ),
            smallBtn(
              context,
              label: '导入日志 / zip',
              icon: Icons.file_upload_outlined,
              onTap: onImportLog,
            ),
            smallBtn(
              context,
              label: '再启动一次',
              icon: Icons.refresh,
              primary: true,
              onTap: onRerun,
            ),
          ],
        ),
        if (d.excerpt.isNotEmpty) ...[
          const SizedBox(height: 10),
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const McSectionLabel('崩溃报告摘录'),
                const SizedBox(height: 8),
                SelectionArea(
                  child: Text(
                    d.excerpt,
                    style: McColors.mono.copyWith(
                      fontSize: 10.5,
                      color: c.muted,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 缺失运行环境时的醒目引导卡片：说清缺哪个文件、属于哪个组件、为什么缺，
  /// 每个文件都能点，点了直接进官方下载页。
  Widget _prereqCard(BuildContext context, PrereqHint hint, McColors c) {
    final comp = hint.component;
    final files = hint.missingFiles;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: c.gold.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.gold.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_off_outlined, size: 17, color: c.gold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '缺失的运行环境：${comp.name}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            comp.reason,
            style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.6),
          ),
          const SizedBox(height: 4),
          Text(
            '识别依据：${hint.evidence}',
            style: McColors.mono.copyWith(fontSize: 10.5, color: c.muted),
          ),
          if (files.isNotEmpty) ...[
            const SizedBox(height: 10),
            const McSectionLabel('需要下载的文件（点击前往官方下载页）'),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final file in files)
                  smallBtn(
                    context,
                    label: file,
                    icon: Icons.download_outlined,
                    onTap: () => onOpenUrl(comp.url),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              smallBtn(
                context,
                label: '前往官方下载页',
                icon: Icons.open_in_new,
                primary: true,
                onTap: () => onOpenUrl(comp.url),
              ),
              smallBtn(
                context,
                label: '装好后重试',
                icon: Icons.refresh,
                onTap: onRerun,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 缺失前置模组卡片：日志里点名要求的 modId 列成按钮，带关键词跳资源下载页。
  Widget _missingModsCard(BuildContext context, List<String> ids, McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: c.gold.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.gold.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_off_outlined, size: 17, color: c.gold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '缺失的前置模组（点击去资源下载页搜索安装）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final id in ids)
                smallBtn(
                  context,
                  label: '去下载：$id',
                  icon: Icons.download_outlined,
                  onTap: () => onSearchMod?.call(id),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
