// AppConfig 配置读写往返测试：saveConfig → 重新 load 配置一致性。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/api_key_placeholder.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart'
    show kDefaultDownloadUrl, kDefaultUpdateUrl;
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('config_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('saveConfig 写文件后字段完整', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.backend = BackendKind.openai;
    cfg.engine.apiKey = 'sk-test';
    cfg.engine.model = 'gpt-4o-mini';
    cfg.themeMode = 'dark';
    cfg.wallpaperPath = 'C:/wallpaper.png';
    cfg.wallpaperOpacity = 0.65;
    cfg.useFuzzy = false;
    cfg.useCache = false;
    cfg.mergeBack = false;
    cfg.showPreview = false;
    cfg.outputMode = 'resourcePack';
    cfg.glossaryIgnore = {'a', 'b'};
    cfg.ignoredHardcoded = {'x|title|Hello World', 'y|text|Some Stone'};
    cfg.lastHardcodedJarPath = 'D:/mods/demo_zh_cn.jar';
    cfg.workshopInputDir = 'D:/Minecraft/.minecraft';
    cfg.workshopOutputDir = 'D:/Minecraft/zh.zip';
    cfg.workshopInstanceDir = 'D:/Minecraft/.minecraft';
    cfg.workshopMcVersion = '1.20.1';
    cfg.saveConfig();

    expect(File(cfg.configPath).existsSync(), isTrue);
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(data['backend'], 'openai');
    // 明文 Key 绝不落盘：config.json 只写占位符，真实值在系统凭据库。
    expect(data['openaiKey'], kKeyPlaceholder);
    expect(data['openaiKey'], isNot(contains('sk-test')));
    // 图像 API Key 同样不落明文。
    expect(data['imageApiKey'], isNot(contains('sk-image')));
    // 图像供应商由翻译地址推导（默认接口是 OpenAI），不再单独存一家。
    expect(data['imageApiProvider'], 'openai');
    expect(data['imageApiBaseUrl'], '');
    expect(data['openaiModel'], 'gpt-4o-mini');
    expect(data['themeMode'], 'dark');
    expect(data['wallpaperPath'], 'C:/wallpaper.png');
    expect(data['wallpaperOpacity'], 0.65);
    expect(data.containsKey('modsDir'), isFalse);
    expect(data['useFuzzy'], isFalse);
    expect(data['useCache'], isFalse);
    expect(data['mergeBack'], isFalse);
    expect(data['showPreview'], isFalse);
    expect(data['outputMode'], 'resourcePack');
    expect(data['glossaryIgnore'], ['a', 'b']);
    expect(data['ignoredHardcoded'], [
      'x|title|Hello World',
      'y|text|Some Stone',
    ]);
    expect(data['lastHardcodedJarPath'], 'D:/mods/demo_zh_cn.jar');
    expect(data['workshopInputDir'], 'D:/Minecraft/.minecraft');
    expect(data['workshopOutputDir'], 'D:/Minecraft/zh.zip');
    expect(data['workshopInstanceDir'], 'D:/Minecraft/.minecraft');
    expect(data['workshopMcVersion'], '1.20.1');
  });

  test('硬编码忽略清单与上次 jar 重新加载后一致', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.ignoredHardcoded = {'a.json|title|Hello', 'b.snbt|body|World'};
    cfg.lastHardcodedJarPath = 'D:/mods/x.jar';
    cfg.saveConfig();

    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.ignoredHardcoded, {
      'a.json|title|Hello',
      'b.snbt|body|World',
    });
    expect(reloaded.lastHardcodedJarPath, 'D:/mods/x.jar');
  });

  test('图像模型往返一致；供应商与地址由翻译接口决定', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.engine.baseUrl = 'https://open.bigmodel.cn/api/paas/v4';
    cfg.imageApiT2iModel = 'cogview-3-flash';
    cfg.imageApiI2iModel = '';
    cfg.imageApiKey = 'sk-image-secret';
    cfg.saveConfig();

    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.imageApiProvider, 'zhipu');
    expect(reloaded.imageApiBaseUrl, '', reason: '地址恒跟随翻译接口');
    expect(reloaded.imageApiT2iModel, 'cogview-3-flash');
    // 明文 Key 不落盘，load 后为空（真实值由凭据库注入）。
    expect(reloaded.imageApiKey, isEmpty);
    expect(reloaded.effectiveImageProvider, 'zhipu');
    expect(
      reloaded.effectiveImageBaseUrl,
      'https://open.bigmodel.cn/api/paas/v4',
    );
  });

  test('旧配置缺少图像 API 字段时按翻译接口推导，且不启用图像取色', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
    cfg.saveConfig();
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data.remove('imageApiProvider');
    data.remove('imageApiBaseUrl');
    data.remove('imageApiT2iModel');
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.imageApiProvider, 'siliconflow');
    expect(reloaded.imageApiBaseUrl, '');
    expect(reloaded.imageApiT2iModel, '');
    expect(reloaded.effectiveImageProvider, 'siliconflow');
  });

  test('旧配置缺少新字段时回退为空', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.saveConfig();
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data.remove('ignoredHardcoded');
    data.remove('lastHardcodedJarPath');
    data.remove('workshopInputDir');
    data.remove('workshopOutputDir');
    data.remove('workshopInstanceDir');
    data.remove('workshopMcVersion');
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.ignoredHardcoded, isEmpty);
    expect(reloaded.lastHardcodedJarPath, '');
    expect(reloaded.workshopInputDir, '');
    expect(reloaded.workshopOutputDir, '');
    expect(reloaded.workshopInstanceDir, '');
    expect(reloaded.workshopMcVersion, '1.20.4');
  });

  test('壁纸透明度往返一致，旧配置缺字段回退 0.18，越界值被 clamp', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.wallpaperOpacity = 0.65;
    cfg.saveConfig();
    expect(AppConfig.loadFrom(tmp.path).wallpaperOpacity, closeTo(0.65, 1e-9));

    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data.remove('wallpaperOpacity');
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    expect(AppConfig.loadFrom(tmp.path).wallpaperOpacity, closeTo(0.18, 1e-9));

    for (final (raw, expected) in <(double, double)>[(-3, 0), (7, 1)]) {
      data['wallpaperOpacity'] = raw;
      File(cfg.configPath).writeAsStringSync(jsonEncode(data));
      expect(
        AppConfig.loadFrom(tmp.path).wallpaperOpacity,
        closeTo(expected, 1e-9),
      );
    }
  });

  test('updateUrl 自定义值保留、空值回退内置默认', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.updateUrl = 'https://custom.example.com/version.json';
    cfg.saveConfig();
    expect(
      AppConfig.loadFrom(tmp.path).updateUrl,
      'https://custom.example.com/version.json',
    );

    // 空串（含纯空白）应回退到内置默认地址。
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data['updateUrl'] = '   ';
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    expect(AppConfig.loadFrom(tmp.path).updateUrl, kDefaultUpdateUrl);
  });

  test('autoCheckUpdate / ignoredUpdateVersion 持久化与缺省回退', () {
    final cfg = AppConfig(dataDir: tmp.path);
    // 默认开、忽略版本为空。
    expect(cfg.autoCheckUpdate, isTrue);
    expect(cfg.ignoredUpdateVersion, isEmpty);
    cfg
      ..autoCheckUpdate = false
      ..ignoredUpdateVersion = '1.7.16';
    cfg.saveConfig();
    final loaded = AppConfig.loadFrom(tmp.path);
    expect(loaded.autoCheckUpdate, isFalse);
    expect(loaded.ignoredUpdateVersion, '1.7.16');

    // 老配置缺字段时回退到默认（开 / 空）。
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data.remove('autoCheckUpdate');
    data.remove('ignoredUpdateVersion');
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    final old = AppConfig.loadFrom(tmp.path);
    expect(old.autoCheckUpdate, isTrue);
    expect(old.ignoredUpdateVersion, isEmpty);
  });

  test('downloadUrl 自定义值保留、空值回退内置默认', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.downloadUrl = 'https://pan.quark.cn/s/abc123';
    cfg.saveConfig();
    expect(
      AppConfig.loadFrom(tmp.path).downloadUrl,
      'https://pan.quark.cn/s/abc123',
    );

    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data['downloadUrl'] = '';
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    expect(AppConfig.loadFrom(tmp.path).downloadUrl, kDefaultDownloadUrl);
  });

  test('旧版失效夸克下载地址自动迁移到 Latest 发布页', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.downloadUrl = 'https://pan.quark.cn/s/4fd6c99d415d';
    cfg.saveConfig();
    expect(AppConfig.loadFrom(tmp.path).downloadUrl, kDefaultDownloadUrl);

    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data['downloadUrl'] = 'https://pan.quark.cn/s/fb16fd500374';
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    expect(AppConfig.loadFrom(tmp.path).downloadUrl, kDefaultDownloadUrl);
  });

  test('旧版本固定 GitHub 安装包链接迁移到 Latest 发布页', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.downloadUrl =
        'https://github.com/pcypan/mc-workshop/releases/download/'
        'v1.10.37/MCWorkshop_Setup_v1.10.37.exe';
    cfg.saveConfig();

    final loaded = AppConfig.loadFrom(tmp.path);
    expect(loaded.downloadUrl, kDefaultDownloadUrl);
    expect(loaded.downloadUrl, contains('/releases/latest'));
    expect(loaded.downloadUrl, isNot(contains('v1.10.37')));
  });

  test('usageStatsEnabled 持久化：默认开、可关闭、缺省回退开', () {
    final cfg = AppConfig(dataDir: tmp.path);
    expect(cfg.usageStatsEnabled, isTrue);
    cfg.usageStatsEnabled = false;
    cfg.saveConfig();
    expect(AppConfig.loadFrom(tmp.path).usageStatsEnabled, isFalse);

    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    data.remove('usageStatsEnabled');
    File(cfg.configPath).writeAsStringSync(jsonEncode(data));
    expect(AppConfig.loadFrom(tmp.path).usageStatsEnabled, isTrue);
  });

  test('config.json 可被重新解析（同步字段）', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.backend = BackendKind.ollama;
    cfg.engine.ollamaHost = 'http://192.168.1.5:11434';
    cfg.engine.ollamaModel = 'qwen3:8b';
    cfg.engine.deeplFree = false;
    cfg.engine.useMsEdge = true;
    cfg.themeMode = 'light';
    cfg.saveConfig();

    // 重新加载：loadFrom 读文件并解析字段
    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.backend, BackendKind.ollama);
    expect(reloaded.themeMode, 'light');
    expect(reloaded.engine.ollamaHost, 'http://192.168.1.5:11434');
    expect(reloaded.engine.ollamaModel, 'qwen3:8b');
    expect(reloaded.engine.deeplFree, isFalse);
    expect(reloaded.engine.useMsEdge, isTrue);
  });

  test('backendKind 名称往返', () {
    for (final kind in BackendKind.values) {
      final name = backendKindName(kind);
      expect(backendKindFromName(name), kind);
    }
  });

  test('损坏 config 不崩溃（loadFrom 静默回退默认）', () {
    File('${tmp.path}${Platform.pathSeparator}config.json')
        .writeAsStringSync('{bad json');
    final cfg = AppConfig.loadFrom(tmp.path);
    expect(cfg.useFuzzy, isTrue); // 默认值保留
    expect(cfg.backend, BackendKind.freeOnline);
  });

  test('persistGlossary 写词库文件', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.glossary = {'Diamond': '钻石'};
    cfg.persistGlossary();
    expect(File(cfg.glossaryPath).existsSync(), isTrue);
    final loaded = jsonDecode(
      File(cfg.glossaryPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(loaded['Diamond'], '钻石');
  });

  test('mergeBackGlossary 只增不减、不覆盖用户手改词条', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.glossary = {'Diamond': '钻石（我手改的）', 'Stone': '石头'};
    final added = cfg.mergeBackGlossary({
      'Diamond': '钻石', // 已存在：绝不覆盖
      'Iron Ingot': '铁锭', // 新词：并入
      'Gold': '', // 空译文：忽略
    });
    expect(added, 1);
    expect(cfg.glossary['Diamond'], '钻石（我手改的）'); // 用户手改值保留
    expect(cfg.glossary['Stone'], '石头'); // 原词条不丢
    expect(cfg.glossary['Iron Ingot'], '铁锭'); // 新词并入
    expect(cfg.glossary.containsKey('Gold'), isFalse);
  });

  group('resolveDataDir（数据目录与 PE 版本信息解耦）', () {
    test('老目录有 config.json → 固定复用老目录，不切品牌名目录', () {
      final base = tmp.path;
      final legacy = Directory(
        '$base${Platform.pathSeparator}com.example'
        '${Platform.pathSeparator}mc_localizer_flutter',
      )..createSync(recursive: true);
      File('${legacy.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      final got = AppConfig.resolveDataDir({'APPDATA': base}, '');
      expect(got, legacy.path);
      // 词库确实能从该目录读到
      File('${legacy.path}${Platform.pathSeparator}glossary.json')
          .writeAsStringSync('{"Iron Ingot":"铁锭"}');
      expect(
        AppConfig.loadFrom(got).glossaryPath,
        '${legacy.path}${Platform.pathSeparator}glossary.json',
      );
    });

    test('老目录空、中间版本目录有数据 → 沿用中间版本目录', () {
      final base = tmp.path;
      final mid = Directory(
        '$base${Platform.pathSeparator}mc_localizer_flutter',
      )..createSync(recursive: true);
      File('${mid.path}${Platform.pathSeparator}glossary.json')
          .writeAsStringSync('{}');
      expect(AppConfig.resolveDataDir({'APPDATA': base}, ''), mid.path);
    });

    test('全新安装 → 固定到纯英文品牌目录 MCWorkshop 且自动创建目录', () {
      final base = tmp.path;
      final got = AppConfig.resolveDataDir({'APPDATA': base}, '');
      expect(got, '$base${Platform.pathSeparator}MCWorkshop');
      AppConfig.ensureDataDir(got);
      expect(Directory(got).existsSync(), isTrue);
    });

    test('旧品牌名目录（MC 模组工坊）有数据 → 升级后仍复用，不丢数据', () {
      final base = tmp.path;
      final legacy = Directory(
        '$base${Platform.pathSeparator}MC 模组工坊'
        '${Platform.pathSeparator}MC 模组工坊',
      )..createSync(recursive: true);
      File('${legacy.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      final got = AppConfig.resolveDataDir({'APPDATA': base}, '');
      expect(got, legacy.path);
    });

    test('无 APPDATA → 返回空串交给 path_provider 兜底', () {
      expect(AppConfig.resolveDataDir({}, ''), '');
    });

    test('便携模式：exe 同级 userdata 有 config.json → 优先用它', () {
      final exeDir = Directory('${tmp.path}${Platform.pathSeparator}app')
        ..createSync(recursive: true);
      final portable = Directory(
        '${exeDir.path}${Platform.pathSeparator}${AppConfig.portableDirName}',
      )..createSync(recursive: true);
      File('${portable.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      // APPDATA 里也放一份数据，验证便携优先
      final appData = Directory('${tmp.path}${Platform.pathSeparator}roaming')
        ..createSync(recursive: true);
      final legacy = Directory(
        '${appData.path}${Platform.pathSeparator}com.example'
        '${Platform.pathSeparator}mc_localizer_flutter',
      )..createSync(recursive: true);
      File('${legacy.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      expect(
        AppConfig.resolveDataDir({'APPDATA': appData.path}, exeDir.path),
        portable.path,
      );
    });

    test('便携包种子 config.json 为 {} 时能被正常加载为默认配置', () {
      final exeDir = Directory('${tmp.path}${Platform.pathSeparator}portable')
        ..createSync(recursive: true);
      final portable = Directory(
        '${exeDir.path}${Platform.pathSeparator}${AppConfig.portableDirName}',
      )..createSync(recursive: true);
      // build_portable.py 写入的最小火种内容
      File('${portable.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      final dir = AppConfig.resolveDataDir({}, exeDir.path);
      expect(dir, portable.path);
      final cfg = AppConfig.loadFrom(dir);
      expect(cfg.configPath, '$dir${Platform.pathSeparator}config.json');
      expect(cfg.glossaryPath, '$dir${Platform.pathSeparator}glossary.json');
      expect(cfg.outputMode, 'inPlace');
      expect(cfg.glossary, isEmpty);
    });

    test('便携目录只有 glossary.json 也算命中', () {
      final exeDir = Directory('${tmp.path}${Platform.pathSeparator}app2')
        ..createSync(recursive: true);
      final portable = Directory(
        '${exeDir.path}${Platform.pathSeparator}${AppConfig.portableDirName}',
      )..createSync(recursive: true);
      File('${portable.path}${Platform.pathSeparator}glossary.json')
          .writeAsStringSync('{}');
      expect(
        AppConfig.resolveDataDir({'APPDATA': tmp.path}, exeDir.path),
        portable.path,
      );
    });

    test('便携目录为空 → 回退到 APPDATA 历史目录', () {
      final exeDir = Directory('${tmp.path}${Platform.pathSeparator}app3')
        ..createSync(recursive: true);
      final appData = Directory('${tmp.path}${Platform.pathSeparator}roaming3')
        ..createSync(recursive: true);
      final legacy = Directory(
        '${appData.path}${Platform.pathSeparator}com.example'
        '${Platform.pathSeparator}mc_localizer_flutter',
      )..createSync(recursive: true);
      File('${legacy.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      expect(
        AppConfig.resolveDataDir({'APPDATA': appData.path}, exeDir.path),
        legacy.path,
      );
    });
  });

  test('UI 视图偏好（下载中心/词库/工坊）保存后重载保持一致', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg
      ..centerKind = 'resourcepack'
      ..centerPlatform = 'curseforge'
      ..centerCategory = 'texture'
      ..centerVersion = '1.20.1'
      ..centerLoader = 'forge'
      ..centerSort = 'downloads'
      ..modpackDownloadDir = 'D:/modpacks'
      ..glossarySort = 'zhAsc'
      ..glossaryTypeFilter = 'phrase'
      ..workshopFilter = 'done';
    expect(cfg.saveConfig(), isTrue);

    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.centerKind, 'resourcepack');
    expect(reloaded.centerPlatform, 'curseforge');
    expect(reloaded.centerCategory, 'texture');
    expect(reloaded.centerVersion, '1.20.1');
    expect(reloaded.centerLoader, 'forge');
    expect(reloaded.centerSort, 'downloads');
    expect(reloaded.modpackDownloadDir, 'D:/modpacks');
    expect(reloaded.glossarySort, 'zhAsc');
    expect(reloaded.glossaryTypeFilter, 'phrase');
    expect(reloaded.workshopFilter, 'done');
  });

  test('窗口位置/尺寸/最大化状态跨会话保持', () {
    final cfg = AppConfig(dataDir: tmp.path);
    cfg
      ..windowX = 120.5
      ..windowY = 80
      ..windowWidth = 1440
      ..windowHeight = 900
      ..windowMaximized = true;
    expect(cfg.saveConfig(), isTrue);

    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.windowX, 120.5);
    expect(reloaded.windowY, 80);
    expect(reloaded.windowWidth, 1440);
    expect(reloaded.windowHeight, 900);
    expect(reloaded.windowMaximized, isTrue);
  });

  test('老配置没有窗口字段时回退到默认，不崩溃', () {
    File('${tmp.path}${Platform.pathSeparator}config.json')
        .writeAsStringSync('{"themeMode":"dark"}');
    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.windowWidth, 0);
    expect(reloaded.windowHeight, 0);
    expect(reloaded.windowMaximized, isFalse);
    expect(reloaded.themeMode, 'dark');
  });

  test('首次启动引导标记：默认 false，save/load 往返保持', () {
    final cfg = AppConfig(dataDir: tmp.path);
    expect(cfg.hasSeenWelcome, isFalse);
    cfg.hasSeenWelcome = true;
    cfg.saveConfig();
    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.hasSeenWelcome, isTrue);
  });

  test('老配置没有引导字段时默认 false（升级用户展示一次）', () {
    File('${tmp.path}${Platform.pathSeparator}config.json')
        .writeAsStringSync('{"themeMode":"dark"}');
    expect(AppConfig.loadFrom(tmp.path).hasSeenWelcome, isFalse);
  });

  group('皮肤 API 完全跟随翻译配置', () {
    test('effectiveImage*：地址 / Key / 供应商全部来自 engine，老字段不再生效', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine
        ..baseUrl = 'https://api.siliconflow.cn/v1'
        ..apiKey = 'sk-translate';

      // 一个真源：Key、地址、供应商都从翻译接口这一份推出来。
      expect(cfg.effectiveImageApiKey, 'sk-translate');
      expect(cfg.effectiveImageBaseUrl, 'https://api.siliconflow.cn/v1');
      expect(cfg.effectiveImageProvider, 'siliconflow');
      expect(cfg.effectiveVerifyApiKey, 'sk-translate');

      // 老配置里残留的独立图像地址 / Key：字段还在（不删用户配置），
      // 但请求用的仍是翻译那一份 —— 地址分叉就必然 401。
      cfg.imageApiKey = 'sk-skin';
      cfg.imageApiBaseUrl = 'https://api.bigmodel.cn/api/paas/v4';
      expect(cfg.effectiveImageApiKey, 'sk-translate');
      expect(cfg.effectiveImageBaseUrl, 'https://api.siliconflow.cn/v1');
      expect(cfg.effectiveImageProvider, 'siliconflow');
    });

    test('imageProviderForBaseUrl：按地址认家门，认不出算 custom', () {
      expect(AppConfig.imageProviderForBaseUrl(''), '');
      expect(
        AppConfig.imageProviderForBaseUrl('https://api.siliconflow.cn/v1'),
        'siliconflow',
      );
      expect(
        AppConfig.imageProviderForBaseUrl(
          'https://open.bigmodel.cn/api/paas/v4',
        ),
        'zhipu',
      );
      expect(
        AppConfig.imageProviderForBaseUrl(
          'https://dashscope.aliyuncs.com/api/v1',
        ),
        'dashscope',
      );
      expect(
        AppConfig.imageProviderForBaseUrl('https://api.openai.com/v1'),
        'openai',
      );
      expect(
        AppConfig.imageProviderForBaseUrl('https://my-gateway.example.com/v1'),
        'custom',
      );
    });

    test('normalizeImageProvider：跨供应商一律清空三个模型槽，交回用户重选', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
      cfg.imageApiProvider = 'zhipu';
      cfg.imageApiBaseUrl = 'https://open.bigmodel.cn/api/paas/v4';
      cfg.imageApiT2iModel = 'cogview-3-flash';
      cfg.imageApiI2iModel = 'cogview-4';
      // 皮肤生成模型填着智谱的（旧供应商 zhipu），换到硅基后同样不匹配。
      cfg.imageApiExpandModel = 'glm-5.3-flash';

      final reset = cfg.normalizeImageProvider();
      expect(reset.t2i, 'cogview-3-flash', reason: '返回被清掉的旧模型，供 UI 提示');
      expect(reset.i2i, 'cogview-4');
      expect(reset.expand, 'glm-5.3-flash');
      expect(reset.provider, 'siliconflow');
      expect(reset.isEmpty, isFalse);
      expect(cfg.imageApiProvider, 'siliconflow');
      expect(cfg.imageApiBaseUrl, '', reason: '地址恒为空 = 跟随翻译接口');
      // 不再替用户填新家的默认值：静默换模型名同样会让人困惑，统一清空 + 提示。
      expect(cfg.imageApiT2iModel, '');
      expect(cfg.imageApiI2iModel, '');
      expect(cfg.imageApiExpandModel, '', reason: '皮肤生成模型跟着一起清，与设置页口径一致');
    });

    test('normalizeImageProvider：同家不动，没配过保持不启用', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';

      // 没配过图像模型：保持空，不凭空多出按张计费的调用。
      expect(cfg.normalizeImageProvider().isEmpty, isTrue);
      expect(cfg.imageApiT2iModel, '');

      // 同家 + 自定义模型名：原样保留。
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiT2iModel = 'my-own-image-model';
      expect(cfg.normalizeImageProvider().isEmpty, isTrue);
      expect(cfg.imageApiT2iModel, 'my-own-image-model');
    });

    test('normalizeImageProvider：自定义网关同样清空，交给用户重填', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://my-gateway.example.com/v1';
      // 老配置里 imageApiProvider 的默认值是 siliconflow，但真正请求走的是
      // 自定义网关。旧模型名是否属于这家网关无从判断，所以一并清空 —— 留着
      // 别家的名字比空着更糟（空着至少会提示用户填）。
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiBaseUrl = 'https://api.siliconflow.cn/v1';
      cfg.imageApiT2iModel = 'my-gateway/image-model-x';
      cfg.imageApiI2iModel = 'my-gateway/edit-model';
      cfg.imageApiExpandModel = 'Qwen/Qwen2.5-72B-Instruct';

      final reset = cfg.normalizeImageProvider();
      expect(reset.t2i, 'my-gateway/image-model-x');
      expect(reset.i2i, 'my-gateway/edit-model');
      expect(reset.expand, 'Qwen/Qwen2.5-72B-Instruct');
      expect(cfg.effectiveImageProvider, 'custom');
      expect(cfg.imageApiProvider, 'custom');
      expect(cfg.imageApiBaseUrl, '', reason: '地址恒为空 = 跟随翻译接口');
      expect(cfg.imageApiT2iModel, '');
      expect(cfg.imageApiI2iModel, '');
      expect(cfg.imageApiExpandModel, '');
    });

    test('normalizeImageProvider：皮肤生成模型旧名恰在新家清单里则保留', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
      // 老配置 imageApiProvider 停在历史默认值 siliconflow，但用户其实已经
      // 换到硅基、皮肤生成模型挑的也是硅基清单里的强模型 → 不该被清。
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiExpandModel = 'zai-org/GLM-5.3';

      final reset = cfg.normalizeImageProvider();
      expect(reset.isEmpty, isTrue);
      expect(cfg.imageApiExpandModel, 'zai-org/GLM-5.3');
    });

    test('normalizeImageProvider：只清图像模型、皮肤生成模型不匹配时返回部分记录', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://open.bigmodel.cn/api/paas/v4';
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiT2iModel = 'Kwai-Kolors/Kolors';
      cfg.imageApiExpandModel = 'zai-org/GLM-5.3'; // 硅基清单里的，智谱里没有 → 清

      final reset = cfg.normalizeImageProvider();
      expect(reset.t2i, 'Kwai-Kolors/Kolors');
      expect(reset.expand, 'zai-org/GLM-5.3');
      expect(cfg.imageApiT2iModel, '');
      expect(cfg.imageApiExpandModel, '');
      expect(reset.message, contains('皮肤图像模型'));
      expect(reset.message, contains('皮肤生成模型'));
    });

    test('loadFrom：跨供应商模型被清空时记入 pendingSkinModelReset，可被取走', () {
      final p = '${tmp.path}${Platform.pathSeparator}config.json';
      File(p).writeAsStringSync(
        jsonEncode({
          'openaiBase': 'https://open.bigmodel.cn/api/paas/v4',
          'openaiModel': 'glm-4-flash',
          'openaiKey': '@secure-store',
          'imageApiProvider': 'siliconflow',
          'imageApiT2iModel': 'Kwai-Kolors/Kolors',
          'imageApiExpandModel': 'Qwen/Qwen2.5-72B-Instruct',
        }),
      );

      final cfg = AppConfig.loadFrom(tmp.path);
      expect(cfg.imageApiT2iModel, '');
      expect(cfg.imageApiExpandModel, '');
      expect(
        cfg.pendingSkinModelReset.isEmpty,
        isFalse,
        reason: '启动清空绝不允许静默：必须留下提示记录',
      );
      expect(cfg.pendingSkinModelReset.t2i, 'Kwai-Kolors/Kolors');
      expect(cfg.pendingSkinModelReset.expand, 'Qwen/Qwen2.5-72B-Instruct');
      expect(cfg.pendingSkinModelReset.message, contains('重新选择'));

      // 取走即清空：只提示一次，不重复骚扰。
      final taken = cfg.takePendingSkinModelReset();
      expect(taken.isEmpty, isFalse);
      expect(cfg.pendingSkinModelReset.isEmpty, isTrue);
    });

    test('loadFrom：同家供应商不产生提示记录', () {
      final p = '${tmp.path}${Platform.pathSeparator}config.json';
      File(p).writeAsStringSync(
        jsonEncode({
          'openaiBase': 'https://api.siliconflow.cn/v1',
          'openaiModel': 'Qwen/Qwen2.5-7B-Instruct',
          'openaiKey': '@secure-store',
          'imageApiProvider': 'siliconflow',
          'imageApiT2iModel': 'Kwai-Kolors/Kolors',
          'imageApiExpandModel': 'zai-org/GLM-5.3',
        }),
      );

      final cfg = AppConfig.loadFrom(tmp.path);
      expect(cfg.imageApiT2iModel, 'Kwai-Kolors/Kolors');
      expect(cfg.imageApiExpandModel, 'zai-org/GLM-5.3');
      expect(cfg.pendingSkinModelReset.isEmpty, isTrue);
    });

    test('saveConfig：落盘时的清空同样留痕，不留第二条静默路径', () {
      final cfg = AppConfig(dataDir: tmp.path);
      // 手改接口地址（没走设置页那个下拉）→ 设置页的 SnackBar 不会触发。
      cfg.engine.baseUrl = 'https://open.bigmodel.cn/api/paas/v4';
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiExpandModel = 'zai-org/GLM-5.3';

      expect(cfg.saveConfig(), isTrue);
      expect(cfg.imageApiExpandModel, '', reason: '跨家模型名必须清掉');
      expect(
        cfg.pendingSkinModelReset.isEmpty,
        isFalse,
        reason: 'saveConfig 清掉模型也必须留痕，否则仍是静默丢配置',
      );
      expect(cfg.pendingSkinModelReset.expand, 'zai-org/GLM-5.3');
    });

    test('normalizeImageProvider：t2i 为空时 i2i 跨家也要清', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
      cfg.imageApiProvider = 'zhipu';
      cfg.imageApiT2iModel = '';
      cfg.imageApiI2iModel = 'cogview-4';

      final reset = cfg.normalizeImageProvider();
      expect(cfg.imageApiI2iModel, '', reason: 'i2i 是别家的模型，留着必然 404');
      expect(reset.i2i, 'cogview-4');
    });

    test('提示文案：自定义网关不露内部 id，无生图这家不叫人重选', () {
      final custom = AppConfig(dataDir: tmp.path);
      custom.engine.baseUrl = 'https://my-gateway.example.com/v1';
      custom.imageApiProvider = 'siliconflow';
      custom.imageApiT2iModel = 'gw/model-x';
      expect(
        custom.normalizeImageProvider().message.contains('custom'),
        isFalse,
      );
      expect(custom.normalizeImageProvider().message, isNotEmpty);

      final deepseek = AppConfig(dataDir: tmp.path);
      deepseek.engine.baseUrl = 'https://api.deepseek.com/v1';
      deepseek.imageApiProvider = 'siliconflow';
      deepseek.imageApiT2iModel = 'Kwai-Kolors/Kolors';
      final msg = deepseek.normalizeImageProvider().message;
      expect(
        msg.contains('重新选择'),
        isFalse,
        reason: '这家没有生图下拉可选，叫用户重选是空指路：$msg',
      );
      expect(msg, contains('留空'));
    });

    test('切换供应商：有旧记录的家恢复，没记录的家清空', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiT2iModel = 'Kwai-Kolors/Kolors';
      cfg.imageApiExpandModel = 'zai-org/GLM-5.3';
      cfg.saveConfig(); // 记下硅基这套
      expect(cfg.skinModelMemory['siliconflow']?.t2i, 'Kwai-Kolors/Kolors');

      // 换到智谱：没配过，清空。
      cfg.engine.baseUrl = 'https://open.bigmodel.cn/api/paas/v4';
      final first = cfg.normalizeImageProvider();
      expect(first.restored, isFalse);
      expect(cfg.imageApiT2iModel, '');
      expect(cfg.imageApiExpandModel, '');
      cfg.saveConfig();

      // 切回硅基：有记录，恢复，不再叫人重选。
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
      final back = cfg.normalizeImageProvider();
      expect(back.restored, isTrue);
      expect(cfg.imageApiT2iModel, 'Kwai-Kolors/Kolors');
      expect(cfg.imageApiExpandModel, 'zai-org/GLM-5.3');
      expect(back.message, contains('已恢复'));
      expect(back.message, contains('不需要重新选择'), reason: '恢复不等于叫人重选');
    });

    test('skinModelMemory 落盘后可读回，且显式清空会删掉该家记录', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
      cfg.imageApiProvider = 'siliconflow';
      cfg.imageApiExpandModel = 'zai-org/GLM-5.3';
      cfg.saveConfig();

      final reloaded = AppConfig.loadFrom(tmp.path);
      expect(
        reloaded.skinModelMemory['siliconflow']?.expand,
        'zai-org/GLM-5.3',
      );

      // 用户显式清掉这家的模型 → 记录删除，下次切回来不会「复活」。
      reloaded.imageApiExpandModel = '';
      reloaded.saveConfig();
      expect(reloaded.skinModelMemory.containsKey('siliconflow'), isFalse);
    });
  });

  group('视觉模型解析', () {
    test('三档回落：手填 → 供应商默认 → 翻译模型（仅当像多模态）', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.engine
        ..baseUrl = 'https://api.siliconflow.cn/v1'
        ..model = 'Qwen/Qwen2.5-7B-Instruct';
      expect(cfg.effectiveSkinVisionModel, 'Qwen/Qwen3-VL-32B-Instruct');

      cfg.skinVisionModel = 'my-vl';
      expect(cfg.effectiveSkinVisionModel, 'my-vl');

      // 认不出的网关 + 翻译模型本来就是多模态 → 直接用翻译那个，配置只需一份。
      cfg.skinVisionModel = '';
      cfg.engine
        ..baseUrl = 'https://my-gateway.example.com/v1'
        ..model = 'gpt-4o';
      expect(cfg.effectiveSkinVisionModel, 'gpt-4o');
      expect(cfg.skinVisionModelGapHint, '');

      // 认不出的网关 + 纯文本模型 → 空，且必须给出「改哪里」的说明。
      cfg.engine
        ..apiKey = 'sk-test'
        ..model = 'Qwen/Qwen2.5-7B-Instruct';
      expect(cfg.effectiveSkinVisionModel, '');
      expect(cfg.skinVisionModelGapHint, contains('手填'));
    });
  });

  group('并发数默认值与一次性迁移', () {
    test('新配置默认 8', () {
      final cfg = AppConfig(dataDir: tmp.path);
      expect(cfg.engine.maxWorkers, 8);
    });

    test('旧默认值 1 首次迁移到 8，迁移后手动设 1 不再被改掉', () {
      final path = '${tmp.path}${Platform.pathSeparator}config.json';
      File(path).writeAsStringSync(jsonEncode({'maxWorkers': 1}));
      final first = AppConfig.loadFrom(tmp.path);
      expect(first.engine.maxWorkers, 8);
      first.saveConfig();

      // 模拟用户在设置页主动选回 1：标记已落盘，重启后保留 1。
      final saved =
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      expect(saved['maxWorkersMigrated'], isTrue);
      saved['maxWorkers'] = 1;
      File(path).writeAsStringSync(jsonEncode(saved));
      final second = AppConfig.loadFrom(tmp.path);
      expect(second.engine.maxWorkers, 1);
    });

    test('旧配置手动设的 4 不被迁移，超过上限夹到 24', () {
      final path = '${tmp.path}${Platform.pathSeparator}config.json';
      File(path).writeAsStringSync(jsonEncode({'maxWorkers': 4}));
      expect(AppConfig.loadFrom(tmp.path).engine.maxWorkers, 4);

      File(path).writeAsStringSync(jsonEncode({'maxWorkers': 99}));
      expect(AppConfig.loadFrom(tmp.path).engine.maxWorkers, 24);

      File(path).writeAsStringSync(jsonEncode({'maxWorkers': 0}));
      expect(AppConfig.loadFrom(tmp.path).engine.maxWorkers, 1);
    });
  });
}
