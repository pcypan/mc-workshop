// 全局配置模型：路径、后端、引擎、词库开关、主题壁纸。
// 纯 Dart（仅 dart:io/dart:convert + core 模块），与 Flutter 解耦以便单测。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'api_key_placeholder.dart';
import 'async_env.dart';
import 'backend_factory.dart';
import 'dashboard_layout.dart'
    show DashboardLayout, DashboardPreset, builtinDashboardPresets;
import 'engines.dart';
import 'glossary.dart';
import 'glossary_audit.dart';
import 'image_api.dart' show imagePresetById, kT2iModelOptions, T2iModelOption;
import 'jar_utils.dart' show JarBackupMode;
import 'prompt_expander.dart' show ExpandModelOption, kExpandModelOptions;
import 'safe_fs.dart';
import 'target_language.dart';
import 'update_checker.dart' show kDefaultDownloadUrl, kDefaultUpdateUrl;

/// 与 pubspec.yaml 的 version 保持一致（标题栏徽标 / 诊断信息用）。
const String kAppVersionShort = '1.10.36';

/// 启动时路径归一化的结果（两步各自的改动条数）。
class PathNormalizeResult {
  final int relocated;
  final int dropped;
  const PathNormalizeResult(this.relocated, this.dropped);
  bool get changed => relocated > 0 || dropped > 0;
}

/// 旧空目录清理结果：被删的目录和原因日志。
class EmptyDirCleanupResult {
  final List<String> removed;
  final List<String> logs;
  const EmptyDirCleanupResult({this.removed = const [], this.logs = const []});
  bool get changed => removed.isNotEmpty;
}

/// 清理「已知旧空壳目录」。
///
/// 白名单式——只处理 [candidates] 里明确列出的旧路径，不递归删任意空目录。
/// 一个候选只有同时满足才删：
/// 1. 目录存在；
/// 2. 递归后 0 个文件（允许嵌套空子目录，一并删除）；
/// 3. [referencedPaths] 里没有任何路径等于它或位于它之下（无配置引用）。
///
/// 任一候选不满足就静默跳过，不抛异常。纯 Dart，便于单测。
EmptyDirCleanupResult cleanEmptyLegacyDirs(
  Iterable<String> candidates,
  Iterable<String> referencedPaths,
) {
  final removed = <String>[];
  final logs = <String>[];
  final refs = referencedPaths
      .map((p) => p.trim().replaceAll('\\', '/'))
      .where((p) => p.isNotEmpty)
      .toList();
  for (final raw in candidates) {
    final dirPath = raw.trim();
    if (dirPath.isEmpty) continue;
    final dir = Directory(dirPath);
    if (!dir.existsSync()) continue;
    // 2. 递归计数：只要有任一文件就不碰。
    var hasFile = false;
    try {
      for (final ent in dir.listSync(recursive: true, followLinks: false)) {
        if (ent is File) {
          hasFile = true;
          break;
        }
      }
    } catch (_) {
      // 枚举失败（权限/占用）→ 保守跳过，不删。
      continue;
    }
    if (hasFile) continue;
    // 3. 无配置引用：没有引用等于该目录或以它为前缀。
    final norm = dirPath.replaceAll('\\', '/');
    final referenced = refs.any((r) {
      final rLower = r.toLowerCase();
      final nLower = norm.toLowerCase();
      return rLower == nLower || rLower.startsWith('$nLower/');
    });
    if (referenced) continue;
    try {
      dir.deleteSync(recursive: true);
      removed.add(dirPath);
      logs.add('已清理旧空目录：$dirPath（无文件、无配置引用）');
    } catch (_) {
      // 删除失败（占用/权限）静默跳过，不影响启动。
    }
  }
  return EmptyDirCleanupResult(removed: removed, logs: logs);
}

/// 「换供应商后皮肤相关模型被清空」的一次性记录。
///
/// 启动加载时 `normalizeImageProvider` 也会做同样的减法（老配置 / 手工改
/// config.json / 上次切供应商时程序没来得及落盘），但它没有设置页那套
/// SnackBar。为了让「模型怎么被清空了」可感知，把清掉的字段原样记下来，
/// 由启动流程写日志并弹一条警告，而不是静默重置用户的配置。
class SkinModelReset {
  const SkinModelReset({
    required this.provider,
    required this.t2i,
    required this.i2i,
    required this.expand,
    this.restored = false,
  });

  const SkinModelReset.none()
    : provider = '',
      t2i = '',
      i2i = '',
      expand = '',
      restored = false;

  /// `true` = 这次不是清空，而是把这家上次用的模型恢复了。
  ///
  /// 复用同一个记录类型是因为两者都是「供应商变更导致的槽位变化」，消息却
  /// 相反（一个说「已清空，请重选」，一个说「已恢复，不用重选」），必须能分开。
  final bool restored;

  /// 清空后对齐到的供应商（'' = 翻译接口还没填地址）。
  final String provider;
  final String t2i;
  final String i2i;

  /// 皮肤生成模型（`imageApiExpandModel`）被清掉的旧值，空串 = 没动。
  final String expand;

  bool get isEmpty => t2i.isEmpty && i2i.isEmpty && expand.isEmpty;

  /// 多次清空合并成一条：字段取「先记下的非空值」，供应商取最新的。
  ///
  /// `loadFrom` 与 `saveConfig` 都会做减法，一次启动里可能连着清两次；合并
  /// 是为了不覆盖掉先清掉的那个名字（用户看到的是「到底丢了哪些」）。
  SkinModelReset merge(SkinModelReset other) => SkinModelReset(
    provider: other.provider.isNotEmpty ? other.provider : provider,
    t2i: t2i.isNotEmpty ? t2i : other.t2i,
    i2i: i2i.isNotEmpty ? i2i : other.i2i,
    expand: expand.isNotEmpty ? expand : other.expand,
  );

  /// 这家供应商到底卖不卖生图（不在清单里 / 清单为空 = 不支持）。
  bool get _providerSellsImages =>
      imagePresetById(provider) != null &&
      (kT2iModelOptions[provider] ?? const <T2iModelOption>[]).isNotEmpty;

  /// 用户能看懂的家名：内部 id `custom` 不能直接怼到脸上。
  String get _providerLabel {
    if (provider.isEmpty) return '';
    final preset = imagePresetById(provider);
    if (preset != null) return preset.label;
    return provider == 'custom' ? '自定义网关' : provider;
  }

  /// 给用户看的一句话：说清改了哪些槽、现在归哪家、去哪里重选。
  ///
  /// 分三种收尾，因为「去哪儿重选」的答案不一样：
  /// - 接口地址还没填：先补地址；
  /// - 这家不卖生图（如 DeepSeek 官方）：图像模型留空就是终态，别叫用户去
  ///   找不存在的东西，说清「皮肤仍能出」；
  /// - 其余：去设置页两个下拉里重选。
  String get message {
    final parts = <String>[
      if (t2i.isNotEmpty || i2i.isNotEmpty) '皮肤图像模型',
      if (expand.isNotEmpty) '皮肤生成模型',
    ];
    final which = parts.isEmpty ? '' : parts.join('与');
    // 恢复：不用重选，只要告诉用户「回来的还是你上次那套」。
    if (restored) {
      final names = <String>[
        if (expand.isNotEmpty) '生成模型 $expand',
        if (t2i.isNotEmpty) '图像模型 $t2i',
      ];
      return '检测到供应商变更：已恢复 $_providerLabel 上次用的皮肤模型'
          '（${names.join('、')}），不需要重新选择。';
    }
    if (provider.isEmpty) {
      return '检测到供应商变更：$which 已清空（当前翻译接口还没填地址），'
          '填写地址后到「设置 → 皮肤模型」的皮肤相关下拉里重新选择。';
    }
    if (!_providerSellsImages) {
      return '检测到供应商变更：$which 已清空（当前翻译供应商为 $_providerLabel，'
          '这家不提供生图接口）。图像模型留空即可，皮肤仍由配方模型出配方、'
          '本地渲染，照常能生成；要开图像取色请把翻译接口换一家。';
    }
    return '检测到供应商变更：$which 已清空（当前翻译供应商为 $_providerLabel），'
        '请到「设置 → 皮肤模型」的皮肤相关下拉里重新选择。';
  }
}

