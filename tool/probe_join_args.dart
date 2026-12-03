import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
void main() {
  final p = buildLaunchPlan(LaunchSettings(
    minecraftDir: r'D:/MC 模组工坊\.minecraft',
    versionId: '26.3', username: 'Steve', javaPath: 'java', javaMajor: 25,
    joinAddress: '127.0.0.1:52642',
  ), checkFiles: false);
  print('FULL: ${p.gameArgs.join(" | ")}');
}
