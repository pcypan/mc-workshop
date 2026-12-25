/// 全局皮肤管理页：当前皮肤状态 + 本地皮肤库 + 导入/下载/安装/卸载/删除。
///
/// 挂在侧栏「开始」分组（tab 25），与账号卡片里的「皮肤管理 ›」跳转共用同一页。
/// 页面只调 SkinLibrary 接口，不直接碰文件 IO；预览用 Flutter Image 解码 PNG。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/web_launcher.dart' show openWebUrl;
import 'launcher/builtin_skin_service.dart';
import 'launcher/launcher_store.dart';
import 'launcher/player_skin_lookup.dart';
import 'launcher/skin_preview_page.dart';
import 'launcher/skin_service.dart';
import 'ui/skin_craft_page.dart';
import 'ui/skin_preview.dart';
import 'ui/theme.dart';

class SkinTab extends StatefulWidget {
  const SkinTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  @override
  State<SkinTab> createState() => SkinTabState();
}

class SkinTabState extends State<SkinTab> {
  late SkinLibrary _lib;
  bool _loaded = false;
  bool _busy = false;
  String _status = '';
  List<BuiltinSkin> _builtin = const [];
  bool _builtinExpanded = false;
  String? _builtinCategory;
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// 英文名大小写不敏感匹配；同时过滤皮肤库和内置皮肤。
  List<SkinEntry> get _filteredEntries {
    if (_query.isEmpty) return _lib.entries;
    return _lib.entries.where((e) => skinNameMatches(e.name, _query)).toList();
  }

  List<BuiltinSkin> get _filteredBuiltin {
    if (_query.isEmpty) return _builtin;
    return _builtin.where((s) => skinNameMatches(s.name, _query)).toList();
  }

  /// 账号设置里的角色性别，决定「皮肤与角色是否一致」的判定基准。
  CharacterGender get _gender => CharacterGenderX.fromWire(
    LauncherStore.load(widget.cfg.dataDir).characterGender,
  );

  /// 选中的皮肤与角色性别不一致时给出明确提示：下次启动会回退默认皮肤。
  void _warnIfMismatch(SkinEntry entry) {
    if (entry.model == _gender.expectedModel) return;
    widget.onWarn(
      '选择的皮肤与角色不一致：皮肤是 ${entry.model.label}，角色是 ${_gender.label}，'
      '下次启动将使用默认皮肤 ${_gender.defaultSkinName} 进入游戏。',
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _lib = SkinLibrary.shared(widget.cfg.dataDir);
      refresh();
      _loadBuiltin();
    }
  }

  Future<void> refresh() async {
    await _lib.load();
    if (mounted) setState(() {});
  }

