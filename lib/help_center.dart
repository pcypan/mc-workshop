/// 应用内帮助中心：分类 + 搜索 + 条目展开，读 core/help_entries.dart 单一数据源。
/// 设置页「使用教程」与 F1 入口共用这里的条目内容，避免文案漂移。
library;

import 'package:material_ui/material_ui.dart';

import 'core/help_entries.dart';
import 'ui/theme.dart';

class HelpCenter extends StatefulWidget {
  const HelpCenter({super.key, this.initialCategory, this.onNavigate});

  /// 传入时打开即定位到该分类（例如从设置页「使用教程」跳来）。
  final HelpCategory? initialCategory;

  /// 条目里提到具体页面时，可跳转到对应页签。
  final void Function(int tab)? onNavigate;

  @override
  State<HelpCenter> createState() => _HelpCenterState();
}

class _HelpCenterState extends State<HelpCenter> {
  final TextEditingController _search = TextEditingController();
  HelpCategory? _category;
  final Set<String> _expanded = <String>{};

  @override
  void initState() {
    super.initState();
    _category = widget.initialCategory;
    _search.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  IconData _icon(String name) => switch (name) {
        'bolt' => Icons.bolt,
        'construction' => Icons.construction_outlined,
        'quiz' => Icons.quiz_outlined,
        'menu_book' => Icons.menu_book_outlined,
        'download' => Icons.download_outlined,
        'health' => Icons.health_and_safety_outlined,
        'keyboard' => Icons.keyboard_outlined,
        'key' => Icons.key_outlined,
        'build' => Icons.build_outlined,
        'gavel' => Icons.gavel_outlined,
        'cloud' => Icons.cloud_download_outlined,
        _ => Icons.help_outline,
      };

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final entries = searchHelpEntries(_search.text, category: _category);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 10),
          child: Row(
            children: [
              Icon(Icons.help_outline, size: 20, color: c.grass),
              const SizedBox(width: 8),
              Text(
                '帮助中心',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                '${entries.length} 条指南',
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索关键词，如 API、缺文件、整合包、快捷键…',
              prefixIcon: const Icon(Icons.search, size: 16),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(7),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 34,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            itemCount: HelpCategory.values.length + 1,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final cat = i == 0 ? null : HelpCategory.values[i - 1];
              final selected = cat == _category;
              return FilterChip(
                label: Text(cat == null
                    ? '全部'
                    : kHelpCategoryLabels[cat] ?? cat.name),
                selected: selected,
                onSelected: (_) => setState(() => _category = cat),
                visualDensity: VisualDensity.compact,
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Text(
                    '没有匹配「${_search.text}」的条目，换个关键词试试',
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                  itemCount: entries.length,
                  itemBuilder: (_, i) => _entryCard(c, entries[i]),
                ),
        ),
      ],
    );
  }

  Widget _entryCard(McColors c, HelpEntry e) {
    final expanded = _expanded.contains(e.id);
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: e.highlight ? c.grassDeep : c.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(() {
              if (expanded) {
                _expanded.remove(e.id);
              } else {
                _expanded.add(e.id);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Icon(_icon(e.icon), size: 17, color: c.grass),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      e.title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                  ),
                  Text(
                    kHelpCategoryLabels[e.category] ?? '',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(39, 0, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.body,
                    style: TextStyle(
                      fontSize: 11.8,
                      height: 1.7,
                      color: c.text2,
                    ),
                  ),
                  if (e.navTab != null &&
                      e.navLabel != null &&
                      widget.onNavigate != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: OutlinedButton.icon(
                        key: ValueKey('help_nav_${e.id}'),
                        onPressed: () => widget.onNavigate!(e.navTab!),
                        icon: const Icon(Icons.arrow_forward, size: 13),
                        label: Text(e.navLabel!,
                            style: const TextStyle(fontSize: 11.5)),
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
