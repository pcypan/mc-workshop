part of 'downloader.dart';

/// Fabric / Quilt 安装：拉 meta 的 profile json，落成独立版本的 version json。
/// 原版父版本必须已安装（json 里有 inheritsFrom）。
Future<String> installFabricLike(
  String mcDir, {
  required String mcVersion,
  required bool quilt,
  String loaderVersion = '',
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
  /// 同路径下载协调器：与其它并行安装链路共用时避免并发写冲突。
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final metaBase = quilt
      ? 'https://meta.quiltmc.org/v3'
      : 'https://meta.fabricmc.net/v2';

  onProgress?.call(
    const DownloadTaskProgress('加载器', 0, 2, '查询可用加载器版本'),
  );
  var loader = loaderVersion;
  if (loader.isEmpty) {
    final list = await http
        .get(Uri.parse('$metaBase/versions/loader/$mcVersion'), headers: _ua)
        .timeout(const Duration(seconds: 20));
    if (list.statusCode != 200) {
      throw Exception('没有找到 $mcVersion 的${quilt ? 'Quilt' : 'Fabric'}加载器');
    }
    final arr = jsonDecode(utf8.decode(list.bodyBytes));
    if (arr is! List || arr.isEmpty) {
      throw Exception('$mcVersion 没有可用的${quilt ? 'Quilt' : 'Fabric'}加载器');
    }
    final first = arr.first;
    loader = first is Map
        ? '${(first['loader'] is Map ? first['loader']['version'] : null) ?? ''}'
        : '';
    if (loader.isEmpty) throw Exception('加载器版本解析失败');
  }
  onProgress?.call(
    DownloadTaskProgress('加载器', 1, 2, '加载器 $loader，获取 profile'),
  );

  final profileUrl =
      '$metaBase/versions/loader/$mcVersion/$loader/profile/json';
  final profile = await _getJson(profileUrl, cancel: cancel);
  final id = '${profile['id'] ?? '${quilt ? 'quilt' : 'fabric'}-loader-$loader-$mcVersion'}';
  final dir = '$mcDir${sep}versions$sep$id';
  Directory(dir).createSync(recursive: true);
  File('$dir$sep$id.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(profile),
  );
  onProgress?.call(DownloadTaskProgress('加载器', 2, 2, '已安装 $id'));

  // profile 里的库没有 downloads 字段，这里按 maven 坐标补下载。
  final meta = VersionMeta.fromJson(profile, fallbackId: id);
  final libsDir = '$mcDir${sep}libraries';
  final libs = meta.librariesFor(OsContext.windows, const {});
  var done = 0;
  await runPool(
    libs,
    (lib) async {
      final rel = lib.relativePath;
      if (rel == null) return;
      final out = '$libsDir$sep${rel.replaceAll('/', sep)}';
      if (File(out).existsSync()) {
        done++;
        return;
      }
      final base = quilt
          ? 'https://maven.quiltmc.org/repository/release'
          : 'https://maven.fabricmc.net';
      await fetchFile(source, '$base/$rel', out,
          cancel: cancel, gate: gate, coordinator: coordinator);
      done++;
      onProgress?.call(
        DownloadTaskProgress('加载器库', done, libs.length, '$done/${libs.length}'),
      );
    },
    concurrency: 6,
    cancel: cancel,
  );
  return id;
}

/// 由 MC 版本 + 加载器版本拼出 installer 的官方下载地址与缓存文件名。
/// 抽成纯函数便于单测（PCL 的 Installer 自动匹配口径）。
({String fileId, String url, String jarName}) forgeInstallerInfo({
  required String mcVersion,
  required String loaderVersion,
  required bool neoForge,
}) {
  if (neoForge) {
    // NeoForge 版本号形如 21.1.172，本身已含 MC 版本。
    return (
      fileId: loaderVersion,
      url: 'https://maven.neoforged.net/releases/net/neoforged/neoforge/'
          '$loaderVersion/neoforge-$loaderVersion-installer.jar',
      jarName: 'neoforge-$loaderVersion-installer.jar',
    );
  }
  final fileId = '$mcVersion-$loaderVersion';
  return (
    fileId: fileId,
    url: 'https://maven.minecraftforge.net/net/minecraftforge/forge/'
        '$fileId/forge-$fileId-installer.jar',
    jarName: 'forge-$fileId-installer.jar',
  );
}

/// Forge 官方 installer 硬性要求目标目录有 `launcher_profiles.json`
/// （或 `launcher_profiles_microsoft_store.json`），否则直接报
/// "There is no minecraft launcher profile in ... you need to run the launcher first!"
/// 并以退出码 1 失败。我们自己的启动器管理的游戏根没有这个文件，
/// 所以整合包安装到全新目录时必现。这里补一份最小兼容 profile，
/// 让 installer 能继续生成合并后的 version json。
///
/// 幂等：已有文件绝不覆盖（用户的官方 profile 内容更完整）。
/// 只写 profiles/settings/version 三个 installer 需要的键。
void ensureLauncherProfile(String mcDir, String mcVersion) {
  final file = File('$mcDir${Platform.pathSeparator}launcher_profiles.json');
  if (file.existsSync()) return;
  final profile = <String, dynamic>{
    'profiles': <String, dynamic>{
      mcVersion: <String, dynamic>{
        'name': mcVersion,
        'lastVersionId': mcVersion,
        'type': 'release',
        'created': '2024-01-01T00:00:00.000Z',
        'lastUsed': '2024-01-01T00:00:00.000Z',
      },
    },
    'settings': <String, dynamic>{},
    'version': 3,
    'lastVersionId': mcVersion,
  };
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(profile));
}
