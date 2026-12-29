// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 SkinTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_tab.dart';

extension _SkinTabImport on SkinTabState {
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
}
