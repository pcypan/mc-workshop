// ignore_for_file: invalid_use_of_protected_member
part of 'launcher_settings_panel.dart';

extension _AccountSectionUi on _AccountSectionState {
  List<Widget> _offlineBody(McColors c) {
    final store = widget.store;
    return [
      kvLine(
        c,
        '玩家名',
        TextFormField(
          initialValue: store.username,
          inputFormatters: offlineUsernameFormatters(),
          decoration: const InputDecoration(
            isDense: true,
            hintText: '离线模式用户名（1–16 字符）',
            border: OutlineInputBorder(),
          ),
          onChanged: (v) {
            store.username = v;
            saveSettingsSoon(store, 'username');
            widget.onChanged();
          },
        ),
      ),
      const SizedBox(height: 4),
      kvLine(
        c,
        '角色性别',
        Row(
          children: [
            for (final g in CharacterGender.values) ...[
              ChoiceChip(
                label: Text(g.label),
                selected: CharacterGenderX.fromWire(store.characterGender) == g,
                onSelected: (_) {
                  store.characterGender = g.wire;
                  saveSettingsSoon(store, 'characterGender');
                  widget.onChanged();
                },
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                '男 = Steve 皮肤 · 女 = Alex 皮肤',
                style: TextStyle(fontSize: 11, color: c.muted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      kvLine(
        c,
        '玩家 ID',
        Row(
          children: [
            Expanded(
              child: Text(
                store.username.trim().isEmpty
                    ? '（先填玩家名）'
                    : offlineUuid(store.username),
                style: TextStyle(fontSize: 11.5, color: c.text),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (store.username.trim().isNotEmpty)
              IconButton(
                tooltip: '复制玩家 ID',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.copy_all_outlined, size: 15, color: c.muted),
                onPressed: () {
                  final id = offlineUuid(store.username);
                  Clipboard.setData(ClipboardData(text: id));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(
                      content: Text('已复制玩家 ID：$id'),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      Text(
        '离线 UUID 由用户名 MD5 生成，和 PCL 一致；换名字等于换玩家身份，'
        '旧存档里的物品会留在原玩家名下。',
        style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
      ),
      if (widget.onOpenSkinManager != null) ...[
        const SizedBox(height: 8),
        InkWell(
          onTap: widget.onOpenSkinManager,
          borderRadius: BorderRadius.circular(6),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Row(
              children: [
                Icon(Icons.checkroom_outlined, size: 16, color: c.grass),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '皮肤管理',
                    style: TextStyle(fontSize: 12, color: c.text),
                  ),
                ),
                Text(
                  '导入 / 下载 / 安装皮肤',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: c.muted),
              ],
            ),
          ),
        ),
      ],
    ];
  }

  List<Widget> _msaBody(McColors c) {
    final session = _session;
    if (session != null && session.isValid) return _msaLoggedIn(c, session);

    final device = _device;
    final legacyUrl = _legacyAuthUrl;
    return [
      if (legacyUrl != null) ...[
        ..._legacyPanel(c, legacyUrl),
      ] else if (device == null) ...[
        // 主操作只有一个按钮——和普通登录一样，不需要理解背后的协议。
        Row(
          children: [
            FilledButton.icon(
              onPressed: (_busy || _clientId.isEmpty) ? null : _login,
              icon: _busy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.login, size: 16),
              label: Text(_busy ? '请稍候…' : '使用微软账号登录'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                isLegacyMsaClientId(_clientId)
                    ? '在浏览器登录，回来粘贴一次地址'
                    : '在浏览器输验证码，不用输密码',
                style: TextStyle(fontSize: 11, color: c.muted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          isLegacyMsaClientId(_clientId)
              ? '登录全程在微软页面完成，启动器不接触你的密码；'
                    '授权成功后浏览器会跳到空白页，把地址栏复制回来即可。'
              : '微软不允许其他程序代收账号密码，因此统一走「浏览器授权 + 验证码」，'
                    'HMCL、PCL、Prism 也是同样做法。',
          style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.55),
        ),
        const SizedBox(height: 10),
        // 启动器识别码：与「你的账号」彻底分开表述，避免被当成登录框。
        // 有 ID 时只留一行掩码 + 修改；没有时才展开配置卡。
        if (_showClientId) ...[
          Container(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '启动器识别码（一次性配置，不是你的微软账号）',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: c.text2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '启动器要在微软登记过才能发起登录，这里填的是那个登记号'
                  '（applicationId / client ID）。它与账号、密码、邮箱都无关，'
                  '也不是商店里的游戏编号。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.muted,
                    height: 1.55,
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _clientIdCtrl,
                  style: const TextStyle(fontSize: 12),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '00000000-0000-0000-0000-000000000000',
                    hintStyle: TextStyle(fontSize: 11.5),
                    border: OutlineInputBorder(),
                  ),
                  onChanged: _saveClientId,
                ),
                if (_clientId.isNotEmpty)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => setState(() => _showClientId = false),
                      child: const Text('收起'),
                    ),
                  ),
                Text(
                  '留空则使用内置的微软公共应用，开箱即可登录。'
                  '换成自己注册的应用更合规，但需向 Mojang 备案后才能换到游戏令牌：'
                  'portal.azure.com → Microsoft Entra ID → 应用注册 → 新注册；'
                  '账户类型选「任何组织目录中的账户和 Microsoft 个人账户」→ '
                  '进「身份验证」把「允许公共客户端流」设为「是」→ '
                  '复制「应用程序(客户端) ID」填到这里。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.muted,
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
        ] else
          Row(
            children: [
              Icon(Icons.badge_outlined, size: 13, color: c.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isLegacyMsaClientId(_clientId)
                      ? '启动器识别码：内置（微软公共应用）'
                      : '启动器识别码：$_clientIdMasked',
                  style: TextStyle(fontSize: 11, color: c.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _showClientId = true),
                child: const Text('修改'),
              ),
            ],
          ),
      ] else ...[
        Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: c.card2,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '验证码已复制到剪贴板。打开下面的页面，粘贴验证码并确认登录：',
                style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.5),
              ),
              const SizedBox(height: 4),
              Text(
                '若卡在「证明你不是机器人」：换 Edge / Chrome 无痕窗口重开，'
                '或直接用手机（关 WiFi 走流量）打开同一地址完成，通常一次通过。',
                style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.55),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      device.userCode,
                      style: TextStyle(
                        fontSize: 22,
                        letterSpacing: 3,
                        color: c.text,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: device.userCode)),
                    icon: const Icon(Icons.copy, size: 14),
                    label: const Text('复制'),
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: () => openWebUrl(device.verificationUri),
                      child: Text(
                        device.verificationUri,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.diamond,
                          decoration: TextDecoration.underline,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => openWebUrl(device.verificationUri),
                    child: const Text('打开浏览器'),
                  ),
                ],
              ),
              Row(
                children: [
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '等待你在浏览器里完成授权…',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                  ),
                  TextButton(onPressed: _cancelLogin, child: const Text('取消')),
                ],
              ),
            ],
          ),
        ),
      ],
      if (_error != null) ...[
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, size: 14, color: c.red),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _error!,
                style: TextStyle(fontSize: 11.5, color: c.red, height: 1.5),
              ),
            ),
          ],
        ),
      ],
      const SizedBox(height: 6),
      Text(
        '正版登录的皮肤与披风由 Mojang 官方下发，多人服务器和 LAN 世界都能正常显示；'
        '登录后可在本页直接换肤、切换官方披风，不必再去 minecraft.net。',
        style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
      ),
    ];
  }

  /// 旧版授权码流程的引导卡：开浏览器 → 复制回调地址 → 粘回来。
  List<Widget> _legacyPanel(McColors c, String authUrl) {
    return [
      Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: c.card2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '第 1 步：在刚打开的浏览器里登录，并点「允许访问」',
              style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.5),
            ),
            const SizedBox(height: 4),
            Text(
              '登录成功后会跳到一个空白页面，这是正常的。'
              '把那个页面的地址栏整段复制下来（Ctrl+A、Ctrl+C）。',
              style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.55),
            ),
            const SizedBox(height: 8),
            Text(
              '第 2 步：把地址粘到下面',
              style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.5),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _codeCtrl,
              style: const TextStyle(fontSize: 11.5),
              minLines: 1,
              maxLines: 2,
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'https://login.live.com/oauth20_desktop.srf?code=...',
                hintStyle: TextStyle(fontSize: 11),
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _completeLegacyLogin(),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _completeLegacyLogin,
                  icon: _busy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check, size: 16),
                  label: Text(_busy ? '登录中…' : '完成登录'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => openWebUrl(authUrl),
                  child: const Text('重新打开授权页'),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _legacyAuthUrl = null;
                          _codeCtrl.clear();
                          _error = null;
                        }),
                  child: const Text('取消'),
                ),
              ],
            ),
          ],
        ),
      ),
    ];
  }

  /// 打开正版皮肤面板。面板里可能把 token 续期掉，回来重新读一次，
  /// 避免界面继续拿着旧凭据。
  Future<void> _openSkinPanel() async {
    final s = _session;
    if (s == null) return;
    await showMsaSkinDialog(
      context: context,
      session: s,
      dataDir: File(widget.store.path).parent.path,
    );
    if (mounted) await _loadSession();
  }

  List<Widget> _msaLoggedIn(McColors c, MsaSession session) {
    return [
      Row(
        children: [
          Icon(Icons.verified_user_outlined, size: 16, color: c.grass),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已登录：${session.name}',
                  style: TextStyle(fontSize: 12.5, color: c.text),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '正版账号 · 皮肤披风由官方下发',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                  overflow: TextOverflow.ellipsis,
                ),
                if (session.uuid.isNotEmpty)
                  Text(
                    '玩家 ID：${formatPlayerUuid(session.uuid)}',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          TextButton(
            onPressed: _busy ? null : _logout,
            child: const Text('退出'),
          ),
        ],
      ),
      const SizedBox(height: 6),
      if (session.clientId.isNotEmpty && session.clientId != _clientId) ...[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_rounded, size: 14, color: c.gold),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '启动器识别码已变更，当前凭据过期后无法续期，建议退出后重新登录。',
                style: TextStyle(fontSize: 11, color: c.gold, height: 1.5),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
      ],
      InkWell(
        onTap: _busy ? null : _openSkinPanel,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
          child: Row(
            children: [
              Icon(Icons.checkroom_outlined, size: 16, color: c.grass),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '皮肤与披风',
                  style: TextStyle(fontSize: 12, color: c.text),
                ),
              ),
              Text(
                '换肤 / 切换披风 / 存进本地库',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right, size: 16, color: c.muted),
            ],
          ),
        ),
      ),
      const SizedBox(height: 2),
      Text(
        '正版账号在 LAN 世界也使用官方会话，房主与房客互相都能看到皮肤和披风。',
        style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
      ),
    ];
  }
}
