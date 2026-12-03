/// 发版前跑一次：实测内置节点池的当前可达性。
///
/// 运行：
///   flutter pub get && dart run tool/probe_easytier_nodes.dart
///
/// 结果用于更新 `lib/core/easytier_nodes.dart` 里 kEasyTierNodePool 各节点的
/// note（实测延迟/失效记录）与 tier（长期不通的降到 community 或移除）。
/// 运行时工坊还会按用户当前网络再探测一次，所以池里保留候选是安全的。
library;

import 'dart:io';

import 'package:mc_localizer_flutter/core/easytier_nodes.dart';

Future<void> main() async {
  stdout.writeln('EasyTier 内置节点池探测');
  stdout.writeln('=' * 60);
  for (final node in kEasyTierNodePool) {
    final ms = await probeEasyTierNode(node.address);
    final result = ms == null ? 'FAIL' : '${ms}ms';
    stdout.writeln(
      '$result\t${node.address}\t[${node.tier.name}]\t${node.note}',
    );
  }
  stdout.writeln('=' * 60);
  stdout.writeln('提示：DNS 不通时优先检查本地解析，再决定是否调整 tier。');
}
