/// 自包含整合包与「已有游戏根存档」的探测 / 复制辅助。
///
/// 背景：自包含包装到 `<installRoot>/<包名>/`，installRoot 通常是
/// `<...>/.minecraft/versions`。游戏以包根为 game_directory，所以同级
/// `.minecraft/saves` 里的世界在包内看不到。本模块提供两步：
///
/// 1. [probeExistingGameData]：安装**前**探测父目录 `.minecraft` 是否已有
///    存档/配置，决定是否打扰用户；
/// 2. [copyGameDataToPack]：安装**后**把存档复制进包根（包根此时才存在），
///    流式 + 校验字节数，失败只回报不回滚——存档不能因为复制失败把安装撤销。
///
/// 纯 Dart，无 Flutter 依赖，便于单测。
library;

import 'dart:io';

/// 探测结果：已有游戏根里的存档/配置概况。
class ExistingGameData {
  /// `.minecraft/saves` 下「看起来像世界」的子目录数（含 level.dat）。
  final int worldCount;
  final bool hasOptionsTxt;
  final bool hasServersDat;
  /// 第三项探针：user cache。只用于提示，不复制（复制它没有意义）。
  final bool hasUserCache;
  /// 探测到的 `.minecraft` 绝对路径（提示里给用户看）。
  final String gameRoot;

  const ExistingGameData({
    required this.worldCount,
    required this.hasOptionsTxt,
    required this.hasServersDat,
    required this.hasUserCache,
    required this.gameRoot,
  });

  /// 三项（世界 / options.txt / servers.dat）都为空 → 静默放行，不打扰。
  bool get isEmpty => worldCount == 0 && !hasOptionsTxt && !hasServersDat;

  /// 给提示文案用的简短描述。
  String get summary {
    final parts = <String>[];
    if (worldCount > 0) parts.add('$worldCount 个世界');
    if (hasOptionsTxt) parts.add('options.txt');
    if (hasServersDat) parts.add('servers.dat');
    if (hasUserCache) parts.add('usercache.json');
    return parts.join('、');
  }
}

/// 安装前探测：取 [installRoot] 的父目录（通常是 `.minecraft`），看里面
/// 有没有现成的存档/配置。
///
/// 只读、不抛异常：路径不存在 / 权限不足时返回全空结果（静默放行）。
/// [installRoot] 传安装根（如 `D:\MC\.minecraft\versions`）。
ExistingGameData probeExistingGameData(String installRoot) {
  final root = installRoot.trim();
  if (root.isEmpty) {
    return const ExistingGameData(
      worldCount: 0,
      hasOptionsTxt: false,
      hasServersDat: false,
      hasUserCache: false,
      gameRoot: '',
    );
  }
  final sep = Platform.pathSeparator;
  final gameRoot = Directory(root).parent.path;
  try {
    if (!Directory(gameRoot).existsSync()) {
      return ExistingGameData(
        worldCount: 0,
        hasOptionsTxt: false,
        hasServersDat: false,
        hasUserCache: false,
        gameRoot: gameRoot,
      );
    }
    var worlds = 0;
    final savesDir = Directory('$gameRoot${sep}saves');
    if (savesDir.existsSync()) {
      for (final ent in savesDir.listSync(followLinks: false)) {
        if (ent is! Directory) continue;
        // 只有带 level.dat 的才算世界，避免把临时文件夹数进去。
        if (File('${ent.path}${sep}level.dat').existsSync()) worlds++;
      }
    }
    return ExistingGameData(
      worldCount: worlds,
      hasOptionsTxt: File('$gameRoot${sep}options.txt').existsSync(),
      hasServersDat: File('$gameRoot${sep}servers.dat').existsSync(),
      hasUserCache: File('$gameRoot${sep}usercache.json').existsSync(),
      gameRoot: gameRoot,
    );
  } catch (_) {
    return ExistingGameData(
      worldCount: 0,
      hasOptionsTxt: false,
      hasServersDat: false,
      hasUserCache: false,
      gameRoot: gameRoot,
    );
  }
}

/// 复制结果（给用户看的汇总 + 失败明细）。
class SavesCopyReport {
  final int copiedFiles;
  final int skippedFiles; // 目标已存在同名，未覆盖。
  final int copiedBytes;
  final List<String> errors;

  const SavesCopyReport({
    this.copiedFiles = 0,
    this.skippedFiles = 0,
    this.copiedBytes = 0,
    this.errors = const [],
  });

  bool get ok => errors.isEmpty;
}

/// 安装**后**把已有存档复制进包根。[gameRoot] 由探测时记下，
/// [packRoot] 是安装完成后的目标包根（= 游戏运行时 game_directory）。
///
/// - 流式复制，不整文件读进内存（存档可能几百 MB）；
/// - 校验实际写入字节数 == 源文件字节数，不一致算失败；
/// - 目标已存在同名世界/文件 → 跳过不覆盖（包内自带的优先），避免冲掉包预设；
/// - 单项失败只记入 [SavesCopyReport.errors] 继续下一项，绝不回滚安装。
Future<SavesCopyReport> copyGameDataToPack(
  String gameRoot,
  String packRoot,
) async {
  final errors = <String>[];
  var copied = 0;
  var skipped = 0;
  var bytes = 0;
  if (gameRoot.trim().isEmpty || packRoot.trim().isEmpty) {
    return const SavesCopyReport(errors: ['来源或目标目录为空']);
  }
  final sep = Platform.pathSeparator;

  Future<void> copyOne(File src, File dst) async {
    if (await dst.exists()) {
      // 不覆盖包内自带文件；同名世界冲突时保留包内那份。
      skipped++;
      return;
    }
    try {
      await dst.parent.create(recursive: true);
      final expected = await src.length();
      final input = src.openRead();
      final output = dst.openWrite();
      await input.pipe(output);
      await output.close();
      final actual = await dst.length();
      if (actual != expected) {
        // 字节数不一致：删掉半截文件，算失败，但继续复制其它项。
        try {
          await dst.delete();
        } catch (_) {}
        errors.add('${src.path}：复制后字节数 $actual != 源文件 $expected');
        return;
      }
      copied++;
      bytes += actual;
    } catch (e) {
      errors.add('${src.path}：$e');
    }
  }

  try {
    final savesDir = Directory('$gameRoot${sep}saves');
    if (savesDir.existsSync()) {
      for (final ent in savesDir.listSync(followLinks: false)) {
        if (ent is! Directory) continue;
        if (!File('${ent.path}${sep}level.dat').existsSync()) continue;
        final name = ent.path.split(sep).last;
        final dstDir = Directory([packRoot, 'saves', name].join(sep));
        // 逐文件复制整个世界目录（含 level.dat / region / playerdata 等）。
        final files = ent
            .listSync(recursive: true, followLinks: false)
            .whereType<File>();
        for (final f in files) {
          final rel = f.path.substring(ent.path.length + 1);
          await copyOne(f, File([dstDir.path, rel].join(sep)));
        }
      }
    }
    for (final name in const ['options.txt', 'servers.dat']) {
      final src = File([gameRoot, name].join(sep));
      if (await src.exists()) {
        await copyOne(src, File([packRoot, name].join(sep)));
      }
    }
  } catch (e) {
    errors.add('枚举存档目录失败：$e');
  }
  return SavesCopyReport(
    copiedFiles: copied,
    skippedFiles: skipped,
    copiedBytes: bytes,
    errors: errors,
  );
}
