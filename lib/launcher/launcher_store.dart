/// 启动器设置持久化（独立于汉化器的 config.json）。
///
/// 单独放 `launcher.json`，避免动到既有配置结构，
/// 也保证「装/卸启动器功能」不会影响词库与翻译设置。
library;

import 'dart:convert';
import 'dart:io';

import 'game_scanner.dart';
import 'launch_plan.dart';
import 'version_meta.dart';

/// 单个实例的覆盖设置（不同 MC 版本对 Java / 内存要求不同）。
class InstanceOverride {
  String javaPath;
  int? maxMemoryMb;
  int? width;
  int? height;

  InstanceOverride({
    this.javaPath = '',
    this.maxMemoryMb,
    this.width,
    this.height,
  });

  Map<String, dynamic> toJson() => {
    'javaPath': javaPath,
    if (maxMemoryMb != null) 'maxMemoryMb': maxMemoryMb,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
  };

  factory InstanceOverride.fromJson(Map<String, dynamic> j) => InstanceOverride(
    javaPath: (j['javaPath'] as String?) ?? '',
    maxMemoryMb: (j['maxMemoryMb'] as num?)?.toInt(),
    width: (j['width'] as num?)?.toInt(),
    height: (j['height'] as num?)?.toInt(),
  );
}

class LauncherStore {
  final String path;
  String minecraftDir = '';
  String selectedVersion = '';
  String username = 'Steve';
  String javaPath = ''; // 全局 Java（留空 = 自动挑选）
  int maxMemoryMb = 4096;
  int minMemoryMb = 512;
  String jvmArgs = '';
  String gameArgs = '';
  int width = 1280;
  int height = 720;
  bool fullscreen = false;

  /// 下载源：bmclapi（国内镜像，默认）/ official（Mojang 官方）
  String downloadMirror = 'bmclapi';

  /// 启动游戏后把汉化器最小化，省得抢焦点
  bool minimizeOnLaunch = true;

  /// 关闭游戏后自动刷新实例状态
  bool autoRefresh = true;

  /// 一次性联机地址：只在本次启动生效，不写进 launcher.json。
  /// 由「联机」页签的一键加入设置，_launch 消费后清空。
  String pendingJoinAddress = '';
  Map<String, InstanceOverride> overrides = {};

  /// 版本管理界面扫描到的游戏库（每个版本一行）。
  /// 「移除」只从本列表删除，不触碰磁盘文件；可重新扫描找回。
  List<GameScanEntry> gameLibrary = [];

  /// 上次扫描的目录指纹与对应结果：指纹一致时直接复用，免去重扫。
  /// key 是扫描起点路径（小写归一），value 里的 signature 来自 gameScanSignature。
  String lastScanPath = '';
  String lastScanSignature = '';
  List<GameScanEntry> lastScanEntries = [];

  LauncherStore(this.path);

