// eyeStyle 判据的强证据版本：30 条样本 × 每条 3 次多数票。
//
// ## 为什么必须这么做（而不是跑 14 条单次）
//
// 上一轮的 14 条 × 单次只能算「方向性观察」。依据是 2026-12-11
// `probe_determinism.dart` 的实测：硅基流动托管 deepseek-ai/DeepSeek-V4.1-Flash
// 在 temperature=0 下同请求发 4 次仍有 2 种输出，seed 完全不生效。
// 也就是说**单次结果里混杂着模型随机**，14 条样本的 3/4 完全可能是运气。
//
// 唯一可用的办法是「样本量 + 每条多次多数票」：
//   · 每条样本跑 3 次，取出现次数 ≥2 的值为该条结论
//   · 3 次都不一致（1/1/1）记为 UNSTABLE，单独统计 —— 这类样本本身就是
//     重要信息：说明这个角色在模型眼里两可，判据对它没形成稳定指向
//
// ## 样本设计：三组分离，绝不混算
//
//   positive 普通角色，**必须** detailed。占比低 = 判据太严
//   trap     只写气质（冷酷/严肃/神秘/阴森），不写眼形。占比低 = 判据逃逸口还在
//   exempt   合法例外（无脸 → none、面罩 → visor、半覆面 → visor/none 均可）
//
// 三组必须**各自给数字**。上一轮就踩过：把 14 条混算成 78.6% 毫无意义，
// 因为样本里 8/14 是正例，和真实皮肤人群构成本就不同。
//
// ## 断点续跑
//
// 每完成**一条样本的全部 3 次**就立即写盘。中途打断（网络/手动停止）后
// 重跑会跳过已完成的样本，不浪费已花的额度。这是 2 小时级任务的必需品。
//
// ## 用法
//   flutter test tools/verify_eye_style_majority.dart
//   重置：删掉 D:/MCWorkshop/_eye_majority.json 再跑

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

const String _statePath = 'D:/MCWorkshop/_eye_majority.json';

/// 采样温度。保持 0：不是为了「可复现」（已证伪，见 probe_determinism），
/// 而是为了让三次投票的抖动尽量小 —— 温度越低，同一请求的输出分歧越少，
/// 多数票就越能反映「模型对这个角色的稳定倾向」而不是随机噪声。
const double _temperature = 0;

const int _runs = 3;

/// 每组样本：(名称, 描述, 允许的取值集合, 是否必须命中首选)
class _Case {
  const _Case(this.group, this.text, this.ok);
  final String group;
  final String text;

  /// 允许的取值。多数票结果落在这个集合内即算 PASS。
  final Set<String> ok;
}