  Future<void> _run(String label, Future<void> Function() task) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '$label…';
    });
    try {
      await task();
      if (mounted) setState(() => _status = '$label 完成');
    } catch (e) {
      widget.onWarn('$label 失败：$e');
      if (mounted) setState(() => _status = '$label 失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importFile() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png'],
      dialogTitle: '选择皮肤 PNG（64×32 / 64×64 / 64×128）',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    await _run('导入皮肤', () async {
      final bytes = File(path).readAsBytesSync();
      final name = path
          .split(Platform.pathSeparator)
          .last
          .replaceFirst(RegExp(r'\.png$', caseSensitive: false), '');
      final entry = await _lib.importBytes(bytes, name: name);
      widget.onLog('已导入皮肤：$name');
      await refresh();
      // slim 模型的判定留给导入对话框；这里按默认 classic，用户可在卡片上切换（后续）。
      if (entry.model == SkinModel.classic && bytes.length > 1000) {
        // 仅记录，不打扰。
      }
    });
  }

  /// 粘贴直链下载。
  Future<void> _downloadUrl(String url, String name) => _run('下载皮肤', () async {
    final e = await _lib.download(
      url,
      name: name.isNotEmpty ? name : 'downloaded',
    );
    widget.onLog('已下载皮肤：${e.name}');
    return refresh();
  });

  /// 按正版玩家昵称拉取其当前皮肤与披风（Mojang 公开 API，只读、不认证）。
  ///
  /// 走 [PlayerSkinLookup]：带进程缓存与限流排队，避免同一玩家重复请求被 429；
  /// 披风一并入库（与皮肤同名 `_cape.png`），导入后自动设为当前皮肤。
  Future<void> _downloadByName(String nickname) => _run('按昵称下载', () async {
    if (nickname.trim().isEmpty) throw const FormatException('请输入玩家昵称');
    final lookup = PlayerSkinLookup();
    final uuid = await lookup.resolveUuid(nickname);
    if (uuid == null) {
      throw FormatException('查不到玩家「${nickname.trim()}」（仅正版 Java 版账号可查）');
    }
    final profile = await lookup.fetchProfile(uuid);
    if (profile == null) throw const FormatException('玩家档案不存在');
    if (!profile.hasSkin) {
      throw FormatException('${profile.username} 没有设置自定义皮肤（用默认皮肤）');
    }
    final imported = await lookup.importToLibrary(_lib, [profile]);
    if (imported.isEmpty) throw const FormatException('皮肤文件下载或校验失败');
    final entry = imported.first;
    widget.onLog(
      '已按昵称下载皮肤：${profile.username}'
      '（${entry.model.label}${profile.hasCape ? ' · 含披风' : ''}）',
    );
    // 成功即接入离线皮肤库并设为当前，下次启动进游戏生效。
    await _lib.setCurrent(entry.id);
    widget.onLog('已启用皮肤：${entry.name}');
    _warnIfMismatch(entry);
    await refresh();
  });

  /// 批量导入对话框：多行粘贴昵称/UUID/Namemc 链接，一行一个或逗号/空格分隔。
  ///
  /// 三类输入自动分流：
  /// - `namemc.com/skin/<hash>` 链接或裸 hash → 走官方纹理直链（快，不受档案限流）；
  /// - 正版昵称 / UUID → 走档案接口（能拿到披风与规范玩家名，有限流）。
  /// 两类混在一起也能处理，各自排队。
  Future<void> _showBatchImportDialog() async {
    final ctrl = TextEditingController();
    final picked = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('批量导入皮肤'),
        content: SizedBox(
          width: 480,
          child: ConstrainedBox(
            // 小窗口下对话框内容会溢出，限制高度并允许滚动，
            // 保证皮肤站按钮与输入框在任何窗口尺寸都可达。
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.62,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '去皮肤站挑一张，复制作品链接粘回下方即可自动下载入库：',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final site in kSkinSites)
                        OutlinedButton.icon(
                          key: Key('skin_open_site_${site.id}'),
                          onPressed: () => openWebUrl(site.url),
                          icon: const Icon(Icons.open_in_new, size: 14),
                          label: Text(site.label),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            textStyle: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '支持四种输入，一行一个（也可逗号/空格分隔）：',
                    style: TextStyle(fontSize: 12.5),
                  ),
                  const SizedBox(height: 4),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: McColors.of(context).card2.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '① Namemc 皮肤页链接（最快，hash 即官方纹理）\n'
                      '   https://zh-cn.namemc.com/skin/2629cf54...（64 位）\n'
                      '② 皮肤 hash 或 textures.minecraft.net 直链\n'
                      '③ 任意皮肤站的 PNG 图片地址（.png 结尾）\n'
                      '   MinecraftSkins 等作品页右键「复制图片地址」\n'
                      '④ 正版玩家昵称 / UUID（可带披风）',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: McColors.of(context).text2,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: ctrl,
                    minLines: 5,
                    maxLines: 9,
                    decoration: const InputDecoration(
                      hintText:
                          'Notch\n'
                          'https://zh-cn.namemc.com/skin/2629cf541bd7d364...\n'
                          'jeb_',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Namemc 链接走官方纹理直链，下载快；昵称走档案接口，能带披风但约每分钟 1 次。\n'
                    '导入后自动存入离线皮肤库；单张导入会自动启用，批量导入请在库里点选。',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开始导入'),
          ),
        ],
      ),
    );
    if (picked != true) return;
    final inputs = ctrl.text
        .split(RegExp(r'[,，\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (inputs.isEmpty) return;
    await _importMixed(inputs);
  }

  /// 混合导入：按输入形状分三路，最后统一入库。
  ///
  /// - Namemc 链接 / 纹理直链 / 裸 hash → 官方纹理短路径（不受档案限流）；
  /// - 其它 `.png` 结尾的图片直链（别的皮肤站右键复制的地址）→ 直接抓图；
  /// - 剩余当正版昵称 / UUID → 档案接口（可带披风，有限流）。
  Future<void> _importMixed(List<String> inputs) async {
    final lookup = PlayerSkinLookup();
    final cancel = <bool>[false];
    final byHash = <String>[];
    final byImage = <String>[];
    final byName = <String>[];
    for (final s in inputs) {
      if (PlayerSkinLookup.parseNamemcHash(s).isNotEmpty) {
        byHash.add(s);
      } else if (PlayerSkinLookup.parseDirectImageUrl(s).isNotEmpty) {
        byImage.add(s);
      } else {
        byName.add(s);
      }
    }
    final total = inputs.length;
    setState(() {
      _busy = true;
      _status = '批量导入 0/$total…';
    });
    try {
      final profiles = <PlayerSkinProfile>[];
      final failures = <PlayerSkinFailure>[];
      var base = 0;

      if (byHash.isNotEmpty) {
        final r = await lookup.importNamemcHashes(
          byHash,
          shouldCancel: () => cancel[0],
          onProgress: (d, t, cur) {
            if (mounted) {
              setState(() => _status = '下载 Namemc 皮肤 $d/$t · $cur');
            }
          },
        );
        profiles.addAll(r.profiles);
        failures.addAll(r.failures);
        base += byHash.length;
      }

      if (byImage.isNotEmpty && !(cancel[0])) {
        final r = await lookup.importImageUrls(
          byImage,
          shouldCancel: () => cancel[0],
          onProgress: (d, t, cur) {
            if (mounted) {
              setState(() => _status = '解析图片直链 ${base + d}/$total · $cur');
            }
          },
        );
        profiles.addAll(r.profiles);
        failures.addAll(r.failures);
        base += byImage.length;
      }

      if (byName.isNotEmpty && !(cancel[0])) {
        final r = await lookup.lookupMany(
          byName,
          shouldCancel: () => cancel[0],
          onProgress: (d, t, cur) {
            if (mounted) {
              setState(() => _status = '查询正版档案 ${base + d}/$total · $cur');
            }
          },
        );
        profiles.addAll(r.profiles);
        failures.addAll(r.failures);
      }

      if (!mounted) return;
      if (profiles.isEmpty) {
        setState(() => _status = '没有可导入的皮肤');
        widget.onWarn(
          '批量导入没有可导入的皮肤：'
          '${failures.take(3).map((f) => f.toString()).join('；')}',
        );
        return;
      }

      setState(() => _status = '下载并入库 ${profiles.length} 张…');
      final imported = await lookup.importToLibrary(
        _lib,
        profiles,
        shouldCancel: () => cancel[0],
        onProgress: (d, t, cur) {
          if (mounted) setState(() => _status = '入库 $d/$t · $cur');
        },
      );
      // 只有一张时直接启用，符合「下载的皮肤自动接入」的直觉。
      if (imported.length == 1) {
        await _lib.setCurrent(imported.first.id);
        widget.onLog('已导入并启用皮肤：${imported.first.name}');
      }
      widget.onLog(
        '批量导入完成：成功 ${imported.length} 张'
        '${failures.isNotEmpty ? '，失败 ${failures.length} 个' : ''}',
      );
      if (failures.isNotEmpty) {
        widget.onWarn(
          '以下未导入：'
          '${failures.take(5).map((f) => f.toString()).join('；')}'
          '${failures.length > 5 ? ' 等 ${failures.length} 个' : ''}',
        );
      }
      await refresh();
      if (mounted) {
        setState(() => _status = '导入完成：${imported.length} 张已入库');
      }
    } catch (e) {
      widget.onWarn('批量导入失败：$e');
      if (mounted) setState(() => _status = '批量导入失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _install(SkinEntry entry) => _run('安装皮肤', () async {
    await _lib.setCurrent(entry.id);
    widget.onLog('已启用皮肤：${entry.name}（下次启动进游戏生效）');
    _warnIfMismatch(entry);
    return refresh();
  });

  Future<void> _uninstall() => _run('卸载皮肤', () async {
    await _lib.setCurrent('');
    widget.onLog('已还原默认皮肤（下次启动生效）');
    return refresh();
  });

  Future<void> _delete(SkinEntry entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除皮肤'),
        content: Text(
          '确定删除「${entry.name}」？此操作不可撤销。${_lib.currentId == entry.id ? '\n该皮肤正在使用，删除后将还原默认。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run('删除皮肤', () async {
      await _lib.delete(entry.id);
      widget.onLog('已删除皮肤：${entry.name}');
      return refresh();
    });
  }

  /// 打开本地皮肤目录（`dataDir/skins`），用户可直接往里放 PNG。
  void _openSkinDir() {
    final path = _lib.rootDir;
    if (path.isEmpty) return;
    try {
      Directory(path).createSync(recursive: true);
      Process.start('explorer', [path]);
    } catch (_) {
      widget.onWarn('无法打开本地皮肤目录：$path');
    }
  }

  Future<void> _loadBuiltin() async {
    try {
      final list = await BuiltinSkinCatalog.load();
      if (mounted) setState(() => _builtin = list);
    } catch (e) {
      widget.onWarn('读取内置皮肤清单失败：$e');
    }
  }

  /// 打开内置皮肤的 3D 交互预览。
  ///
  /// 直接把 assets 里的 PNG 读出来交给预览页，不经过本地皮肤库——
  /// 这样「还没启用」的内置皮肤也能先看 3D 效果，用户不必先导入再预览。
  Future<void> _open3d({
    required String name,
    required String skinAssetPath,
    String? capeAssetPath,
    bool slim = false,
  }) async {
    try {
      await SkinPreviewPage.openBuiltin(
        context,
        name: name,
        skinAssetPath: skinAssetPath,
        capeAssetPath: capeAssetPath,
        slim: slim,
      );
    } catch (e) {
      widget.onWarn('打开 3D 预览失败：$e');
    }
  }

  void _openBuiltin3d(BuiltinSkin skin) {
    _open3d(
      name: skin.name,
      skinAssetPath: skin.assetPath,
      capeAssetPath: skin.cape.isEmpty ? null : skin.capeAssetPath,
      slim: skin.skinModel == SkinModel.slim,
    );
  }

  /// 打开本地皮肤的 3D 交互预览（用户自己导入的 PNG 走同一条链路）。
  Future<void> _openLocal3d(SkinEntry e) async {
    try {
      final sep = Platform.pathSeparator;
      final skinBytes = await File(_skinPath(e)).readAsBytes();
      Uint8List? capeBytes;
      if (e.capeFileName.isNotEmpty) {
        final capeFile = File('${_lib.rootDir}$sep${e.capeFileName}');
        if (await capeFile.exists()) {
          capeBytes = await capeFile.readAsBytes();
        }
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => SkinPreviewPage(
            request: SkinPreviewRequest(
              name: e.name,
              skinPng: skinBytes,
              capePng: capeBytes,
              slim: e.model == SkinModel.slim,
            ),
          ),
        ),
      );
    } catch (err) {
      widget.onWarn('打开 3D 预览失败：$err');
    }
  }

  Future<void> _installBuiltin(BuiltinSkin skin) => _run('启用内置皮肤', () async {
    final entry = await BuiltinSkinCatalog.importInto(_lib, skin);
    await _lib.setCurrent(entry.id);
    widget.onLog('已启用内置皮肤：${entry.name}');
    _warnIfMismatch(entry);
    return refresh();
  });

  Future<void> _importAllBuiltin() => _run('导入全部内置皮肤', () async {
    var count = 0;
    for (final skin in _builtin) {
      await BuiltinSkinCatalog.importInto(_lib, skin);
      count++;
    }
    widget.onLog('已导入 $count 款内置皮肤到皮肤库');
    return refresh();
  });

  /// 打开「图片做皮肤」页：选图 → 转 64×64 → 保存并启用。
  Future<void> _openCraftPage() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SkinCraftPage(
          cfg: widget.cfg,
          onLog: widget.onLog,
          onWarn: widget.onWarn,
          onSaved: refresh,
        ),
      ),
    );
    // 返回时刷新，确保「自制并启用」的皮肤立即出现在列表里。
    await refresh();
  }

  Future<void> _showDownloadDialog() async {
    final urlCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final nickCtrl = TextEditingController();
    int mode = 0; // 0 = 粘贴直链, 1 = 正版昵称
    final picked = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('下载皮肤'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('图片直链'),
                      selected: mode == 0,
                      onSelected: (_) => setS(() => mode = 0),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('正版昵称'),
                      selected: mode == 1,
                      onSelected: (_) => setS(() => mode = 1),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (mode == 0) ...[
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'PNG 图片地址（http/https）',
                      hintText: '从 NameMC / 皮肤站复制的皮肤直链',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: '名称（可选）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: nickCtrl,
                    decoration: const InputDecoration(
                      labelText: '正版 Java 版玩家昵称',
                      hintText: '仅能取到当前在用皮肤，离线名查不到',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '读取 Mojang 公开皮肤数据，不涉及账号登录。皮肤版权归原作者，请勿冒用他人身份。',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('下载'),
            ),
          ],
        ),
      ),
    );
    if (picked != true) return;
    if (mode == 0) {
      await _downloadUrl(urlCtrl.text.trim(), nameCtrl.text.trim());
    } else {
      await _downloadByName(nickCtrl.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final current = _lib.current;
    final entries = _filteredEntries;
    final builtin = _filteredBuiltin;
    final searching = _query.isNotEmpty;
    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.fromLTRB(26, 22, 26, 32),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '皮肤管理',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '导入、下载并管理本地皮肤库',
                      style: TextStyle(fontSize: 13, color: c.muted),
                    ),
                  ],
                ),
              ),
              if (_busy)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              const SizedBox(width: 8),
              Tooltip(
                message: '打开本地皮肤目录，可直接放入 PNG',
                child: OutlinedButton.icon(
                  onPressed: _openSkinDir,
                  icon: const Icon(Icons.folder_open_outlined, size: 16),
                  label: const Text('本地皮肤目录'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_status.isNotEmpty)
            Text(_status, style: TextStyle(fontSize: 12, color: c.muted)),
          const SizedBox(height: 16),

          // 可见性提示：明确本地皮肤只有自己可见，避免「换了皮肤别人看不到」的差评。
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: c.card2.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 17, color: c.grass),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '本地皮肤单机可见；普通启动联机时其他玩家也能看到，'
                    '但工坊「一键 LAN 联机」会强制用默认皮肤（避免被服务端拒绝）。',
                    style: TextStyle(fontSize: 12, color: c.text, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),

          // 当前皮肤状态卡
          _sectionLabel(c, Icons.person_outline, '当前皮肤'),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              children: [
                if (current != null)
                  GestureDetector(
                    onTap: () => showSkinPreviewDialog(
                      context: context,
                      name: current.name,
                      model: current.model,
                      filePath: _skinPath(current),
                    ),
                    child: SkinFigure(
                      filePath: _skinPath(current),
                      model: current.model,
                      width: 44,
                      height: 88,
                    ),
                  )
                else
                  Icon(Icons.person_outline, size: 52, color: c.muted),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 名字与披风徽章同一行：当前皮肤也可能是带披风的，
                      // 以前这块只显示名字，用户看不出它带披风。
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              current == null
                                  ? 'Steve / Alex（默认）'
                                  : current.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                                color: c.text,
                              ),
                            ),
                          ),
                          if (current != null &&
                              hasCapeBadge(current.capeFileName)) ...[
                            const SizedBox(width: 8),
                            _capeBadge(c),
                          ],
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        current == null
                            ? '未启用本地皮肤'
                            : '${current.model.label} · 下次启动生效 · 来源 ${current.source}',
                        style: TextStyle(fontSize: 12, color: c.muted),
                      ),
                    ],
                  ),
                ),
                if (current != null) ...[
                  const SizedBox(width: 8),
                  // 平面预览（正反面）与 3D 预览并排，图标尺寸与卡片角标一致（16px）。
                  // 热区仍给 32px：当前皮肤是用户最常看的一块，值得给足点击面积；
                  // 视觉尺寸统一、热区按各自空间安排，才不会一边显小一边显挤。
                  IconButton(
                    key: const Key('skin_current_preview'),
                    icon: Icon(
                      Icons.visibility_outlined,
                      size: 16,
                      color: c.muted,
                    ),
                    tooltip: '预览正反面',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    onPressed: () => showSkinPreviewDialog(
                      context: context,
                      name: current.name,
                      model: current.model,
                      filePath: _skinPath(current),
                    ),
                  ),
                  IconButton(
                    key: const Key('skin_current_3d'),
                    icon: Icon(
                      Icons.view_in_ar_outlined,
                      size: 16,
                      color: c.grass,
                    ),
                    tooltip: '3D 预览',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    style: IconButton.styleFrom(
                      // 3D 入口给主题色底突出：一行灰图标里一眼能认出它。
                      backgroundColor: c.grass.withValues(alpha: 0.14),
                      side: BorderSide(color: c.grass.withValues(alpha: 0.45)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    onPressed: () => _openLocal3d(current),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _uninstall,
                    icon: const Icon(Icons.restore, size: 16),
                    label: const Text('还原默认'),
                  ),
                ],
              ],
            ),
          ),
          if (current != null && current.model != _gender.expectedModel) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: c.card2.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.warning_amber_outlined, size: 16, color: c.red),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '选择的皮肤与角色不一致：皮肤是 ${current.model.label}，'
                      '角色是 ${_gender.label}。下次启动将使用默认皮肤 '
                      '${_gender.defaultSkinName} 进入游戏。',
                      style: TextStyle(
                        fontSize: 12,
                        color: c.text,
                        height: 1.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),

          // 英文名搜索：同时过滤皮肤库和内置皮肤
          Container(
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (v) {
                final q = v.trim();
                setState(() {
                  _query = q;
                  if (q.isNotEmpty) _builtinExpanded = true;
                });
              },
              style: TextStyle(fontSize: 13, color: c.text),
              decoration: InputDecoration(
                prefixIcon: Icon(Icons.search, size: 18, color: c.muted),
                hintText: '搜索英文名（如 Maple、Knight、Void）',
                hintStyle: TextStyle(fontSize: 13, color: c.muted),
                suffixIcon: searching
                    ? IconButton(
                        icon: Icon(Icons.clear, size: 16, color: c.muted),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      )
                    : null,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),

          // 皮肤库
          Row(
            children: [
              Expanded(
                child: _sectionLabel(
                  c,
                  Icons.checkroom_outlined,
                  searching
                      ? '皮肤库（${entries.length}/${_lib.entries.length}）'
                      : '皮肤库（${_lib.entries.length}）',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _importFile,
                icon: const Icon(Icons.upload_file, size: 16),
                label: const Text('导入 PNG'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('skin_open_craft'),
                onPressed: _busy ? null : _openCraftPage,
                icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                label: const Text('皮肤生成器'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _busy ? null : _showDownloadDialog,
                icon: const Icon(Icons.download, size: 16),
                label: const Text('下载皮肤'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('skin_batch_import'),
                onPressed: _busy ? null : _showBatchImportDialog,
                icon: const Icon(Icons.playlist_add, size: 16),
                label: const Text('批量导入'),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // 皮肤站快捷入口：常驻一行，不必先进对话框才看得到。
          // 用户挑好皮肤后回「批量导入」粘链接即可自动入库。
          Row(
            children: [
              Icon(Icons.travel_explore, size: 15, color: c.muted),
              const SizedBox(width: 6),
              Text('去皮肤站挑：', style: TextStyle(fontSize: 12.5, color: c.muted)),
              const SizedBox(width: 6),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final site in kSkinSites)
                      OutlinedButton(
                        key: Key('skin_site_bar_${site.id}'),
                        onPressed: () => openWebUrl(site.url),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(site.label),
                            const SizedBox(width: 3),
                            const Icon(Icons.open_in_new, size: 11),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (entries.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 40),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.card2.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.line2),
              ),
              child: Column(
                children: [
                  Icon(Icons.checkroom_outlined, size: 34, color: c.muted),
                  const SizedBox(height: 10),
                  Text(
                    searching ? '没有匹配的皮肤，换个英文名试试' : '皮肤库还是空的，导入一张 PNG 或下载皮肤开始吧',
                    style: TextStyle(fontSize: 13, color: c.muted),
                  ),
                ],
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final cross = constraints.maxWidth >= 720
                    ? 4
                    : constraints.maxWidth >= 480
                    ? 3
                    : 2;
                return GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cross,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.70,
                  ),
                  itemCount: entries.length,
                  itemBuilder: (context, i) =>
                      _skinCard(entries.toList()[i], c),
                );
              },
            ),
          const SizedBox(height: 24),

          // 内置皮肤：随包分发的原创皮肤，完全离线可用。
          Row(
            children: [
              Expanded(
                child: _sectionLabel(
                  c,
                  Icons.auto_awesome_outlined,
                  searching
                      ? '内置皮肤（${builtin.length}/${_builtin.length}）'
                      : '内置皮肤（${_builtin.length}）',
                ),
              ),
              OutlinedButton.icon(
                onPressed: _busy || _builtin.isEmpty ? null : _importAllBuiltin,
                icon: const Icon(Icons.library_add, size: 16),
                label: const Text('全部导入'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _builtin.isEmpty
                    ? null
                    : () =>
                          setState(() => _builtinExpanded = !_builtinExpanded),
                icon: Icon(
                  _builtinExpanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                ),
                label: Text(_builtinExpanded ? '收起' : '展开挑选'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '随安装包附带的原创皮肤，无需联网。点“启用”会导入皮肤库并立即设为当前皮肤。',
            style: TextStyle(fontSize: 12, color: c.muted),
          ),
          if (_builtinExpanded) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                _builtinFilterChip(c, null, '全部'),
                for (final cat in _builtinCategories)
                  _builtinFilterChip(c, cat, _builtinCategoryLabel(cat)),
              ],
            ),
            const SizedBox(height: 12),
            if (builtin.isEmpty)
              Text(
                searching ? '没有匹配的内置皮肤' : '内置皮肤列表为空',
                style: TextStyle(fontSize: 12, color: c.muted),
              )
            else
              ..._builtinSections(c),
          ],
          const SizedBox(height: 24),
          Text(
            '皮肤尺寸支持 64×32 / 64×64 / 64×128 PNG。下载来源：内置原创皮肤、图片直链、正版玩家昵称（Mojang 公开 API，只读）。皮肤版权归原作者，请仅个人使用。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
        ],
      ),
    );
  }

  List<String> get _builtinCategories {
    final cats = <String>{};
    for (final skin in _filteredBuiltin) {
      cats.add(skin.category);
    }
    final list = cats.toList()..sort();
    return list;
  }

  String _builtinCategoryLabel(String cat) => switch (cat) {
    'casual-and-cozy' => '日常休闲',
    'explorers-and-adventurers' => '探险户外',
    'knights-and-warriors' => '骑士战士',
    'sci-fi-and-tech' => '科幻科技',
    // 知名角色演绎系列新增四类（原创设计，非任何角色复制品）
    'manga-legends' => '日漫风格',
    'super-heroes' => '超英风格',
    'game-protagonists' => '游戏主角',
    'animation-classics' => '动画经典',
    // 社区热门：从 NameMC 全时热搜榜抓取的真实玩家皮肤（非自研，来源见 credit）
    'community-picks' => '社区热门',
    _ => cat,
  };

  Widget _builtinFilterChip(McColors c, String? cat, String label) =>
      ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: _builtinCategory == cat,
        onSelected: (_) => setState(() => _builtinCategory = cat),
      );

  List<Widget> _builtinSections(McColors c) {
    final cats = _builtinCategory == null
        ? _builtinCategories
        : [_builtinCategory!];
    final widgets = <Widget>[];
    for (final cat in cats) {
      final list = _filteredBuiltin.where((s) => s.category == cat).toList();
      if (list.isEmpty) continue;
      widgets.add(
        Text(
          _builtinCategoryLabel(cat),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: c.text,
          ),
        ),
      );
      widgets.add(const SizedBox(height: 8));
      widgets.add(
        LayoutBuilder(
          builder: (context, constraints) {
            final cross = constraints.maxWidth >= 720
                ? 6
                : constraints.maxWidth >= 480
                ? 4
                : 3;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cross,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 0.72,
              ),
              itemCount: list.length,
              itemBuilder: (context, i) => _builtinCard(list[i], c),
            );
          },
        ),
      );
      widgets.add(const SizedBox(height: 14));
    }
    return widgets;
  }

  /// 披风标识徽章：叠在卡片预览左上角，和右上角的预览按钮不冲突。
  /// 内置皮肤看 `cape` 字段，本地皮肤看 `capeFileName`。
  static bool hasCapeBadge(String? capeName) =>
      capeName != null && capeName.isNotEmpty;

  Widget _capeBadge(McColors c) => Tooltip(
    message: '该皮肤附带披风（进游戏单独加载 64×32 披风贴图）',
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: c.gold,
        borderRadius: BorderRadius.circular(6),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.front_hand_outlined, size: 11, color: Colors.black87),
          SizedBox(width: 2),
          Text(
            '披风',
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.bold,
              color: Colors.black87,
            ),
          ),
        ],
      ),
    ),
  );

  /// 预览「舞台」：给皮肤小人一块独立底色 + 内描边的区域。
  ///
  /// 上一版卡片是「卡片底色上直接摆一个 48×96 小人」，浅色主题下轮廓和阴影
  /// 全糊在一片白里，一眼看去像一排空格子。这里用品牌色的极淡渐变打底，
  /// 压住背景又不抢皮肤自身的颜色，卡片就有了「预览框」的层次。
  Widget _previewStage(
    McColors c, {
    required Widget child,
    Widget? overlay,
  }) => SizedBox(
    // 必须撑满卡片宽度：Column 的交叉轴是松约束，不给 width 时这个舞台会缩成
    // 皮肤图那么宽（68px），右上角的操作药丸就会压在角色头上。
    width: double.infinity,
    child: Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line2),
        // 底色走中性冷灰，不再掺品牌绿：舞台染色会连同小人的配色一起偏色，
        // 皮肤本身偏冷/偏暖都被这层底吃掉一截，观感就成了「颜色发脏」。
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color.alphaBlend(c.line2.withValues(alpha: 0.55), c.card2),
            Color.alphaBlend(c.line2.withValues(alpha: 0.20), c.card2),
          ],
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [child, ?overlay],
      ),
    ),
  );

  /// 按舞台高度自适应的小人。
  ///
  /// 之前两处卡片都写死 `SkinFigure(68×136)`，但舞台在窄卡片里只有 ~128 高，
  /// 小人的腿会穿出舞台盖到名字行上（用户看到的就是「没覆盖全」）。
  /// 这里按可用高度等比缩放：宽 = 高 / 2（画布 80×160），永不溢出。
  Widget _stageFigure({
    String? assetPath,
    String? filePath,
    required SkinModel model,
  }) => LayoutBuilder(
    builder: (ctx, cons) {
      final h = (cons.maxHeight - 6).clamp(24.0, 480.0);
      return SkinFigure(
        assetPath: assetPath,
        filePath: filePath,
        model: model,
        width: h / 2,
        height: h,
        backdrop: false,
      );
    },
  );

  /// 右上角操作组：两个图标收进一枚半透明药丸，避免裸图标浮在预览上。
  Widget _iconPill(McColors c, List<Widget> buttons) => Container(
    margin: const EdgeInsets.all(4),
    padding: const EdgeInsets.symmetric(horizontal: 1),
    decoration: BoxDecoration(
      color: c.card.withValues(alpha: 0.8),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: c.line2.withValues(alpha: 0.7)),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
  );

  /// 图标按钮：用 InkWell + 固定尺寸的 SizedBox，而不是 IconButton——
  /// IconButton 在 Material3 下自带 40×40 的最小尺寸，两枚并排会宽到压住角色头部。
  Widget _cardIcon(
    McColors c,
    IconData icon,
    String tip,
    VoidCallback onTap, {
    bool highlight = false,
  }) => Tooltip(
    message: tip,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 24,
        height: 24,
        decoration: highlight
            ? BoxDecoration(
                // 3D 入口用主题色底突出：一排灰图标里一眼能认出它。
                color: c.grass.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.grass.withValues(alpha: 0.45)),
              )
            : null,
        child: Icon(icon, size: 14, color: highlight ? c.grass : c.muted),
      ),
    ),
  );

  /// 卡片底部的小标签（模型 / 披风 / 使用中）。
  Widget _metaChip(McColors c, String text, {Color? color}) {
    final tint = color ?? c.muted;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 2),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: tint.withValues(alpha: 0.35)),
      ),
      child: Text(text, style: TextStyle(fontSize: 9, color: tint, height: 1.2)),
    );
  }

  Widget _builtinCard(BuiltinSkin skin, McColors c) => _SkinTile(
    child: (hover) => AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        // 悬停反馈做成「整张卡」级别：底色微染 + 2px 描边 + 抬起的投影。
        // 只给 1px 半透明描边时，浅色主题下几乎看不见，容易被误读成
        // 「只框住了半张卡」。
        color: hover
            ? Color.alphaBlend(c.grass.withValues(alpha: 0.035), c.card)
            : c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: hover ? c.grass : c.line2,
          width: 2,
        ),
        boxShadow: hover
            ? [
                BoxShadow(
                  color: c.grass.withValues(alpha: 0.18),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ]
            : const [],
      ),
      child: Column(
        children: [
          Expanded(
            // 操作按钮只在悬停时出现：常驻会压在角色头上（药丸比半个卡片还宽），
            // 悬停出现既让默认视图干净，也不丢功能。
            child: _previewStage(
              c,
              child: _stageFigure(
                assetPath: skin.assetPath,
                model: skin.skinModel,
              ),

              overlay: hover
                  ? Positioned(
                      top: 0,
                      right: 0,
                      child: _iconPill(c, [
                        _cardIcon(
                          c,
                          Icons.visibility_outlined,
                          '预览正反面',
                          () => showSkinPreviewDialog(
                            context: context,
                            name: skin.name,
                            model: skin.skinModel,
                            assetPath: skin.assetPath,
                          ),
                        ),
                        // 3D 预览入口：可拖拽旋转 / 滚轮缩放，能看外层壳与披风。
                        _cardIcon(
                          c,
                          Icons.view_in_ar_outlined,
                          '3D 预览',
                          () => _openBuiltin3d(skin),
                          highlight: true,
                        ),
                      ]),
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            skin.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _metaChip(c, skin.skinModel.label),
              if (hasCapeBadge(skin.cape)) _metaChip(c, '披风', color: c.gold),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 26,
            child: TextButton(
              onPressed: _busy ? null : () => _installBuiltin(skin),
              style: TextButton.styleFrom(
                padding: EdgeInsets.zero,
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: c.grass.withValues(alpha: 0.12),
                foregroundColor: c.grass,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              // 字号写在 Text 上而不是 styleFrom(textStyle:)：
              // textStyle 会整体替换默认文本样式，把字体族一起丢掉（测试里直接变方块）。
              child: const Text(
                '启用',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  String _skinPath(SkinEntry e) =>
      '${_lib.rootDir}${Platform.pathSeparator}${e.fileName}';

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
    children: [
      Icon(icon, size: 16, color: c.grass),
      const SizedBox(width: 8),
      Text(
        text,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: c.text,
        ),
      ),
    ],
  );

  Widget _skinCard(SkinEntry e, McColors c) {
    final inUse = _lib.currentId == e.id;
    return _SkinTile(
      child: (hover) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: hover
              ? Color.alphaBlend(c.grass.withValues(alpha: 0.035), c.card)
              : c.card,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: inUse
                ? c.grass
                : (hover ? c.grass : c.line2),
            width: 2,
          ),
          boxShadow: hover && !inUse
              ? [
                  BoxShadow(
                    color: c.grass.withValues(alpha: 0.18),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ]
              : const [],
        ),
        child: Column(
          children: [
            Expanded(
              // 同内置卡片：预览区自带底色，操作按钮收进药丸，不再压皮肤图。
              child: _previewStage(
                c,
                child: _stageFigure(
                  filePath: _skinPath(e),
                  model: e.model,
                ),
                overlay: hover
                    ? Positioned(
                        top: 0,
                        right: 0,
                        child: _iconPill(c, [
                          _cardIcon(
                            c,
                            Icons.visibility_outlined,
                            '预览正反面',
                            () => showSkinPreviewDialog(
                              context: context,
                              name: e.name,
                              model: e.model,
                              filePath: _skinPath(e),
                            ),
                          ),
                          _cardIcon(
                            c,
                            Icons.view_in_ar_outlined,
                            '3D 预览',
                            () => _openLocal3d(e),
                            highlight: true,
                          ),
                        ]),
                      )
                    : null,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              e.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _metaChip(
                  c,
                  inUse ? '使用中' : e.model.label,
                  color: inUse ? c.grass : null,
                ),
                if (hasCapeBadge(e.capeFileName))
                  _metaChip(c, '披风', color: c.gold),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 26,
                    child: TextButton(
                      onPressed: _busy
                          ? null
                          : (inUse ? _uninstall : () => _install(e)),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor: c.grass.withValues(alpha: 0.12),
                        foregroundColor: c.grass,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(7),
                        ),
                      ),
                      child: Text(
                        inUse ? '卸载' : '安装',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: SizedBox(
                    height: 26,
                    child: TextButton(
                      onPressed: _busy ? null : () => _delete(e),
                      style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor: c.red,
                        side: BorderSide(
                          color: c.red.withValues(alpha: 0.35),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(7),
                        ),
                      ),
                      child: const Text(
                        '删除',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 卡片悬停壳：250 张皮肤排成网格，没有 hover 反馈时很难判断鼠标停在哪张。
/// 只负责 hover 状态，样式仍由卡片自己决定（内置卡与本地卡边框规则不同）。
class _SkinTile extends StatefulWidget {
  const _SkinTile({required this.child});

  final Widget Function(bool hover) child;

  @override
  State<_SkinTile> createState() => _SkinTileState();
}

class _SkinTileState extends State<_SkinTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: widget.child(_hover),
  );
}




