part of 'pixel_skin_painter.dart';

/// 画外层配件。没有配件时一个像素都不写，外层保持全透明（露出内层）。
///
/// [lockOuter] 为 true 时**三处随机配额全部让位**：外层覆盖率配额（55% 直接
/// 不画外层）、露肤配额（30% 全包 / 22% 短袖短裤）、免帽子配额（25% 不外画
/// 头发）。含义是「配方说要穿什么就穿什么」。
///
/// 为什么需要这个开关：这三条配额按角色名哈希分档，是为了把整体分布掰向真人
/// （真人只有 19% 穿外层），代价是**配方里的外层颜色有 42% 根本不生效**
/// （248 张内置配方实测：改 jacket 只有 105 张出现像素变化）。文字路线看不出来
/// ——模型本来就在猜；但参考图路线不行：用户传了张红蓝配色的角色，模型照实
/// 报了 `outer.jacket=red`，被配额整片删掉，渲染出来是一只灰的，图就白传了。
void _drawOuter(PixelBuffer b, SkinRecipe r,
    {int limbRampCap = kSkinLimbRampCap,
    String outerDrop = '',
    bool lockOuter = false}) {
  final o = r.outer;
  // —— 外层覆盖率配额（v14）——
  //
  // 按 UV 逐区统计覆盖率，这是"我们像剪纸、真人像玩具"最直接的一条：
  //
  //   区域        我们    真人 588 张
  //   躯干外层    79%     19%
  //   手臂外层    79%     18%
  //   腿外层      79%     21%
  //   头外层      57%     31%
  //
  // 真人约八成角色根本不穿外层——64×64 双层皮肤的第二层在他们手里是
  // "可选装饰"（帽檐、袖口、裤脚留几格），在我们这里是"人人一件外套"。
  // 这多出来的一圈直接把模型撑大，还把内层的高光全盖住（腿区亮度我们
  // 0.25 / 真人 0.39），细节也只能堆在外层上（手臂碎度我们 28% / 真人 7%）。
  //
  // 配额按角色名哈希分档，不改配方、不重跑模型。
  //
  // 分档比例是反推出来的：真人躯干 19%、四肢 18~21%，三个区几乎一致，
  // 说明他们的分布是**二选一**——要么整件外套，要么一件都没有，几乎没有
  // 「只留躯干不留袖子」这类中间态。所以这里也只做两档，任何中间档都会把
  // 躯干覆盖率顶回 30% 以上。
  //   76%  只有内层 + 帽子（外层躯干/四肢全不画）→ 躯干 0 / 四肢 0
  //   24%  维持现状                             → 躯干 79 / 四肢 79
  // 加权后 19 / 19，与真人一致。没有真实角色名的调用（测试、最小配方）
  // 保持原样，不参与配额。
  // 参考图模式（lockOuter）下不参与：外层颜色是用户给的事实，不能被配额删掉。
  final outerCovSel = (lockOuter || r.name == kDefaultSkinName)
      ? -1
      : _coverHash('${skinNameSeed(r.name)}#outer') % 100;
  var effDrop = outerDrop;
  // 两档：55% 无外层 / 45% 装饰档（躯干只留领口+下摆两行、四肢只留袖口一行）。
  //   躯干外层 = 0.45×25% ≈ 11~17%（真人 19%）
  //   四肢外层 = 0.45×17% ≈ 8%（真人 18~21%）
  // 原来还有一档「22% 保持整件」，实测躯干 33% 高于真人 19%，所以要压下来的
  // 正是这一档，不是装饰档本身。
  var decorOuter = false;
  if (effDrop.isEmpty && outerCovSel >= 0) {
    if (outerCovSel < 55) {
      effDrop = 'limbsBody';
    } else {
      decorOuter = true;
    }
  }
  final dropBody = effDrop == 'limbsBody';
  final dropLimbs = effDrop == 'limbs' || dropBody;
  // 外层衣物同样要跟着配方的着色模式走：ramp 配方下用色阶，
  // 否则外层会以纯色盖住内层，整块正面变成死平板。
  final rampMode = r.shading == 'ramp';

  // —— 外层默认全开（v10）——
  //
  // 旧默认全是 `none`，模型拿不准就全填 `none`，生成出来的皮肤只有内层，
  // 而内层是贴着身体的，没有 0.5 格外壳，所以永远是「一颗光方块」。
  // 现在没写的部位一律按 `auto` 补，只有明确写 `none` 才不画。
  final autoHat = o.hat == 'auto';
  final autoGarment = o.jacket == 'auto' ||
      o.sleeves == 'auto' ||
      o.pants == 'auto';
  // auto 部位与内层不同色。默认走 **panel（继承式实心衣面）**。
  //
  // 这里踩过两次坑，记清楚免得再走回头路：
  //
  // 1) 第一版 auto 走 outline：只画一圈边、中间透出内层。抓取 60 个主流皮肤
  //    实测后确认那是错的——它们的躯干外层是实心面料，逐像素覆盖率中间也有
  //    42~58%，内层细节直接画在 overlay 上。outline 的结果是「口字框」。
  // 2) 第二版 auto 走 panel 的「单色铺满」：overlay 只有一个派生色，8×12 的
  //    整面铺满必然吞掉内层分区——白衬衫变深蓝、红白分层糊成一片红，两轮
  //    3D 对比都证明更差，于是又退回 outline。
  //
  // 现在这一版把「继承」放在最前：先用内层同一面的像素（压暗 14%）作布料
  // 底色，再把肩线、下摆、描边、反光画在它之上。实测 7 个角色：全身 overlay
  // 色数 11.3 → 15.0，躯干肩线/下摆亮度差 3.6~88 → 87~146，配色分区与图案
  // 全部保留，3D 下每行都比旧版饱满。所以 auto 重新指向 panel。
  //
  // full 只在部位被显式写成具体颜色（autoGarment 为 false）时才是旧行为。
  // —— 露肤配额：把分布掰成真人那样的两极 ——
  //
  // 抓 203 张手绘皮肤：躯干「完全包住」50.5%、「露超 35%」14.5%，中间那档
  // 反而少；手臂全包 54.2%、腿全包 71.0%。我们是人人露一点（躯干裸露中位
  // 0.120、全包只有 32.4%，腿全包 42.4%），所以 250 条看着像同一批人。
  //
  // 按角色名哈希分配：30% 全包（敞怀的也收成实心）、10% 彻底短袖短裤、
  // 其余照配方。配额定在渲染层而不是改写 all250.json，是因为重跑配方要
  // 40 分钟，而这里改完重渲染 5 分钟就能看到新分布。
  // 没有真实角色名的调用（测试、最小配方）用默认名，不参与配额分配。
  final covSel = (lockOuter || r.name == kDefaultSkinName)
      ? -1
      : _coverHash(skinNameSeed(r.name)) % 100;
  // 比例照校准后的真人分布定（用每张脸自己的肤色当参考，不再靠固定阈值，
  // 否则米色/棕褐衣服会被误判成皮肤，把真实覆盖率算成 34%）：
  //
  //   部位   真人全包   真人露>35%   我们（30/10 版）
  //   躯干    61.2%       7.9%        56.0% / 3.2%
  //   手臂    62.6%      11.7%        78.2% / 4.4%
  //   腿      72.9%       7.0%        90.7% / 3.2%
  //
  // 也就是说我们不是露多了，是**包太严**——手臂比真人多包 16 个点、腿多包
  // 18 个点，「露超过三成」的角色只有真人的一半不到。所以全包档压回 30%，
  // 短袖档从 10% 提到 22%，正好把多包的那十来个点还回去。
  final coverAll = covSel >= 0 && covSel < 30;
  final bareLimbs = covSel >= 30 && covSel < 52;

  var garmentStyle = o.garmentStyle == 'auto'
      ? (autoGarment ? 'panel' : 'full')
      : o.garmentStyle;
  if (coverAll && (garmentStyle == 'open' || garmentStyle == 'sleeve')) {
    // 收到 panel 而不是 full：full 是六面全填纯色，会把胸前的挎带、口袋、
    // 分区全部吞成一块（试过，crimson-castle-heir 的黑带直接没了）；
    // panel 继承 base 那一面的像素，闭合的同时图案全留。
    garmentStyle = 'panel';
  }
  // 装饰档：外层不画整件，只留一圈轮廓（＝领口 + 两襟 + 下摆）。
  //
  // 依据是真人躯干外层的实际形状——把 588 张里外层非空的裁出来看，那上面
  // 是背带、领口线、腰带点、裙摆边这几样零散件，没有一张是整件衣服；
  // 衣服本体全画在内层。我们反过来了：内层一套、外层又套一件，等于穿两件。
  // outline 在 8×12 的躯干上正好是那一圈，落在内层同一件衣服上就是「有边」。
  if (decorOuter && garmentStyle != 'full') {
    garmentStyle = 'outline';
  }

  // —— 帽子 / 头发 ——
  final hat = autoHat ? _autoHairColor(r) : r.color(o.hat);
  // 帽子造型先定下来：下面「抽签不出外层」只看头发档，见 noHatOuter 的注释。
  // auto 帽子的本体是头发；写死了颜色但没写造型时保持旧的 helmet 行为。
  final hatStyleResolved =
      o.hatStyle == 'auto' ? (autoHat ? 'hair' : 'helmet') : o.hatStyle;
  // 25% 角色不外画头发，直接露出内层那块短发（真人有相当一部分是这样：
  // 外层头覆盖只有 31%，而「顶+背」两面就占 33%，说明不少角色的头外层是空的）。
  // 这条同时把 headO 从 55% 往 31% 压，是 3D 里最显眼的「脑袋大一圈」。
  // lockOuter 时不参与：参考图里看到的头发/头盔得照画。
  //
  // **只对「自动长出来的头发」（style = hair）抽空**：这条的原始理由是「露出
  // 内层那块短发」，前提是内层确实画了头发。抽到 cap / helmet / hood 时内层
  // 没有对应的发面承接，一抽就是一个光头——250 张内置库里 `baker-hat` 真的
  // 没了帽子、三款奥特曼没了头盔，就是这条抽签抽出来的。硬质头饰是有设计
  // 意图的角色锚点，不能用统计手段删。
  final noHatOuter = !lockOuter &&
      hatStyleResolved == 'hair' &&
      r.name.isNotEmpty &&
      r.name != kDefaultSkinName &&
      _coverHash('${skinNameSeed(r.name)}#noHat') % 100 < 25;
  if (hat != null && o.hat != 'none' && !noHatOuter) {
    final f = _faces('head');
    final trim = r.color(o.hatTrim);
    final style = hatStyleResolved;
    // 内层没头发时不走「发环」形状：薄发环之所以能读成头发，是因为它下面接着
    // 内层画好的发面（脸侧、后脑、头顶都是发色）。内层是光头时，这一圈薄片
    // 没有承接对象，3D 下读作「光头戴了个发箍」——比旧版的实心壳更怪。
    // 所以退回到 cap 的实心铺法：那本来就是「一顶帽子」该有的样子。
    final innerBald =
        r.head.hairStyle.isEmpty || r.head.hairStyle == 'none';

    if (style == 'hair' && !innerBald) {
      // 形状按 587 张真人皮肤**逐面**实测的覆盖率定（旧版是「顶/底/背全铺」）：
      //
      //   面        真人    旧版    现在
      //   top      0.188   0.875   0.188  ← 只铺前缘 6×2
      //   bottom   0.000   1.000   0.000  ← 整面留空
      //   side     0.297   0.500   0.313  ← 顶 2 行 + 第 3 行中间 4 格
      //   front    0.430   0.156   0.375  ← 刘海 2 行 + 两道鬓角
      //   back     0.375   1.000   0.375  ← 顶 3 行
      //   ——整层    0.279   0.672   0.281
      //
      // 旧版是「一个把整颗头包死的壳」：顶面 8 行、底面 8 行、后脑 8 行全铺，
      // 只剩正面抠出 1 行。真人反过来——外层头是「沿头顶一圈的环 + 正面刘海 +
      // 两道鬓角」，底面 0%（那 64 格在 3D 里永远朝下，铺满等于白占一层，
      // 还让半径大一圈），顶面只在前缘留一道发际（后半个顶盖是空的），
      // 而正面反而比我们厚 2.7 倍：真人的头发是**压在脸上**的，不是顶在头上。
      //
      // 顶面留 1 列边（x+1..x+6）：3D 下头顶左右前角各露 1 像素内层发色，
      // 读作「头发与自己发际的分层」，而不是一整块齐平的帽壳。
      b.fill(f.topX + 1, f.y, f.w - 2, 2, hat);
      // 底面整面不铺（见上表 bottom 0.000）。
      // 后脑：只铺顶 3 行，下半个后脑露内层短发——真人后脑本来就有一大片
      // 是内层画的，外层只补「后脑勺上方那一块」，铺满会让后脑变成一顶扣死的头盔。
      b.fill(f.backX, f.sideY, f.w, 3, hat);
      // 两侧：顶 2 行整行 + 第 3 行中间 4 格。第 3 行两头各空 2 格，
      // 让侧脸的发际线不是一条笔直横线（真人的侧面覆盖在 0.25~0.45 之间浮动）。
      final hairSideTall =
          _coverHash('${skinNameSeed(r.name)}#hairSide') % 100 < 40;
      final sideRows = hairSideTall ? 3 : 2;
      b.fill(f.x, f.sideY, f.d, sideRows, hat);
      b.fill(f.leftX, f.sideY, f.d, sideRows, hat);
      // 第 3 行固定补中间 4 格：把 2 行档从 0.25 抬到 0.313，3 行档补到 0.375，
      // 两档合起来的中位落在 0.313（真人 0.297），而且发际线不是一条笔直横线。
      b.fill(f.x + 2, f.sideY + 2, 4, 1, hat);
      b.fill(f.leftX + 2, f.sideY + 2, 4, 1, hat);
      // 正面：刘海 2 行（第 2 行收窄到中间 6 列，露出两侧鬓角的转折）
      // + 两道鬓角沿脸侧垂到第 6 行。
      //
      // 只沿最外 1 列画鬓角：内层紧凑五官占 x9–14（即脸的 1..6 列），
      // 外层比内层大约 3%，占 2 列就会啃掉外眼角的眼白，脸立刻变窄。
      b.fill(f.frontX, f.sideY, f.w, 1, hat);
      b.fill(f.frontX + 1, f.sideY + 1, f.w - 2, 1, hat);
      b.fill(f.frontX, f.sideY + 2, 1, 6, hat);
      b.fill(f.frontX + f.w - 1, f.sideY + 2, 1, 6, hat);
    } else if (style == 'cap' || style == 'hair') {
      // 鸭舌帽：顶面 + 两侧/背面各上 4 行 + 正面上 2 行 + 帽檐。
      // 内层没头发（hairStyle=none）的「hair」也走这里，理由见上面的 innerBald。
      //
      // 但「自动长出来的头发」这一档要留最前一排空（8×7）：光头没有内层发面
      // 承接，顶盖整块扣死会读成帽壳而不是头发，留一条空排才有发际的分层。
      // 显式写 hatStyle=cap 的真帽子仍然整面铺满（内置 11 条皮肤全是这一档）。
      if (style == 'hair') {
        b.fill(f.topX, f.y + 1, f.w, f.d - 1, hat);
      } else {
        b.fill(f.topX, f.y, f.w, f.d, hat);
      }
      // 同上：两侧要铺满整条侧脸（d 列），原来的 2 列只盖住前半张侧脸。
      b.fill(f.x, f.sideY, f.d, 4, hat);
      b.fill(f.leftX, f.sideY, f.d, 4, hat);
      b.fill(f.backX, f.sideY, f.w, 4, hat);
      b.fill(f.frontX, f.sideY, f.w, 2, hat);
      if (trim != null) b.fill(f.frontX, f.sideY + 2, f.w, 1, trim);
    } else if (style == 'hood') {
      // 兜帽：这是「alpha 镂空」最典型的用法，专门用来打破方块感。
      //
      // 做法：顶部与后脑整面铺满，正面挖一个**上宽下窄的不规则开口**，
      // 只露出一部分脸（而不是像 helmet 那样规整地挖两个眼洞）。
      // 镂空形状是硬编码的三段宽度，但因为是 8×8 的小面，这个手调形状
      // 反而比程序化生成更像「布料自然的开口」。
      //
      // 开口形状（正面 8 列 × 8 行，行下标 0 是头顶）：
      //   行 0-1：不挖（帽檐压在额头上）
      //   行 2-3：挖中间 6 列（额头露出）
      //   行 4-5：挖中间 6 列（眼睛露出）
      //   行 6  ：挖中间 4 列（鼻/嘴上部）
      //   行 7  ：挖中间 2 列（下巴一点点，其余仍是布料 → 兜帽的兜口感）
      const openings = <int>[0, 0, 6, 6, 6, 6, 4, 2];
      b.fill(f.topX, f.y, f.w, f.d, hat);          // 头顶整铺
      b.fill(f.topX + f.w, f.y, f.w, f.d, hat);    // 底
      b.fill(f.backX, f.sideY, f.w, f.h, hat);     // 后脑整铺
      b.fill(f.x, f.sideY, f.d, f.h, hat);         // 右侧整铺
      b.fill(f.leftX, f.sideY, f.d, f.h, hat);     // 左侧整铺
      for (var row = 0; row < 8; row++) {
        final keep = openings[row];
        final pad = (8 - keep) ~/ 2;
        if (keep > 0) {
          b.fill(f.frontX + pad, f.sideY + row, keep, 1, hat);
        }
      }
      // 帽沿压一道暗边，让兜帽有厚度
      if (trim != null) b.fill(f.frontX, f.sideY, f.w, 1, trim);
    } else {
      // helmet（默认）：六面全铺，正面挖出眼睛窗口让内层眼睛可见。
      f.fillAll(b, hat);
      _clearRect(b, f.frontX + 1, f.sideY + 3, 2, 2);
      _clearRect(b, f.frontX + 5, f.sideY + 3, 2, 2);
      if (trim != null) b.fill(f.frontX, f.sideY + 7, f.w, 1, trim);
    }

    // —— 着色：六面都上，且只作用于「已经画上去的像素」——
    //
    // 旧版只重刷顶面与后脑/两侧，正面为了保住镂空形状完全不参与着色，
    // 于是帽子正面永远是一块纯色（`b.fill` 的结果）。在 3D 里，一块没有
    // 明暗变化、没有织纹的平面方块，无论颜色多准都只会读成「塑料盒子」。
    if (rampMode) {
      final ramp = _headGearRamp(hat, o.rampSteps);
      final last = ramp.length - 1;
      // 头发比布料碎，织纹给强一档（单位是色阶档数）
      final strand = style == 'hair' ? 0.45 : 0.30;
      // 六面各占一档：顶最亮 → 正 → 侧/背 → 底。用下标而不是百分比，
      // 深色帽子和浅色帽子都不会被推到「朝白 62%」那一档上去。
      final topStep = last;
      final frontStep = last - 1;
      final sideStep = last - 2;
      // 凹凸强度：同一套下标，放大「上亮下暗 + 褶皱」的幅度。
      final rc = o.recess;

      _resculptExisting(b, f.topX, f.y, f.w, f.d, ramp, topStep,
          sculpt: 0.8 * rc, strand: strand * 0.5, gradient: 0.5, keep: trim);
      _resculptExisting(b, f.topX + f.w, f.y, f.w, f.d, ramp, 1,
          sculpt: 0.6 * rc, strand: strand * 0.5, keep: trim);
      _resculptExisting(b, f.x, f.sideY, f.d, f.h, ramp, sideStep,
          sculpt: 1.0 * rc, strand: strand * rc, keep: trim);
      _resculptExisting(b, f.frontX, f.sideY, f.w, f.h, ramp, frontStep,
          sculpt: 1.0 * rc, strand: strand * rc, gradient: 0.4, keep: trim);
      _resculptExisting(b, f.leftX, f.sideY, f.d, f.h, ramp, sideStep,
          sculpt: 1.0 * rc, strand: strand * rc, keep: trim);
      _resculptExisting(b, f.backX, f.sideY, f.w, f.h, ramp, sideStep,
          sculpt: 1.0 * rc, strand: strand * rc, gradient: 0.4, keep: trim);

      // 下缘压一档：帽檐压在额头、兜帽口压在脸颊，这条缝是「帽子有厚度」
      // 最关键的暗示。手绘皮肤几乎都会画这一道。
      final seam = PixelBuffer.darken(hat, 0.55);
      _shadowLowerEdge(b, f.x, f.sideY, f.d, f.h, seam);
      _shadowLowerEdge(b, f.frontX, f.sideY, f.w, f.h, seam);
      _shadowLowerEdge(b, f.leftX, f.sideY, f.d, f.h, seam);
      _shadowLowerEdge(b, f.backX, f.sideY, f.w, f.h, seam);
    }
    if (o.trimOutline) {
      final edge = PixelBuffer.darken(hat, 0.58);
      // 只描「真正露在轮廓上的边」：六个面都过一遍，透明处自动跳过，
      // 所以镂空形状（眼窗/兜帽开口）也会有一圈暗边，形状才立得住。
      _outlineOuterFace(b, f.topX, f.y, f.w, f.d, edge);
      _outlineOuterFace(b, f.topX + f.w, f.y, f.w, f.d, edge);
      _outlineOuterFace(b, f.x, f.sideY, f.d, f.h, edge);
      _outlineOuterFace(b, f.frontX, f.sideY, f.w, f.h, edge);
      _outlineOuterFace(b, f.leftX, f.sideY, f.d, f.h, edge);
      _outlineOuterFace(b, f.backX, f.sideY, f.w, f.h, edge);
    }
    // 帽子的边缘反光。只做正面与两侧：顶面在 3D 里本来就最亮，再补一圈
    // 反光会读成「帽顶开了个白洞」。
    if (o.edgeLight && rampMode) {
      final gearRamp = _headGearRamp(hat, o.rampSteps);
      final glow = gearRamp.step(gearRamp.length - 1);
      _innerRimLight(b, f.frontX, f.sideY, f.w, f.h, glow);
      _innerRimLight(b, f.x, f.sideY, f.d, f.h, glow);
      _innerRimLight(b, f.leftX, f.sideY, f.d, f.h, glow);
    }
  }

  // —— 夹克（身体外层）——
  //
  // 躯干 8×12 够宽，outline/open 的镂空环能站得住，所以直接用配方给的
  // garmentStyle（默认 full 保持旧外观）。
  // auto 衣物色不再照抄内层同色——那会让外层只是内层的一圈同色描边，
  // 特征读不出来。改为从内层色派生一个同色相、错开明度的变体。
  final jacketInner = r.color(r.body.base);
  final jacket = o.jacket == 'auto'
      ? (jacketInner == null ? null : _deriveAutoGarment(jacketInner))
      : r.color(o.jacket);
  // 躯干外层与四肢一样**不再跟着配额走**：配额（55% 无外层）原本把整块外衣
  // 删掉，只剩部件层（腰带/胸徽），逐行剖面于是变成「上端一道领、中间塌、
  // 下端一道带」。真人剖面是平的（竖条），所以这里也改成按名字哈希抽签，
  // 配额组与装饰组统一走 [_fillBodyOuter]。
  var bodyGrade = 0;
  if (jacket != null && o.jacket != 'none') {
    if (outerDrop.isNotEmpty && dropBody) {
      // 显式 `outerDrop: 'limbsBody'` 是「连躯干外套一起丢掉」的硬开关（A/B 对照、
      // 参考图路线都会用到），不能被哈希抽签救回来，否则这个开关就不成立了。
      bodyGrade = 0;
    } else if (decorOuter || dropBody) {
      // 装饰档不再是「领口 + 下摆两行」的横条，改成与腿/手臂同样思路的独立
      // 抽签（31% 不画 / 一条衣襟 / 两条背带 + 侧缝 / 背带+领口+下摆 / 整件）。
      // 依据见 [_fillBodyOuter]：真人躯干外层逐行密度是平的，说明是竖条不是横条。
      bodyGrade = _fillBodyOuter(b, jacket,
          sel: _coverHash('${skinNameSeed(r.name)}#bodyouter') % 100,
          shape: _coverHash('${skinNameSeed(r.name)}#bodyshape') % 100,
          ramp: rampMode);
    } else if (garmentStyle == 'panel') {
      bodyGrade = 3;
      // panel 走「继承内层分区的实心衣面」，见 [_fillPanelFromInner]。
      // 不能再先调 _fillGarment：那会先铺一层单色再被继承整面覆写，
      // 肩线/下摆/描边/反光全部作废（上一版就是这个缺陷，实测 overlay/base
      // 亮度比稳定 0.80~0.90 且没有任何梯度），而且白白画一遍。
      //
      // 参考图模式下改成「用外层色、借内层结构」：panel 会连**颜色**一起
      // 继承，红外套会被染回内层的银色（实测奥特曼），所以必须换实现。
      if (lockOuter) {
        _fillOuterTintFromInner(b, 'body', jacket, o, ramp: rampMode);
      } else {
        _fillPanelFromInner(b, 'body', o, ramp: rampMode);
      }
    } else if (lockOuter && garmentStyle == 'full') {
      // full 是整面平涂，参考图路线里等于把胸口结构全部抹掉。锁外层时
      // 换成「外层色 + 内层结构」，一件红外套才有领口、下摆、口袋的位置感。
      bodyGrade = 3;
      _fillOuterTintFromInner(b, 'body', jacket, o, ramp: rampMode);
    } else {
      bodyGrade = 3;
      _fillGarment(b, 'body', jacket,
          ramp: rampMode,
          noise: r.noise,
          style: garmentStyle,
          hemCut: o.hemCut,
          trimOutline: o.trimOutline,
          rampSteps: o.rampSteps,
          recess: o.recess,
          edgeLight: o.edgeLight);
    }
  }

  // —— 袖子（双臂外层）与裤腿（双腿外层）——
  //
  // 手臂/腿只有 4 像素宽。若把配方的 outline 直接套上去，环宽 1 会吃掉
  // 左右两列，中间只剩 2 列 —— 镂空效果几乎看不出来，还白白丢了 50% 的
  // 布料面积。所以这里改用 sleeve 风格：留肩线 + 袖口 + 两侧，中间留空，
  // 视觉上是「袖筒」而不是「袖子上刷了漆」。
  //
  // 但如果配方本身写的是 full，就尊重配方（有些设计就是紧身长袖）。
  // 造型来源：配方显式指定 armStyle/legStyle 就用它，否则跟随 garmentStyle。
  // garmentStyle 的 auto 已改走 panel，四肢因此拿到「实心长袖/裤筒」，
  // 不再是旧默认的 only-cuff（全身只剩末端 2px 袖口）。
  // 想要短袖/短裤时由配方写 armStyle/legStyle = "short"。
  final explicitArm = o.armStyle != 'auto';
  final explicitLeg = o.legStyle != 'auto';
  String armWanted = explicitArm ? o.armStyle : garmentStyle;
  String legWanted = explicitLeg ? o.legStyle : garmentStyle;
  // 露肤配额直接覆盖配方的 armStyle/legStyle。
  //
  // 为什么不让位给配方：all250 里 armStyle 显式写 full 的有 182 条、legStyle
  // 193 条，让位等于这条配额只对 60 来张生效，分布根本掰不动（第一版实测
  // 248 张只变了 56 张）。配方里原本的 short/sleeve 是被分配而不是被设计，
  // 覆盖掉不丢信息。
  if (coverAll) {
    armWanted = 'full';
    legWanted = 'full';
  } else if (bareLimbs) {
    armWanted = 'short';
    legWanted = 'short';
  }
  // 装饰档的四肢：只留末端一道袖口/裤脚，跟真人外层里那几格同义。
  if (decorOuter) {
    armWanted = 'short';
    legWanted = 'short';
  }
  String limbStyle(String want) {
    if (want == 'full' ||
        want == 'outline' ||
        want == 'open' ||
        want == 'short') {
      return want;
    }
    // panel / auto 都落到 sleeve：四肢只有 4px 宽，单色实心会把整条手臂
    // 糊成一根同色柱子，3D 下角色会失去「手臂 vs 躯干」的层次。
    // 袖筒（肩线+袖口+两侧）既有覆盖又留出内层，才是这里的正确形态。
    return 'sleeve';
  }
  // 显式造型才允许 4px 面镂空（auto 保持旧的铺满外观）；配额档一律实心。
  final armHollow =
      explicitArm && armWanted != 'full' && !coverAll && !bareLimbs;
  final legHollow =
      explicitLeg && legWanted != 'full' && !coverAll && !bareLimbs;

  final sleevesInner = r.color(r.arms.base);
  final sleeves = o.sleeves == 'auto'
      ? (sleevesInner == null ? null : _deriveAutoGarment(sleevesInner))
      : r.color(o.sleeves);
  // 四肢只有 4 列宽，色阶要封顶（见 kSkinLimbRampCap 的注释）。
  final limbSteps = o.rampSteps > limbRampCap ? limbRampCap : o.rampSteps;
  // —— 袖子（双臂外层）——
  //
  // 与腿部同样改法：不再跟着躯干的「装饰档 / 无外层」二元配额走，按名字哈希
  // 独立抽签（31% 不画 / 一道袖口 / 两行袖口 / 竖缝 + 袖口 / 整只袖筒）。
  // 依据见 [_fillArmOuter]：真人 68.6% 有手臂外层，逐面中位只有一行，
  // 但有 6% 是整只袖子——旧逻辑的 5 行袖口恰好卡在两者中间。
  // 只有「调用方显式传 outerDrop」时四肢外层才整体让位；自动配额（55% 无外层）
  // 只管躯干，手臂和腿一样独立抽签（腿部已是这个语义，手臂跟上，否则真人的
  // 68.6% 手臂外层永远补不上——实测跟着配额走只有 46%）。
  final explicitDrop = outerDrop.isNotEmpty;
  if (sleeves != null &&
      o.sleeves != 'none' &&
      !(explicitDrop && dropLimbs)) {
    // 没有真实角色名（测试、最小配方、内置 11 条）、或调用方显式指定了
    // outerDrop（A/B 对照开关）时都不走抽签，保持旧实心袖外观——显式参数
    // 是「用户/测试给的事实」，不能又被哈希覆盖一遍。
    if (lockOuter ||
        explicitDrop ||
        r.name.isEmpty ||
        r.name == kDefaultSkinName) {
      // 参考图模式 / 默认皮肤：保持「实心长袖继承内层配色」的旧外观。
      final armStyleFinal = limbStyle(armWanted);
      for (final key in const ['rightArm', 'leftArm']) {
        if (lockOuter && armStyleFinal == 'full') {
          _fillOuterTintFromInner(b, key, sleeves, o, ramp: rampMode);
        } else {
          _fillGarment(b, key, sleeves,
              ramp: rampMode,
              noise: r.noise,
              style: armStyleFinal,
              hemCut: o.hemCut,
              trimOutline: o.trimOutline,
              rampSteps: limbSteps,
              recess: o.recess,
              edgeLight: o.edgeLight,
              hollowNarrow: armHollow);
        }
      }
    } else {
      final armSel = _coverHash('${skinNameSeed(r.name)}#armouter') % 100;
      final armShape = _coverHash('${skinNameSeed(r.name)}#armshape') % 100;
      for (final key in const ['rightArm', 'leftArm']) {
        _fillArmOuter(b, key, sleeves,
            sel: armSel,
            shape: armShape,
            ramp: rampMode,
            style: explicitArm ? o.armStyle : 'auto',
            bare: bareLimbs);
      }
    }
  }
  final pantsInner = r.color(r.legs.base);
  final pants = o.pants == 'auto'
      ? (pantsInner == null ? null : _deriveAutoGarment(pantsInner))
      : r.color(o.pants);
  // —— 裤腿（双腿外层）——
  //
  // 腿部与手臂**解耦**：手臂仍走「装饰档只留 5 行袖口」的旧配额，腿部改由
  // [_fillLegOuter] 按真人实测形态抽签（38% 空 / 窄缝 / 裤脚 / 膝带）。
  // 解耦的原因：真人 62% 有腿部外层，但从来没有一条整裤筒，而旧逻辑只有
  // 两档——装饰档 5 行裤脚（覆盖率 0.417，真人 0.107 的四倍）、配额档全空。
  // 两档一起把 50 张的中位数压成 0.000。
  if (pants != null && o.pants != 'none') {
    if (lockOuter) {
      // 参考图模式 / 默认皮肤：保持「实心裤筒继承内层配色」的旧外观，
      // 内置 11 条皮肤的输出因此逐字节不变。
      final legStyleFinal = limbStyle(legWanted);
      for (final key in const ['rightLeg', 'leftLeg']) {
        if (legStyleFinal == 'full') {
          _fillOuterTintFromInner(b, key, pants, o, ramp: rampMode);
        } else {
          _fillGarment(b, key, pants,
              ramp: rampMode,
              noise: r.noise,
              style: legStyleFinal,
              hemCut: o.hemCut,
              trimOutline: o.trimOutline,
              rampSteps: limbSteps,
              recess: o.recess,
              edgeLight: o.edgeLight,
              hollowNarrow: legHollow);
        }
      }
    } else {
      final legSel = _coverHash('${skinNameSeed(r.name)}#legouter') % 100;
      final legShape = _coverHash('${skinNameSeed(r.name)}#legshape') % 100;
      // 露肤配额（短裤）把内层下 1/3 改成了肤色，外层布料只能画到那之前。
      final legFaces = _faces('rightLeg');
      final hemRow = bareLimbs
          ? legFaces.sideY + (legFaces.h * 2 ~/ 3) - 1
          : null;
      for (final key in const ['rightLeg', 'leftLeg']) {
        _fillLegOuter(b, key, pants,
            sel: legSel,
            shape: legShape,
            ramp: rampMode,
            style: explicitLeg ? o.legStyle : 'auto',
            hemRow: hemRow);
      }
    }
  }

  // —— 短袖/短裤档：把 base 四肢上被收短后露出来的那一段改成肤色 ——
  //
  // 只把第二层收短是不够的：露出来的是 base 层的颜色，而 base 四肢通常画
  // 的是袖色/裤色而不是皮肤（body.base 是衣服色）。实测 8 个角色出 3D，
  // 短袖的样子全读成「手臂从肘部断掉、剩一根深色细条」。
  //
  // 肤色取 head.base（头部底色基本就是这张图的肤色），并把上下两段各压
  // 一档明度，避免露出一整块死平的面。
  if (bareLimbs) {
    // 用 rawColor：露出来的是皮肤，不该跟着衣服一起被压深/提亮，否则深色档
    // 角色的手臂会变成深褐色、亮色档的会变成惨白。
    final skinRaw = r.rawColor(r.head.base);
    if (skinRaw != null) {
      // 肤色封顶：配方里有相当比例的角色肤色接近纯白（机器人/幽灵/白化设定），
      // 直接露出来在 3D 里读成「穿了条白裤子」，比不露还怪。压到 0.86 为止。
      final skinTone = _lumOf(skinRaw) > 0.86
          ? PixelBuffer.darken(skinRaw, 0.86)
          : skinRaw;
      final skinDark = PixelBuffer.darken(skinTone, 0.88);
      for (final key in const ['rightArm', 'leftArm', 'rightLeg', 'leftLeg']) {
        final g = _baseFaces(key);
        final cut = g.h * 2 ~/ 3;
        final rest = g.h - cut;
        if (rest <= 0) continue;
        void paint(int x, int y, int w) {
          b.fill(x, y, w, rest, skinTone);
          b.fill(x, y + rest - 1, w, 1, skinDark);
        }

        paint(g.frontX, g.sideY + cut, g.w);
        paint(g.backX, g.sideY + cut, g.w);
        paint(g.x, g.sideY + cut, g.d);
        paint(g.leftX, g.sideY + cut, g.d);
      }
    }
  }

  // —— 眼镜（头部外层，只画镜框，镜片留空露出内层眼睛）——
  final glasses = r.color(o.glasses);
  if (glasses != null && o.glasses != 'none') {
    final f = _faces('head');
    final style = o.glassesStyle;
    if (style == 'visor') {
      // 护目镜：正面一条 8×3 横带，中间两行挖空露出眼睛。
      b.fill(f.frontX, f.sideY + 2, f.w, 3, glasses);
      _clearRect(b, f.frontX + 1, f.sideY + 3, 2, 1);
      _clearRect(b, f.frontX + 5, f.sideY + 3, 2, 1);
      b.fill(f.x, f.sideY + 3, f.d, 1, glasses);
      b.fill(f.leftX, f.sideY + 3, f.d, 1, glasses);
    } else {
      // round/square：双眼各一个 3×3 镜框，中心 1×1 挖空露出内层眼睛。
      for (final ex in [1, 5]) {
        final gx = f.frontX + ex - 1;
        final gy = f.sideY + 3;
        b.fill(gx, gy, 3, 1, glasses); // 上沿
        b.fill(gx, gy + 2, 3, 1, glasses); // 下沿
        b.set(gx, gy + 1, glasses);
        b.set(gx + 2, gy + 1, glasses);
        if (style == 'square') {
          // 方框：上下沿补满，中心 1×1 挖空。
          _clearRect(b, gx + 1, gy + 1, 1, 1);
        }
      }
      b.fill(f.frontX + 3, f.sideY + 4, 2, 1, glasses); // 鼻梁
      b.fill(f.x, f.sideY + 4, f.d, 1, glasses); // 镜腿
      b.fill(f.leftX, f.sideY + 4, f.d, 1, glasses);
    }
  }

  // —— 袖口（双臂外层末端一圈）——
  //
  // `cuffStyle` 必须是三态：band / frill / none。旧版只特判 `frill`，
  // 于是 `none` 和 `band` 走同一条实心带分支 —— 短袖配方即使写了
  // `cuffStyle:'none'` 也会在裸露的小臂末端画一圈 2px 袖口，看起来像
  // 「袖口悬空套在皮肤上」。这里按样式分流。
  final cuffs = r.color(o.cuffs);
  final cuffStyle = o.cuffStyle;
  // `armWanted == 'short'` 时袖子的填充只到 2/3 高处，袖口却按整面取末端
  // 两行 —— 那两行落在裸露的小臂上，画出来就是「悬空袖口」。模型侧已经
  // 由 normalizeRenderFields 把短袖的 cuffStyle 推成 none，这里再兜一层，
  // 让编辑器里手动改成短袖的配方也一样干净。
  if (cuffs != null &&
      o.cuffs != 'none' &&
      cuffStyle != 'none' &&
      armWanted != 'short') {
    for (final key in ['rightArm', 'leftArm']) {
      final f = _faces(key);
      if (cuffStyle == 'frill') {
        // 褶边袖口：末端两行做亮暗交替的细褶，比实带更像布。
        final shade = PixelBuffer.darken(cuffs, 0.68);
        for (var row = 0; row < 2; row++) {
          for (var col = f.frontX; col < f.frontX + f.w; col++) {
            final c = (col - f.frontX + row) % 2 == 0 ? cuffs : shade;
            b.set(col, f.sideY + f.h - 2 + row, c);
          }
        }
      } else {
        b.fill(f.frontX, f.sideY + f.h - 2, f.w, 2, cuffs);
        // 袖口上缘 1px 硬高光：真人皮肤在袖口/衣摆这类「布与布交界」处
        // 习惯压一道高对比的 1px 亮线，而不是靠色阶慢慢过渡。内层降到 2 阶
        // 之后过渡更少，这条亮线正好补回「局部硬细节」，且只占 1 行像素，
        // 不会把色数推高（仍是 cuffs 的一个提亮档）。
        final hi = PixelBuffer.lighten(cuffs, 0.11);
        b.fill(f.frontX, f.sideY + f.h - 2, f.w, 1, hi);
        b.fill(f.backX, f.sideY + f.h - 2, f.w, 1, hi);
      }
      b.fill(f.backX, f.sideY + f.h - 2, f.w, 2, cuffs);
      b.fill(f.x, f.sideY + f.h - 2, f.d, 2, cuffs);
      b.fill(f.leftX, f.sideY + f.h - 2, f.d, 2, cuffs);
    }
  }

  // —— 局部部件层（肩甲/斜挎带/腰带/腰扣/翻领/胸徽）——
  // 画在所有衣物之后，因此无论 garmentStyle 怎么镂空，部件都完整可见。
  // 腰带/翻领/胸徽只在躯干真有「成片衣面」（≥中档）时才画：竖条背带上悬空
  // 挂一条腰带既不合语义，也会在逐行剖面的第 8~9 行戳出整行 1.0 的尖峰。
  _drawOuterParts(b, r, rampMode, bodySolid: bodyGrade >= 2);
}

