/// 全局皮肤管理页：当前皮肤状态 + 本地皮肤库 + 导入/下载/安装/卸载/删除。
///
/// 挂在侧栏「开始」分组（tab 25），与账号卡片里的「皮肤管理 ›」跳转共用同一页。
/// 页面只调 SkinLibrary 接口，不直接碰文件 IO；预览用 Flutter Image 解码 PNG。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/web_launcher.dart' show openWebUrl;
import 'launcher/builtin_skin_service.dart';
import 'launcher/launcher_store.dart';
import 'launcher/player_skin_lookup.dart';
import 'launcher/skin_preview_page.dart';
import 'launcher/skin_service.dart';
import 'ui/skin_craft_page.dart';
import 'ui/skin_live_stage.dart';
import 'ui/skin_preview.dart';
import 'ui/theme.dart';

class SkinTab extends StatefulWidget {
  const SkinTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.onBack,
    this.onOpenAccount,
    this.onOpenEdit,
    this.onOpenCraft,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final VoidCallback? onBack;
  final VoidCallback? onOpenAccount;
  final VoidCallback? onOpenEdit;
  final VoidCallback? onOpenCraft;

  @override
  State<SkinTab> createState() => SkinTabState();
}

class SkinTabState extends State<SkinTab> {
  late SkinLibrary _lib;
  bool _loaded = false;
  bool _busy = false;
  String _status = '';
  List<BuiltinSkin> _builtin = const [];
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  int _stageToken = 0; // SkinLiveStage 重载令牌：换肤/安装/卸载后 +1
  String _sourceFilter = 'local'; // 皮肤库筛选：local / builtin / cape
  String? _selectedId; // 当前选中的本地皮肤 id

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
    if (mounted) {
      setState(() {
        _stageToken++;
        if (_selectedId != null &&
            !_lib.entries.any((e) => e.id == _selectedId)) {
          _selectedId = null;
        }
      });
    }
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

