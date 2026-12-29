/// 自包含整合包安装：把整合包所需的一切装进「安装目录下的同名子目录」。
///
/// 目标是一棵可独立启动的游戏根 `<installRoot>/<包名>/`：
///   `versions/<id>/<id>.json` + client.jar + libraries + assets + mods + overrides
///
/// 准备游戏根的资源获取顺序（用户约定）：
///   1. 整合包自带 —— 有些"懒人包"zip 直接带 versions/libraries/assets，优先用；
///   2. 完全相同版本复制 —— 本地已有 MC 版本 + 加载器版本都一致的实例，整棵复制；
///   3. 重新下载 —— 本地没有完全一致的（例如加载器小版本不同），避免串包。
///
/// 本模块只做编排与纯文件操作；下载/加载器安装复用 downloader.dart 的现成 API，
/// 整合包文件安装复用 mod_center.dart。所有步骤都可通过 [onStage] 汇报，便于
/// 现有三个入口（游戏中心安装页 / 资源获取页 / 整合包页）共用同一套 UI。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import '../core/async_env.dart';
import '../core/modpack.dart'
    show
        decodeZipTolerant,
        manifestIsMcbbs,
        mcbbsLoader,
        mcbbsMcVersion,
        modpackWorkDir,
        parseFullPackVersionText,
        resolvePackManifest,
        safeModpackTarget;
import '../core/modpack.dart' show ModpackKind;
import '../core/modpack_resources.dart' show CfLinkCache, extractLoaderVersion;
import '../core/retry_unpack.dart' show retryUnpack;
import '../core/workshop_apply.dart' show pruneMissingResourcePacks;
import 'downloader.dart';
import 'download_coordinator.dart' show DownloadCoordinator;
import 'download_manager.dart' show DownloadManager;
import 'instance.dart';
import 'mod_center.dart' show ModpackMissingFile, installModpack;
import 'net_engine.dart';

part 'selfcontained_types.dart';
part 'selfcontained_manifest.dart';
part 'selfcontained_tasks.dart';
part 'selfcontained_lookup.dart';
part 'selfcontained_resources.dart';
part 'selfcontained_meta.dart';
part 'selfcontained_extract.dart';
part 'selfcontained_install.dart';
