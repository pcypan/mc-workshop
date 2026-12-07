// 只读探针：检查若干「候选安装根」会不会被防护拦下，并说明原因。
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

void main(List<String> roots) {
  for (final r in roots) {
    final p = installRootProblem(r);
    print('${p == null ? '✅ 可装' : '⛔ 拦下'}  $r');
    if (p != null) print('      $p');
  }
}
