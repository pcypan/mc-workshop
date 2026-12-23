/// 首次启动引导：三步速览，告诉新用户「这软件能干什么、从哪开始」。
///
/// 只在 AppConfig.hasSeenWelcome == false 时弹出一次；关闭（任意方式）即
/// 落盘标记。内容复用现有的「关于」口径，不引入新概念。
library;

import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'ui/theme.dart';

/// 引导页的「入口」动作，交给调用方跳 tab。
enum WelcomeAction { none, gameCenter, download, workshop, settings }

/// 显示首次启动引导；返回后调用方负责按 [WelcomeAction] 跳页。
/// [cfg] 传空时仅展示不落盘（测试/预览用）。
Future<WelcomeAction> showWelcomeIfNeeded(
  BuildContext context,
  AppConfig? cfg,
) async {
  final action = await showDialog<WelcomeAction>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const _WelcomeDialog(),
  );
  if (cfg != null) {
    cfg.hasSeenWelcome = true;
    cfg.saveConfig();
  }
  return action ?? WelcomeAction.none;
}

class _WelcomeDialog extends StatefulWidget {
  const _WelcomeDialog();

  @override
  State<_WelcomeDialog> createState() => _WelcomeDialogState();
}

class _WelcomeDialogState extends State<_WelcomeDialog> {
  int _step = 0;
  static const _steps = <_Step>[
    _Step(
      icon: Icons.videogame_asset_outlined,
      title: '欢迎来到 MC 汉化启动器',
      body: '一个窗口，从装游戏到汉化好直接开玩。\n'
          '启动 · 下载 · 整合包 · 汉化，一站式搞定。',
    ),
    _Step(
      icon: Icons.folder_open_outlined,
      title: '第一步：指定游戏目录',
      body: '到「游戏中心」选择你的 .minecraft 目录，\n'
          '软件会自动识别已装版本、Java 与模组。',
      action: WelcomeAction.gameCenter,
      actionLabel: '去设置游戏目录',
    ),
    _Step(
      icon: Icons.translate_outlined,
      title: '第二步：开始汉化',
      body: '「汉化工坊」整包翻译 mods，「单文件」翻译单个 jar。\n'
          '自带 MC 官方译名词库与占位符保护，开箱即用。',
      action: WelcomeAction.workshop,
      actionLabel: '去汉化工坊',
    ),
    _Step(
      icon: Icons.download_outlined,
      title: '还能做什么',
      body: '资源下载、整合包一键安装、存档备份、Mod 体检…\n'
          '更多功能在左侧栏，随时按 Ctrl+K 直达下载页。',
      action: WelcomeAction.download,
      actionLabel: '去看看下载中心',
    ),
  ];

  void _finish(WelcomeAction action) => Navigator.of(context).pop(action);

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final step = _steps[_step];
    final last = _step == _steps.length - 1;
    return AlertDialog(
      backgroundColor: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.line),
      ),
      contentPadding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: c.grassSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(step.icon, size: 22, color: c.grass),
                ),
                const Spacer(),
                Text(
                  '${_step + 1} / ${_steps.length}',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              step.title,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              step.body,
              style: TextStyle(fontSize: 13, color: c.text2, height: 1.55),
            ),
            const SizedBox(height: 18),
            // 步骤指示点
            Row(
              children: [
                for (var i = 0; i < _steps.length; i++)
                  Container(
                    width: i == _step ? 16 : 5,
                    height: 5,
                    margin: const EdgeInsets.only(right: 5),
                    decoration: BoxDecoration(
                      color: i == _step ? c.grass : c.line,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      actions: [
        TextButton(
          onPressed: () => _finish(WelcomeAction.none),
          child: const Text('跳过'),
        ),
        if (step.action != WelcomeAction.none)
          TextButton(
            onPressed: () => _finish(step.action),
            child: Text(step.actionLabel ?? '前往'),
          ),
        if (_step > 0)
          TextButton(
            onPressed: () => setState(() => _step--),
            child: const Text('上一步'),
          ),
        FilledButton(
          onPressed: () {
            if (last) {
              _finish(WelcomeAction.none);
            } else {
              setState(() => _step++);
            }
          },
          child: Text(last ? '开始使用' : '下一步'),
        ),
      ],
    );
  }
}

class _Step {
  const _Step({
    required this.icon,
    required this.title,
    required this.body,
    this.action = WelcomeAction.none,
    this.actionLabel,
  });

  final IconData icon;
  final String title;
  final String body;
  final WelcomeAction action;
  final String? actionLabel;
}