  factory LauncherStore.load(String dataDir) {
    final sep = Platform.pathSeparator;
    final store = LauncherStore('$dataDir${sep}launcher.json');
    try {
      final f = File(store.path);
      if (f.existsSync()) {
        final j = Map<String, dynamic>.from(
          jsonDecode(f.readAsStringSync()) as Map,
        );
        store.minecraftDir = (j['minecraftDir'] as String?) ?? '';
        store.selectedVersion = (j['selectedVersion'] as String?) ?? '';
        store.username = (j['username'] as String?) ?? 'Steve';
        store.javaPath = (j['javaPath'] as String?) ?? '';
        // 损坏或被手改过的配置不能生成 -Xmx0M / -Xmx-1M 这种非法参数。
        store.maxMemoryMb = ((j['maxMemoryMb'] as num?)?.toInt() ?? 4096).clamp(
          512,
          65536,
        );
        store.minMemoryMb = ((j['minMemoryMb'] as num?)?.toInt() ?? 512).clamp(
          256,
          65536,
        );
        store.jvmArgs = (j['jvmArgs'] as String?) ?? '';
        store.gameArgs = (j['gameArgs'] as String?) ?? '';
        store.width = (j['width'] as num?)?.toInt() ?? 1280;
        store.height = (j['height'] as num?)?.toInt() ?? 720;
        store.fullscreen = (j['fullscreen'] as bool?) ?? false;
        store.downloadMirror = (j['downloadMirror'] as String?) ?? 'bmclapi';
        store.minimizeOnLaunch = (j['minimizeOnLaunch'] as bool?) ?? true;
        store.autoRefresh = (j['autoRefresh'] as bool?) ?? true;
        final o = j['overrides'];
        if (o is Map) {
          for (final e in o.entries) {
            if (e.value is Map) {
              store.overrides['${e.key}'] = InstanceOverride.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
            }
          }
        }
        // 游戏库（新字段）：老 launcher.json 没有此键时保持为空。
        final lib = j['gameLibrary'];
        if (lib is List) {
          for (final e in lib) {
            if (e is Map) {
              store.gameLibrary.add(
                GameScanEntry.fromJson(Map<String, dynamic>.from(e)),
              );
            }
          }
        }
        // 扫描缓存（新字段）：老配置缺键时留空，退化为全量重扫。
        store.lastScanPath = (j['lastScanPath'] as String?) ?? '';
        store.lastScanSignature = (j['lastScanSignature'] as String?) ?? '';
        final cached = j['lastScanEntries'];
        if (cached is List) {
          for (final e in cached) {
            if (e is Map) {
              store.lastScanEntries.add(
                GameScanEntry.fromJson(Map<String, dynamic>.from(e)),
              );
            }
          }
        }
      }
    } catch (_) {}
    return store;
  }

  /// 从本实例对应的 launcher.json 重新读取，返回一个全新的 Store。
  ///
  /// 跨页面/跨流程写入后用它同步，避免调用方误把 [path]（完整文件路径）
  /// 当成数据目录传给 [LauncherStore.load]，那样会读到 `<path>/launcher.json`
  /// 这个不存在的路径，得到一个空 Store，表现为「版本管理列表突然清空」。
  LauncherStore reload() => LauncherStore.load(File(path).parent.path);

  void save() {
    try {
      File(path).parent.createSync(recursive: true);
      File(path).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'minecraftDir': minecraftDir,
          'selectedVersion': selectedVersion,
          'username': username,
          'javaPath': javaPath,
          'maxMemoryMb': maxMemoryMb,
          'minMemoryMb': minMemoryMb,
          'jvmArgs': jvmArgs,
          'gameArgs': gameArgs,
          'width': width,
          'height': height,
          'fullscreen': fullscreen,
          'downloadMirror': downloadMirror,
          'minimizeOnLaunch': minimizeOnLaunch,
          'autoRefresh': autoRefresh,
          'overrides': {
            for (final e in overrides.entries) e.key: e.value.toJson(),
          },
          'gameLibrary': [for (final e in gameLibrary) e.toJson()],
          'lastScanPath': lastScanPath,
          'lastScanSignature': lastScanSignature,
          'lastScanEntries': [for (final e in lastScanEntries) e.toJson()],
        }),
      );
    } catch (_) {}
  }

  InstanceOverride overrideFor(String versionId) =>
      overrides.putIfAbsent(versionId, InstanceOverride.new);

  InstanceOverride? peekOverride(String versionId) => overrides[versionId];

  /// 合并全局设置与实例覆盖，产出真正用于启动的参数。
  LaunchSettings toSettings(String versionId, String resolvedJava) {
    final o = overrides[versionId];
    return LaunchSettings(
      minecraftDir: minecraftDir,
      versionId: versionId,
      username: username.trim().isEmpty ? 'Steve' : username.trim(),
      javaPath: resolvedJava,
      maxMemoryMb: o?.maxMemoryMb ?? maxMemoryMb,
      minMemoryMb: minMemoryMb,
      jvmArgs: jvmArgs.trim().isEmpty ? const [] : [jvmArgs],
      gameArgs: gameArgs.trim().isEmpty ? const [] : [gameArgs],
      width: o?.width ?? width,
      height: o?.height ?? height,
      fullscreen: fullscreen,
      os: OsContext.windows,
      joinAddress: pendingJoinAddress,
    );
  }
}
