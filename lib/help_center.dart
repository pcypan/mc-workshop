/// 应用内帮助中心（效果图 34）：分类 + 搜索 + 条目展开，读 core/help_entries.dart 单一数据源。
/// 设置页「使用教程」与 F1 入口共用这里的条目内容，避免文案漂移。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'core/about_info.dart' show ChangeEntry, kChangelog;
import 'core/app_config.dart' show kAppVersionShort;
import 'core/help_entries.dart';
import 'ui/theme.dart';
import 'welcome_dialog.dart' show WelcomeAction, showWelcomeIfNeeded;

class HelpCenter extends StatefulWidget {
  const HelpCenter({
    super.key,
    this.initialCategory,
    this.onNavigate,
    this.recentLogProvider,
  });

  /// 传入时打开即定位到该分类（例如从设置页「使用教程」跳来）。
  final HelpCategory? initialCategory;

  /// 条目里提到具体页面时，可跳转到对应页签。
  final void Function(int tab)? onNavigate;

  /// 复制诊断信息时附带最近日志（由宿主提供，最新在前）。
  final String Function()? recentLogProvider;

  @override
  State<HelpCenter> createState() => _HelpCenterState();
}

class _HelpCenterState extends State<HelpCenter> {
  final TextEditingController _search = TextEditingController();
  late HelpCategory _category;

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory ?? HelpCategory.gettingStarted;
    _search.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  IconData _categoryIcon(HelpCategory cat) => switch (cat) {
        HelpCategory.gettingStarted => Icons.rocket_launch_outlined,
        HelpCategory.translation => Icons.translate_rounded,
        HelpCategory.gameCenter => Icons.sports_esports_outlined,
        HelpCategory.resources => Icons.download_outlined,
        HelpCategory.faq => Icons.help_outline_rounded,
      };

  Future<void> _openGuide() async {
    final action = await showWelcomeIfNeeded(context, null);
    if (!mounted) return;
    final tab = switch (action) {
      WelcomeAction.gameCenter => 9,
      WelcomeAction.download => 3,
      WelcomeAction.workshop => 10,
      WelcomeAction.settings => 7,
      WelcomeAction.none => null,
    };
    if (tab != null) widget.onNavigate?.call(tab);
  }

