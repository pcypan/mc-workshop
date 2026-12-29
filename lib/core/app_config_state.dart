// AppConfig 的配置字段，以及界面/皮肤模型相关实例方法。
part of 'app_config.dart';

mixin _AppConfigState {
  String get dataDir;
  String get configPath;
  String get glossaryPath;
  final EngineConfig engine = EngineConfig();
  BackendKind backend = BackendKind.freeOnline;
  Map<String, String> glossary = {};
  Set<String> glossaryIgnore = {};
  bool useBuiltinGlossary = true;
  bool useFuzzy = true;
  bool useCache = true;
  bool mergeBack = true;
  // 汉化时先查在线社区标准译文（dict.vmct.top，CC BY-NC-SA 4.0），
  // 命中直接用标准译文省 LLM token，未命中/离线/失败自动降级到本地+LLM。
  bool useOnlineDict = true;
  // 模糊替换参与的词条类型：all / phrase / word（默认 all，与历史行为一致）
  String fuzzyTermMode = 'all';
  bool localizeBackToOriginal = false;
  // 翻译后原版备份方式：'copy'（默认，复制成 PCL 的 xxx.jar.disabled）
  // / 'disable'（翻译即把原版重命名为 xxx.jar.disabled，不额外复制）。
  String backupMode = 'copy';
  bool showPreview = true;
  // 翻译产物输出模式：'inPlace'（默认，原文件名 + .disabled 备份）
  // / 'resourcePack'（标准资源包 ZIP，原 JAR 完全不动）。
  String outputMode = 'inPlace';
  String lastJarPath = '';
  String themeMode = 'system';

  /// 强调色方案：blue（默认）/ grass / purple / orange / cyan / custom。
  String accentColor = 'blue';

  /// 自定义强调色 HEX（#RRGGBB），仅 accentColor=custom 时生效。
  String accentCustomHex = '';

  /// 界面底色方案：cool（默认，冷灰）/ natural / warm / slate / eye / navy / sand / custom。
  /// 只换中性色，不动强调色；默认冷灰底 + 强调蓝，老配置的显式值仍优先生效。
  String surfaceColor = 'cool';

  /// 自定义界面底色 HEX（#RRGGBB），仅 surfaceColor=custom 时生效。
  /// 空值回退内置原色，避免非法输入导致主题构建失败。
  String surfaceCustomHex = '';

  /// LAN 联机房间发现的地址方案：
  /// auto（默认，真实广播→EasyTier 映射→内置代理，逐级兜底）/
  /// proxy（工坊内置 TCP 代理）/ easytier（EasyTier port-forward，陶瓦同款）/
  /// lan（仅真实 LAN 广播，不伪造；同机/同网段用）。
  /// 非法值在加载时归一到 auto。
  String lanAddressMode = 'auto';

  /// 正文色方案：auto（默认，色号随界面底色逐通道反相）/
  /// crisp / soft / ink / navy / warm / violet。
  /// 老配置里的 natural 在加载时迁移到 auto。
  String textColor = 'auto';
  String wallpaperPath = '';

  /// 壁纸可见度（0=纯色背景看不到壁纸，1=壁纸完全显示无遮罩）。
  /// 默认 0.18 对应历史固定的 0.82 遮罩，升级后外观不变。
  double wallpaperOpacity = 0.18;

  /// 全局字号缩放（0.85 ~ 1.3）。通过 MediaQuery.textScaler 生效，
  /// 覆盖硬编码 fontSize 的控件；老配置缺省 1.0 外观不变。
  double uiTextScale = 1.0;

  /// 卡片 / 对话框圆角（6 ~ 20），默认沿用历史 12。
  double uiCardRadius = 12;

  /// 检查更新用的 version.json 地址（内置默认值开箱即用，用户可覆盖）。
  String updateUrl = kDefaultUpdateUrl;

  /// 启动时自动检查更新并弹窗提示（默认开）。网络失败静默，不打扰启动。
  bool autoCheckUpdate = true;

  /// 用户选择「不再提醒此版本」时记下的版本号；同一版本不再弹窗。
  /// 出新版本后自动恢复提示。
  String ignoredUpdateVersion = '';

  /// 并发数默认值（旧版串行 1 → 8）一次性迁移是否已完成。
  /// 标记落盘后，用户手动选择的 1~24 并发不再被启动加载改掉。
  bool maxWorkersMigrated = true;

  /// 下载页地址（如夸克分享链接），有更新时可跳转；内置默认 + 用户可覆盖。
  String downloadUrl = kDefaultDownloadUrl;

  /// 匿名使用统计开关（只上报随机设备ID做去重计数，默认开启，用户可关闭）。
  bool usageStatsEnabled = true;

  /// 汉化工坊：上次扫描的目录与资源包导出位置（空值时由界面给默认值）。
  String workshopInputDir = '';
  String workshopOutputDir = '';

  /// 汉化工坊：上一键应用到的游戏实例目录（空值时回退启动器 minecraftDir）。
  String workshopInstanceDir = '';

  /// 汉化工坊：目标 MC 版本，用于推导资源包 pack_format。
  String workshopMcVersion = '1.20.4';

  /// 汉化工坊：增量翻译策略（append / skipCovered / force），存字符串解耦。
  String workshopTranslateMode = 'append';

  // ===== 汉化质量增强（借鉴 AiNiee / Crowdin / Aaalice）=====
  /// 翻译记忆库（TM）：跨会话复用历史译文 + 相似度模糊匹配。
  bool useTranslationMemory = true;

  /// 翻译前预检：检测 Mod 自带 zh_cn 并提示跳过，避免重复劳动。
  bool preflightSkipLocalized = true;

  /// 上下文提示词增强：把词条批次 + 术语表注入 system prompt。
  bool useContextPrompt = true;

  /// 多 API Key 轮询池：逗号/换行分隔的多个 Key，绕限流提吞吐。
  /// 为空时回退到 engine.apiKey（单 Key，兼容旧配置）。
  String extraApiKeys = '';

  /// CurseForge API Key（可选，仅用于整合包补下的官方 API 回退）。
  /// 留空时自动使用内置的社区公开 Key，无需用户申请；填自己的 Key 则优先。
  /// CF 官方设计上 Key 随客户端分发，明文存 config.json 不构成秘密泄露；
  /// 也与翻译/图像 Key 完全独立，不进系统凭据库。
  String curseforgeApiKey = '';

  /// 双模型交叉验证：主模型翻完后再用次模型复核，成本翻倍但更准。
  bool useDualVerification = false;

  /// 次模型配置（交叉验证用），为空时回退到主模型 base/key/不同 model。
  String verifyModel = '';
  String verifyApiKey = '';
  String verifyBaseUrl = '';

  /// 翻译记忆库落盘路径。
  String get translationMemoryPath =>
      '$dataDir${Platform.pathSeparator}translation_memory.json';

  /// 返回可用的 API Key —— **只有一把**。
  ///
  /// 曾经这里是「主 Key + extraApiKeys 轮询池」，用来绕限流。实测下来代价大于收益：
  /// 多把 Key 得分别测、分别失效、分别泄露风险，而用户真正想要的是「填一次，所有
  /// 模型（翻译 / 皮肤设计 / 视觉审查 / 图像取色 / 双模型复核）都能用」。所以轮询池
  /// 已下线，[extraApiKeys] 只作为老配置的读取兼容而保留，不再参与任何请求。
  ///
  /// 返回 List 是为了不破坏 `engineToBackend(apiKeys:)` 的签名，长度恒为 0 或 1。
  List<String> get apiKeys {
    final primary = engine.apiKey.trim();
    return primary.isEmpty ? const <String>[] : <String>[primary];
  }

  // ===== UI 视图偏好：只影响展示，重启后保持用户上次选择 =====
  // 资源获取中心：分类/平台/版本/加载器/排序与整合包下载目录（存枚举 name）
  String centerKind = 'mod';
  String centerPlatform = 'both';
  String centerCategory = '';
  String centerVersion = '';
  String centerLoader = '';
  String centerSort = 'relevance';
  String modpackDownloadDir = '';

  // ===== 下载与安装默认路径（留空 = 使用内置默认，玩家可随时修改）=====
  /// 游戏中心下载根目录：留空时按「该游戏版本目录」推导（版本隔离优先）。
  String gameCenterDownloadDir = '';

  /// 资源获取页下载根目录：留空时为 `<MC汉化启动器安装路径>/downloads`。
  String resourceDownloadDir = '';

  /// 整合包安装根目录：留空时为 `<MC汉化启动器安装路径>/.minecraft/versions`。
  /// 与 PCL 一致，整合包和原版共用同一个游戏根，按 versions/<包名> 隔离。
  String modpackInstallDir = '';

  // ===== 皮肤生成器：图像模型配置 =====
  //
  // 只有「模型名」是可调的；供应商与接口地址一律跟随翻译接口
  // （见 effectiveImageProvider / effectiveImageBaseUrl）。下面三个字段里
  // provider / baseUrl / imageApiKey 都只为读老配置保留，不参与任何请求。
  /// 图像供应商 id（老配置遗留，运行时以 [effectiveImageProvider] 为准）。
  String imageApiProvider = 'siliconflow';

  /// 接口地址（老配置遗留，运行时恒等于翻译地址）。
  String imageApiBaseUrl = '';

  /// 文生图 / 图生图模型名；留空 = 不启用图像取色（不会凭空产生按张计费调用）。
  String imageApiT2iModel = '';
  String imageApiI2iModel = '';

  /// 角色名扩写 + 出配方用的文本模型；留空 = 直接用翻译模型。
  ///
  /// 「尽量保持一致」是默认行为：皮肤链路的文本调用默认就是翻译那个模型，
  /// 不额外要求用户再配一次。只有在翻译模型明显撑不住（认不出中文 IP 名、
  /// 同一角色多次生成配色乱跳）时，才需要在这里单独换一个强模型。
  String imageApiExpandModel = '';

  /// 每家供应商上次用过的皮肤模型（provider id → 记录）。
  ///
  /// 为什么要有这份记忆：切供应商时把模型清空是必须的（拿 A 家的模型名请求
  /// B 家必然 404），但「切回去」不该忘事 —— 用户上一次给硅基挑好的
  /// Kolors + 强模型，来回切一次就要重选一遍，纯属折腾。所以清空的规则改成
  /// 「这家有记录 → 恢复记录；没记录 → 留空让用户选」。
  ///
  /// 写入时机：每次落盘前按当前供应商记一次；用户把某家的模型清空（全空）
  /// 就把那条记录删掉 —— 显式清空是「这家我不配」，不该被下次切换复活。
  final Map<String, SkinModelRec> skinModelMemory = {};

  /// 「看图」用的多模态模型；留空时按接口地址推一个该服务商的视觉模型。
  ///
  /// 为什么单独一个槽而不是跟配方模型共用一个：实测把 4.3 万字符的配方
  /// 提示词喂给多模态模型，出配方要 93.9 秒（DeepSeek 同任务 3.9 秒），
  /// 而且配色会退化成一串概念正色（蓝就 `#0000FF`）。所以固定分工：
  /// 视觉模型只「看图说话」，配方模型只「按描述出 JSON」。
  String skinVisionModel = '';

  /// 生成后是否把四视图交给视觉模型做一次观感审查。
  ///
  /// 默认开启：一次生成只多一张图 + 一次多模态调用，换来「明显塌方在交付前
  /// 被拦下」。用户可以在皮肤页关掉（比如视觉接口按次计费、或不想把皮肤
  /// 发到外部接口）。
  bool skinLookReview = true;

  /// 规格审查不过时是否自动回炉一轮。
  ///
  /// 回炉要再花一次配方调用，所以做成开关；默认开，因为接缝/明度这类缺陷
  /// 靠回炉修好的概率远高于重抽。
  bool skinRepairRound = true;

  /// 视觉模型实际生效的模型名。
  ///
  /// 三档回落，越往后越「兜底」：
  /// 1. 用户手填的 [skinVisionModel]；
  /// 2. 该供应商一定有的默认多模态模型（[defaultVisionModelFor]）；
  /// 3. 翻译模型本身 —— 只在名字看起来是多模态时才用（见
  ///    [looksMultimodalModel]），保证「同一套配置尽量走通」而不是硬塞一个
  ///    文本模型进去。
  ///
  /// 三档都空 = 没有视觉通道。调用方**必须**把原因展示出来
  /// （[skinVisionModelGapHint]），不许静默跳过 —— 否则用户只会看到
  /// 「参考图没反应」「观感审查没生效」，却不知道该改哪里。
  String get effectiveSkinVisionModel {
    final own = skinVisionModel.trim();
    if (own.isNotEmpty) return own;
    final byProvider = AppConfig.defaultVisionModelFor(engine.baseUrl);
    if (byProvider.isNotEmpty) return byProvider;
    final m = engine.model.trim();
    return AppConfig.looksMultimodalModel(m) ? m : '';
  }

  /// 没有可用视觉模型时的原因说明；有可用模型时返回空串。
  ///
  /// 文案要求是「说清改哪里」，不是「失败了」。
  String get skinVisionModelGapHint {
    if (effectiveSkinVisionModel.isNotEmpty) return '';
    if (engine.baseUrl.trim().isEmpty) return '翻译接口还没填地址';
    if (engine.apiKey.trim().isEmpty) return '翻译接口还没填 Key';
    final model = engine.model.trim();
    return '这家接口认不出默认视觉模型'
        '${model.isEmpty ? '' : '，翻译模型 $model 也不是多模态'}：'
        '请到「皮肤生成 → 视觉模型」手填一个该供应商的多模态模型';
  }


  /// 图像 API Key 只在内存态，真实值存系统凭据库（kPrefImageApi），
  /// config.json 永久只写占位符，不落明文。
  String imageApiKey = '';

  // ===== 皮肤生成完全跟随翻译接口那一套连接 =====
  //
  // 历史上有三套并存（翻译 / 图像 / 复核），实测后果是「Key 是 A 家的、地址是
  // B 家的、模型是 C 家的」三重错配，日志里 401 反复出现。现在只有一个真源：
  // 地址、Key、供应商全部来自 engine，皮肤这边只剩「用哪个模型」可选。
  //
  // [imageApiProvider] / [imageApiBaseUrl] / [imageApiKey] 三个字段只为读老配置
  // 保留，不参与任何请求；启动时由 [normalizeImageProvider] 把它们对齐到 engine。

  /// 皮肤生成实际生效的 API Key —— 恒等于翻译接口那一把。
  ///
  /// 一个 Key 打通翻译、皮肤设计、视觉审查、图像取色、双模型复核。同一把 Key
  /// 跨供应商必然 401，所以地址也不再允许分叉（见 [effectiveImageBaseUrl]）。
  String get effectiveImageApiKey => engine.apiKey.trim();

  /// 双模型交叉验证实际生效的 API Key —— 同样恒等于翻译接口那一把。
  String get effectiveVerifyApiKey => engine.apiKey.trim();

  /// 图像接口地址 —— 恒等于翻译接口地址。
  ///
  /// 不再有「图像接口单独填地址」：地址一分叉，就变成拿 A 家的 Key 请求 B 家，
  /// 而图像取色是旁路，失败只会被跳过 —— 用户只会觉得「取色怎么没生效」。
  String get effectiveImageBaseUrl => engine.baseUrl.trim();

  /// 图像接口供应商 —— 由翻译接口地址推导。
  ///
  /// 供应商不是「身份标签」，而是**请求体风格**：通义万相是异步任务制、智谱
  /// CogView 字段不同、其余走 OpenAI 兼容的 images/generations。所以它必须跟着
  /// 地址走，否则地址和风格会打架（拿万相的地址发 OpenAI 风格请求 = 400）。
  String get effectiveImageProvider => AppConfig.imageProviderForBaseUrl(engine.baseUrl);


  /// 把老配置里的图像供应商 / 地址 / 模型对齐到当前翻译接口。
  ///
  /// 三条规则，全是「减法」：
  /// 1. 供应商与地址一律改写为从 engine 推导出的值（地址直接留空 = 跟随）；
  /// 2. **换了供应商就清空模型名**（t2i / i2i / 皮肤生成模型三槽都清），交给
  ///    用户重新下拉选：拿 A 家的模型名去请求 B 家必然 404；替用户填 B 家的
  ///    默认值又等于静默改了他的配置（早先「换成新家默认推荐模型」就是这么
  ///    干的，用户回头只看到 404 或「我的模型名怎么变了」）。自定义网关
  ///    （`custom`）同样清空 —— 它的模型名只能手填，清空后输入框空着，比留
  ///    一个别家的名字诚实。
  /// 3. 没配置过（三槽都空）就保持空 = 不启用，不凭空多出按张计费的调用。
  ///
  /// 一处例外：老配置里 `imageApiProvider` 常年停在历史默认值 'siliconflow'，
  /// 光看它对不上就清空，会把用户刚给「智谱」手挑的 cogview 也一起抹掉。
  /// 所以判定顺序是「同家 → 保留；旧名在新家清单里 → 保留；否则 → 清空」。
  /// 皮肤生成模型（`imageApiExpandModel`）同理按供应商清单判，与设置页
  /// `_blankSkinModelsOnProviderSwitch` 的清空范围保持一致（两边都清三槽）。
  /// 真正由用户操作触发的切换在设置页即时清空并提示，这条只是启动/落盘时
  /// 的兜底 —— 返回值由调用方（尤其 `loadFrom`）拿去写日志 / 提示，**不许
  /// 静默**：老用户升级后打开软件若模型被清，必须能知道为什么。
  SkinModelReset normalizeImageProvider() {
    final provider = effectiveImageProvider;
    final oldProvider = imageApiProvider.trim();
    final oldT2i = imageApiT2iModel.trim();
    final oldI2i = imageApiI2iModel.trim();
    final oldExpand = imageApiExpandModel.trim();
    imageApiBaseUrl = '';
    imageApiProvider = provider;
    final t2iOptions = kT2iModelOptions[provider] ?? const <T2iModelOption>[];
    // 同一家且旧供应商已知：三个槽都有效，不动。旧供应商为空（很早的配置）
    // 时按「旧名是否恰好在新家清单里」判，避免把刚挑好的模型误清。
    final sameFamily = oldProvider == provider;
    // 换到「配过的一家」：有旧记录就直接恢复，不清空。清空的本意只是「别拿
    // A 家的模型名请求 B 家」，而这家自己用过的名字天然不会 404，没必要让人
    // 每次来回切都重选一遍。
    final memo = skinModelMemory[provider];
    if (!sameFamily && memo != null && !memo.isEmpty) {
      // 恢复出来的和现值一模一样就别报「已恢复」——否则每次启动都弹一句
      // 什么都没变的话。
      if (memo.t2i == oldT2i &&
          memo.i2i == oldI2i &&
          memo.expand == oldExpand) {
        return const SkinModelReset.none();
      }
      imageApiT2iModel = memo.t2i;
      imageApiI2iModel = memo.i2i;
      imageApiExpandModel = memo.expand;
      return SkinModelReset(
        provider: provider,
        t2i: memo.t2i,
        i2i: memo.i2i,
        expand: memo.expand,
        restored: true,
      );
    }
    // 图像模型：旧名恰好就是新家的型号（只是供应商字段没跟上）→ 留着。
    final t2iKnownHere = t2iOptions.any((o) => o.model == oldT2i);
    final clearT2i = oldT2i.isNotEmpty && !sameFamily && !t2iKnownHere;
    // 生图图生图模型：单独判它自己那家。早先「跟着 t2i 一起清」有个洞 ——
    // t2i 空着、i2i 填着别家的模型时永远清不掉，请求照样 404。
    final presetI2i = imagePresetById(provider)?.i2iModel.trim() ?? '';
    final i2iKnownHere = presetI2i.isNotEmpty && oldI2i == presetI2i;
    final clearI2i = oldI2i.isNotEmpty && !sameFamily && !i2iKnownHere;
    // 皮肤生成模型：按扩写模型表的供应商归属判；`custom` 不在表里，视作
    // 「认不出家门」，除同家外一律清（与设置页口径一致）。
    final expandOptions =
        kExpandModelOptions[provider] ?? const <ExpandModelOption>[];
    final expandKnownHere = expandOptions.any((o) => o.model == oldExpand);
    final clearExpand = oldExpand.isNotEmpty && !sameFamily && !expandKnownHere;
    if (clearT2i) imageApiT2iModel = '';
    if (clearI2i) imageApiI2iModel = '';
    if (clearExpand) imageApiExpandModel = '';
    return (clearT2i || clearI2i || clearExpand)
        ? SkinModelReset(
            provider: provider,
            t2i: clearT2i ? oldT2i : '',
            i2i: clearI2i ? oldI2i : '',
            expand: clearExpand ? oldExpand : '',
          )
        : const SkinModelReset.none();
  }

  /// 启动加载时被清空、等待 UI 提示的一次性记录；消费后清空。
  ///
  /// 只在 `loadFrom` 里被写入（设置页里的切换有自己的 SnackBar 提示），
  /// 由启动流程交给主界面写日志并弹警告 —— 不落盘、不参与请求。
  SkinModelReset pendingSkinModelReset = const SkinModelReset.none();

  /// 记下某家这次用的皮肤模型；三个槽全空 = 用户显式清空这家，删记录。
  ///
  /// 两处调用：落盘前按当前供应商记一次（[saveConfig]），以及离开某一家时
  /// 先记一次（设置页切供应商，防止刚选完、防抖还没落盘就被清掉）。
  void rememberSkinModels(
    String provider, {
    String t2i = '',
    String i2i = '',
    String expand = '',
  }) {
    final key = provider.trim();
    if (key.isEmpty) return;
    final rec = SkinModelRec(
      t2i: t2i.trim(),
      i2i: i2i.trim(),
      expand: expand.trim(),
    );
    if (rec.isEmpty) {
      skinModelMemory.remove(key);
    } else {
      skinModelMemory[key] = rec;
    }
  }

  /// 取走并清空一次性记录。
  SkinModelReset takePendingSkinModelReset() {
    final r = pendingSkinModelReset;
    pendingSkinModelReset = const SkinModelReset.none();
    return r;
  }

  // 词库页：排序与类型筛选
  String glossarySort = 'enAsc';
  String glossaryTypeFilter = 'all';
  // 汉化工坊：条目筛选
  String workshopFilter = 'all';

  // ===== 窗口状态：跨会话记住用户上次的窗口位置与尺寸 =====
  // 0 / 0 表示未记录，由启动器居中显示；宽高有值时按记录恢复。
  double windowX = 0;
  double windowY = 0;
  double windowWidth = 0;
  double windowHeight = 0;
  bool windowMaximized = false;

  // 硬编码 tab：跨扫描持久化的「忽略清单」（用户手动取消勾选的误报项）
  Set<String> ignoredHardcoded = {};
  // 硬编码 tab 自己上次选择的 jar（与单文件 tab 的 lastJarPath 分开）
  String lastHardcodedJarPath = '';

  // 首次启动引导是否已展示过。老配置里没有此键 → 默认 false，升级后展示一次。
  bool hasSeenWelcome = false;

  /// 工作台卡片布局（显隐 + 顺序），与 config.json 一起持久化。
  DashboardLayout dashboardLayout = DashboardLayout.defaults();

  /// 用户保存的命名布局预设；内置三套预设不写盘，需要通过 [applyDashboardPreset] 应用。
  List<DashboardPreset> dashboardPresets = <DashboardPreset>[];

  void applyDashboardPreset(String name) {
    final preset = dashboardPresets.cast<DashboardPreset?>().firstWhere(
      (p) => p?.name == name,
      orElse: () => null,
    );
    final target =
        preset ??
        builtinDashboardPresets().cast<DashboardPreset?>().firstWhere(
          (p) => p?.name == name,
          orElse: () => null,
        );
    if (target != null) {
      dashboardLayout = DashboardLayout(
        order: target.layout.order,
        hidden: target.layout.hidden,
      );
    }
  }
}
