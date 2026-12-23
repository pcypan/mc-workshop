/// split file
library;

import 'package:material_ui/material_ui.dart';

import 'launcher/game_process.dart';
import 'ui/launcher_common.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

class LaunchLogPanel extends StatefulWidget {
  final McColors c;
  final GamePhase phase;
  final List<String> lines;
  final bool running;
  final VoidCallback onStop;
  final VoidCallback onOpenLog;
  final VoidCallback onClear;

  const LaunchLogPanel({
    super.key,
    required this.c,
    required this.phase,
    required this.lines,
    required this.running,
    required this.onStop,
    required this.onOpenLog,
    required this.onClear,
  });

  @override
  State<LaunchLogPanel> createState() => _LaunchLogPanelState();
}

class _LaunchLogPanelState extends State<LaunchLogPanel> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant LaunchLogPanel old) {
    super.didUpdateWidget(old);
    if (widget.lines.length != old.lines.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McToolbar(
          children: [
            McPill(
              widget.phase.label,
              tone: switch (widget.phase) {
                GamePhase.running => McTone.ok,
                GamePhase.starting || GamePhase.preparing => McTone.run,
                GamePhase.idle => McTone.neutral,
                GamePhase.exited => McTone.warn,
              },
            ),
            Text(
              '${widget.lines.length} 行',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
            // McToolbar 内部 Wrap 已有 8px 间距，这里只留一个分组间隔。
            const SizedBox(width: 12),
            if (widget.running)
              smallBtn(
                context,
                label: '结束游戏',
                icon: Icons.stop_circle_outlined,
                danger: true,
                onTap: widget.onStop,
              ),
            smallBtn(
              context,
              label: '打开 latest.log',
              icon: Icons.description_outlined,
              onTap: widget.onOpenLog,
            ),
            smallBtn(context, label: '清空', onTap: widget.onClear),
          ],
        ),
        Expanded(
          child: widget.lines.isEmpty
              ? McEmpty('还没有启动记录\n点上方「启动游戏」，这里会实时显示游戏输出', icon: Icons.terminal)
              : SelectionArea(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                    itemCount: widget.lines.length,
                    itemBuilder: (ctx, i) {
                      final line = widget.lines[i];
                      final warn =
                          line.contains('ERROR') ||
                          line.contains('Exception') ||
                          line.startsWith('[启动器] 游戏异常');
                      return Text(
                        line,
                        style: McColors.mono.copyWith(
                          fontSize: 11.5,
                          height: 1.5,
                          color: warn ? c.red : c.text2,
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}