  Future<void> _showChangelog() async {
    await showDialog<void>(
      context: context,
      builder: (d) {
        final c = McColors.of(d);
        return AlertDialog(
          title: const Text('更新日志'),
          content: SizedBox(
            width: 520,
            height: 380,
            child: kChangelog.isEmpty
                ? Center(
                    child: Text(
                      '暂无更新记录',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  )
                : ListView.separated(
                    itemCount: kChangelog.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 18, color: c.line2),
                    itemBuilder: (_, i) {
                      final ChangeEntry e = kChangelog[i];
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text(
                                'v${e.version}',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: c.text,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                e.date,
                                style:
                                    TextStyle(fontSize: 11.5, color: c.muted),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            e.notes,
                            style: TextStyle(
                              fontSize: 12,
                              color: c.text2,
                              height: 1.6,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(d).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _copyDiagnostic() async {
    final log = widget.recentLogProvider?.call() ?? '';
    final tail = log.length > 4000 ? log.substring(0, 4000) : log;
    final text = StringBuffer()
      ..writeln('MC 模组工坊 $kAppVersionShort')
      ..writeln('系统：${Platform.operatingSystem} ${Platform.operatingSystemVersion}')
      ..writeln('时间：${DateTime.now().toIso8601String()}');
    if (tail.trim().isNotEmpty) {
      text
        ..writeln('最近日志：')
        ..writeln(tail);
    }
    await Clipboard.setData(ClipboardData(text: text.toString()));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('已复制诊断信息，可直接粘贴到反馈里'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final query = _search.text.trim();
    final searching = query.isNotEmpty;
    final entries = searching
        ? searchHelpEntries(query)
        : searchHelpEntries('', category: _category);
    final heading = searching
        ? '搜索结果'
        : (kHelpCategoryLabels[_category] ?? _category.name);

    return ColoredBox(
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '帮助中心',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: c.text,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '按问题搜索使用指南；也可以直接跳到对应功能并自动带入上下文。',
                        style: TextStyle(fontSize: 12, color: c.muted),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: c.line2),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.help_outline_rounded,
                        size: 15,
                        color: c.grassDeep,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${kHelpEntries.length} 条指南 · 离线可用',
                        style: TextStyle(fontSize: 12, color: c.text2),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 42,
                    child: TextField(
                      controller: _search,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索关键词，如 API、缺文件、整合包、保存位置、快捷键…',
                        hintStyle: TextStyle(fontSize: 12.5, color: c.muted),
                        prefixIcon:
                            Icon(Icons.search, size: 17, color: c.muted),
                        filled: true,
                        fillColor: c.card,
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: c.line2),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: c.line2),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                InkWell(
                  key: const Key('help_shortcuts'),
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    _search.text = '快捷键';
                    _search.selection = TextSelection.collapsed(
                      offset: _search.text.length,
                    );
                  },
                  child: Container(
                    height: 42,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.line2),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.keyboard_command_key,
                          size: 16,
                          color: c.text2,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '查看快捷键',
                          style: TextStyle(fontSize: 12.5, color: c.text2),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: 196,
                    padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.line2),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final cat in HelpCategory.values)
                          _categoryItem(c, cat),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.line2),
                      ),
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            heading,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: c.text,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Expanded(
                            child: entries.isEmpty
                                ? Center(
                                    child: Text(
                                      '没有匹配「$query」的条目，换个关键词试试',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: c.muted,
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    padding: EdgeInsets.zero,
                                    itemCount: entries.length,
                                    separatorBuilder: (_, _) => Divider(
                                      height: 1,
                                      color: c.line2.withValues(alpha: 0.7),
                                    ),
                                    itemBuilder: (_, i) =>
                                        _entryRow(c, entries[i]),
                                  ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _actionPill(
                                  c,
                                  key: const Key('help_open_guide'),
                                  label: '打开首次使用引导',
                                  primary: true,
                                  onTap: _openGuide,
                                ),
                                _actionPill(
                                  c,
                                  key: const Key('help_changelog'),
                                  label: '查看完整更新日志',
                                  onTap: _showChangelog,
                                ),
                                _actionPill(
                                  c,
                                  key: const Key('help_copy_diag'),
                                  label: '复制诊断信息用于反馈',
                                  onTap: _copyDiagnostic,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _categoryItem(McColors c, HelpCategory cat) {
    final active = cat == _category && _search.text.trim().isEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: InkWell(
        key: Key('help_cat_${cat.name}'),
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          setState(() {
            _category = cat;
            _search.clear();
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            color: active ? c.grassSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Icon(
                _categoryIcon(cat),
                size: 16,
                color: active ? c.grassDeep : c.text2,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  kHelpCategoryLabels[cat] ?? cat.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? c.grassDeep : c.text2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryRow(McColors c, HelpEntry e) {
    final nav = e.navTab;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  e.title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
              ),
              if (nav != null && e.navLabel != null)
                Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: InkWell(
                    key: ValueKey('help_nav_${e.id}'),
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => widget.onNavigate?.call(nav),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            e.navLabel!,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: c.grassDeep,
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 16,
                            color: c.grassDeep,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            e.body,
            style: TextStyle(fontSize: 12, color: c.text2, height: 1.55),
          ),
        ],
      ),
    );
  }

  Widget _actionPill(
    McColors c, {
    Key? key,
    required String label,
    required VoidCallback onTap,
    bool primary = false,
  }) {
    return InkWell(
      key: key,
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: primary ? c.grassSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: primary ? FontWeight.w700 : FontWeight.w500,
            color: primary ? c.grassDeep : c.text2,
          ),
        ),
      ),
    );
  }
}