/// 某一家供应商上次用过的皮肤模型（三个槽原样存，空串 = 那槽没配）。
///
/// 只做「记住/恢复」，不参与请求；字段与 `AppConfig` 的同名配置一一对应，
/// 避免再引入第三套命名。
class SkinModelRec {
  const SkinModelRec({this.t2i = '', this.i2i = '', this.expand = ''});

  final String t2i;
  final String i2i;
  final String expand;

  bool get isEmpty => t2i.isEmpty && i2i.isEmpty && expand.isEmpty;

  Map<String, String> toJson() => {'t2i': t2i, 'i2i': i2i, 'expand': expand};

  static SkinModelRec fromJson(Object? raw) {
    if (raw is! Map) return const SkinModelRec();
    String read(String k) {
      final v = raw[k];
      return v is String ? v.trim() : '';
    }

    return SkinModelRec(
      t2i: read('t2i'),
      i2i: read('i2i'),
      expand: read('expand'),
    );
  }
}

class AppConfig {
  final String dataDir;
  final String configPath;
  late String glossaryPath;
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
    final byProvider = defaultVisionModelFor(engine.baseUrl);
    if (byProvider.isNotEmpty) return byProvider;
    final m = engine.model.trim();
    return looksMultimodalModel(m) ? m : '';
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

  /// 名字看起来像多模态模型。纯字符串判断，只用于兜底，不断言真实能力。
  static bool looksMultimodalModel(String id) {
    final s = id.toLowerCase();
    if (s.isEmpty) return false;
    if (s.contains('vl-') || s.contains('-vl') || s.contains('vision')) {
      return true;
    }
    return s.contains('omni') ||
        s.contains('gpt-4o') ||
        s.contains('gpt-4.1') ||
        s.contains('gpt-5') ||
        s.contains('glm-4.5v') ||
        s.contains('glm-4v') ||
        s.contains('gemini') ||
        s.contains('claude-3') ||
        s.contains('claude-4');
  }