/// 画外层的局部辨识部件：肩甲、斜挎带、腰带、腰扣、翻领、胸徽。
///
/// 这是外层「加法」的核心。旧版外层只有挖空和打光，任何角色看起来都是
/// 一块带明暗的矩形壳；能让人一眼认出的肩甲/腰带/胸徽此前都画在内层，
/// 被外层一盖就没了。这里把它们提到外层之上，全部默认 'none'（老配方
/// 外观不变），由配方按角色描述自由开启、自由配色——没有任何硬编码的
/// 角色锚点，"孙悟空必有金箍"这类映射一概不存在。
void _drawOuterParts(PixelBuffer b, SkinRecipe r, bool rampMode,
    {bool bodySolid = true}) {
  final o = r.outer;

  // —— 肩甲：左右臂顶端一块覆盖。用内层手臂色派生明度，可显式配色。——
  final shoulder = r.color(o.shoulder);
  if (shoulder != null && o.shoulder != 'none') {
    final hi = rampMode ? PixelBuffer.scale(shoulder, 1.10) : shoulder;
    final lo = rampMode ? PixelBuffer.darken(shoulder, 0.74) : shoulder;
    for (final key in ['rightArm', 'leftArm']) {
      final f = _faces(key);
      // 顶面整铺，正面/背面/两侧各覆盖上 3 行，读起来像扣在肩上的甲片。
      b.fill(f.topX, f.y, f.w, f.d, hi);
      b.fill(f.frontX, f.sideY, f.w, 3, shoulder);
      b.fill(f.backX, f.sideY, f.w, 3, lo);
      b.fill(f.x, f.sideY, f.d, 3, shoulder);
      b.fill(f.leftX, f.sideY, f.d, 3, shoulder);
      // 甲片下缘压一道暗边，做出厚度。
      b.fill(f.frontX, f.sideY + 3, f.w, 1, lo);
    }
  }

  final bodyF = _faces('body');

  // —— 斜挎带：从右肩到左腰的一条斜线，只画正面与背面。——
  final sash = r.color(o.sash);
  if (sash != null && o.sash != 'none') {
    final lo = rampMode ? PixelBuffer.darken(sash, 0.72) : sash;
    for (var row = 0; row < bodyF.h; row++) {
      // 斜线：列随行线性下降，2 像素宽才在 8 列正面立得住。
      final col = bodyF.w - 1 - (row * (bodyF.w - 1) ~/ (bodyF.h - 1));
      b.set(bodyF.frontX + col, bodyF.sideY + row, sash);
      if (col + 1 < bodyF.w) {
        b.set(bodyF.frontX + col + 1, bodyF.sideY + row, lo);
      }
      // 背面镜像一条，转过去也能看到。
      final bc = row * (bodyF.w - 1) ~/ (bodyF.h - 1);
      b.set(bodyF.backX + bc, bodyF.sideY + row, sash);
    }
  }

  // —— 腰带：躯干腰部一圈（正面/背面整条 + 两侧）——
  final belt = r.color(o.belt);
  if (belt != null && o.belt != 'none' && bodySolid) {
    final by = bodyF.sideY + bodyF.h - 4;
    final lo = rampMode ? PixelBuffer.darken(belt, 0.70) : belt;
    b.fill(bodyF.frontX, by, bodyF.w, 2, belt);
    b.fill(bodyF.backX, by, bodyF.w, 2, lo);
    b.fill(bodyF.x, by, bodyF.d, 2, belt);
    b.fill(bodyF.leftX, by, bodyF.d, 2, belt);

    // —— 腰扣：腰带正中 2×2 的亮块 + 一圈暗边。——
    final buckle = r.color(o.buckle);
    if (buckle != null && o.buckle != 'none') {
      final bx = bodyF.frontX + (bodyF.w - 2) ~/ 2;
      b.fill(bx, by - 1, 2, 4, PixelBuffer.darken(buckle, 0.55));
      b.fill(bx, by, 2, 2, buckle);
    }
  }

  // —— 翻领：领口两侧各一片 V 形，比 body.chest 更上层。——
  final collar = r.color(o.collar);
  if (collar != null && o.collar != 'none' && bodySolid) {
    final lo = rampMode ? PixelBuffer.darken(collar, 0.78) : collar;
    // 正面：左片从 (0,0) 斜向中心，右片镜像，形成 V 领。
    for (var i = 0; i < 3; i++) {
      b.set(bodyF.frontX + i, bodyF.sideY + i, collar);
      b.set(bodyF.frontX + bodyF.w - 1 - i, bodyF.sideY + i, collar);
      b.set(bodyF.frontX + i + 1, bodyF.sideY + i, lo);
      b.set(bodyF.frontX + bodyF.w - 2 - i, bodyF.sideY + i, lo);
    }
    // 背面：整条立领。
    b.fill(bodyF.backX, bodyF.sideY, bodyF.w, 1, collar);
  }

  // —— 胸徽：胸口正中 2×2 的小徽记。——
  final emblem = r.color(o.chestEmblem);
  if (emblem != null && o.chestEmblem != 'none' && bodySolid) {
    final ex = bodyF.frontX + (bodyF.w - 2) ~/ 2;
    final ey = bodyF.sideY + 3;
    final edge = PixelBuffer.darken(emblem, 0.55);
    b.fill(ex - 1, ey - 1, 4, 4, edge);
    b.fill(ex, ey, 2, 2, emblem);
  }
}