  /// 打开「图片做皮肤」页：选图 → 转 64×64 → 保存并启用。
  Future<void> _openCraftPage() async {
    await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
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
    return Scaffold(
      backgroundColor: c.page,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 1000;
          final panelWidth =
              (constraints.maxWidth * 0.27).clamp(330.0, 390.0).toDouble();
          if (!wide) {
            return Column(
              children: [
                _skinPageHeader(c),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 22),
                    child: Column(
                      children: [
                        SizedBox(height: 430, child: _stageCard(c)),
                        const SizedBox(height: 14),
                        SizedBox(height: 660, child: _libraryPanel(c)),
                      ],
                    ),
                  ),
                ),
              ],
            );
          }
          return Column(
            children: [
              _skinPageHeader(c),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(22, 14, 22, 18),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _stageCard(c)),
                      const SizedBox(width: 16),
                      SizedBox(width: panelWidth, child: _libraryPanel(c)),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _skinPageHeader(McColors c) {
    final current = _lib.current;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 22, 4),
          child: Row(
            children: [
              TextButton.icon(
                key: const Key('skin_back_home'),
                onPressed: widget.onBack,
                icon: const Icon(Icons.chevron_left_rounded, size: 18),
                label: const Text('返回启动页'),
                style: TextButton.styleFrom(
                  foregroundColor: c.text2,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Text(
                '角色与皮肤',
                style: TextStyle(
                  fontSize: 21,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  '查看、导入、下载和启用角色外观',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
              ),
              if (_status.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: c.grass.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _status,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: c.grassDeep,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Row(
            children: [
              _pageTab(c, '账户', false,
                  widget.onOpenAccount ?? () => widget.onWarn('请从启动页右上角进入账户页')),
              _pageTab(c, '皮肤库', true, null),
              _pageTab(c, '编辑外观', false,
                  widget.onOpenEdit ?? () => unawaited(_openCraftPage())),
              _pageTab(c, '皮肤工坊', false,
                  widget.onOpenCraft ?? () => unawaited(_openCraftPage())),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: c.line),
        if (current == null && _lib.entries.isEmpty) const SizedBox.shrink(),
      ],
    );
  }

  Widget _pageTab(
    McColors c,
    String label,
    bool active,
    VoidCallback? onTap,
  ) {
    final color = active ? c.grassDeep : c.text2;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: active ? c.grass : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: color,
          ),
        ),
      ),
    );
  }

  Widget _stageCard(McColors c) {
    final current = _lib.current;
    final name = current?.name ?? '琥珀冠军';
    final modelLabel = current?.model.label ?? '经典 4 格';
    final cape = current != null &&
        current.capeFileName.isNotEmpty &&
        hasCapeBadge(current.capeFileName);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF8FBFF), Color(0xFFEAF4FF), Color(0xFFD3E8FC)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white, width: 1.2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14355E8A),
            blurRadius: 22,
            offset: Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 14, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '当前角色',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF6B859E),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1F3850),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _stageTag(modelLabel),
                          if (cape) ...[
                            const SizedBox(width: 5),
                            _stageTag('披风', color: const Color(0xFFF5B73B)),
                          ],
                          const SizedBox(width: 5),
                          _stageTag('已启用', color: const Color(0xFF2F9E62)),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  key: const Key('skin_current_3d'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.82),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: Colors.white),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.threed_rotation,
                          size: 13, color: Color(0xFF2F7CF6)),
                      SizedBox(width: 5),
                      Text(
                        '3D 可拖动旋转',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF2F5F96),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: KeyedSubtree(
              key: const Key('skin_current_preview'),
              child: SkinLiveStage(
                key: const ValueKey('skin_live_stage'),
                cfg: widget.cfg,
                reloadToken: _stageToken,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _stageTag(String text, {Color? color}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: (color ?? const Color(0xFF4B8DDB)).withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w600,
            color: color ?? const Color(0xFF2F6DB5),
          ),
        ),
      );

  Widget _libraryPanel(McColors c) {
    final localAll = _lib.entries;
    final local = _filteredEntries;
    final builtin = _filteredBuiltin;
    final showLocal = _sourceFilter == 'local' || _sourceFilter == 'cape';
    final showBuiltin = _sourceFilter == 'builtin' || _sourceFilter == 'cape';
    final localList = _sourceFilter == 'cape'
        ? local.where((e) => hasCapeBadge(e.capeFileName)).toList()
        : local;
    final builtinList = _sourceFilter == 'cape'
        ? builtin.where((s) => hasCapeBadge(s.cape)).toList()
        : builtin;
    final count = (showLocal ? localList.length : 0) +
        (showBuiltin ? builtinList.length : 0);
    final selected = _selectedId == null
        ? null
        : localAll.cast<SkinEntry?>().firstWhere(
              (e) => e?.id == _selectedId,
              orElse: () => null,
            );
    final deleteTarget = selected ?? _lib.current;

    Widget grid;
    if (count == 0) {
      grid = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.person_search_outlined, size: 34, color: c.muted),
            const SizedBox(height: 8),
            Text(
              _query.isEmpty ? '这里还没有皮肤' : '没有找到匹配「$_query」的皮肤',
              style: TextStyle(fontSize: 12.5, color: c.muted),
            ),
            const SizedBox(height: 4),
            Text(
              _query.isEmpty ? '导入 PNG 或从内置原创皮肤里挑一张' : '试试英文名或其他关键词',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      );
    } else {
      final tiles = <Widget>[
        if (showLocal)
          for (final e in localList) _compactLocalTile(e, c),
        if (showBuiltin)
          for (final s in builtinList) _compactBuiltinTile(s, c),
      ];
      grid = GridView.builder(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        itemCount: tiles.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 7,
          crossAxisSpacing: 7,
          childAspectRatio: 0.80,
        ),
        itemBuilder: (_, i) => tiles[i],
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2.withValues(alpha: 0.7)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0F2B547D),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '皮肤库',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _sourceFilter == 'cape' ? '含披风 $count' : '共 $count 款',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: c.muted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '本地皮肤 ${localAll.length} · 内置原创皮肤 ${_builtin.length} · '
                  '支持 64×32 / 64×64 / 64×128 PNG',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 9),
                SizedBox(
                  height: 34,
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: TextStyle(fontSize: 12.5, color: c.text),
                    decoration: InputDecoration(
                      hintText: '搜索英文名，如 Amber、Glacier',
                      hintStyle: TextStyle(fontSize: 11.5, color: c.muted),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      filled: true,
                      fillColor: c.page.withValues(alpha: 0.75),
                      prefixIcon: Icon(Icons.search, size: 17, color: c.muted),
                      prefixIconConstraints:
                          const BoxConstraints(minWidth: 34, minHeight: 32),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              padding: EdgeInsets.zero,
                              icon: Icon(Icons.close, size: 15, color: c.muted),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: c.line2),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: c.grass, width: 1.3),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 9),
                Container(
                  height: 34,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: c.page.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      _filterSegment(c, '本地', 'local'),
                      _filterSegment(c, '内置', 'builtin'),
                      _filterSegment(c, '含披风', 'cape'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: grid),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
            child: Wrap(
              spacing: 2,
              runSpacing: 0,
              children: [
                for (final site in kSkinSites)
                  TextButton(
                    key: Key('skin_site_bar_${site.id}'),
                    onPressed: () => openWebUrl(site.url),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 3),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: c.grassDeep,
                      textStyle: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.open_in_new, size: 10.5),
                        const SizedBox(width: 3),
                        Text(site.label),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Container(
            margin: const EdgeInsets.fromLTRB(10, 2, 10, 10),
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
            decoration: BoxDecoration(
              color: c.page.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2.withValues(alpha: 0.6)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    _panelAction(c, '导入 PNG', _importFile, primary: true),
                    _panelAction(c, '下载皮肤', _showDownloadDialog),
                    _panelAction(c, '批量导入', _showBatchImportDialog),
                  ],
                ),
                Divider(height: 10, thickness: 1, color: c.line2),
                Row(
                  children: [
                    _panelAction(c, '本地目录', _openSkinDir),
                    _panelAction(c, '还原默认', _busy ? null : _uninstall),
                    _panelAction(
                      c,
                      '删除',
                      _busy || deleteTarget == null
                          ? null
                          : () => _delete(deleteTarget),
                      danger: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterSegment(McColors c, String label, String value) {
    final active = _sourceFilter == value;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _sourceFilter = value),
        borderRadius: BorderRadius.circular(7),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.card : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: active ? Border.all(color: c.line2.withValues(alpha: 0.6)) : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? c.grassDeep : c.text2,
            ),
          ),
        ),
      ),
    );
  }

  Widget _panelAction(
    McColors c,
    String label,
    VoidCallback? onTap, {
    bool primary = false,
    bool danger = false,
  }) {
    final fg = danger ? c.red : (primary ? c.grassDeep : c.text2);
    return Expanded(
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          foregroundColor: fg,
          backgroundColor: primary
              ? c.grass.withValues(alpha: 0.12)
              : Colors.transparent,
          textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        ),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }

  Widget _compactLocalTile(SkinEntry e, McColors c) {
    final inUse = _lib.currentId == e.id;
    final selected = _selectedId == e.id;
    final cape = hasCapeBadge(e.capeFileName);
    return _SkinTile(
      child: (hover) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _busy
            ? null
            : () {
                if (inUse) {
                  setState(() => _selectedId = e.id);
                } else {
                  setState(() => _selectedId = e.id);
                  unawaited(_install(e));
                }
              },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
          decoration: BoxDecoration(
            color: hover || selected
                ? const Color(0xFFF2F8FF)
                : c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: inUse
                  ? c.grass
                  : (selected
                      ? c.grass.withValues(alpha: 0.55)
                      : (hover ? c.grass.withValues(alpha: 0.45) : c.line2)),
              width: inUse ? 1.4 : 1,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF4F8FD),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: _SkinFaceThumb.file(_skinPath(e), size: 46),
                    ),
                    if (inUse)
                      Positioned(
                        left: 3,
                        top: 3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: c.grass,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (hover)
                      Positioned(
                        top: -2,
                        right: -2,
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
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                e.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                inUse ? '当前使用' : '${e.model.label}${cape ? ' · 披风' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w500,
                  color: inUse ? c.grassDeep : c.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _compactBuiltinTile(BuiltinSkin skin, McColors c) {
    final currentName = _lib.current?.name;
    final inUse = currentName != null && currentName == skin.name;
    final cape = hasCapeBadge(skin.cape);
    return _SkinTile(
      child: (hover) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _busy ? null : () => _installBuiltin(skin),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(6, 6, 6, 5),
          decoration: BoxDecoration(
            color: hover ? const Color(0xFFF2F8FF) : c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: inUse
                  ? c.grass
                  : (hover ? c.grass.withValues(alpha: 0.45) : c.line2),
              width: inUse ? 1.4 : 1,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF4F8FD),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: _SkinFaceThumb.asset(skin.assetPath, size: 46),
                    ),
                    if (inUse)
                      Positioned(
                        left: 3,
                        top: 3,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: c.grass,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            '当前',
                            style: TextStyle(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    if (hover)
                      Positioned(
                        top: -2,
                        right: -2,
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
                          _cardIcon(
                            c,
                            Icons.view_in_ar_outlined,
                            '3D 预览',
                            () => _openBuiltin3d(skin),
                            highlight: true,
                          ),
                        ]),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              Text(
                skin.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                '${skin.skinModel.label}${cape ? ' · 披风' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w500,
                  color: c.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }


  /// 披风标识徽章：叠在卡片预览左上角，和右上角的预览按钮不冲突。
  /// 内置皮肤看 `cape` 字段，本地皮肤看 `capeFileName`。
  static bool hasCapeBadge(String? capeName) =>
      capeName != null && capeName.isNotEmpty;

  String _skinPath(SkinEntry e) =>
      '${_lib.rootDir}${Platform.pathSeparator}${e.fileName}';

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





/// 卡片头像：从 64×64 / 64×32 皮肤贴图里裁出正面脸部（含外层帽/头饰），
/// 用最近邻缩放保持像素感；比整身缩略图在 3 列小卡里更容易辨认。
class _SkinFaceThumb extends StatefulWidget {
  const _SkinFaceThumb.file(this.path, {this.size = 46})
      : assetPath = null;

  const _SkinFaceThumb.asset(this.assetPath, {this.size = 46})
      : path = null;

  final String? path;
  final String? assetPath;
  final double size;

  @override
  State<_SkinFaceThumb> createState() => _SkinFaceThumbState();
}

class _SkinFaceThumbState extends State<_SkinFaceThumb> {
  ui.Image? _image;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _SkinFaceThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.assetPath != widget.assetPath) {
      _failed = false;
      _load();
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      Uint8List? bytes;
      final path = widget.path;
      final assetPath = widget.assetPath;
      if (path != null) {
        final file = File(path);
        if (!file.existsSync()) {
          if (mounted) setState(() => _failed = true);
          return;
        }
        bytes = file.readAsBytesSync();
      } else if (assetPath != null) {
        final data = await rootBundle.load(assetPath);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      }
      if (bytes == null) return;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      final old = _image;
      setState(() => _image = frame.image);
      old?.dispose();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Icon(Icons.person_outline_rounded,
          size: widget.size * 0.62, color: const Color(0xFF8FA8BF));
    }
    if (_image == null) {
      return SizedBox(
        width: widget.size,
        height: widget.size,
        child: const Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 1.5),
          ),
        ),
      );
    }
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: CustomPaint(painter: _FacePainter(_image!)),
    );
  }
}

class _FacePainter extends CustomPainter {
  const _FacePainter(this.image);
  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    final dst = Offset.zero & size;
    final paint = Paint()
      ..filterQuality = FilterQuality.none
      ..isAntiAlias = false;
    canvas.drawImageRect(
      image,
      const Rect.fromLTWH(8, 8, 8, 8),
      dst,
      paint,
    );
    if (image.width >= 64 && image.height >= 64) {
      canvas.drawImageRect(
        image,
        const Rect.fromLTWH(40, 8, 8, 8),
        dst,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FacePainter oldDelegate) =>
      oldDelegate.image != image;
}