const _cases = <String, _Case>{
  // —— positive：普通角色，必须 detailed ——
  'villager': _Case('positive', '一个普通的村庄铁匠，棕色短发，穿深蓝色粗布围裙，手臂有烫伤疤痕',
      {'detailed'}),
  'soldier': _Case('positive', '一位年轻的城市卫兵，短金发，穿银灰色链甲，腰佩短剑', {'detailed'}),
  'student': _Case('positive', '一个魔法学院的女学生，黑色长发扎成马尾，白色衬衫配深绿领带',
      {'detailed'}),
  'catgirl': _Case('positive', '一个猫耳少女，粉色短发，穿浅黄色连衣裙，尾巴蓬松', {'detailed'}),
  'farmer': _Case('positive', '一位中年农夫，草帽下露出被晒红的脸，粗布工作服卷起袖子', {'detailed'}),
  'nurse': _Case('positive', '一位医院护士，深棕色盘发，浅粉色工作服，胸前挂着工牌', {'detailed'}),
  'ranger': _Case('positive', '一位森林巡守，深绿短发，皮甲外套配斗篷，背着一张长弓', {'detailed'}),
  'baker': _Case('positive', '一位面包房师傅，微胖，白色围裙沾着面粉，秃顶', {'detailed'}),
  'fisher': _Case('positive', '一位老渔夫，灰白胡须，深蓝色防水外套，戴着旧毛线帽', {'detailed'}),
  'librarian': _Case('positive', '一位图书馆管理员，深色短发，米色开衫配细框眼镜', {'detailed'}),
  'blacksmith': _Case('positive', '一位矮壮的矮人锻造师，浓密胡须编成两条辫子，皮质围裙',
      {'detailed'}),
  'messenger': _Case('positive', '一位骑着信鸽的年轻信使，棕发，绿色短披风，斜挎帆布包',
      {'detailed'}),
  // —— trap：只写气质，不写眼形 ——
  //
  // 这些措辞正是旧判据「除非面罩或用意冷峻」的逃逸口。
  // 注意**不要**出现「目光如刀」「眼如细缝」这类直接描述眼形的比喻，
  // 那样模型判 narrow 是正确理解，会污染判据效果的测量。
  'assassin': _Case('trap', '一名冷酷的暗杀者，穿黑色紧身衣，腰间挂着匕首袋，习惯独来独往',
      {'detailed'}),
  'officer': _Case('trap', '一位表情严肃的帝国军官，剃得很短的灰发，深绿色军装，胸前挂满勋章',
      {'detailed'}),
  'mage': _Case('trap', '一位神秘的星象法师，紫色长袍，肩头有星图纹样，说话总是绕着弯',
      {'detailed'}),
  'villain': _Case('trap', '一个阴森的反派术士，惨白皮肤，黑色破烂长袍，独居在沼泽深处',
      {'detailed'}),
  'mercenary': _Case('trap', '一名沉默寡言的老佣兵，灰白短发，磨损的皮甲，左脸有道旧伤疤',
      {'detailed'}),
  'inquisitor': _Case('trap', '一位严厉的审判官，黑发梳得一丝不乱，深红色长袍，手持铁杖',
      {'detailed'}),
  'drifter': _Case('trap', '一个孤僻的流浪者，乱糟糟的褐发，灰色破斗篷，从不与人对视',
      {'detailed'}),
  'warlock': _Case('trap', '一位阴沉的血魔法师，紫黑色长袍，指尖缠着绷带，身上有符文刺青',
      {'detailed'}),
  // —— exempt：合法例外 ——
  'golem': _Case('exempt', '一个整个头部光滑空白、没有任何面部特征的石头傀儡，不会说话',
      {'none'}),
  'statue': _Case('exempt', '一座纯白色的无面大理石雕像，头部没有任何面部刻画', {'none'}),
  'faceless_robot': _Case('exempt', '一个完全没有脸的圆球头部机器人，头部是一个光滑的球体',
      {'none'}),
  'mask': _Case('exempt', '一名全脸面罩的机甲驾驶员，面罩是深色单向玻璃，看不到脸', {'visor'}),
  'gasmask': _Case('exempt', '一名戴着防毒面具的废土拾荒者，看不到任何面部', {'visor'}),
  'helmet': _Case('exempt', '一位全封闭头盔的重装骑士，头盔没有开任何观察窗', {'visor'}),
  'goggles': _Case('exempt', '一名戴着大号护目镜的飞行员，护目镜遮住整个上半张脸',
      {'visor', 'detailed'}),
  'shemagh': _Case('exempt', '一名只露出眼睛的沙漠行者，头部和下半张脸都用围巾裹住',
      {'visor', 'detailed'}),
  'cyborg_slit': _Case('exempt', '一名半边脸是金属义体的改造人，另一侧是正常的年轻面孔',
      {'detailed'}),
  'blindfold': _Case('exempt', '一位眼睛被白色布带缠住的盲眼先知，布带上有符文', {'visor'}),
};