/// 按配方绘制一张 64×32 披风 PNG（Java 版披风纹理）。
///
/// 披风模型 10×16×1，纹理只用到左上角 22×17 区域：
/// outside (1,1) 10×16（别人从背后看到的外面）、inside (12,1) 10×16、
/// top (1,0) 10×1、bottom (11,0) 10×1、左右各 1×16 边条。
/// 其余像素保持全透明——这是原版披风模板的实际布局。
///
/// 注意：outside 是 x=1..10，不是 x=12..21。早期版本把徽记画到了 inside
/// 面，导致别人看到的披风只有一片纯色，看起来像「披风没生效」。
Future<Uint8List> paintCape(SkinRecipe r) async {
  final c = r.cape;
  final b = PixelBuffer(64, 32);
  final base = r.color(c.base) ?? const ui.Color(0xFFC4182C);
  final trim = r.color(c.trim) ?? const ui.Color(0xFF141418);
  final emblem = r.color(c.emblem);

  // 披风与皮肤主体共用同一套着色规则：ramp 配方走色阶 + 朝向 + 噪声，
  // flat 配方保持历史纯色输出。此前披风一直只看 2–3 种颜色（主色 + 边条），
  // 在游戏里就是一块死平的布——色阶改造时漏掉了这条路径。
  final rampMode = r.shading == 'ramp';
  final ramp = ShadeRamp(base);

  /// 填一块披风面：outside 面朝后（背对玩家视线最外层），
  /// inside 面朝前，边条按侧面处理。
  void capeFill(int x, int y, int w, int h, double facing) {
    if (rampMode) {
      fillShaded(b, x, y, w, h, ramp, facing,
          gradient: w >= 6, gradientAmount: 0.24);
    } else {
      b.fill(x, y, w, h, base);
    }
  }

  // 两个大面（outside 外面 + inside 内面）都填主色。
  // 玩家从背后看到的是 outside 面，给它背向光；inside 面贴身体一侧稍亮。
  capeFill(1, 1, 10, 16, FaceLight.back);
  capeFill(12, 1, 10, 16, FaceLight.side);

  // 四条边条：top(1,0) / bottom(11,0) / left(0,1) / right(11,1)。
  // 边条用 trim 色，同样走色阶以便和主色一起呈现体积感。
  final trimRamp = ShadeRamp(trim);
  void trimFill(int x, int y, int w, int h, double facing) {
    if (rampMode) {
      fillShaded(b, x, y, w, h, trimRamp, facing);
    } else {
      b.fill(x, y, w, h, trim);
    }
  }

  trimFill(1, 0, 10, 1, FaceLight.top);
  trimFill(11, 0, 10, 1, FaceLight.top);
  trimFill(0, 1, 1, 16, FaceLight.side);
  trimFill(11, 1, 1, 16, FaceLight.side);

  // 图案只画在 outside 面（x 1..10），这面才是别人看到的。
  if (c.style == 'border' || c.style == 'emblem') {
    for (var i = 0; i < 10; i++) {
      b.set(1 + i, 1, rampMode ? trimRamp.forLight(FaceLight.top) : trim);
      b.set(1 + i, 16, rampMode ? trimRamp.forLight(FaceLight.bottom) : trim);
    }
  }
  if (c.style == 'emblem' && emblem != null) {
    // 居中 7 行菱形徽记：outside 面 x=1..10 的中心列是 5。
    // 早期只有 5 行，在 10×16 的披风面上偏小，游戏里几乎看不出图案；
    // 放大到 7 行（宽 7 像素、高 7 行）后辨识度明显提升，且仍完整落在
    // outside 面内（x=2..8 / y=5..11），不会越界到 inside。
    const halfWidths = [0, 1, 2, 3, 2, 1, 0];
    for (var row = 0; row < halfWidths.length; row++) {
      final half = halfWidths[row];
      // ramp 模式下徽记按行微调明度：上半偏亮、下半偏暗，
      // 否则一块纯色菱形贴在有色阶的布上会显得像贴纸。
      final rowColor = rampMode
          ? PixelBuffer.lighten(emblem, 0.18 - row * 0.06)
          : emblem;
      for (var col = -half; col <= half; col++) {
        b.set(5 + col, 5 + row, rowColor);
      }
    }
  }

  if (rampMode) {
    // 噪声：只作用于两面大布，幅度比其他材质低（布面本身就该有细微纹理）。
    applyNoise(b, 1, 1, 10, 16, amount: r.noise * 0.8, salt: 4101);
    applyNoise(b, 12, 1, 10, 16, amount: r.noise * 0.8, salt: 4102);
    // 材质交界描边：布面与边条之间明度差通常已超阈值，会自动描一道暗边，
    // 让披风边缘在游戏里不至于糊成一片。
    _strokeSeams(b, const [
      [1, 0, 10, 1],
      [11, 0, 10, 1],
      [0, 1, 1, 16],
      [11, 1, 1, 16],
      [1, 1, 10, 16],
      [12, 1, 10, 16],
    ], trim: trim, threshold: 0.34);
  }

  return b.toPng();
}













