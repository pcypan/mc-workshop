// 验证眼型配额稀释的实际分布。
//
// 用法：flutter test tools/eye_budget_probe.dart
//
// 为什么要单独探一次：稀释逻辑是纯函数，但它的分布对不对，只能靠跑。
// 输入刻意取「模型全部给 lidded」这个最坏情况（实测 96.7%），看输出能不能
// 落到 40/28/14/10/8 附近。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';

void main() {
  test('眼型配额稀释分布', () {
    final names = <String>[
      'shopkeeper', 'student', 'clerk', 'villager', 'librarian', 'barista',
      'tailor', 'postman', 'cook', 'nurse', 'athlete', 'skater', 'cyclist',
      'streetwear', 'bartender', 'actor', 'drummer', 'guard', 'veteran',
      'hacker', 'mechanic', 'sniper', 'elder', 'robot', 'mech', 'doll',
      'mascot', 'statue', 'painter', 'baker', 'florist', 'grocer', 'butcher',
      'driver', 'pilot', 'sailor', 'miner', 'farmer', 'hunter', 'angler',
      'musician', 'dancer', 'teacher', 'doctor', 'lawyer', 'engineer',
      'designer', 'writer', 'editor', 'curator', 'guide', 'porter', 'waiter',
      'cashier', 'vendor', 'courier', 'janitor', 'plumber', 'electrician',
      'carpenter', 'welder', 'mason', 'roofer', 'locksmith', 'jeweler',
      'potter', 'weaver', 'dyer', 'tanner', 'brewer', 'vintner', 'chef',
      'barista2', 'barista3', 'barista4', 'barista5', 'barista6', 'barista7',
      'barista8', 'barista9', 'barista10', 'barista11', 'barista12',
      'barista13', 'barista14', 'barista15', 'barista16', 'barista17',
      'barista18', 'barista19', 'barista20', 'barista21', 'barista22',
      'barista23', 'barista24', 'barista25', 'barista26', 'barista27',
      'barista28', 'barista29', 'barista30',
    ];
    final counts = <String, int>{};
    for (final n in names) {
      final v = dilateEyeBudget('lidded', n);
      counts[v] = (counts[v] ?? 0) + 1;
    }
    final total = names.length;
    for (final e in counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value))) {
      // ignore: avoid_print
      print('  ${e.key.padRight(9)} ${e.value.toString().padLeft(3)}  '
          '${(100.0 * e.value / total).toStringAsFixed(1)}%');
    }
    // 面罩/无脸/机械眼必须原样放行，不能被稀释逻辑碰到。
    expect(dilateEyeBudget('visor', 'knight'), 'visor');
    expect(dilateEyeBudget('none', 'golem'), 'none');
    expect(dilateEyeBudget('oval', 'cyborg'), 'oval');
    // 确定性：同名同结果。
    expect(dilateEyeBudget('lidded', 'shopkeeper'),
        dilateEyeBudget('lidded', 'shopkeeper'));
    // lidded 不能继续一枝独大。
    final lidded = counts['lidded'] ?? 0;
    expect(lidded / total, lessThan(0.60));
  });
}
