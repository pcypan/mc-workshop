/// Java 运行时安装根的候选与可写性判定。
///
/// 为什么需要这层：JRE 解压后 200–300 MB，默认放在应用数据目录
/// （`%APPDATA%\com.example\mc_localizer_flutter\java`）下。部分 Windows
/// 环境里这个子目录会被安全软件的「文件/文件夹保护」拦下，或残留了只有
/// 管理员可写的 ACL，创建时直接抛
/// `PathAccessException: Creation failed ... (OS Error: 拒绝访问。, errno = 5)`，
/// 用户看到的就是一句没头没脑的「启动失败」。
///
/// 另外 `%APPDATA%` 是漫游目录，域账户下几百 MB 的运行时会被同步，本身就不
/// 适合放大文件。所以这里按「历史位置 → 程序目录便携 → 本机应用数据 → 临时
/// 目录」逐个探测，挑第一个**真能写进去**的根；全都不行才报一条人话错误。
library;

import 'dart:io';

import 'fs_probe.dart';

export 'fs_probe.dart' show isWritableDir;

/// 一个候选安装根及其给用户看的来源说明。
class JavaRootCandidate {
  final String path;
  final String label;
  const JavaRootCandidate(this.path, this.label);

  @override
  String toString() => '$label（$path）';
}

/// 记录「上一次实际选中的根」的文件名，放在数据目录下。
/// 属于缓存性质：读不到就按默认候选重探一遍，不影响功能。
const String kJavaRootHintFile = 'java_root.txt';

/// 判断目录是否真的可写：建目录成功不代表能写文件（只读卷、组策略只允许
/// 建目录都见过），所以额外落一个探针文件再删掉。
/// 实现在 core/fs_probe.dart，这里 re-export 方便调用方一起引入。

/// 按优先级生成候选安装根（已去重）。
///
/// [dataDir] 为应用数据目录；[exeDir] 为程序所在目录（便携版即解压根）；
/// [env] 可注入环境变量便于单测。
List<JavaRootCandidate> javaRootCandidates({
  required String dataDir,
  String? exeDir,
  Map<String, String>? env,
}) {
  final e = env ?? Platform.environment;
  final sep = Platform.pathSeparator;
  final out = <JavaRootCandidate>[];
  final seen = <String>{};

  void add(String base, String label) {
    if (base.trim().isEmpty) return;
    final path = '$base${sep}java';
    // Windows 路径大小写不敏感，比较前统一小写，避免同一目录进两次。
    if (!seen.add(path.toLowerCase().replaceAll('/', sep))) return;
    out.add(JavaRootCandidate(path, label));
  }

  // ① 历史位置：已装过的 JRE 就在这里，必须优先复用，否则会重复下载。
  add(dataDir, '应用数据目录');
  // ② 便携版：整个程序目录可以整体搬走，运行时跟着走。
  if (exeDir != null && exeDir.trim().isNotEmpty) {
    final portable = '$exeDir${sep}userdata';
    if (portable.toLowerCase() != dataDir.toLowerCase()) {
      add(portable, '程序目录');
    }
  }
  // ③ 本机应用数据：不参与漫游同步，安全软件放行率也更高。
  final local = e['LOCALAPPDATA'] ?? '';
  if (local.isNotEmpty) add('$local${sep}MCWorkshop', '本机应用数据目录');
  // ④ 最后的兜底。临时目录可能被清理，但至少能让用户先装上 Java 进游戏。
  final temp = e['TEMP'] ?? e['TMP'] ?? '';
  if (temp.isNotEmpty) add('$temp${sep}MCWorkshop', '临时目录');

  return out;
}

/// 选根的结果：命中的候选 + 被跳过（不可写）的候选。
class JavaRootPick {
  final JavaRootCandidate? chosen;
  final List<JavaRootCandidate> rejected;
  const JavaRootPick(this.chosen, this.rejected);

  bool get ok => chosen != null;
}

/// 逐个探测，返回第一个可写的根。
///
/// [preferred] 允许把「上次用户实际用的根」插到最前，避免每次启动都重探。
/// [subDir] 指定时探测的是 `<根>/<subDir>`（例如 `jdk-17`），这样「根能写但
/// 目标子目录被占/被拦」的情况也能提前发现并换下一个根。
JavaRootPick pickWritableJavaRoot(
  List<JavaRootCandidate> candidates, {
  String? preferred,
  String? subDir,
}) {
  final ordered = <JavaRootCandidate>[];
  final seen = <String>{};
  if (preferred != null && preferred.trim().isNotEmpty) {
    ordered.add(JavaRootCandidate(preferred.trim(), '上次使用的目录'));
    seen.add(preferred.trim().toLowerCase());
  }
  for (final c in candidates) {
    if (seen.add(c.path.toLowerCase())) ordered.add(c);
  }

  final sep = Platform.pathSeparator;
  final sub = (subDir ?? '').trim();
  final rejected = <JavaRootCandidate>[];
  for (final c in ordered) {
    final probe = sub.isEmpty ? c.path : '${c.path}$sep$sub';
    if (isWritableDir(probe)) return JavaRootPick(c, rejected);
    rejected.add(c);
  }
  return JavaRootPick(null, rejected);
}

/// Java 安装根全部不可写时抛出。message 直接面向用户，能照着做。
class JavaInstallDirException implements Exception {
  final List<JavaRootCandidate> attempted;
  JavaInstallDirException(this.attempted);

  @override
  String toString() {
    final detail = attempted.isEmpty
        ? ''
        : '\n已尝试：${attempted.map((e) => e.label).join('、')}';
    return '无法创建 Java 安装目录，系统拒绝写入（errno = 5）。'
        '通常是安全软件的「文件/文件夹保护」拦下了，或该目录权限被改过。'
        '请把本程序加入安全软件白名单后重试，'
        '也可以在设置页直接指定一个已装好的 Java。$detail';
  }
}

/// 选中根后落一份提示，供下次探测与下次安装复用。
void writeJavaRootHint(String dataDir, String root) {
  if (dataDir.trim().isEmpty || root.trim().isEmpty) return;
  try {
    final dir = Directory(dataDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File('$dataDir${Platform.pathSeparator}$kJavaRootHintFile')
        .writeAsStringSync(root.trim(), flush: true);
  } catch (_) {
    // 数据目录本身写不了时忽略：最多下次多探一次目录。
  }
}

/// 读上次选中的根；没有或读失败返回 null。
String? readJavaRootHint(String dataDir) {
  if (dataDir.trim().isEmpty) return null;
  try {
    final f = File('$dataDir${Platform.pathSeparator}$kJavaRootHintFile');
    if (!f.existsSync()) return null;
    final t = f.readAsStringSync().trim();
    return t.isEmpty ? null : t;
  } catch (_) {
    return null;
  }
}
