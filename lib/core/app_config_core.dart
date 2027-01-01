// AppConfig 核心：基字段、构造与静态入口（路径默认值、读取/序列化）。
part of 'app_config.dart';

class AppConfig with _AppConfigState, _AppConfigPaths, _AppConfigCache, _AppConfigPersistence {
  @override
  final String dataDir;
  @override
  final String configPath;
  @override
  late String glossaryPath;

  AppConfig({required this.dataDir})
    : configPath = '$dataDir${Platform.pathSeparator}config.json' {
    glossaryPath = defaultGlossaryPath(dataDir);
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
  /// 旧品牌安装根目录名（改名前用过）：配置里物化的绝对路径可能还指着它们。
  static const List<String> legacyBrandTokens = ['MC 模组工坊', 'MC 模组汉化器'];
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
  /// 确保数据目录存在（写 config / 词库 / 缓存前调用）。
  static void ensureDataDir(String dataDir) {
    if (dataDir.isEmpty) return;
    try {
      final d = Directory(dataDir);
      if (!d.existsSync()) d.createSync(recursive: true);
    } catch (_) {}
  }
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
        // 旧版本内置夸克页已失效；旧 GitHub 直链绑定具体版本，发新版后会停在
        // 旧安装包。这些程序自动生成的地址统一迁移到永久 Latest 发布页，
        // 用户自定义的其他下载地址保持不变。
        const legacyDeadDownloadUrls = {
          'https://pan.quark.cn/s/4fd6c99d415d',
          'https://pan.quark.cn/s/fb16fd500374',
        };
        final normalizedDownload = savedDownload.endsWith('/')
            ? savedDownload.substring(0, savedDownload.length - 1)
            : savedDownload;
        final shouldResetDownloadUrl = savedDownload.isEmpty ||
            legacyDeadDownloadUrls.contains(normalizedDownload) ||
            isPinnedOfficialInstallerUrl(savedDownload);
        cfg.downloadUrl =
            shouldResetDownloadUrl ? kDefaultDownloadUrl : savedDownload;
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
}
