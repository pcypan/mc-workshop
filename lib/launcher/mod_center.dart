/// PCL 风格「下载中心」：Mod / 资源包 / 光影 / 整合包的搜索、筛选、下载与安装。
///
/// - Modrinth：官方 v2 API（免 key），文件自带 SHA1，交给 [NetFile] 校验。
/// - CurseForge：走 PCL 源码注释里记录的国内镜像 mod.mcimirror.top，免 key；
///   CDN 也按 PCL 的映射替换为同一镜像加速。
/// - 整合包：Modrinth .mrpack 与 CurseForge manifest.zip，装进当前选中的实例。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import '../core/data_source.dart'
    show DataSourceParseException, SourceId, looksLikeModrinthSearch;
import '../core/download.dart' show assertWithinDir, loaderModrinth;
import '../core/http_client.dart' show newHttpClient;
import '../core/modpack.dart'
    show
        ModpackKind,
        decodeZipTolerant,
        isMcbbsLoaderOrGameAddon,
        manifestIsMcbbs,
        mcbbsMcVersion,
        mrpackEnvClient,
        mrpackIndex,
        parseMcbbsAddonId,
        resolvePackManifest,
        safeModpackTarget;
import '../core/modpack_resources.dart'
    show
        CfLinkCache,
        CfModLink,
        LocalModIndex,
        cfApiKeyPool,
        cfFilePageUrl,
        resolveCfModLink,
        resolveCfSlug;
import 'download_manager.dart' show DownloadManager;
import 'download_registry.dart' show DownloadItemStatus, DownloadSession;
import 'downloader.dart' show runPool;
import 'net_engine.dart';

part 'mod_center_models.dart';
part 'mod_center_search.dart';
part 'mod_center_install_common.dart';
part 'mod_center_mrpack.dart';
part 'mod_center_curseforge.dart';
part 'mod_center_mcbbs.dart';
part 'mod_center_api_helpers.dart';


const _mrApi = 'https://api.modrinth.com/v2';
const _cfApi = 'https://mod.mcimirror.top/curseforge/v1';
const _cfOfficialApi = 'https://api.curseforge.com/v1';
const _cfGameId = 432;

/// 整合包安装时的文件下载并发。默认 6 在几百个 Mod 的包上会被单文件往返
/// 拖长；PCL 同级的批量安装用十几到几十并发。
const int _kPackDownloadConcurrency = 16;

/// CurseForge 直链解析并发。每个条目至少一次镜像往返，逐个 await 在
/// 300 个 Mod 的 CF 包上要几分钟；8 路并发足够把这一段压到几十秒，
/// 又不至于把按 IP 限流的镜像一次打满。
const int _kCfResolveConcurrency = 8;

const _ua = {
  'User-Agent': 'MCModLocalizer/4.0 (download center)',
  'Accept': 'application/json',
};