  /// 按服务商推默认视觉模型。纯函数，便于单测。
  static String defaultVisionModelFor(String baseUrl) {
    final b = baseUrl.trim().toLowerCase();
    if (b.isEmpty) return '';
    if (b.contains('siliconflow')) return 'Qwen/Qwen3-VL-32B-Instruct';
    if (b.contains('dashscope') || b.contains('aliyuncs')) {
      return 'qwen3-vl-plus';
    }
    if (b.contains('bigmodel') || b.contains('zhipu')) return 'glm-4.5v';
    if (b.contains('volces') || b.contains('ark.cn')) {
      return 'doubao-1.5-vision-pro';
    }
    if (b.contains('openai.com')) return 'gpt-4o-mini';
    return '';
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
  String get effectiveImageProvider => imageProviderForBaseUrl(engine.baseUrl);

  /// 按接口地址推图像供应商。纯函数，便于单测。
  ///
  /// 返回 '' 表示还没配地址；'custom' 表示认不出家门的 OpenAI 兼容网关
  /// （按 images/generations 通用风格请求，模型名由用户手填）。
  static String imageProviderForBaseUrl(String baseUrl) {
    final b = baseUrl.trim().toLowerCase();
    if (b.isEmpty) return '';
    if (b.contains('siliconflow')) return 'siliconflow';
    if (b.contains('bigmodel') || b.contains('zhipu')) return 'zhipu';
    if (b.contains('dashscope') || b.contains('aliyuncs')) return 'dashscope';
    if (b.contains('openai.com')) return 'openai';
    if (b.contains('deepseek')) return 'deepseek';
    if (b.contains('volces') || b.contains('ark.cn')) return 'volces';
    return 'custom';
  }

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

  AppConfig({required this.dataDir})
    : configPath = '$dataDir${Platform.pathSeparator}config.json' {
    glossaryPath = defaultGlossaryPath(dataDir);
  }

  static String defaultGlossaryPath(String dataDir) =>
      '$dataDir${Platform.pathSeparator}glossary.json';

  /// 便携数据目录名：与 exe 同级。注意不能用 `data`——那是 Flutter 运行时
  /// 资源目录（app.so / flutter_assets / icudtl.dat），会被覆盖。
  static const portableDirName = 'userdata';

  /// 解析应用数据目录（纯 Dart，便于单测）。
  ///
  /// 优先级：
  /// 1. **便携模式**：exe 同级的 `userdata/` 已有 config.json 或 glossary.json
  ///    → 用它。这样整个安装目录搬到任意盘/任意机器，配置、词库、缓存都跟着走。
  /// 2. 历史 APPDATA 目录（与 PE 版本信息解耦，见下方说明）。
  ///
  /// path_provider_windows 的 `getApplicationSupportDirectory()` 会按 exe 的
  /// VersionInfo 里 **CompanyName\ProductName** 拼目录；Runner.rc 修好中文
  /// 版本资源后，目录会跟着品牌名变，老用户的词库/配置/缓存会静默读不到
  /// （豆包第三次复测 P0）。这里把数据目录与 PE 版本信息彻底解耦：
  /// 优先复用任何一处已有数据的历史目录（只判断、不搬移、不删除）；
  /// 都没有（全新安装）则用纯英文品牌目录 `%APPDATA%\MCWorkshop`
  /// （品牌更名「MC 汉化启动器」后，新装默认路径不再含中文）。
  ///
  /// [exeDir] 可注入以便单测；缺省用当前 exe 所在目录。
  /// 返回空串表示交给调用方用 path_provider 兜底（非 Windows / 无 APPDATA）。
  static String resolveDataDir([Map<String, String>? env, String? exeDir]) {
    final e = env ?? Platform.environment;
    if (!Platform.isWindows && exeDir == null) return '';
    final sep = Platform.pathSeparator;

    // ① 便携模式：exe 同级 userdata 已有配置 → 优先。
    final dir = exeDir ?? _exeDir();
    if (dir.isNotEmpty) {
      final portable = '$dir$sep$portableDirName';
      if (File('$portable${sep}config.json').existsSync() ||
          File('$portable${sep}glossary.json').existsSync()) {
        return portable;
      }
    }

    // ② 历史 APPDATA 目录：优先复用任何一处已有数据的目录。
    final appData = e['APPDATA'];
    if (appData == null || appData.isEmpty) return '';
    final candidates = <String>[
      '$appData${sep}com.example${sep}mc_localizer_flutter', // 老用户主路径
      '$appData${sep}mc_localizer_flutter', // 版本资源读不到时的回退路径
      // 历史品牌名路径（改名前）：这些目录必须保留旧品牌名原样，
      // 否则老用户升级后读不到词库/配置/缓存。
      '$appData${sep}MC 模组汉化器${sep}MC 模组汉化器',
      '$appData${sep}MC 模组工坊${sep}MC 模组工坊',
    ];
    for (final c in candidates) {
      if (File('$c${sep}config.json').existsSync() ||
          File('$c${sep}glossary.json').existsSync()) {
        return c;
      }
    }
    // 全新安装：默认落到纯英文品牌目录 `%APPDATA%\MCWorkshop`，
    // 规避中文 APPDATA 路径在游戏链路（Java/脚本/驱动）里的兼容性隐患。
    return '$appData${sep}MCWorkshop';
  }

  /// 当前可执行文件所在目录（失败返回空串）。
  static String _exeDir() {
    try {
      return File(Platform.resolvedExecutable).parent.path;
    } catch (_) {
      return '';
    }
  }

  /// MC 汉化启动器安装路径（exe 所在目录；便携版即解压根目录）。
  /// [exeDir] 可注入以便单测。
  static String appInstallDir([String? exeDir]) => exeDir ?? _exeDir();

  /// 在安装路径下拼一个默认子目录；安装路径取不到时返回空串，
  /// 让调用方明确提示用户设置，而不是写到相对目录里。
  static String _defaultUnderInstall(String sub, [String? installDir]) {
    final base = appInstallDir(installDir);
    if (base.isEmpty) return '';
    return '$base${Platform.pathSeparator}$sub';
  }

  /// 资源类型对应的标准子目录名。
  static const String modFolder = 'mods';
  static const String resourcePackFolder = 'resourcepacks';
  static const String shaderFolder = 'shaderpacks';
  static const String dataPackFolder = 'datapacks';

  /// 资源获取页下载根目录（不含类型子目录）。
  String resourceDownloadRoot([String? installDir]) {
    final t = resourceDownloadDir.trim();
    return t.isNotEmpty ? t : _defaultUnderInstall('downloads', installDir);
  }

  /// 整合包下载根目录。
  String modpackDownloadRoot([String? installDir]) {
    final t = modpackDownloadDir.trim();
    return t.isNotEmpty ? t : _defaultUnderInstall('modpacks', installDir);
  }

  /// PCL 式统一游戏根：`<安装目录>/.minecraft`。
  ///
  /// 原版版本与整合包都落在 `<根>/versions`，与 PCL 的 `.minecraft` 目录
  /// 语义一致——单一游戏根、按 versions/<实例名> 隔离，不再另设 installed 层。
  static String defaultMinecraftRoot([String? installDir]) =>
      _defaultUnderInstall('.minecraft', installDir);

  /// 整合包安装目录的内置默认值；不读配置字段，供迁移逻辑安全调用。
  static String modpackInstallDefault([String? installDir]) {
    final base = appInstallDir(installDir);
    if (base.isEmpty) return '';
    return '$base${Platform.pathSeparator}.minecraft'
        '${Platform.pathSeparator}versions';
  }

  /// 整合包安装根目录（`<安装目录>/.minecraft/versions`）。
  ///
  /// 下载目录仍单独保留在 `<安装目录>/modpacks`（见 [modpackDownloadRoot]），
  /// 因为它是资源缓存而不是游戏数据，允许玩家单独指定盘符。
  String modpackInstallRoot([String? installDir]) {
    final t = modpackInstallDir.trim();
    if (t.isNotEmpty) return t;
    return modpackInstallDefault(installDir);
  }

  /// 游戏中心默认落点：游戏根（`.minecraft`），其下仍按版本隔离。
  ///
  /// 字段留空时按当前安装目录现算，指望「换安装目录后自动跟随」；
  /// [gameDir] 可注入已探测到的游戏根，取不到就回落 `<安装目录>/.minecraft`。
  String gameCenterRoot([String? gameDir]) {
    final t = gameCenterDownloadDir.trim();
    if (t.isNotEmpty) return t;
    return gameCenterDefault(gameDir);
  }

  /// 不读配置字段的游戏中心默认值（留空时实际生效的那条）。
  static String gameCenterDefault([String? gameDir]) {
    final g = (gameDir ?? '').trim();
    if (g.isNotEmpty) return g;
    return defaultMinecraftRoot(null);
  }

  /// 探测 gameCenterDownloadDir 是否疑似误填（按设计应指向游戏根）。
  ///
  /// 依次看三条证据，命中即可给出建议值（纯探测，是否改由用户决定）：
  /// 1. 值本身穿过 `.minecraft`（`D:\MC\.minecraft\saves`）→ 截到 `.minecraft`；
  /// 2. 值下面就有 `.minecraft` 子目录（`D:\MC` → `D:\MC\.minecraft`）；
  /// 3. 安装目录下的默认游戏根（`<安装根>\.minecraft`）。
  ///
  /// 1、2 都是跨盘安全的：程序装 C:、游戏放 D: 时也能命中。旧实现先做
  /// 「建议值必须同盘」的提前返回，跨盘直接放弃——于是最典型的
  /// 「C 盘装程序 / D 盘放游戏、值填成 D:\MC」永远得不到提示（漏检）。
  /// 第 3 条仍然限定同盘：跨盘把游戏数据搬到程序盘只会更糟。
  static String? gameCenterDirSuspect(String current, [String? installDir]) {
    final t = current.trim();
    if (t.isEmpty) return null;
    final sep = Platform.pathSeparator;

    // 1) 值穿过了 .minecraft：截到该段为止。分隔符归一后再找，索引长度不变。
    final norm = t.replaceAll('/', '\\').toLowerCase();
    final hit = norm.indexOf('\\.minecraft\\');
    if (hit > 0) {
      final root = t.substring(0, hit + '\\.minecraft'.length);
      if (_hasGameData(root)) return root;
    }

    // 已经指向某个游戏根（以 .minecraft 结尾）就不打扰。
    final tail = t.split(sep).where((s) => s.isNotEmpty).toList();
    if (tail.isNotEmpty && tail.last.toLowerCase() == '.minecraft') {
      return null;
    }

    // 2) 值下面就有 .minecraft 子目录：跨盘也成立，是最常见的一种误填。
    final nested = '$t$sep.minecraft';
    if (Directory(nested).existsSync() && _hasGameData(nested)) {
      return nested;
    }

    // 3) 兜底：安装目录下的默认游戏根，仍限定同盘，避免把游戏数据搬盘。
    final installRoot = defaultMinecraftRoot(installDir);
    if (installRoot.isEmpty) return null;
    if (!Directory(installRoot).existsSync()) return null;
    final curDrive = _driveOf(t);
    final sugDrive = _driveOf(installRoot);
    if (curDrive.isNotEmpty &&
        sugDrive.isNotEmpty &&
        curDrive.toLowerCase() != sugDrive.toLowerCase()) {
      return null;
    }
    return installRoot;
  }

  /// 目录里是否真有游戏数据（`versions` 或 `launcher_profiles.json`）。
  ///
  /// 只靠「叫 .minecraft」不够：随便一个空目录也可能叫这名字，建议过去
  /// 等于把用户从错的地方骗到另一个空的地方。
  static bool _hasGameData(String dir) {
    try {
      if (Directory('$dir${Platform.pathSeparator}versions').existsSync()) {
        return true;
      }
      return File('$dir${Platform.pathSeparator}launcher_profiles.json')
          .existsSync();
    } catch (_) {
      return false;
    }
  }

  static String _driveOf(String path) {
    final m = RegExp(r'^[A-Za-z]:').firstMatch(path.trim());
    return m?.group(0) ?? '';
  }

  /// 不读配置字段的资源下载默认根（`<安装目录>/downloads`）。
  static String resourceDownloadDefault([String? installDir]) =>
      _defaultUnderInstall('downloads', installDir);

  /// 不读配置字段的整合包下载默认根（`<安装目录>/modpacks`）。
  static String modpackDownloadDefault([String? installDir]) =>
      _defaultUnderInstall('modpacks', installDir);

  /// 把「已被物化成绝对路径、其实只是默认值」的项还原成空，恢复「留空即跟随」。
  ///
  /// 1.7.35 及更早：首次启动会把空字段填成当时的绝对路径写盘（为了设置页输入框
  /// 不空白），换安装目录后这些值就永远指着旧目录。这里只清两种可以确定是默认值的：
  /// 1. 值恰好等于当前安装目录推导出的默认值；
  /// 2. 值是「另一个安装根 + 标准子路径」，且那个根下确实还留着本程序
  ///    （`mc_localizer_flutter.exe` 或 `userdata/config.json`）。
  ///
  /// 玩家手选到别处的路径不满足任何一条，原样保留。返回被清空的项数。
  int dropMaterializedDefaults({String? installDir, String? gameDir}) {
    final cur = appInstallDir(installDir).trim();
    var dropped = 0;

    void drop(String current, void Function(String) assign, List<String> tail) {
      final v = current.trim();
      if (v.isEmpty) return;
      final root = _installRootOfDefault(v, tail);
      if (root == null) return;
      if ((cur.isNotEmpty && _samePath(root, cur)) ||
          _hasProgramSignature(root)) {
        assign('');
        dropped++;
      }
    }

    drop(resourceDownloadDir, (v) => resourceDownloadDir = v, ['downloads']);
    drop(modpackDownloadDir, (v) => modpackDownloadDir = v, ['modpacks']);
    drop(modpackInstallDir, (v) => modpackInstallDir = v, [
      '.minecraft',
      'versions',
    ]);

    // 游戏中心存的是游戏根本身，尾巴是 `.minecraft`；等于探测到的游戏根也算默认。
    final gc = gameCenterDownloadDir.trim();
    if (gc.isNotEmpty) {
      final g = (gameDir ?? '').trim();
      final isDetected = g.isNotEmpty && _samePath(gc, g);
      final isDefaultHere = _samePath(gc, defaultMinecraftRoot(installDir));
      if (isDetected || isDefaultHere) {
        gameCenterDownloadDir = '';
        dropped++;
      } else {
        drop(gameCenterDownloadDir, (v) => gameCenterDownloadDir = v, [
          '.minecraft',
        ]);
      }
    }
    return dropped;
  }

  /// 值是「某安装根 + 标准子路径」时，返回那个根；否则 null。
  ///
  /// 只认尾部恰好等于 [tail] 的形态，`E:\my-downloads` 这类自选目录不会命中。
  static String? _installRootOfDefault(String value, List<String> tail) {
    var raw = value.trim();
    final sep = Platform.pathSeparator;
    while (raw.length > 1 && (raw.endsWith('/') || raw.endsWith(sep))) {
      raw = raw.substring(0, raw.length - 1);
    }
    final norm = raw.replaceAll('\\', '/').toLowerCase();
    final suffix = '/${tail.join('/').toLowerCase()}';
    if (!norm.endsWith(suffix)) return null;
    var root = raw.substring(0, raw.length - suffix.length);
    while (root.length > 1 && (root.endsWith('/') || root.endsWith(sep))) {
      root = root.substring(0, root.length - 1);
    }
    return root.isEmpty ? null : root;
  }

  /// 该目录是否还留着本程序的痕迹（用来区分「别的安装根」与玩家自选目录）。
  static bool _hasProgramSignature(String root) {
    final sep = Platform.pathSeparator;
    try {
      if (File('$root${sep}mc_localizer_flutter.exe').existsSync()) return true;
      if (File('$root${sep}userdata${sep}config.json').existsSync()) {
        return true;
      }
    } catch (_) {
      // 权限不足等异常一律当作没有痕迹，宁可不动配置。
    }
    return false;
  }

  /// 路径等价比较（忽略尾斜杠与大小写），供 UI 判断「输入框里还是默认值」。
  static bool samePath(String a, String b) => _samePath(a, b);

  /// 把旧版物化进配置的整合包安装路径迁到 PCL 式统一游戏根。
  ///
  /// 历史上有两代旧默认值：
  /// - v1.7.2 之前：`<安装目录>/installed`；
  /// - v1.7.3～1.7.6：`<安装目录>/.minecraft/installed`。
  ///
  /// 1.7.7 起整合包和原版共用 `<安装目录>/.minecraft/versions`，这里把
  /// **恰好等于上述旧默认值**的配置迁过去；玩家自己改过的任何路径都不动。
  /// 返回是否改动。
  ///
  /// 注意不能调用 [modpackInstallRoot]：那个 getter 会先读本字段（此时还是
  /// 旧值）并直接返回，导致「新路径 == 旧值」、迁移永远不触发。
  ///
  /// [installDir] 可注入以便单测。
  bool migrateLegacyModpackInstallDir([String? installDir]) {
    final base = appInstallDir(installDir);
    if (base.isEmpty) return false;
    final current = modpackInstallDir.trim();
    if (current.isEmpty) return false; // 留空走新默认，不需要迁移
    final newPath = modpackInstallDefault(installDir);
    if (newPath.isEmpty || _samePath(current, newPath)) return false;
    final legacyRoots = <String>{
      '$base${Platform.pathSeparator}installed',
      '$base${Platform.pathSeparator}.minecraft'
          '${Platform.pathSeparator}installed',
    };
    if (legacyRoots.any((p) => _samePath(current, p))) {
      modpackInstallDir = newPath;
      return true;
    }
    return false;
  }

  /// 旧品牌安装根目录名（改名前用过）：配置里物化的绝对路径可能还指着它们。
  static const List<String> legacyBrandTokens = ['MC 模组工坊', 'MC 模组汉化器'];

  /// 把两套搬迁收成一个调用点：先搬旧安装根的绝对路径，再清空物化默认值。
  ///
  /// 顺序有依赖——relocate 把旧根路径改成当前根后，drop 才能认出
  /// 「其实等于当前默认值」并清空；反过来先 drop 会漏掉这批。
  /// 旧的 [relocateLegacyRootPaths] / [dropMaterializedDefaults] 保留为
  /// 薄包装，测试无需大改。
  PathNormalizeResult normalizeInstallPaths({
    String? installDir,
    String? gameDir,
  }) {
    final relocated = relocateLegacyRootPaths(installDir);
    final dropped = dropMaterializedDefaults(
      installDir: installDir,
      gameDir: gameDir,
    );
    return PathNormalizeResult(relocated, dropped);
  }

  /// 把「旧安装根下的绝对路径」整体搬到当前安装根。
  ///
  /// 场景：用户把程序从 `D:\MC 模组工坊` 搬到 `D:\MCWorkshop`（或重装到新目录），
  /// 配置里物化过的下载/安装/输出路径仍是旧绝对路径，而旧目录往往已被搬空——
  /// 界面显示旧名字、点下载落进空目录、整合包版本列表空白。
  ///
  /// 只处理**路径里含旧品牌目录名**的项：把该前缀换成当前安装根，其余子路径原样
  /// 保留；玩家自己选到别的盘符、不含旧品牌名的路径一律不动。返回改动条数。
  int relocateLegacyRootPaths([String? installDir]) {
    final base = appInstallDir(installDir).trim();
    if (base.isEmpty) return 0;
    // 当前安装根自己就带旧品牌名时不做替换，否则会无限自我拼接。
    final lowerBase = base.toLowerCase();
    if (legacyBrandTokens.any((t) => lowerBase.contains(t.toLowerCase()))) {
      return 0;
    }
    var changed = 0;
    void fix(String current, void Function(String) assign) {
      final next = _relocateLegacyRoot(current, base);
      if (next != null && next != current) {
        assign(next);
        changed++;
      }
    }

    fix(resourceDownloadDir, (v) => resourceDownloadDir = v);
    fix(modpackDownloadDir, (v) => modpackDownloadDir = v);
    fix(modpackInstallDir, (v) => modpackInstallDir = v);
    fix(gameCenterDownloadDir, (v) => gameCenterDownloadDir = v);
    fix(workshopOutputDir, (v) => workshopOutputDir = v);
    return changed;
  }

  /// 单个路径的搬迁：命中旧品牌目录名才返回新值，否则返回 null。
  static String? _relocateLegacyRoot(String value, String base) {
    final v = value.trim();
    if (v.isEmpty) return null;
    final lower = v.toLowerCase();
    for (final token in legacyBrandTokens) {
      final idx = lower.indexOf(token.toLowerCase());
      if (idx < 0) continue;
      final sep = Platform.pathSeparator;
      final root = v.substring(0, idx + token.length);
      // 旧根之后必须紧跟分隔符或就此结束，避免把 `MC 模组工坊备份` 误当旧根。
      final rest = v.substring(idx + token.length);
      if (rest.isNotEmpty && !rest.startsWith('/') && !rest.startsWith(sep)) {
        return null;
      }
      if (_samePath(root, base)) return null;
      return '$base$rest';
    }
    return null;
  }

  /// 路径等价比较：忽略尾部斜杠与大小写（Windows 路径不区分大小写）。
  static bool _samePath(String a, String b) {
    String norm(String p) {
      var s = p.trim().replaceAll('\\', '/');
      while (s.length > 1 && s.endsWith('/')) {
        s = s.substring(0, s.length - 1);
      }
      return s.toLowerCase();
    }

    return norm(a) == norm(b);
  }

  /// 启动时把「实际生效」的下载/安装目录在磁盘上建好（幂等，失败不影响启动）。
  ///
  /// 只创建安装路径相关的目录：资源获取的四个类型子目录、整合包下载目录、
  /// 整合包安装目录。游戏中心默认落在「该游戏版本目录」，属于玩家游戏数据，
  /// 由启动器自己管理，这里不预先创建，避免污染游戏目录。
  ///
  /// [installDir] 可注入以便单测；[onError] 收到不合法路径或创建失败的原因。
  /// 返回本次新建的目录数（已存在的不计）。
  int ensureDefaultDownloadDirs({
    String? installDir,
    void Function(String)? onError,
  }) {
    final sep = Platform.pathSeparator;
    final resRoot = resourceDownloadRoot(installDir);
    final packRoot = modpackDownloadRoot(installDir);
    final installRoot = modpackInstallRoot(installDir);
    final mcRoot = defaultMinecraftRoot(installDir);
    final paths = <String>[
      // PCL 式统一游戏根：安装目录下自带一个 .minecraft，原版/整合包都往里放。
      if (mcRoot.isNotEmpty) mcRoot,
      if (resRoot.isNotEmpty) ...[
        '$resRoot$sep$modFolder',
        '$resRoot$sep$resourcePackFolder',
        '$resRoot$sep$shaderFolder',
        '$resRoot$sep$dataPackFolder',
      ],
      if (packRoot.isNotEmpty) packRoot,
      if (installRoot.isNotEmpty) installRoot,
    ];
    var created = 0;
    for (final p in paths) {
      // 拒绝相对路径，免得在进程工作目录里意外建出一堆文件夹。
      final absolute =
          p.startsWith(sep) ||
          (p.length >= 3 && p[1] == ':' && (p[2] == sep || p[2] == '/'));
      if (!absolute) {
        onError?.call('不是绝对路径，已跳过自动创建：$p');
        continue;
      }
      try {
        final d = Directory(p);
        if (!d.existsSync()) {
          d.createSync(recursive: true);
          created++;
        }
      } catch (e) {
        onError?.call('无法创建目录 $p：$e');
      }
    }
    return created;
  }

  /// 确保数据目录存在（写 config / 词库 / 缓存前调用）。
  static void ensureDataDir(String dataDir) {
    if (dataDir.isEmpty) return;
    try {
      final d = Directory(dataDir);
      if (!d.existsSync()) d.createSync(recursive: true);
    } catch (_) {}
  }

  /// 翻译缓存的配置指纹：任何会改变译文的因素变化时都换一个缓存文件，
  /// 避免「切成日文 / 换模型 / 改提示词」后仍命中旧配置的译文（缓存串味）。
  /// 纳入：后端、模型、接口地址、目标语言、系统提示词、上下文提示词开关、
  /// 模糊模式。不纳入 API Key（Key 变化不该让已翻过的文案重翻）。
  String get cacheFingerprint {
    final raw = [
      backendKindName(backend),
      engine.model,
      engine.baseUrl,
      normalizeTargetLanguage(engine.targetLanguage),
      engine.systemPrompt,
      useContextPrompt.toString(),
      fuzzyTermMode,
    ].join('\u001f');
    return sha1.convert(utf8.encode(raw)).toString().substring(0, 12);
  }

  /// 缓存文件路径按配置指纹分区：老版本固定的 translate_cache.json 不再使用，
  /// 旧缓存自然隔离（不会被新配置误命中），也无需迁移/删除旧文件。
  String get cachePath =>
      '$dataDir${Platform.pathSeparator}translate_cache_$cacheFingerprint.json';

  /// 清空当前配置分区的翻译缓存（设置页「清除翻译缓存」入口调用）。
  /// 返回是否成功删除（文件本就不存在也算成功）。
  bool clearTranslationCache() {
    if (!File(cachePath).existsSync()) return true;
    // 删不掉不能报成功：用户会以为缓存已清，实际下一轮还在命中旧译文。
    return deleteFileVerified(cachePath) == DeleteOutcome.deleted;
  }

  /// 翻译时实际生效的术语表（内置 + 用户，去掉忽略）。
  ///
  /// 实测（内置 46 万 + 用户 18.3 万条）：合并复制约 1.1s，紧接着模糊索引重建
  /// 再约 0.8s；旧实现每次访问都重新合并，扫描 Mod、开始翻译、一键汉化各调一次，
  /// 主 isolate 会反复冻结近 2 秒，表现出来就是切页时窗口「未响应」。
  /// 这里按内容指纹缓存合并结果：命中时只剩 ~11ms 的指纹遍历，且模糊索引按
  /// Map 实例 identity 缓存，也能稳定复用。
  Map<String, String>? _effectiveGlossaryCache;
  int _effectiveGlossaryFingerprint = 0;
  Future<void>? _glossaryWarm;
  // 术语索引增量合并缓存：每次翻译收尾 mergeBackGlossary 都重建 18 万条索引
  // （约 130ms）。缓存按内容指纹校验，命中时只把本次新词增量写入索引。
  Map<String, String>? _termIndexCache;
  int _termIndexFingerprint = 0;

  /// 启动后在后台预先合并生效词库（内置五层 + 用户词 - 忽略）。
  ///
  /// 内置五层预合并首次构建约 0.8~1.0s，叠加用户词约 0.2s，放主线程会让
  /// 首次扫描/翻译时窗口冻结一秒多。这里丢给后台 isolate，主 isolate 只在
  /// 结果回来时接收一次拷贝（实测 62 万条约 85ms），之后直接命中缓存。
  void prewarmEffectiveGlossary() {
    if (!useBuiltinGlossary) return;
    _glossaryWarm ??= _warmEffectiveGlossary();
  }

  Future<void> _warmEffectiveGlossary() async {
    final fp = _glossaryFingerprint();
    try {
      final merged = await getEffectiveGlossaryInIsolate(
        glossary,
        ignore: glossaryIgnore,
      );
      // 后台合并期间词库又被改动（用户编辑 / 翻译自学习）：指纹对不上就丢弃，
      // 绝不把旧结果写进缓存。
      if (_glossaryFingerprint() == fp) {
        _effectiveGlossaryCache = merged;
        _effectiveGlossaryFingerprint = fp;
      }
    } catch (_) {
      // 预热失败不影响功能：后续同步访问会走原来的主线程合并。
    }
  }

  /// 等待后台预热完成后取生效词库（供扫描 / 翻译等可 await 的路径使用）。
  ///
  /// 与同步 [effectiveGlossary] 的区别：缓存未命中时不在主线程合并，而是
  /// 在后台 isolate 里合并，主线程只承担一次回传拷贝。
  Future<Map<String, String>> effectiveGlossaryAsync() async {
    final warm = _glossaryWarm;
    if (warm != null) await warm;
    if (!useBuiltinGlossary) return glossary;
    final fp = _glossaryFingerprint();
    final cached = _effectiveGlossaryCache;
    if (cached != null && _effectiveGlossaryFingerprint == fp) return cached;
    final merged = await getEffectiveGlossaryInIsolate(
      glossary,
      ignore: glossaryIgnore,
    );
    if (_glossaryFingerprint() == fp) {
      _effectiveGlossaryCache = merged;
      _effectiveGlossaryFingerprint = fp;
      return merged;
    }
    // 合并期间词库又变了（极少见）：按最新状态同步兜底。
    return effectiveGlossary;
  }

  /// 用户词库 + 忽略集的廉价内容指纹（FNV 风格累加，只读不拷贝）。
  int _glossaryFingerprint() {
    var h = 0xcbf29ce484222325;
    for (final e in glossary.entries) {
      h ^= e.key.hashCode;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
      h ^= e.value.hashCode;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    for (final k in glossaryIgnore) {
      h ^= k.hashCode;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    h ^= useBuiltinGlossary ? 1 : 0;
    return h;
  }

  Map<String, String> get effectiveGlossary {
    if (!useBuiltinGlossary) return glossary;
    final fp = _glossaryFingerprint();
    final cached = _effectiveGlossaryCache;
    if (cached != null && _effectiveGlossaryFingerprint == fp) return cached;
    final merged = getEffectiveGlossary(glossary, ignore: glossaryIgnore);
    _effectiveGlossaryCache = merged;
    _effectiveGlossaryFingerprint = fp;
    return merged;
  }

  /// 仅在缓存当前有效时同步返回生效词库，未命中返回 null（不在主线程合并）。
  ///
  /// 供「点击后必须同步恢复」的路径使用：命中时零等待，未命中再走
  /// [effectiveGlossaryAsync] 到后台 isolate 合并，避免主线程冻结一秒多。
  Map<String, String>? get warmEffectiveGlossary {
    if (!useBuiltinGlossary) return glossary;
    final fp = _glossaryFingerprint();
    final cached = _effectiveGlossaryCache;
    if (cached != null && _effectiveGlossaryFingerprint == fp) return cached;
    return null;
  }

  /// 模糊替换参与的词条类型；null = 全部（默认，等价于旧行为）。
  Set<GlossaryTermType>? get fuzzyTermTypes => switch (fuzzyTermMode) {
    'phrase' => {GlossaryTermType.phrase},
    'word' => {GlossaryTermType.word},
    _ => null,
  };

  /// 打包层用的备份模式；老 config.json 没这个键时默认 copyDisabled。
  JarBackupMode get jarBackupMode => backupMode == 'disable'
      ? JarBackupMode.disableOriginal
      : JarBackupMode.copyDisabled;

  /// 是否输出标准资源包（非就地改写 JAR）。
  bool get useResourcePackOutput => outputMode == 'resourcePack';

  /// 逐字段安全读取：单个字段类型错误只让该字段回退默认值，
  /// 不再因为一处坏数据中断后面所有字段（含词库/引擎设置）。
  static String _str(Map<String, dynamic> d, String key, [String def = '']) {
    final v = d[key];
    return v is String ? v : def;
  }

  static bool _bool(Map<String, dynamic> d, String key, [bool def = false]) {
    final v = d[key];
    return v is bool ? v : def;
  }

  static int _int(Map<String, dynamic> d, String key, [int def = 0]) {
    final v = d[key];
    if (v is int) return v;
    if (v is num) return v.toInt();
    return def;
  }

  static double _double(Map<String, dynamic> d, String key, [double def = 0]) {
    final v = d[key];
    if (v is num) return v.toDouble();
    return def;
  }

  static Set<String> _strSet(Map<String, dynamic> d, String key) {
    final v = d[key];
    if (v is! List) return const <String>{};
    return {for (final i in v) '$i'};
  }

  /// 从文件加载配置；[dataDir] 为应用数据目录。损坏文件静默回退默认值。
  static AppConfig loadFrom(String dataDir) {
    final cfg = AppConfig(dataDir: dataDir);
    try {
      if (File(cfg.configPath).existsSync()) {
        final decoded = jsonDecode(File(cfg.configPath).readAsStringSync());
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('config.json 顶层不是对象');
        }
        final data = decoded;
        cfg.useFuzzy = _bool(data, 'useFuzzy', true);
        cfg.useCache = _bool(data, 'useCache', true);
        cfg.mergeBack = _bool(data, 'mergeBack', true);
        cfg.useOnlineDict = _bool(data, 'useOnlineDict', true);
        cfg.fuzzyTermMode = _str(data, 'fuzzyTermMode', 'all');
        cfg.localizeBackToOriginal = _bool(data, 'localizeBackToOriginal');
        cfg.backupMode = _str(data, 'backupMode', 'copy');
        cfg.showPreview = _bool(data, 'showPreview', true);
        final savedOutputMode = _str(data, 'outputMode', 'inPlace');
        cfg.outputMode = savedOutputMode == 'resourcePack'
            ? 'resourcePack'
            : 'inPlace';
        cfg.lastJarPath = _str(data, 'lastJarPath');
        cfg.themeMode = _str(data, 'themeMode', 'system');
        cfg.accentColor = _str(data, 'accentColor', 'blue');
        cfg.accentCustomHex = _str(data, 'accentCustomHex');
        cfg.surfaceColor = _str(data, 'surfaceColor', 'cool');
        cfg.surfaceCustomHex = _str(data, 'surfaceCustomHex');
        final savedLanMode = _str(data, 'lanAddressMode', 'auto');
        cfg.lanAddressMode =
            const {'auto', 'proxy', 'easytier', 'lan'}.contains(savedLanMode)
            ? savedLanMode
            : 'auto';
        // 旧版 natural 是固定色号；迁移到 auto 让文字色跟随底色反相。
        final savedText = _str(data, 'textColor', 'auto');
        cfg.textColor = savedText == 'natural' ? 'auto' : savedText;
        cfg.wallpaperPath = _str(data, 'wallpaperPath');
        // 旧配置无此字段时回退 0.18（历史固定遮罩），并 clamp 防越界。
        cfg.wallpaperOpacity = _double(
          data,
          'wallpaperOpacity',
          0.18,
        ).clamp(0.0, 1.0);
        cfg.uiTextScale = _double(data, 'uiTextScale', 1.0).clamp(0.85, 1.3);
        cfg.uiCardRadius = _double(data, 'uiCardRadius', 12).clamp(6.0, 20.0);
        // 空值回退到内置默认地址，保证开箱即用；用户填过自定义地址则沿用。
        final savedUrl = _str(data, 'updateUrl').trim();
        cfg.updateUrl = savedUrl.isEmpty ? kDefaultUpdateUrl : savedUrl;
        cfg.autoCheckUpdate = _bool(data, 'autoCheckUpdate', true);
        cfg.ignoredUpdateVersion = _str(data, 'ignoredUpdateVersion').trim();
        cfg.maxWorkersMigrated = _bool(data, 'maxWorkersMigrated', false);
        final savedDownload = _str(data, 'downloadUrl').trim();
        cfg.downloadUrl = savedDownload.isEmpty
            ? kDefaultDownloadUrl
            : savedDownload;
        cfg.useBuiltinGlossary = _bool(data, 'useBuiltinGlossary', true);
        cfg.usageStatsEnabled = _bool(data, 'usageStatsEnabled', true);
        cfg.workshopInputDir = _str(data, 'workshopInputDir');
        cfg.workshopOutputDir = _str(data, 'workshopOutputDir');
        cfg.workshopInstanceDir = _str(data, 'workshopInstanceDir');
        cfg.workshopMcVersion = _str(data, 'workshopMcVersion', '1.20.4');
        cfg.workshopTranslateMode = _str(
          data,
          'workshopTranslateMode',
          'append',
        );
        cfg.useTranslationMemory = _bool(data, 'useTranslationMemory', true);
        cfg.preflightSkipLocalized = _bool(
          data,
          'preflightSkipLocalized',
          true,
        );
        cfg.useContextPrompt = _bool(data, 'useContextPrompt', true);
        final rawExtra = _str(data, 'extraApiKeys');
        cfg.extraApiKeys = rawExtra == kKeyPlaceholder ? '' : rawExtra;
        cfg.curseforgeApiKey = _str(data, 'curseforgeApiKey');
        cfg.useDualVerification = _bool(data, 'useDualVerification');
        cfg.verifyModel = _str(data, 'verifyModel');
        final rawVerify = _str(data, 'verifyApiKey');
        cfg.verifyApiKey = rawVerify == kKeyPlaceholder ? '' : rawVerify;
        cfg.verifyBaseUrl = _str(data, 'verifyBaseUrl');
        cfg.backend = backendKindFromName(_str(data, 'backend'));
        cfg.lastHardcodedJarPath = _str(data, 'lastHardcodedJarPath');
        cfg.hasSeenWelcome = _bool(data, 'hasSeenWelcome');
        final dl = data['dashboardLayout'];
        if (dl is Map) {
          cfg.dashboardLayout = DashboardLayout.fromJson(
            Map<String, dynamic>.from(dl),
          );
        }
        final presets = data['dashboardPresets'];
        if (presets is List) {
          cfg.dashboardPresets = presets
              .whereType<Map>()
              .map(
                (e) => DashboardPreset.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList();
        }
        cfg.ignoredHardcoded = _strSet(data, 'ignoredHardcoded');
        cfg.centerKind = _str(data, 'centerKind', 'mod');
        cfg.centerPlatform = _str(data, 'centerPlatform', 'both');
        cfg.centerCategory = _str(data, 'centerCategory');
        cfg.centerVersion = _str(data, 'centerVersion');
        cfg.centerLoader = _str(data, 'centerLoader');
        cfg.centerSort = _str(data, 'centerSort', 'relevance');
        cfg.modpackDownloadDir = _str(data, 'modpackDownloadDir');
        // 新键 gameRootOverride 优先；没有则回落旧键 gameCenterDownloadDir，
        // 保证重命名过渡期两种配置都能读。
        final gcOverride = _str(data, 'gameRootOverride');
        cfg.gameCenterDownloadDir = gcOverride.isNotEmpty
            ? gcOverride
            : _str(data, 'gameCenterDownloadDir');
        cfg.resourceDownloadDir = _str(data, 'resourceDownloadDir');
        cfg.modpackInstallDir = _str(data, 'modpackInstallDir');
        cfg.glossarySort = _str(data, 'glossarySort', 'enAsc');
        cfg.glossaryTypeFilter = _str(data, 'glossaryTypeFilter', 'all');
        cfg.imageApiProvider = _str(data, 'imageApiProvider', 'siliconflow');
        cfg.imageApiBaseUrl = _str(data, 'imageApiBaseUrl');
        cfg.imageApiT2iModel = _str(data, 'imageApiT2iModel');
        cfg.imageApiI2iModel = _str(data, 'imageApiI2iModel');
        cfg.imageApiExpandModel = _str(data, 'imageApiExpandModel');
        final memo = data['skinModelMemory'];
        if (memo is Map) {
          for (final entry in memo.entries) {
            final key = entry.key is String ? (entry.key as String).trim() : '';
            if (key.isEmpty) continue;
            final rec = SkinModelRec.fromJson(entry.value);
            if (!rec.isEmpty) cfg.skinModelMemory[key] = rec;
          }
        }
        cfg.skinVisionModel = _str(data, 'skinVisionModel');
        cfg.skinLookReview = _bool(data, 'skinLookReview', true);
        cfg.skinRepairRound = _bool(data, 'skinRepairRound', true);
        final rawImageKey = _str(data, 'imageApiKey');
        cfg.imageApiKey = rawImageKey == kKeyPlaceholder ? '' : rawImageKey;
        cfg.workshopFilter = _str(data, 'workshopFilter', 'all');
        cfg.windowX = _double(data, 'windowX');
        cfg.windowY = _double(data, 'windowY');
        cfg.windowWidth = _double(data, 'windowWidth');
        cfg.windowHeight = _double(data, 'windowHeight');
        cfg.windowMaximized = _bool(data, 'windowMaximized');

        final customGlossary = _str(data, 'glossaryPath');
        if (customGlossary.isNotEmpty && File(customGlossary).existsSync()) {
          cfg.glossaryPath = customGlossary;
        }
        // 自定义词库路径失效（被移动/删除）时回退到默认位置，
        // 避免「更新/重装后词库看起来被重置」。
        if (!File(cfg.glossaryPath).existsSync()) {
          final def = defaultGlossaryPath(cfg.dataDir);
          if (File(def).existsSync()) cfg.glossaryPath = def;
        }

        final e = cfg.engine;
        // API Key 不再明文存 config.json：值只可能是占位符（新配置）
        // 或老版本残留的明文（启动时由 ApiKeyStore.migrateLegacy 迁移）。
        final rawKey = _str(data, 'openaiKey');
        e.apiKey = rawKey == kKeyPlaceholder ? '' : rawKey;
        e.baseUrl = _str(data, 'openaiBase', 'https://api.openai.com/v1');
        e.model = _str(data, 'openaiModel', 'gpt-4o-mini');
        e.temperature = _double(data, 'temperature', 0.3);
        final rawWorkers = _int(data, 'maxWorkers', 8);
        // 只把旧版本默认串行值 1 一次性迁移到 8；用户手动设的 2~24 保持不动，
        // 迁移标记落盘后连 1 也能作为手动选择保留。
        if (!cfg.maxWorkersMigrated && rawWorkers == 1) {
          e.maxWorkers = 8;
        } else {
          e.maxWorkers = rawWorkers.clamp(1, 24);
        }
        cfg.maxWorkersMigrated = true;
        e.timeoutSeconds = _int(data, 'timeoutSeconds', 120);
        e.systemPrompt = _str(data, 'systemPrompt', defaultSystemPrompt);
        e.targetLanguage = normalizeTargetLanguage(
          _str(data, 'targetLanguage', kDefaultTargetLanguage),
        );

        e.ollamaHost = _str(data, 'ollamaHost', 'http://127.0.0.1:11434');
        e.ollamaModel = _str(data, 'ollamaModel', 'qwen2.5:7b');
        e.baiduAppid = _str(data, 'baiduAppid');
        e.baiduSecret = _str(data, 'baiduSecret');
        e.deeplKey = _str(data, 'deeplKey');
        e.deeplFree = _bool(data, 'deeplFree', true);
        e.myMemoryEmail = _str(data, 'myMemoryEmail');
        e.useMyMemory = _bool(data, 'useMyMemory', true);
        e.useMsEdge = _bool(data, 'useMsEdge');
        e.useGoogle = _bool(data, 'useGoogle');

        cfg.glossaryIgnore = _strSet(data, 'glossaryIgnore');

        // 读完 engine 才能推供应商：把老配置里独立的图像供应商 / 地址 / 模型
        // 对齐到翻译接口（一个真源）。放在最后，保证 engine 已经是最终值。
        //
        // 返回值绝不丢弃：老用户升级后若这里清掉了他的皮肤模型，必须在启动时
        // 提示一句（见 main.dart 的 pendingSkinModelReset 处理），否则就是
        // 「设置怎么被重置了」的静默丢配置。
        cfg.pendingSkinModelReset = cfg.normalizeImageProvider();
      }
    } catch (_) {
      // JSON 完全损坏仍回退全部默认值，保证程序可启动。
    }
    cfg.glossary = loadGlossary(cfg.glossaryPath);
    return cfg;
  }

  /// 保存配置。返回是否成功；失败不再无声无息（调用方可按需提示用户）。
  /// 写入采用「先写 .tmp 再 rename」的原子替换，降低写一半崩溃导致 config
  /// 损坏的概率。
  bool saveConfig() {
    try {
      // 先对齐：interface 只有一份真源，落盘前把「模型属于哪一家」和当前
      // 翻译地址对齐，避免写下一份自相矛盾的配置（跨家的模型名 = 必然 404）。
      //
      // 返回值同样不能丢：手改接口地址（没走设置页那个下拉）时这里也会清
      // 模型，而设置页那条 SnackBar 根本不会触发。留痕到待提示记录里，启动
      // 流程会补一句 —— 「模型怎么没了」必须能问出答案。
      final reset = normalizeImageProvider();
      if (!reset.isEmpty) {
        // 先取走旧的再合并，不把「上一次已经说过的」续进这一次：设置页弹完
        // 提示就取走了它；但如果旧记录没被取走（比如没有设置页的路径），
        // 下一次 saveConfig 会把它原样续回来，设置页就会把一句旧话再弹一遍。
        // 一次调用只对它自己清掉（或恢复）的模型负责。
        final earlier = pendingSkinModelReset;
        pendingSkinModelReset = const SkinModelReset.none();
        pendingSkinModelReset = earlier.merge(reset);
      }
      // 记一笔「这家现在用的是什么」：下次切回来直接恢复，不用重选。
      // 三个槽全空 = 用户显式清空了这家，删记录，避免切换时把它复活。
      rememberSkinModels(
        effectiveImageProvider,
        t2i: imageApiT2iModel,
        i2i: imageApiI2iModel,
        expand: imageApiExpandModel,
      );
      final data = {
        'useFuzzy': useFuzzy,
        'useCache': useCache,
        'mergeBack': mergeBack,
        'useOnlineDict': useOnlineDict,
        'fuzzyTermMode': fuzzyTermMode,
        'localizeBackToOriginal': localizeBackToOriginal,
        'backupMode': backupMode,
        'showPreview': showPreview,
        'outputMode': outputMode,
        'lastJarPath': lastJarPath,
        'themeMode': themeMode,
        'accentColor': accentColor,
        'accentCustomHex': accentCustomHex,
        'surfaceColor': surfaceColor,
        'surfaceCustomHex': surfaceCustomHex,
        'lanAddressMode': lanAddressMode,
        'textColor': textColor,
        'wallpaperPath': wallpaperPath,
        'wallpaperOpacity': wallpaperOpacity,
        'uiTextScale': uiTextScale,
        'uiCardRadius': uiCardRadius,
        'updateUrl': updateUrl,
        'autoCheckUpdate': autoCheckUpdate,
        'ignoredUpdateVersion': ignoredUpdateVersion,
        'maxWorkersMigrated': maxWorkersMigrated,
        'downloadUrl': downloadUrl,
        'usageStatsEnabled': usageStatsEnabled,
        'workshopInputDir': workshopInputDir,
        'workshopOutputDir': workshopOutputDir,
        'workshopInstanceDir': workshopInstanceDir,
        'workshopMcVersion': workshopMcVersion,
        'workshopTranslateMode': workshopTranslateMode,
        'useTranslationMemory': useTranslationMemory,
        'preflightSkipLocalized': preflightSkipLocalized,
        'useContextPrompt': useContextPrompt,
        'extraApiKeys': extraApiKeys.isEmpty ? '' : kKeyPlaceholder,
        'curseforgeApiKey': curseforgeApiKey,
        'useDualVerification': useDualVerification,
        'verifyModel': verifyModel,
        'verifyApiKey': verifyApiKey.isEmpty ? '' : kKeyPlaceholder,
        'verifyBaseUrl': verifyBaseUrl,
        'centerKind': centerKind,
        'centerPlatform': centerPlatform,
        'centerCategory': centerCategory,
        'centerVersion': centerVersion,
        'centerLoader': centerLoader,
        'centerSort': centerSort,
        'modpackDownloadDir': modpackDownloadDir,
        'gameCenterDownloadDir': gameCenterDownloadDir,
        // 双写新键：新版只读新键/旧键兼容，旧版降级仍能读旧键，避免丢设置。
        'gameRootOverride': gameCenterDownloadDir,
        'resourceDownloadDir': resourceDownloadDir,
        'modpackInstallDir': modpackInstallDir,
        'glossarySort': glossarySort,
        'glossaryTypeFilter': glossaryTypeFilter,
        // 图像接口没有自己的地址（恒跟随翻译接口）；供应商这一格记录的是
        // 「图像模型属于哪一家」，用来在换接口后判断模型名是否还有效。
        'imageApiProvider': imageApiProvider,
        'imageApiBaseUrl': '',
        'imageApiT2iModel': imageApiT2iModel,
        'imageApiI2iModel': imageApiI2iModel,
        'imageApiExpandModel': imageApiExpandModel,
        'skinModelMemory': {
          for (final e in skinModelMemory.entries)
            if (!e.value.isEmpty) e.key: e.value.toJson(),
        },
        'skinVisionModel': skinVisionModel,
        'skinLookReview': skinLookReview,
        'skinRepairRound': skinRepairRound,
        // 图像 Key 真实值在凭据库，config.json 只写占位符。
        'imageApiKey': imageApiKey.isEmpty ? '' : kKeyPlaceholder,
        'workshopFilter': workshopFilter,
        'windowX': windowX,
        'windowY': windowY,
        'windowWidth': windowWidth,
        'windowHeight': windowHeight,
        'windowMaximized': windowMaximized,
        'glossaryPath': glossaryPath,
        'useBuiltinGlossary': useBuiltinGlossary,
        'backend': backendKindName(backend),
        // 占位符而非明文：真实 Key 在系统凭据库，config.json 可安全分享/同步。
        'openaiKey': engine.apiKey.isEmpty ? '' : kKeyPlaceholder,
        'openaiBase': engine.baseUrl,
        'openaiModel': engine.model,
        'temperature': engine.temperature,
        'maxWorkers': engine.maxWorkers,
        'timeoutSeconds': engine.timeoutSeconds,
        'systemPrompt': engine.systemPrompt,
        'targetLanguage': normalizeTargetLanguage(engine.targetLanguage),
        'ollamaHost': engine.ollamaHost,
        'ollamaModel': engine.ollamaModel,
        'baiduAppid': engine.baiduAppid,
        'baiduSecret': engine.baiduSecret,
        'deeplKey': engine.deeplKey,
        'deeplFree': engine.deeplFree,
        'myMemoryEmail': engine.myMemoryEmail,
        'useMyMemory': engine.useMyMemory,
        'useMsEdge': engine.useMsEdge,
        'useGoogle': engine.useGoogle,
        'glossaryIgnore': glossaryIgnore.toList(),
        'ignoredHardcoded': ignoredHardcoded.toList(),
        'lastHardcodedJarPath': lastHardcodedJarPath,
        'hasSeenWelcome': hasSeenWelcome,
        'dashboardLayout': dashboardLayout.toJson(),
        'dashboardPresets': [for (final p in dashboardPresets) p.toJson()],
      };
      final content = jsonEncode(data);
      final target = File(configPath);
      final tmp = File('$configPath.tmp');
      try {
        tmp.writeAsStringSync(content);
        // Windows 上 rename 到已存在文件会失败，先删目标再改名为兜底。
        // 删除可能被安全软件静默吞掉——那就直接走下面的覆盖写分支，
        // 不在这里硬 rename（会失败并丢失「已写入 tmp」的机会）。
        if (target.existsSync()) deleteFileVerified(configPath);
        if (!target.existsSync()) {
          tmp.renameSync(configPath);
          // 改名也要复查：确认不了就不算成功。
          if (target.existsSync()) return true;
        }
      } catch (_) {}
      // 原子替换失败则退回直接写入，尽量保住用户设置。
      try {
        target.writeAsStringSync(content);
        deleteFileVerified('$configPath.tmp');
        return target.existsSync();
      } catch (_) {
        return false;
      }
    } catch (_) {
      return false;
    }
  }

  void persistGlossary() {
    saveGlossary(glossaryPath, glossary);
  }

  Future<void> _glossarySaveChain = Future<void>.value();

  /// 词库后台落盘：排序 / 缩进 JSON 编码 / 写盘整段放到后台 isolate。
  ///
  /// 18 万条用户词库同步写盘实测 0.5~0.6s，正好卡在「翻译刚结束、用户想切页」
  /// 的时机。连续触发时按顺序排队，保证后写覆盖先写；返回的 Future 带错误，
  /// 调用方可决定是否提示，链自身不会因一次失败而中断。
  Future<void> persistGlossaryInBackground() {
    final path = glossaryPath;
    final source = glossary;
    final fp = _glossaryFingerprint();
    final next = _glossarySaveChain.then((_) async {
      await runCpuTask(() => saveGlossary(path, source));
      // 写盘期间词库又被改动（比如用户顺手编辑了词条）：补写一次最新内容，
      // 否则这份旧快照落到磁盘会把刚保存的新词条盖回去。
      if (_glossaryFingerprint() != fp) {
        await runCpuTask(() => saveGlossary(path, glossary));
      }
    });
    _glossarySaveChain = next.then<void>((_) {}, onError: (_) {});
    return next;
  }

  /// 把「本次翻译学到的新词」增量并入「我的词库」。
  /// 铁律：只添加词库中尚不存在的键；绝不覆盖用户手工维护/编辑过的词条，
  /// 绝不清空或整体替换词库。返回实际新增条数。
  /// 修复「翻译后 / 更新后词库被重置」——此前调用方直接
  /// `cfg.glossary = result.mergedGlossary` 会整体替换，冲掉用户词条。
  int mergeBackGlossary(Map<String, String> learned) {
    var added = 0;
    final fp = _glossaryFingerprint();
    final cachedIdx = _termIndexCache;
    final idx = (cachedIdx != null && _termIndexFingerprint == fp)
        ? cachedIdx
        : buildTermIndex(glossary);
    learned.forEach((en, zh) {
      final z = zh.trim();
      if (z.isEmpty || en.trim().isEmpty) return;
      final norm = normalizeTermKey(en);
      // 归一化后已存在（含大小写 / 首尾空格变体）→ 不覆盖、也不新增重复键。
      // 铁律不变：用户手工维护过的词条一律不动。
      if (idx.containsKey(norm)) return;
      final key = canonicalTermKey(en);
      glossary[key] = z;
      idx[norm] = key;
      added++;
    });
    if (added > 0 || cachedIdx == null || _termIndexFingerprint != fp) {
      // 索引与词库同步失效前先存下最新指纹：下次翻译收尾命中缓存即可增量，
      // 不必每次都在主线程重建 18 万条索引。
      _termIndexCache = idx;
      _termIndexFingerprint = _glossaryFingerprint();
    }
    return added;
  }

  /// 词库页手动编辑（新增 / 复制为我的 / 导入 / 词库翻译）复用增量术语索引：
  /// 缓存有效时零重建直接返回；失效才重建一次 18 万条索引（约 130ms）。
  /// 调用方用 `upsertTerm` / `upsertTerms(index: ...)` 改完词库后，须调用
  /// [commitGlossaryEdit] 刷新指纹，下一次才能命中缓存。删除 / 清空 / 撤销等
  /// 会删键的操作不要 commit，让指纹自然失效、下次重建，避免索引里残留旧键。
  Map<String, String> beginGlossaryEdit() {
    final fp = _glossaryFingerprint();
    final cachedIdx = _termIndexCache;
    if (cachedIdx != null && _termIndexFingerprint == fp) return cachedIdx;
    final idx = buildTermIndex(glossary);
    _termIndexCache = idx;
    _termIndexFingerprint = fp;
    return idx;
  }

  /// 编辑落库后刷新索引指纹，使后续 [mergeBackGlossary] / [beginGlossaryEdit]
  /// 直接命中缓存。仅用于「索引与词库仍一致」的写入（upsert 系列 / 仅改译文）。
  void commitGlossaryEdit() {
    if (_termIndexCache != null) {
      _termIndexFingerprint = _glossaryFingerprint();
    }
  }
}
