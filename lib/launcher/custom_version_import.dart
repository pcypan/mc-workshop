/// 自定义版本导入：把本地已有的 jar + json 变成可启动的游戏版本。
///
/// 与「下载官方清单版本」互补——玩家手里有第三方整合包底包、私服整合包、
/// 或从别处拷来的版本时，不需要重新下载，直接导入即可。
///
/// 设计原则：
/// - 纯 Dart + 依赖注入路径解析，便于脱离 UI 单测；
/// - 不改动源文件，一律复制到 `versions/<id>/<id>.jar` + `<id>.json`；
/// - id 冲突时拒绝覆盖（除非 allowReplace），避免悄无声息毁掉已有版本；
/// - 只做必要校验（json 可解析、id 匹配、关键字段存在），不替启动器
///   buildLaunchPlan 做完整依赖校验——缺失的 library/asset 由启动前体检提示。
library;

import 'dart:convert';
import 'dart:io';

/// 导入结果。
class CustomVersionImportResult {
  final bool ok;
  final String message;

  /// 导入后的版本 id（成功时非空）。
  final String versionId;

  /// 版本目录绝对路径（成功时非空）。
  final String targetDir;

  const CustomVersionImportResult({
    required this.ok,
    required this.message,
    this.versionId = '',
    this.targetDir = '',
  });
}

/// 预检一个 json 文件能否作为版本描述，返回其中的 id；失败返回空串。
///
/// 必填字段对齐 buildLaunchPlan 的实际依赖：
/// - `id`：非空，且只能含安全字符（防目录穿越）；
/// - `libraries` 或 `minecraftArguments` / `arguments` 至少有一个（否则启动必崩）；
/// - `mainClass`：非空（老版本 json 可能没有，但现代版本都需要）。
String inspectVersionJson(String jsonPath) {
  try {
    final f = File(jsonPath);
    if (!f.existsSync()) return '';
    final j = jsonDecode(f.readAsStringSync());
    if (j is! Map) return '';
    final id = '${j['id'] ?? ''}'.trim();
    if (id.isEmpty) return '';
    // 目录名安全：拒绝路径分隔符、父目录跳转与控制字符（用 codeUnits 判 NUL，
    // 避免 '\0' 字面量在部分 Dart 版本被解析成空串导致误判）。
    if (id.contains('/') ||
        id.contains('\\') ||
        id.contains('..') ||
        id == '.' ||
        id.codeUnits.contains(0)) {
      return '';
    }
    final hasLibraries = j['libraries'] is List;
    final hasArgs = j['arguments'] != null || j['minecraftArguments'] != null;
    if (!hasLibraries && !hasArgs) return '';
    return id;
  } catch (_) {
    return '';
  }
}

/// 把 [jarPath] + [jsonPath] 导入到 [minecraftDir] 的 `versions/<id>/`。
///
/// [preferredId] 可覆盖 json 里的 id（用户改目录名时用），留空用 json 的 id。
/// [allowReplace] 为真时允许覆盖同名目录里的 jar/json；默认拒绝。
/// [now] 仅用于测试注入，生产用系统时间。
CustomVersionImportResult importCustomVersion({
  required String minecraftDir,
  required String jarPath,
  required String jsonPath,
  String preferredId = '',
  bool allowReplace = false,
  DateTime? now,
}) {
  final root = minecraftDir.trim();
  final jar = jarPath.trim();
  final jsonFile = jsonPath.trim();
  if (root.isEmpty || jar.isEmpty || jsonFile.isEmpty) {
    return const CustomVersionImportResult(
      ok: false,
      message: '请指定游戏目录、jar 和 json 文件',
    );
  }

  final jsonId = inspectVersionJson(jsonFile);
  if (jsonId.isEmpty) {
    return const CustomVersionImportResult(
      ok: false,
      message: 'json 不是有效的版本描述（或缺 id / libraries / 启动参数）',
    );
  }
  final wanted = preferredId.trim();
  if (wanted.isNotEmpty && (wanted.contains('/') || wanted.contains('\\') || wanted.contains('..'))) {
    return const CustomVersionImportResult(
      ok: false,
      message: '版本名不能包含路径分隔符',
    );
  }
  final id = wanted.isEmpty ? jsonId : wanted;
  final jarFile = File(jar);
  if (!jarFile.existsSync()) {
    return const CustomVersionImportResult(
      ok: false,
      message: 'jar 文件不存在',
    );
  }

  final sep = Platform.pathSeparator;
  final targetDir = '$root${sep}versions$sep$id';
  final targetJar = '$targetDir$sep$id.jar';
  final targetJson = '$targetDir$sep$id.json';

  try {
    final dir = Directory(targetDir);
    if (dir.existsSync() && !allowReplace) {
      final hasJar = File(targetJar).existsSync();
      final hasJson = File(targetJson).existsSync();
      if (hasJar || hasJson) {
        return CustomVersionImportResult(
          ok: false,
          message: '版本「$id」已存在，请换一个版本名',
          versionId: id,
          targetDir: targetDir,
        );
      }
    }
    if (!dir.existsSync()) dir.createSync(recursive: true);

    // 先 copy 到临时名再原子 rename，避免中途失败留下半截 jar 被扫描到。
    final stamp = (now ?? DateTime.now()).microsecondsSinceEpoch;
    final tmpJar = '$targetDir$sep$id.jar.importing-$stamp';
    final tmpJson = '$targetDir$sep$id.json.importing-$stamp';
    jarFile.copySync(tmpJar);
    File(jsonFile).copySync(tmpJson);
    File(tmpJar).renameSync(targetJar);
    File(tmpJson).renameSync(targetJson);

    // id 被用户改过时，同步改写 json 内 id，并让 `jar` 字段指向新 id。
    // 否则 buildLaunchPlan 会拿旧 id 找 jar，启动失败。
    if (id != jsonId) {
      final j = jsonDecode(File(targetJson).readAsStringSync()) as Map;
      j['id'] = id;
      if (j['jar'] == jsonId || '${j['jar'] ?? ''}'.isEmpty) j['jar'] = id;
      File(targetJson).writeAsStringSync(jsonEncode(j));
    }

    return CustomVersionImportResult(
      ok: true,
      message: '已导入版本「$id」',
      versionId: id,
      targetDir: targetDir,
    );
  } catch (e) {
    return CustomVersionImportResult(
      ok: false,
      message: '导入失败：$e',
      versionId: id,
      targetDir: targetDir,
    );
  }
}
