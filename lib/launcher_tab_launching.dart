// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherLaunching on LauncherTabState {
  Future<void> quickLaunch() async {
    if (_running) {
      await _stopGame();
      return;
    }
    await _launch();
  }

  /// 联机页「一键加入」：把地址注入一次性启动参数，再走正常启动流程。
  ///
  /// [viaLan] 为 true 时走 LAN 发现模式：不注入 joinAddress（启动到主菜单），
  /// 禁用离线皮肤 agent，并提示用户在多人列表点击 LAN 世界加入。
  /// 这是离线账号进 MC 26.x 原版 LAN 世界的唯一可行路径 —— quickPlay 直连
  /// 写死 ServerData.Type.OTHER，正版验证失败即被断开（jar 反编译实证）。
  Future<void> joinServer(
    String address, {
    bool viaLan = false,
    int? forwardPort,
  }) async {
    if (_running) {
      widget.onWarn('游戏正在运行，先停止再加入服务器');
      // 联机页在调用本方法前可能已建立 EasyTier 端口映射；启动被拒绝时
      // 没有后续流程清理它，必须在这里移除，避免 core 里残留无效规则。
      if (forwardPort != null) {
        await EasyTierPortForward(dataDir: widget.cfg.dataDir)
            .remove(forwardPort);
      }
      return;
    }
    _store.pendingJoinAddress = viaLan ? '' : address;
    _store.pendingJoinViaLan = viaLan;
    _store.pendingLanAddress = address;
    if (viaLan) {
      await _startLanAnnouncerIfNeeded(address, forwardPort: forwardPort);
      // 整合包自带大量官方服务器条目，LAN 世界排在列表最底部，
      // FancyMenu 也可能接管多人界面。把房主世界直接写入服务器列表顶部，
      // 保证一打开多人游戏就能看到并点击加入，不依赖 LAN 世界是否渲染。
      //
      // 写房主直连地址，而不是本机代理/映射端口：后者（如 127.0.0.1:64437）
      // 会随启动器退出、EasyTier 重连或映射规则丢失而失效，二次进入时
      // 点服务器列表就「连接被拒绝」；房主虚拟 IP:端口只要房间还在就可达，
      // 和用户手动输入 IP:端口能进的路径完全一致。LAN 伪造广播仍指向本机
      // 转发端口（MC 用广播源 IP 作为地址，必须走本机代理）。
      final inst = _instance;
      final parsed = parseHostPort(address);
      if (inst != null) {
        try {
          final endpoint =
              parsed != null ? '${parsed.host}:${parsed.port}' : null;
          if (endpoint != null) {
            final isolation =
                _store.isolationFor(inst.id, root: inst.gameRoot);
            final gameDir = gameDirectoryFor(inst.gameRoot, inst, isolation);
            final serversDat =
                '$gameDir${Platform.pathSeparator}servers.dat';
            upsertServerEntryFile(
              serversDat,
              hostPort: endpoint,
              name: kLanAnnouncerMotd,
            );
            widget.onLog(
                '已把「$kLanAnnouncerMotd」写入多人游戏服务器列表顶部（$endpoint）');
          }
        } catch (e) {
          widget.onWarn('写入多人游戏服务器列表失败：$e');
        }
      }
    }
    // 一次性联机状态的清理由 _launch() 的最终轮次负责（见其 finally）。
    // 不能在这里清：若启动途中因缺加载器自动安装而 restart，下一轮 _launch()
    // 仍需这些状态保持 LAN 模式；提前清空会让重启那一局退回普通启动并注入 agent。
    await _launch();
  }

  /// LAN 联机地址方案（逐级兜底）：
  /// 1. 探测真实 LAN 广播（同机 / 广播中继生效）→ 直接可用，不伪造；
  /// 2. 联机页已建立 EasyTier port-forward → 只发伪造广播，[AD] 用映射端口；
  /// 3. 否则用工坊内置 TCP 代理 → 发广播 + 本机转发。
  /// 失败只记日志，不阻断启动——用户仍可手动输入地址连接。
  /// 返回 LAN 世界实际使用的本机入口端口（转发/代理端口）；没有启用
  /// 伪造广播（收到真实广播、仅 LAN 模式或启动失败）时返回 null。
  Future<int?> _startLanAnnouncerIfNeeded(
    String address, {
    int? forwardPort,
  }) async {
    final parsed = parseHostPort(address);
    if (parsed == null) {
      widget.onWarn('LAN 联机地址格式错误：$address');
      return null;
    }

    // 联机页在加入房间时可能已经添加了 EasyTier 映射；任何不走该映射的
    // 路径都要主动移除，避免 core 里残留无用的端口规则。
    final portForward = forwardPort == null
        ? null
        : EasyTierPortForward(dataDir: widget.cfg.dataDir);
    Future<void> dropUnusedForward() async {
      if (forwardPort != null) await portForward?.remove(forwardPort);
    }

    if (await detectReachableLanBroadcast(
      parsed.port,
      expectedHost: parsed.host,
    )) {
      widget.onLog('已收到房主真实 LAN 广播，跳过伪造广播');
      await dropUnusedForward();
      return null;
    }

    final mode = widget.cfg.lanAddressMode;
    if (mode == 'lan') {
      widget.onWarn(
        '未收到房主 LAN 广播，当前为「仅 LAN」模式，不会伪造；'
        '请确认与房主同网段，或把地址方案切到「自动」',
      );
      await dropUnusedForward();
      return null;
    }

    // forwardPort 非空 = 第 2 级；空则第 3 级。用户在联机页强制 ET 映射但
    // 添加失败时联机页会回退（不传 forwardPort），这里自动落到内置代理。
    final viaEasyTier = forwardPort != null;
    // 组播出卡：在所有候选网卡上同时发送，而不是只钉物理网卡。
    // EasyTier 虚拟网卡启用后接口 metric 往往更低，MC 的 MulticastSocket
    // 会默认加入虚拟网卡上的 224.0.2.60；只从物理网卡发包时 MC 收不到 ——
    // 表现就是「进了房间但多人列表没有世界」，而手动输入 IP 却能进。
    final lanIfaces = collectLanInterfaceIpv4s(
      (await NetworkInterface.list(type: InternetAddressType.IPv4))
          .expand((ni) => ni.addresses)
          .map((a) => a.address),
    );
    final announcer = LanWorldAnnouncer(
      motd: kLanAnnouncerMotd,
      targetHost: parsed.host,
      targetPort: parsed.port,
      useBuiltInProxy: !viaEasyTier,
      externalPort: forwardPort,
      multicastInterfaces: lanIfaces,
      // 先停保活（等待进行中的重建收尾），再移除规则，避免「刚移除又被续上」。
      onStop: viaEasyTier
          ? () async {
              await _forwardKeepAlive?.stop();
              _forwardKeepAlive = null;
              await portForward!.remove(forwardPort);
            }
          : null,
      // 房客在列表里点了世界但代理连不上房主时，MC 只会显示「连接失败」。
      // 把真实 socket 错误转到运行日志，用户才知道该让房主重开局域网还是换端口。
      onError: (msg) {
        if (mounted) widget.onWarn(msg);
      },
    );
    try {
      final localPort = await announcer.start();
      _lanAnnouncer = announcer;
      if (viaEasyTier) {
        // 自动续命：EasyTier core 重连/重启会丢 port-forward 规则，本机映射
        // 端口随之消失，此时 LAN 广播仍指向该端口 → 点 LAN 世界「连接被拒绝」。
        // 后台周期探活，掉线后用同一端口重建规则，直到游戏退出停止广播。
        _forwardKeepAlive = portForward!.startKeepAlive(
          bindPort: forwardPort,
          dstHost: parsed.host,
          dstPort: parsed.port,
          onRebuilt: () {
            if (mounted) {
              widget.onLog(
                'EasyTier 端口映射已自动重建：本机 $forwardPort → 房主 $address',
              );
            }
          },
          onRebuildFailed: () {
            if (mounted) {
              widget.onWarn('EasyTier 端口映射失效（本机 $forwardPort 不再监听），'
                  '正在自动重试重建…');
            }
          },
        );
      }
      widget.onLog(
        viaEasyTier
            ? 'LAN 广播已启用：EasyTier 映射本机 $localPort → 房主 $address'
            : 'LAN 广播代理已启动：本机 $localPort → 房主 $address',
      );
      widget.onLog(
        lanIfaces.isEmpty
            ? '广播出口网卡：系统默认'
            : '广播出口网卡：${lanIfaces.join('、')}',
      );
      widget.onLog('多人列表点「$kLanAnnouncerMotd」加入');
      return localPort;
    } catch (e) {
      widget.onWarn('LAN 广播代理启动失败：$e');
      // start 成功后 onStop 才生效；start 本身失败时需在这里兜底清理映射。
      final started = announcer.localProxyPort != null;
      await announcer.stop();
      if (!started) await dropUnusedForward();
      return null;
    }
  }

  /// 回收实例下过期的 natives_*（多开产物，详见 [pruneStaleNatives]）。
  /// 纯优化动作：失败只记日志，绝不影响启动。
  void _pruneStaleNatives(String versionId, {required String keepTag}) {
    try {
      final dir =
          '${_store.minecraftDir}${Platform.pathSeparator}'
          'versions${Platform.pathSeparator}$versionId';
      final removed = pruneStaleNatives(dir, keepTag: keepTag);
      if (removed.isNotEmpty) {
        widget.onLog(
          '已清理 ${removed.length} 个过期 natives 目录：${removed.join('、')}',
        );
      }
    } catch (_) {}
  }

  Future<void> _launch() async {
    final inst = _instance;
    if (inst == null) {
      widget.onWarn('还没有可启动的实例，先去「原版游戏」装一个版本');
      if (_store.pendingJoinViaLan) {
        LanSessionNotice.instance.report('联机失败：还没有可启动的实例，请先装一个游戏版本');
      }
      widget.onNavigate?.call(11);
      return;
    }
    if (_preparing) return;
    var restartLaunch = false;
    setState(() {
      _preparing = true;
      _diag = null;
      _prepMsg = '检查 Java 与依赖…';
    });
    try {
      var java = await _resolveJava(inst);
      if (java == null) {
        final ok = await _confirm(
          '缺少 Java $_requiredJava',
          '这个实例需要 Java $_requiredJava，本机没有找到合适的运行时。\n\n'
              '是否现在自动下载 Temurin JDK $_requiredJava（约 180–300 MB）？',
        );
        if (!ok) return;
        setState(() => _prepMsg = '下载 Java $_requiredJava…');
        final tracker = DownloadManager.instance.startStaged(
          '下载 Java $_requiredJava',
          stages: const ['查询', '下载', '解压', '完成'],
        );
        late final JavaDownloadResult r;
        try {
          r = await downloadJava(
            _requiredJava,
            '${widget.cfg.dataDir}${Platform.pathSeparator}java',
            fallbackRoots: _javaFallbackRoots(),
            flavor: _store.javaFlavor,
            onProgress: (p) {
              tracker.report(p);
              setState(() => _prepMsg = '${p.stage}：${p.message}');
            },
            cancel: () => tracker.cancelled,
            gate: tracker.gate.gate,
          );
          tracker.finish();
          _memoJavaRoot(r.root);
        } catch (e) {
          tracker.fail(e);
          rethrow;
        }
        await _probeJava();
        final found = _javas.where((j) => j.path == r.javaExe).toList();
        if (found.isEmpty) {
          widget.onWarn('Java 下载完成但没探测到，请手动选择：${r.javaExe}');
          return;
        }
        java = found.first;
      }

      // PCL 同款 Java 兼容性预检：32 位 JVM 无法用满大内存、Java 版本
      // 明显高于游戏要求时容易出 NoSuchMethodError，只提示不阻断。
      final memMb =
          _store.peekOverride(inst.id, root: inst.gameRoot)?.maxMemoryMb ??
          _store.maxMemoryMb;
      if (java.arch.toLowerCase() == 'x86' && memMb > 1024) {
        widget.onWarn(
          '当前选中的是 32 位 Java（${java.label}），却分配了 $memMb MB 内存。'
          '32 位 JVM 通常最多只能用到约 1.2GB，建议换 64 位 Java 或把内存调到 1024MB 以下。',
        );
      }
      final wantJava = inst.javaMajor > 0
          ? inst.javaMajor
          : recommendedJavaMajor(inst.mcVersion);
      if (java.major > wantJava + 1) {
        widget.onWarn(
          'Java ${java.major} 明显高于 Minecraft ${inst.mcVersion} 需要的 Java $wantJava，'
          '可能出现类缺失或模组兼容问题；可在设置里为这个版本单独指定 Java。',
        );
      }

      // PCL 同款「启动前执行命令」：可全局配置，也可按实例覆盖。
      final preCommand = _store.preLaunchCommandFor(
        inst.id,
        root: inst.gameRoot,
      );
      if (preCommand.trim().isNotEmpty) {
        final wait = _store.preLaunchWaitFor(inst.id, root: inst.gameRoot);
        setState(() => _prepMsg = '执行启动前命令…');
        final run = Process.run('cmd', [
          '/c',
          preCommand,
        ], workingDirectory: _store.minecraftDir);
        if (wait) {
          final r = await run;
          if (r.exitCode != 0) {
            widget.onWarn('启动前命令失败（退出码 ${r.exitCode}）：${r.stderr}');
            return;
          }
          widget.onLog('启动前命令完成');
        } else {
          unawaited(
            run
                .then((r) {
                  if (r.exitCode != 0) {
                    widget.onWarn('启动前命令失败（未等待）：${r.stderr}');
                  }
                })
                .catchError((e) => widget.onWarn('启动前命令失败：$e')),
          );
        }
      }

      // 启动前体检：有 mod 但版本是原版/OptiFine → mod 不会生效，先问用户。
      final missing = detectLoaderMissing(inst);
      if (missing != null) {
        setState(() => _prepMsg = '分析 mod 所需的加载器…');
        final hints = await _loaderHintsFor(inst);
        final suggestions = suggestLoaders(hints);
        final result = await _confirmLoaderMissing(missing, suggestions);
        if (result.choice == _LoaderMissingChoice.cancel) return;
        if (result.choice == _LoaderMissingChoice.goInstall) {
          widget.onLog('已取消启动，请为 Minecraft ${inst.mcVersion} 安装加载器后再启动');
          widget.onNavigate?.call(11);
          return;
        }
        if (result.choice == _LoaderMissingChoice.install &&
            result.suggestion != null) {
          final ok = await _installSuggestedLoader(
            inst,
            java,
            result.suggestion!,
          );
          if (!ok) return;
          // 装完已自动切换到新版本；等 finally 清掉 _preparing 后重新走启动。
          restartLaunch = true;
          return;
        }
        widget.onWarn('已忽略加载器缺失提示，本次启动 mod 可能不生效');
      }

      setState(() => _prepMsg = '构建启动命令…');
      // 版本隔离决定 game_directory：隔离时游戏读写版本目录（PCL 同款）。
      final isolation = _store.isolationFor(inst.id, root: inst.gameRoot);
      final gameDir = gameDirectoryFor(inst.gameRoot, inst, isolation);

      // 离线皮肤准备：按角色性别决定生效皮肤（男 Steve / 女 Alex）。
      String skinJarPath = '';
      String skinApiRoot = '';
      // 正版登录：读凭据库里的微软会话，快过期就用 refresh_token 续期。
      // 拿不到完整会话时按离线启动并明确告知——绝不带半截 token 硬上，
      // 那样游戏只会抛 `Invalid session`，用户反而不知道是账号问题。
      MsaSession? msaSession;
      if (_store.accountType == kAccountMicrosoft) {
        final stored = await SecureMsaTokenStore().read();
        if (stored == null || !stored.isValid) {
          widget.onWarn('正版凭据已失效，本次按离线身份启动（可在账号页重新登录）');
        } else {
          try {
            msaSession = await MsaAuthService.ensureFresh(
              clientId: resolveMsaClientId(_store.msaClientId),
              session: stored,
            );
            if (!identical(msaSession, stored)) {
              await SecureMsaTokenStore().write(msaSession);
              widget.onLog('正版令牌已自动续期');
            }
          } catch (e) {
            msaSession = null;
            widget.onWarn('正版登录续期失败，本次按离线身份启动：$e');
          }
        }
      }
      final useMsaAuth = msaSession != null && msaSession.isValid;
      // 玩家身份自检：同名但 UUID 不同，存档与服务器都会把你当成另一个人
      // （物品/进度留在旧 ID 名下，OP 与白名单也对不上）。只提示，不挡启动。
      final effectiveName = useMsaAuth
          ? msaSession.name
          : sanitizeOfflineUsername(_store.username);
      final effectiveUuid = useMsaAuth
          ? msaSession.uuid
          : offlineUuid(effectiveName);
      try {
        final conflict = findStoredPlayerIdConflict(
          roots: [gameDir, inst.gameRoot],
          username: effectiveName,
          currentUuid: effectiveUuid,
        );
        if (conflict != null) widget.onWarn(conflict.message);
      } catch (e) {
        widget.onWarn('玩家 ID 自检失败（不影响启动）：$e');
      }
      final skinLib = SkinLibrary.shared(widget.cfg.dataDir);
      await skinLib.load();
      final gender = CharacterGenderX.fromWire(_store.characterGender);
      final effectiveSkin = resolveEffectiveSkin(
        gender,
        skinLib.current,
        currentPath: skinLib.currentPath(),
      );
      if (effectiveSkin.mismatch) {
        widget.onWarn(
          '选择的皮肤与角色不一致：当前皮肤是 ${skinLib.current?.model.label}，'
          '角色为 ${gender.label}，将使用默认皮肤 ${gender.defaultSkinName} 进入游戏。',
        );
      }
      // 男 + 未选皮肤 + 无披风：游戏内建就是 Steve，保持原行为不注入 agent；
      // 女 / 选了皮肤 / 生效皮肤带披风：必须注入，才能把 Alex / 自定义皮肤
      // 或 CAPE.url 交给游戏。
      final hasCape = effectiveSkin.capeBytes?.isNotEmpty ?? false;
      // LAN 发现联机必须纯离线、不注入 agent：agent 会由 ProfileKeyFilter
      // 塞 1 字节假签名 AA==，被原版 LAN 服务端拒绝（Invalid signature for
      // profile public key）。跳过皮肤注入，用默认 Steve/Alex 进服。
      final skinWouldInject =
          gender == CharacterGender.female ||
          skinLib.current != null ||
          hasCape;
      // 正版账号不需要任何皮肤 agent：皮肤和披风由 Mojang 按 uuid 下发；
      // 而且注入会把 session service 劫持到本地源，正版 token 反而通不过。
      final needsSkinInjection =
          !useMsaAuth && skinWouldInject && !_store.pendingJoinViaLan;
      if (!useMsaAuth && _store.pendingJoinViaLan && skinWouldInject) {
        widget.onWarn('LAN 联机本次使用默认皮肤（离线皮肤注入会导致被服务器拒绝）');
      }
      if (useMsaAuth) {
        widget.onLog('正版登录：${msaSession.name}（皮肤披风由官方下发）');
      } else if (needsSkinInjection) {
        try {
          setState(() => _prepMsg = '准备离线皮肤…');
          // 整合包自带 CustomSkinLoader 时会劫持皮肤加载、绕过 authlib-injector；
          // 把当前皮肤/披风同步到它的 LocalSkin 目录并设为优先，才能真正生效。
          // 这一步是增强项，失败只告警，绝不影响正常的 agent 注入流程。
          try {
            final csl = syncSkinToCsl(
              gameDir: gameDir,
              username: _store.username,
              skinBytes: effectiveSkin.bytes,
              capeBytes: effectiveSkin.capeBytes,
            );
            if (csl.applied) widget.onLog(csl.message);
          } catch (e) {
            widget.onWarn('同步皮肤到 CustomSkinLoader 失败（不影响启动）：$e');
          }
          // CSL 加载了披风但游戏里看不见，最常见原因是 1.20.5+ 的皮肤部件
          // 开关把它关了（options.txt modelPart_cape:false）。带披风时强制打开。
          if (hasCape) {
            try {
              final shown = ensureCapeModelPartEnabled(gameDir);
              widget.onLog(
                shown
                    ? '已确保游戏内披风显示开启（options.txt modelPart_cape=true）'
                    : '未能自动开启游戏内披风显示，请在游戏内“选项 → 皮肤自定义”打开披风',
              );
            } catch (e) {
              widget.onWarn('自动开启游戏内披风显示失败（不影响启动）：$e');
            }
            // Epic Fight 开启化妆品时会用自己的布料披风图层，整层跳过原版
            // CapeLayer，导致 CSL 下发的披风完全不渲染。带披风时自动关掉。
            try {
              if (disableEpicFightCosmetics(gameDir)) {
                widget.onLog('已关闭 Epic Fight 化妆品披风（让 CSL 披风正常显示）');
              }
            } catch (e) {
              widget.onWarn('关闭 Epic Fight 化妆品披风失败（不影响启动）：$e');
            }
          }
          skinJarPath = await ensureAuthlibJar(
            '${widget.cfg.dataDir}${Platform.pathSeparator}authlib',
          );
          _skinServer = LocalYggdrasilServer(
            username: _store.username,
            library: skinLib,
            gender: gender,
            effectiveSkin: effectiveSkin,
          );
          skinApiRoot = await _skinServer!.start();
          final capeNote = hasCape ? '，披风已随皮肤下发（64×32）' : '，该皮肤无披风';
          widget.onLog(
            effectiveSkin.isDefault
                ? '离线皮肤已就绪：${effectiveSkin.displayName}（角色性别 ${gender.label}）$capeNote'
                : '离线皮肤已就绪：${effectiveSkin.displayName}$capeNote',
          );
        } catch (e) {
          // 皮肤准备失败不能拦住启动：降级为无皮肤启动并明确告知。
          skinJarPath = '';
          skinApiRoot = '';
          await _skinServer?.stop();
          _skinServer = null;
          widget.onWarn(
            '离线皮肤准备失败，本次按游戏默认皮肤启动'
            '（${gender == CharacterGender.female ? '将无法使用 Alex 皮肤' : '通常为 Steve'}）：$e',
          );
        }
      }
      // 启动前体检：缺文件时弹窗提示，可尝试补全；补不全也允许启动
      // （保留 PCL 的「不硬拦」哲学，真缺文件交给 JVM 报错 + 崩溃分析）。
      // 注意：根因「游戏目录选错导致补到空壳目录」已在 _bootstrap 修复，
      // 正常不会误报；这里只是兜底提示。
      var plan = buildLaunchPlan(
        _store.toSettings(
          inst.id,
          java.path,
          gameDirectory: gameDir,
          rootDir: inst.gameRoot,
          javaMajor: java.major,
          skinJarPath: skinJarPath,
          skinApiRoot: skinApiRoot,
          launcherVersion: kAppVersionShort,
          msaSession: msaSession,
        ),
      );
      if (plan.missingFiles.isNotEmpty) {
        final choice = await _confirmFilesMissing(
          plan.missingFiles,
          inst.gameRoot,
        );
        if (choice == _FilesMissingChoice.cancel) return;
        if (choice == _FilesMissingChoice.download) {
          setState(() => _prepMsg = '补全缺失文件…');
          final session = await DownloadManager.instance.repair(
            mcDir: inst.gameRoot,
            versionId: inst.id,
            files: collectMissingLaunchFiles(inst.gameRoot, inst.id),
            source: DownloadSource(
              useMirror: _store.downloadMirror == 'bmclapi',
            ),
            onProgress: (p) =>
                setState(() => _prepMsg = '${p.stage}：${p.message}'),
          );
          final fixed = session.doneFiles;
          final errors = session.items
              .where((e) => e.status == DownloadItemStatus.failed)
              .map((e) => '${e.label}: ${e.error}')
              .toList();
          plan = buildLaunchPlan(
            _store.toSettings(
              inst.id,
              java.path,
              gameDirectory: gameDir,
              rootDir: inst.gameRoot,
              javaMajor: java.major,
              skinJarPath: skinJarPath,
              skinApiRoot: skinApiRoot,
              launcherVersion: kAppVersionShort,
              msaSession: msaSession,
            ),
          );
          if (plan.missingFiles.isNotEmpty) {
            // 补不全也照常启动，只把真实原因作为警告记录，绝不阻断。
            final names = plan.missingFiles
                .take(5)
                .map((p) => '· ${p.split(Platform.pathSeparator).last}')
                .join('\n');
            final more = plan.missingFiles.length > 5 ? '\n· …' : '';
            final reasons = errors.isEmpty
                ? ''
                : '\n补全失败：${errors.take(3).join('；')}';
            widget.onWarn(
              '补全 $fixed 个后仍提示缺 ${plan.missingFiles.length} 个文件'
              '（已尝试启动，若真的缺文件游戏会报错）：\n'
              '$names$more$reasons',
            );
          }
        }
      }

      // 多开产生的 natives_<tag> 从来没有回收路径，长期使用会堆一堆
      // 20–50MB 的原生库副本。启动前顺手回收：保留当前会话 + 3 天内
      // 改动过的（另一个正在运行的会话刚写过，不会误删）。
      _pruneStaleNatives(inst.id, keepTag: '');

      setState(() {
        _prepMsg = '';
        _sub = 2;
        _logLines = [];
      });
      if (_store.minimizeOnLaunch) {
        try {
          await windowManager.minimize();
        } catch (_) {}
      }
      widget.onLog(
        '启动 ${inst.id}（Java ${java.major}，${_store.maxMemoryMb} MB）',
      );
      if (_store.pendingJoinViaLan) {
        widget.onLog('LAN 联机模式：进入主菜单后，点「多人游戏」→ 局域网列表里的房主世界加入');
      }
      // 记住本次实际用的 JVM 参数：崩溃后排查 JPMS 冲突时可直接核对 -p 上的 jar。
      // 放在 launch 之前，JVM 起不来（也会进崩溃分析）时同样有据可查。
      _lastJvmArgs = List<String>.of(plan.jvmArgs);
      final result = await _runner.launch(plan);
      // 游戏进程已退出，本地皮肤服务立即关闭，不留后台端口。
      await _skinServer?.stop();
      _skinServer = null;
      _lastCrashReport = result.crashReportPath;
      final diag = analyzeCrash(
        reportPath: result.crashReportPath,
        // 先喂 hs_err / crash-reports 正文：原生崩溃时 latest.log 是断的，
        // 只有这些文件里有真正的出错位置。
        logTail: result.evidence.isEmpty
            ? result.tail
            : '${result.evidence}\n\n${result.tail}',
        exitCode: result.exitCode,
        userStopped: result.stoppedByUser,
      );
      if (!mounted) return;
      setState(() {
        _diag = diag;
        if (diag.crashed) _sub = 3;
        _instances = scanInstances(
          _store.minecraftDir,
          isolation: _store.versionIsolation,
        );
      });
      if (diag.crashed) {
        widget.onWarn('游戏异常退出：${diag.headline}');
        // 从联机页发起的那一局崩了，用户在联机页看不到启动页的日志，
        // 只会觉得「联机还是连不上」。把原因顶到联机页。
        if (_store.pendingJoinViaLan) {
          LanSessionNotice.instance.report('游戏启动后崩溃：${diag.headline}');
        }
      } else {
        widget.onLog('游戏正常退出（${result.duration.inSeconds} 秒）');
      }
    } catch (e) {
      widget.onWarn('启动失败：$e');
      // 同上：联机启动的失败原因必须回流到联机页，否则表现为「点了没反应」。
      if (_store.pendingJoinViaLan) {
        LanSessionNotice.instance.report('联机启动失败：$e');
      }
    } finally {
      // 兜底：任何路径退出都关掉本地皮肤服务（正常退出路径已在上面关过，这里幂等）。
      await _skinServer?.stop();
      _skinServer = null;
      if (mounted) setState(() => _preparing = false);
      if (restartLaunch) {
        // 缺加载器自动安装后重启：保留一次性联机参数与 LAN 广播代理，
        // 让下一轮 _launch() 仍是 LAN 模式（不注入 agent、继续用代理）。
        // 清理由最终轮的 finally 完成，这里绝不提前清。
        unawaited(_launch());
      } else {
        // 最终退出：清空一次性联机参数与广播代理，避免下次普通启动误联机/端口占用。
        _store.pendingJoinAddress = '';
        _store.pendingJoinViaLan = false;
        _store.pendingLanAddress = '';
        await _lanAnnouncer?.stop();
        _lanAnnouncer = null;
      }
    }
  }

  /// 多开：启动一个额外游戏会话，不影响当前主 runner 的日志与状态。
  ///
  /// 复用 Java 解析与启动计划构建，但跳过「缺文件弹窗」这类交互式体检
  /// （多开通常是同一实例再开一窗，依赖已就绪）；natives 目录按会话 tag 隔离。
  Future<void> _launchAnother() async {
    final inst = _instance;
    if (inst == null) {
      widget.onWarn('还没有可启动的实例');
      return;
    }
    if (_preparing) return;
    setState(() => _preparing = true);
    try {
      final java = await _resolveJava(inst);
      if (java == null) {
        widget.onWarn('没有可用的 Java $_requiredJava，无法多开');
        return;
      }
      final isolation = _store.isolationFor(inst.id, root: inst.gameRoot);
      final gameDir = gameDirectoryFor(inst.gameRoot, inst, isolation);
      final sessionId = _sessions.nextId(inst.id);
      final tag = sessionId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      // 多开沿用同一个账号身份，否则新会话会退回离线 uuid、变成另一个玩家。
      // 正版账号直接复用凭据库里的会话；过期时这里不再单独续期（续期是
      // 主启动流程的职责），过期就按离线开，避免两个会话抢刷新同一 token。
      MsaSession? msaSession;
      if (_store.accountType == kAccountMicrosoft) {
        final stored = await SecureMsaTokenStore().read();
        if (stored != null && stored.isValid) msaSession = stored;
      }
      var plan = buildLaunchPlan(
        _store.toSettings(
          inst.id,
          java.path,
          gameDirectory: gameDir,
          rootDir: inst.gameRoot,
          javaMajor: java.major,
          nativesTag: tag,
          launcherVersion: kAppVersionShort,
          msaSession: msaSession,
        ),
      );
      if (plan.missingFiles.isNotEmpty) {
        widget.onWarn(
          '该实例有 ${plan.missingFiles.length} 个文件缺失，多开可能失败；'
          '建议先用主启动流程补全依赖',
        );
      }
      _pruneStaleNatives(inst.id, keepTag: tag);
      _sessions.launch(
        inst.id,
        plan,
        onLog: (line) => widget.onLog('[$sessionId] $line'),
        onPhase: (_) {
          if (mounted) {
            setState(() => _sessionViews = _sessions.snapshot());
          }
        },
      );
      setState(() => _sessionViews = _sessions.snapshot());
      widget.onLog('已多开会话 $sessionId（Java ${java.major}）');
    } catch (e) {
      widget.onWarn('多开失败：$e');
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  /// 停止一个多开会话。
  Future<void> _stopSession(String id) async {
    await _sessions.stop(id);
    if (mounted) setState(() => _sessionViews = _sessions.snapshot());
    widget.onLog('已结束会话 $id');
  }

  /// 关闭全部多开会话。
  Future<void> _stopAllSessions() async {
    if (_sessions.isEmpty) return;
    final ok = await _confirm('关闭全部会话', '确定要结束所有多开的游戏吗？未保存的进度会丢失。');
    if (!ok) return;
    await _sessions.stopAll();
    if (mounted) setState(() => _sessionViews = _sessions.snapshot());
    widget.onLog('已关闭全部多开会话');
  }

  /// 从本机选择 .jar 安装到当前实例的 mods 目录。
  /// 文件名原样保留（包括 .jar.disabled 这类禁用后缀，绝不剥离）。
  Future<void> _installModFiles() async {
    final inst = _instance;
    if (inst == null || inst.gameRoot.isEmpty) {
      widget.onWarn('请先选择游戏版本');
      return;
    }
    // 必须与 _loadMods / 启动组装同口径使用 instanceModsDir（首参为实例
    // gameRoot）：自包含整合包的包根不是 .minecraft，若按 _store.minecraftDir
    // 计算会装到 .minecraft/versions/<内部版本号>/mods，列表和游戏都读不到。
    final dir = instanceModsDir(
      inst,
      isolation: _store.isolationFor(inst.id, root: inst.gameRoot),
    );
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['jar', 'zip', 'disabled'],
        allowMultiple: true,
        dialogTitle: '选择要安装的 Mod 文件',
      );
      if (result == null || result.files.isEmpty) return;
      Directory(dir).createSync(recursive: true);
      var installed = 0;
      var skipped = 0;
      for (final f in result.files) {
        final src = f.path;
        if (src == null) continue;
        final dest = File('$dir${Platform.pathSeparator}${f.name}');
        if (dest.existsSync()) {
          skipped++;
          continue;
        }
        await File(src).copy(dest.path);
        installed++;
      }
      await _loadMods();
      widget.onLog(
        '已安装 $installed 个 Mod 到 $dir'
        '${skipped > 0 ? '，跳过 $skipped 个同名文件' : ''}',
      );
    } catch (err) {
      widget.onWarn('安装 Mod 失败：$err');
    }
  }

  /// 扫描当前实例的 mods 目录，收集每个已启用 mod 的加载器线索。
  Future<List<ModLoaderHint>> _loaderHintsFor(InstanceInfo inst) async {
    final dir = instanceModsDir(
      inst,
      isolation: _store.isolationFor(inst.id, root: inst.gameRoot),
    );
    if (!Directory(dir).existsSync()) return const [];
    try {
      final mods = await loadModsInIsolate(dir);
      return [
        for (final m in mods)
          if (m.enabled) ModLoaderHint(m.loaderKind, m.displayName),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 加载器类别是否与清单里写的一致（清单存的是 `forge`/`neoforge`/…）。
  bool _sameLoaderKind(ModLoaderKind kind, String loader) {
    final l = loader.trim().toLowerCase();
    switch (kind) {
      case ModLoaderKind.forge:
        return l.contains('forge') && !l.contains('neo');
      case ModLoaderKind.neoForge:
        return l.contains('neo');
      case ModLoaderKind.fabric:
        return l.contains('fabric');
      case ModLoaderKind.quilt:
        return l.contains('quilt');
    }
  }

  /// 切换当前选中的游戏版本并落盘。
  ///
  /// 安装加载器后立即调用：新版本才是带加载器的那个实例，
  /// 按推断出的加载器类型直接下载安装，并切换到新版本。
  Future<bool> _installSuggestedLoader(
    InstanceInfo inst,
    JavaInfo java,
    LoaderSuggestion suggestion,
  ) async {
    final tracker = DownloadManager.instance.startStaged(
      '安装 ${suggestion.label} 加载器',
      stages: const ['加载器', '加载器库', '安装包', '安装'],
    );
    try {
      final source = DownloadSource(
        useMirror: _store.downloadMirror == 'bmclapi',
      );
      void progress(DownloadTaskProgress p) {
        tracker.report(p);
        if (mounted) setState(() => _prepMsg = '${p.stage}：${p.message}');
      }

      setState(() => _prepMsg = '下载 ${suggestion.label} 加载器…');
      // 装到实例自己所属的游戏根：自包含整合包的 libraries/versions 在包根，
      // 装进 `.minecraft` 只会得到一份「包根里仍没有加载器」的死版本。
      final root = inst.gameRoot;
      late final String newId;
      if (suggestion.kind == ModLoaderKind.fabric ||
          suggestion.kind == ModLoaderKind.quilt) {
        newId = await installFabricLike(
          root,
          mcVersion: inst.mcVersion,
          quilt: suggestion.kind == ModLoaderKind.quilt,
          source: source,
          onProgress: progress,
          gate: tracker.gate.gate,
        );
      } else {
        // 整合包清单里写明了加载器版本（如 forge-47.4.0）就严格按清单装，
        // 绝不取该 MC 版本的最新 Forge：最新版与本包 Mod 不配套，
        // 装完往往连主类都进不去。
        final packReq = readPackRequirementFile(root);
        var version = '';
        if (packReq != null &&
            packReq.mcVersion == inst.mcVersion &&
            _sameLoaderKind(suggestion.kind, packReq.loader)) {
          version = packReq.loaderVersion.trim();
          if (version.isNotEmpty) {
            widget.onLog('按整合包清单安装 ${packReq.loader} $version');
          }
        }
        if (version.isEmpty) {
          version =
              await resolveLoaderVersion(suggestion.kind, inst.mcVersion) ?? '';
        }
        if (version.isEmpty) {
          tracker.fail('未找到适配 Minecraft ${inst.mcVersion} 的版本');
          widget.onWarn(
            '没能自动找到适配 Minecraft ${inst.mcVersion} 的 ${suggestion.label} 版本，'
            '请在「原版游戏」页手动选择',
          );
          widget.onNavigate?.call(11);
          return false;
        }
        newId = await installForgeLike(
          root,
          mcVersion: inst.mcVersion,
          loaderVersion: version,
          javaPath: java.path,
          neoForge: suggestion.kind == ModLoaderKind.neoForge,
          source: source,
          onProgress: progress,
          gate: tracker.gate.gate,
        );
      }

      tracker.finish();
      await selectVersion(newId);
      widget.onLog('已安装 ${suggestion.label} 加载器：$newId，并切换到该版本');
      final oldModsDir = modsDirFor(
        root,
        inst,
        isolation: _store.isolationFor(inst.id, root: inst.gameRoot),
      );
      final newInst = _instances.where((e) => e.id == newId).firstOrNull;
      final newModsDir = newInst == null
          ? ''
          : modsDirFor(
              root,
              newInst,
              isolation: _store.isolationFor(newId, root: newInst.gameRoot),
            );
      if (newModsDir.isNotEmpty && newModsDir != oldModsDir) {
        widget.onWarn(
          'mod 原来放在版本专用目录（$oldModsDir），新加载器版本不会读取。'
          '请把 mods 移到 .minecraft/mods 后再启动。',
        );
      }
      return true;
    } catch (e) {
      tracker.fail(e);
      widget.onWarn('安装 ${suggestion.label} 失败：$e');
      return false;
    }
  }

  Future<void> _stopGame() async {
    final ok = await _confirm('结束游戏', '确定要结束正在运行的 Minecraft 吗？未保存的进度会丢失。');
    if (!ok) return;
    await _runner.stop();
    widget.onLog('已请求结束游戏进程');
  }

  /// 加载器缺失弹窗：按 mod 类型给出一键安装入口，仍可取消/忽略/手动安装。
  Future<_LoaderMissingResult> _confirmLoaderMissing(
    LoaderMissingIssue issue,
    List<LoaderSuggestion> suggestions,
  ) async {
    final r = await showDialog<_LoaderMissingResult>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('启动前体检：mod 不会生效', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${issue.reason}\n\n${issue.advice}',
                  style: const TextStyle(fontSize: 12.5, height: 1.7),
                ),
                if (suggestions.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text(
                    '检测到 mod 需要的加载器：',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final s in suggestions.take(3)) ...[
                    Text(
                      '${s.label} × ${s.count}${s.examples.isEmpty ? '' : "（${s.examples.join('、')}）"}',
                      style: const TextStyle(fontSize: 11.5, height: 1.5),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () => Navigator.pop(
                          ctx,
                          _LoaderMissingResult(_LoaderMissingChoice.install, s),
                        ),
                        icon: const Icon(Icons.download_outlined, size: 15),
                        label: Text('一键安装 ${s.label}'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
                const Text(
                  '安装后会自动切换到新版本并继续启动；也可取消后手动选择。',
                  style: TextStyle(fontSize: 11, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(
              ctx,
              const _LoaderMissingResult(_LoaderMissingChoice.cancel),
            ),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              ctx,
              const _LoaderMissingResult(_LoaderMissingChoice.launchAnyway),
            ),
            child: const Text('仍然启动'),
          ),
          if (suggestions.isEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(
                ctx,
                const _LoaderMissingResult(_LoaderMissingChoice.goInstall),
              ),
              child: const Text('去装加载器'),
            ),
        ],
      ),
    );
    return r ?? const _LoaderMissingResult(_LoaderMissingChoice.cancel);
  }

  /// 文件体检缺失对话框：显示真实检查目录，永远给「仍然启动」出路。
  Future<_FilesMissingChoice> _confirmFilesMissing(
    List<String> missing,
    String minecraftDir,
  ) async {
    final r = await showDialog<_FilesMissingChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('启动前体检：部分文件未找到', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '体检提示下列文件不在预期位置（可能只是精简包/改名，未必真的缺）：',
                  style: TextStyle(fontSize: 12.5, height: 1.7),
                ),
                const SizedBox(height: 8),
                for (final p in missing.take(8))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '· ${p.split(Platform.pathSeparator).last}',
                          style: const TextStyle(fontSize: 11.5, height: 1.4),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(left: 10),
                          child: Text(
                            shortPath(p, keep: 4),
                            style: McColors.mono.copyWith(
                              fontSize: 10,
                              color: McColors.of(ctx).muted,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (missing.length > 8)
                  Text(
                    '· …另有 ${missing.length - 8} 个',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                const SizedBox(height: 12),
                Text(
                  '检查目录：$minecraftDir',
                  style: const TextStyle(fontSize: 11, height: 1.5),
                ),
                const SizedBox(height: 6),
                const Text(
                  '如果这不是你平时用的游戏目录，请到「设置 → 游戏目录」改正后再启动。'
                  '也可以直接启动，真缺文件时游戏会给出具体报错。',
                  style: TextStyle(fontSize: 11, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, _FilesMissingChoice.cancel),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, _FilesMissingChoice.launchAnyway),
            child: const Text('仍然启动'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, _FilesMissingChoice.download),
            child: const Text('尝试补全'),
          ),
        ],
      ),
    );
    return r ?? _FilesMissingChoice.cancel;
  }

  Future<bool> _confirm(String title, String content) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 15)),
        content: Text(
          content,
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    return r ?? false;
  }
}
