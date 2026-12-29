/// 整合包（modpack）处理：识别 / 解包 / 扫描 / 缺失检测 / 重打包。
///
/// 移植自 Python 版 mc_localizer_core.py 的 detect_modpack /
/// unpack_modpack / scan_modpack_mods / modpack_missing_mods /
/// update_mrpack_index / pack_modpack。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';


import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

import 'fs_probe.dart';
import 'game_instance_pack.dart'
    show kFullPackExcludedDirs, isExcludedFullPackFile;
import 'jar_utils.dart' show isDisabledModFileName;

import 'retry_unpack.dart' show retryUnpack;

part 'modpack_manifest.dart';
part 'modpack_detect.dart';
part 'modpack_zip_meta.dart';
part 'modpack_unpack.dart';
part 'modpack_missing.dart';
part 'modpack_pack.dart';

/// 容错解码 zip/jar 中央目录。
///
/// 不少中文整合包（如「沉浸战斗」）用 GBK 编码文件名且未设置 UTF-8 标志，
/// archive 旧版会直接对文件名做严格 UTF-8 解码并抛 FormatException，
/// 导致整包识别/解包失败、扫描不到任何 Mod。这里给 ZipDecoder 传
/// latin1 作兜底编码：ASCII 路径逐字节无损，非 UTF-8 的 GBK 字节也不会
/// 抛异常（归档库内部会按 CP437 回退），保证 mods/ 下的 JAR 能被扫到。
Archive decodeZipTolerant(InputFileStream input) =>
    ZipDecoder(filenameEncoding: latin1).decodeStream(input);

/// archive 4.x 的 ZipDecoder 对非 zip 文件过于宽松（读不到 EOCD 时返回空
/// Archive 而不抛异常），会把普通文本误判成"有效 zip / 0 Mods"。解码前先
/// 校验本地文件头 magic `PK\x03\x04` / 空归档 `PK\x05\x06` / 跨盘 `PK\x07\x08`。
bool looksLikeZip(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return false;
    final raf = f.openSync();
    try {
      final head = raf.readSync(4);
      return head.length == 4 &&
          head[0] == 0x50 &&
          head[1] == 0x4b &&
          (head[2] == 0x03 || head[2] == 0x05 || head[2] == 0x07) &&
          (head[3] == 0x04 || head[3] == 0x06 || head[3] == 0x08);
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return false;
  }
}

/// 索引文件名
const String mrpackIndex = 'modrinth.index.json';
const String cfManifest = 'manifest.json';
const String mcbbsPackmeta = 'mcbbs.packmeta';
const String mmcPackJson = 'mmc-pack.json';
const String hmclPackJson = 'modpack.json';

/// 整合包清单文件与类型（按优先级排列，与安装页 readPackRequirement 对齐）。
///
/// 清单可能在 zip 根目录或一级目录下（PCL 同款查法），大小写不敏感。
const List<({String file, ModpackKind kind})> kPackManifests = [
  (file: mrpackIndex, kind: ModpackKind.mrpack),
  // PCL ModModpack.vb 同款顺序：mcbbs / mmc 必须在 manifest.json 之前。
  // MCBBS 包常同时带一个带 addons 字段的 manifest.json，先判 manifest 会
  // 误判成 CurseForge，进而取错 MC 版本与加载器。
  (file: mcbbsPackmeta, kind: ModpackKind.mcbbs),
  (file: mmcPackJson, kind: ModpackKind.mmc),
  (file: cfManifest, kind: ModpackKind.curseforge),
  (file: hmclPackJson, kind: ModpackKind.hmcl),
];

/// manifest.json 带 addons 字段的是 MCBBS 包（PCL 同款判别），不是 CurseForge。
/// 用于只有 manifest.json、没有 mcbbs.packmeta 的场景。
bool manifestIsMcbbs(Map json) =>
    json['addons'] is List && (json['addons'] as List).isNotEmpty;

/// 清单可能出现在这些内容目录里（例如某个 Mod 自带 manifest.json），
/// 它们不代表整合包格式，扫描时要排除。
const Set<String> _kPackContentDirs = {
  'overrides',
  'client-overrides',
  'server-overrides',
  '.minecraft',
  'mods',
  'config',
};
