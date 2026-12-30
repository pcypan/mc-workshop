/// 汉化 · 高级内容总览（效果图 22）。
///
/// 仅重排入口与说明，不复制任何业务逻辑：点卡片仍进入原有高级工具页。
library;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

class LocalizeAdvancedHubPage extends StatelessWidget {
  const LocalizeAdvancedHubPage({
    super.key,
    required this.onOpenTab,
    this.onOpenCurrent,
  });

  final ValueChanged<int> onOpenTab;
  final VoidCallback? onOpenCurrent;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final cards = <_AdvancedCard>[
      const _AdvancedCard(
        'FTB Quests 任务',
        '任务标题、副标题与描述',
        Icons.widgets_outlined,
        18,
      ),
      const _AdvancedCard(
        'Patchouli 手册',
        '手册名称、说明与页面文字',
        Icons.menu_book_outlined,
        19,
      ),
      const _AdvancedCard(
        '光影语言文件',
        '只处理 shaders/lang，不触碰 GLSL',
        Icons.wb_sunny_outlined,
        20,
      ),
      const _AdvancedCard(
        '服务器插件',
        'plugin.yml、config 与消息 YAML',
        Icons.bolt_rounded,
        26,
      ),
      const _AdvancedCard(
        'BetterQuesting / HQM',
        'JSON 任务树中的显示文本',
        Icons.fact_check_outlined,
        27,
      ),
      const _AdvancedCard(
        'KubeJS / CraftTweaker',
        '只处理显示文本字面量',
        Icons.code_rounded,
        28,
      ),
      const _AdvancedCard(
        '硬编码与元数据',
        'JSON、mods.toml、SNBT 与类常量报告',
        Icons.manage_search_rounded,
        6,
      ),
    ];

    final left = Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '自动识别的内容类型',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '数量来自最近一次扫描；进入具体内容类型后可单独扫描。',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 14),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: cards.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              mainAxisExtent: 78,
            ),
            itemBuilder: (_, i) => _card(c, cards[i]),
          ),
          const SizedBox(height: 16),
          Text(
            '普通任务会自动识别并处理这些内容；需要逐项检查、勾选或单独重跑时再进入。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
          ),
        ],
      ),
    );

    Widget principle(String title, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ),
          Text(value, style: TextStyle(fontSize: 10.5, color: c.muted)),
        ],
      ),
    );

    Widget bullet(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.grassSoft,
              shape: BoxShape.circle,
            ),
            child: Text(
              text[0],
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: c.grassDeep,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text.substring(1),
              style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );

    final right = Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '高级处理原则',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '进入任一类型后，仍保留原有扫描、预览、写回和还原能力。',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 8),
          Divider(height: 1, color: c.line2),
          principle('预览与逐条修改', 'FTB · Patchouli · 硬编码'),
          Divider(height: 1, color: c.line2),
          principle('先备份再写回', '.bak / .disabled'),
          Divider(height: 1, color: c.line2),
          principle('一键还原', '按工具保留备份'),
          Divider(height: 1, color: c.line2),
          principle('签名 JAR', '跳过写回并说明原因'),
          const SizedBox(height: 14),
          Text(
            '默认行为',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 10),
          bullet('1整合包与批量任务会自动扫描并合并计数。'),
          bullet('2已包含官方中文的内容会跳过，不重复机翻。'),
          bullet('3硬编码中的 Java 常量池只报告，不自动改写。'),
          bullet('4只有需要专家控制时才打开单独工具。'),
          if (onOpenCurrent != null) ...[
            const SizedBox(height: 6),
            FilledButton.tonalIcon(
              key: const Key('localize_advanced_rescan'),
              onPressed: onOpenCurrent,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('重新扫描高级内容'),
            ),
          ],
        ],
      ),
    );

    return ColoredBox(
      color: Colors.transparent,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 22),
        child: LayoutBuilder(
          builder: (_, constraints) {
            if (constraints.maxWidth < 900) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [left, const SizedBox(height: 12), right],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: left),
                const SizedBox(width: 14),
                Expanded(flex: 2, child: right),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _card(McColors c, _AdvancedCard data) {
    return Material(
      color: c.card2,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: Key('localize_advanced_${data.tab}'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => onOpenTab(data.tab),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: c.grassSoft.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(data.icon, size: 18, color: c.grassDeep),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      data.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      data.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '单独处理',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: c.grassDeep,
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 15, color: c.grassDeep),
            ],
          ),
        ),
      ),
    );
  }
}

class _AdvancedCard {
  const _AdvancedCard(this.title, this.subtitle, this.icon, this.tab);
  final String title;
  final String subtitle;
  final IconData icon;
  final int tab;
}