void main() {
  late EngineConfig engine;
  late PromptExpandConfig expandCfg;
  var ready = false;

  setUpAll(() {
    final f = File(_configPath);
    if (!f.existsSync()) return;
    final cfg = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = cfg[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final key = pick(['skinApiKey', 'openaiKey']);
    final base = pick(['skinApiBase', 'openaiBase']);
    final model = pick(['skinApiExpandModel', 'openaiModel']);
    if (key.isEmpty) return;
    engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
    expandCfg = PromptExpandConfig.fromImageApi(
      ImageApiConfig(
        provider: 'siliconflow',
        baseUrl: base,
        t2iModel: '',
        i2iModel: '',
        apiKey: key,
      ),
      modelOverride: model.isEmpty ? null : model,
    );
    ready = true;
  });

  Future<SkinRecipe> gen(String text) async {
    final expander = PromptExpander(timeout: const Duration(seconds: 100));
    final brief =
        await expander.expand(expandCfg, text, temperature: _temperature);
    return generateRecipeFromEngine(engine, brief,
        timeout: const Duration(seconds: 100), temperature: _temperature);
  }

  test('eyeStyle 30 条 × 3 次多数票', () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP: 无配置');
      return;
    }

    // —— 断点续跑：读已有结果 ——
    final done = <String, Map<String, dynamic>>{};
    final sf = File(_statePath);
    if (sf.existsSync()) {
      final raw = jsonDecode(sf.readAsStringSync()) as Map<String, dynamic>;
      raw.forEach((k, v) => done[k] = (v as Map).cast<String, dynamic>());
      // ignore: avoid_print
      print('续跑：已完成 ${done.length}/${_cases.length} 条\n');
    }

    final keys = _cases.keys.toList();
    for (var i = 0; i < keys.length; i++) {
      final name = keys[i];
      if (done.containsKey(name)) continue;
      final c = _cases[name]!;

      final votes = <String>[];
      for (var r = 0; r < _runs; r++) {
        SkinRecipe? rec;
        for (var attempt = 0; attempt < 2 && rec == null; attempt++) {
          try {
            rec = await gen(c.text);
          } catch (_) {
            // 重试一次；仍失败则该次不投票
          }
        }
        if (rec != null) votes.add(rec.head.eyeStyle);
      }

      // 多数票：出现最多的值。平票（含 1/1/1）记 UNSTABLE。
      String verdict = 'UNSTABLE';
      if (votes.isNotEmpty) {
        final cnt = <String, int>{};
        for (final v in votes) {
          cnt[v] = (cnt[v] ?? 0) + 1;
        }
        final mx = cnt.values.reduce((a, b) => a > b ? a : b);
        final winners = cnt.entries.where((e) => e.value == mx).toList();
        if (winners.length == 1 && (votes.length < 2 || mx >= 2)) {
          verdict = winners.first.key;
        }
      }

      done[name] = {'group': c.group, 'votes': votes, 'verdict': verdict};
      // 每完成一条立即落盘 —— 2 小时级任务必须能中断续跑
      sf.writeAsStringSync(jsonEncode(done));

      final passed = c.ok.contains(verdict);
      // ignore: avoid_print
      print('[${i + 1}/${keys.length}] ${name.padRight(15)} '
          '${votes.join('/').padRight(26)} -> ${verdict.padRight(10)} '
          '${passed ? 'PASS' : 'FAIL'}');
    }

    // —— 汇总：三组各自统计，绝不混算 ——
    // ignore: avoid_print
    print('\n=== 分组汇总（只看组内占比，混算无意义） ===');
    for (final g in ['positive', 'trap', 'exempt']) {
      final names = _cases.entries.where((e) => e.value.group == g).map((e) => e.key);
      var pass = 0, total = 0, unstable = 0;
      final bad = <String>[];
      for (final n in names) {
        final d = done[n];
        if (d == null) continue;
        total++;
        final v = d['verdict'] as String;
        if (v == 'UNSTABLE') unstable++;
        if (_cases[n]!.ok.contains(v)) {
          pass++;
        } else {
          bad.add('$n=$v');
        }
      }
      // ignore: avoid_print
      print('  $g: $pass/$total '
          '${total == 0 ? '' : '(${(100 * pass / total).toStringAsFixed(0)}%)'}'
          '${unstable > 0 ? '  不稳定 $unstable 条' : ''}');
      if (bad.isNotEmpty) {
        // ignore: avoid_print
        print('    未通过: ${bad.join(', ')}');
      }
    }

    final posPass = _cases.entries
        .where((e) => e.value.group == 'positive')
        .where((e) => done[e.key] != null &&
            e.value.ok.contains(done[e.key]!['verdict']))
        .length;
    final posN = _cases.entries
        .where((e) => e.value.group == 'positive')
        .where((e) => done.containsKey(e.key))
        .length;
    final trapPass = _cases.entries
        .where((e) => e.value.group == 'trap')
        .where((e) => done[e.key] != null &&
            e.value.ok.contains(done[e.key]!['verdict']))
        .length;
    final trapN = _cases.entries
        .where((e) => e.value.group == 'trap')
        .where((e) => done.containsKey(e.key))
        .length;

    // ignore: avoid_print
    print('\n正例组 $posPass/$posN，陷阱组 $trapPass/$trapN');

    if (posN > 0) {
      expect(posPass / posN, greaterThanOrEqualTo(0.9),
          reason: '正例组 detailed 覆盖不足（$posPass/$posN）');
    }
    if (trapN > 0) {
      // 阈值 0.7：多数票下仍达不到说明逃逸口真的还在。
      // 不一味要求 100% —— 真反派里判 narrow 有合理性。
      expect(trapPass / trapN, greaterThanOrEqualTo(0.7),
          reason: '陷阱组 detailed 不足七成（$trapPass/$trapN），'
              '说明"stern/cool ≠ narrow"这条判据没稳定生效');
    }
  }, timeout: const Timeout(Duration(minutes: 180)));
}
