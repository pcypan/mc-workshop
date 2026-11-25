/// 汉化工坊「高级：质量与加速」选项区：从 workshop_tab.dart 提取的纯展示组件。
///
/// 开关/输入的状态写操作通过回调与父级传入的 controller 完成，此处只渲染。
library;

import 'package:flutter/material.dart';

import 'theme.dart' show McColors;

class WorkshopAdvancedOptions extends StatelessWidget {
  const WorkshopAdvancedOptions({
    super.key,
    required this.c,
    required this.running,
    required this.useTm,
    required this.useContextPrompt,
    required this.useDualVerify,
    required this.obscureKey,
    required this.verifyModelCtl,
    required this.verifyBaseCtl,
    required this.verifyKeyCtl,
    required this.extraKeysCtl,
    required this.onUseTmChanged,
    required this.onUseContextPromptChanged,
    required this.onUseDualVerifyChanged,
  });

  final McColors c;
  final bool running;
  final bool useTm;
  final bool useContextPrompt;
  final bool useDualVerify;
  final bool obscureKey;
  final TextEditingController verifyModelCtl;
  final TextEditingController verifyBaseCtl;
  final TextEditingController verifyKeyCtl;
  final TextEditingController extraKeysCtl;
  final void Function(bool value) onUseTmChanged;
  final void Function(bool value) onUseContextPromptChanged;
  final void Function(bool value) onUseDualVerifyChanged;

  @override
  Widget build(BuildContext context) {
    // ExpansionTile 内部是 ListTile，其点击水波纹画在最近的 Material 上。
    // 本组件嵌在 McPanel（带背景色的 DecoratedBox）里，若不自带 Material，
    // 水波纹会被卡片背景盖住并触发 Flutter 断言。用透明 Material 承接即可。
    return Material(
      color: Colors.transparent,
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 4),
        title: Row(
          children: [
            Icon(Icons.tune_outlined, size: 16, color: c.muted),
            const SizedBox(width: 6),
            const Text('高级：质量与加速', style: TextStyle(fontSize: 12.5)),
          ],
        ),
        subtitle: Text(
          'TM 记忆${useTm ? '开' : '关'} · 上下文${useContextPrompt ? '开' : '关'}'
          ' · 双模型${useDualVerify ? '开' : '关'}',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        children: [
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              '翻译记忆库（跨会话复用历史译文）',
              style: TextStyle(fontSize: 12.5),
            ),
            value: useTm,
            onChanged: running ? null : onUseTmChanged,
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              '上下文提示词（术语表 + 同批词条注入）',
              style: TextStyle(fontSize: 12.5),
            ),
            value: useContextPrompt,
            onChanged: running ? null : onUseContextPromptChanged,
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text(
              '双模型交叉验证（成本翻倍，更准）',
              style: TextStyle(fontSize: 12.5),
            ),
            value: useDualVerify,
            onChanged: running ? null : onUseDualVerifyChanged,
          ),
          if (useDualVerify) ...[
            const SizedBox(height: 4),
            TextField(
              controller: verifyModelCtl,
              enabled: !running,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '复核模型（如 gpt-4o）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: verifyBaseCtl,
              enabled: !running,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '复核接口地址（留空用主接口）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: verifyKeyCtl,
              enabled: !running,
              obscureText: obscureKey,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '复核 API Key（留空用主 Key）',
                border: OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 6),
          TextField(
            controller: extraKeysCtl,
            enabled: !running,
            maxLines: 2,
            decoration: const InputDecoration(
              isDense: true,
              labelText: '额外 API Key（逗号/换行分隔，轮询绕限流）',
              border: OutlineInputBorder(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '密钥只存在本机 config.json，不会上传。多 Key 会轮流发请求；'
              '双模型复核会额外消耗一次额度。',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }
}
