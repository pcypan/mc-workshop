part of 'launcher_settings_panel.dart';

/// 账号区块：离线用户名 / 外置登录切换。
///
/// 外置登录复用启动器已有的 authlib-injector 基础设施，这里只负责换取 token：
/// 登录成功后 token 存系统凭据库，launcher.json 只记录账号类型与认证源地址，
/// 密码不落盘。
///
/// 账号区块：离线 / 正版切换与登录，设置页「账号」分区的唯一实现。
class AccountSection extends StatefulWidget {
  const AccountSection({
    super.key,
    required this.c,
    required this.store,
    required this.onChanged,
    this.onOpenSkinManager,
    this.tokenStore,
  });

  final McColors c;
  final LauncherStore store;
  final VoidCallback onChanged;
  final VoidCallback? onOpenSkinManager;

  /// 正版凭据存储。生产走系统凭据库；测试注入内存实现，
  /// 免得依赖平台通道。
  final MsaTokenStore? tokenStore;

  @override
  State<AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends State<AccountSection> {
  bool _busy = false;
  String? _error;
  MsaSession? _session;
  MsaDeviceCode? _device;
  bool _cancelled = false;

  /// 已生成的旧版授权页地址。非空表示：授权页已打开，正等用户把
  /// 回调地址（或授权码）粘回来。
  String? _legacyAuthUrl;
  final _codeCtrl = TextEditingController();

  /// 启动器识别码配置卡是否展开。内置了微软公共 ID 做兜底，默认收起；
  /// 用户想换成自己注册的 Azure 应用时再手动展开。
  bool _showClientId = false;
  final _clientIdCtrl = TextEditingController();

  /// 本次生效的启动器识别码：用户自填优先，其次构建期注入。
  String get _clientId => resolveMsaClientId(widget.store.msaClientId);

  /// 凭据读写统一入口，便于测试替换成内存实现。
  MsaTokenStore get _tokens => widget.tokenStore ?? SecureMsaTokenStore();

  @override
  void initState() {
    super.initState();
    _clientIdCtrl.text = widget.store.msaClientId;
    _loadSession();
  }

  @override
  void dispose() {
    // 关闭面板时让轮询循环尽快退出，不留后台请求。
    _cancelled = true;
    _clientIdCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSession() async {
    final s = await _tokens.read();
    if (!mounted) return;
    setState(() => _session = s);
  }

  bool get _isMsa => widget.store.accountType == kAccountMicrosoft;

  /// 应用 ID 太长，界面上只露头尾，够确认是哪一个即可。
  String get _clientIdMasked {
    final id = _clientId;
    if (id.length <= 13) return id;
    return '${id.substring(0, 8)}…${id.substring(id.length - 4)}';
  }

  void _saveClientId(String raw) {
    final v = raw.trim();
    if (widget.store.msaClientId == v) return;
    widget.store.msaClientId = v;
    saveSettingsSoon(widget.store, 'msaClientId');
    setState(() => _error = null);
    widget.onChanged();
  }

  void _switchType(String type) {
    if (widget.store.accountType == type) return;
    widget.store.accountType = type;
    saveSettingsSoon(widget.store, 'accountType');
    setState(() => _error = null);
    widget.onChanged();
  }

  Future<void> _login() async {
    if (_busy) return;
    // 没有应用 ID 就不发请求：微软一定会回 unsupported_response_type / 400。
    final clientId = _clientId;
    if (clientId.isEmpty) {
      setState(() {
        _showClientId = true;
        _error =
            '还差一步：启动器需要在微软登记过才能发起登录。'
            '请先填入下方的「启动器识别码」（一次性配置，与你的账号无关）';
      });
      return;
    }
    // 内置的微软公共 ID 只认旧版 Live Connect 授权码流程，
    // 打到 consumers/oauth2/v2.0/devicecode 会得到 AADSTS700016。
    if (isLegacyMsaClientId(clientId)) {
      final url = MsaLegacyAuth.buildAuthorizeUrl(clientId);
      setState(() {
        _legacyAuthUrl = url;
        _device = null;
        _error = null;
      });
      await openWebUrl(url);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _device = null;
      _legacyAuthUrl = null;
      _cancelled = false;
    });
    try {
      final session = await MsaAuthService.signInWithDeviceCode(
        clientId: clientId,
        onDeviceCode: (code) async {
          if (!mounted) return;
          setState(() => _device = code);
          // 直接放进剪贴板：用户切到浏览器就能粘贴，省一次手抄。
          await Clipboard.setData(ClipboardData(text: code.userCode));
        },
        isCancelled: () => _cancelled || !mounted,
      );
      await _tokens.write(session);
      widget.store.accountType = kAccountMicrosoft;
      saveSettingsSoon(widget.store, 'accountType');
      if (!mounted) return;
      setState(() {
        _session = session;
        _device = null;
      });
      widget.onChanged();
    } on MsaException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '登录失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 旧流程第二步：用用户粘回来的回调地址换 token 并走完后续链路。
  Future<void> _completeLegacyLogin() async {
    if (_busy) return;
    final code = MsaLegacyAuth.extractCode(_codeCtrl.text);
    if (code.isEmpty) {
      setState(
        () => _error =
            '没找到授权码。请把浏览器地址栏那一整段复制过来，'
            '形如 https://login.live.com/oauth20_desktop.srf?code=M.R3_BAY...',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final session = await MsaLegacyAuth.signInWithCode(
        clientId: _clientId,
        code: code,
      );
      await _tokens.write(session);
      widget.store.accountType = kAccountMicrosoft;
      saveSettingsSoon(widget.store, 'accountType');
      if (!mounted) return;
      setState(() {
        _session = session;
        _legacyAuthUrl = null;
        _device = null;
        _codeCtrl.clear();
      });
      widget.onChanged();
    } on MsaException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '登录失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _logout() async {
    setState(() => _busy = true);
    await _tokens.clear();
    widget.store.accountType = kAccountOffline;
    saveSettingsSoon(widget.store, 'accountType');
    if (!mounted) return;
    setState(() {
      _session = null;
      _busy = false;
      _error = null;
      _device = null;
    });
    widget.onChanged();
  }

  /// 取消设备码登录：置标志让轮询循环在下一轮退出，立刻收掉授权码面板。
  void _cancelLogin() {
    _cancelled = true;
    setState(() => _device = null);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return McCardBox(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const McSectionLabel('账号'),
              const Spacer(),
              McPill(
                _isMsa ? '正版登录' : '离线登录',
                tone: _isMsa ? McTone.run : McTone.neutral,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              ChoiceChip(
                label: const Text('离线'),
                selected: !_isMsa,
                onSelected: (_) => _switchType(kAccountOffline),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('正版'),
                selected: _isMsa,
                onSelected: (_) => _switchType(kAccountMicrosoft),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_isMsa) ..._msaBody(c) else ..._offlineBody(c),
        ],
      ),
    );
  }
}
