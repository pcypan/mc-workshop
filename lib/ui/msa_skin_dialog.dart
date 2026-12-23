/// 正版账号的「皮肤与披风」面板。
///
/// 定位：只做正版账号才有的动作（上传到 Mojang、切换官方披风、把官方皮肤
/// 存进本地库），界面与本地皮肤库、预览组件全部复用离线那套，避免两套
/// 皮肤体验割裂。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../launcher/msa_auth.dart';
import '../launcher/msa_skin_service.dart';
import '../launcher/msa_token_store.dart';
import '../launcher/skin_service.dart';
import 'skin_preview.dart';
import 'theme.dart';

/// 打开正版账号的皮肤披风面板。
Future<void> showMsaSkinDialog({
  required BuildContext context,
  required MsaSession session,
  required String dataDir,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => MsaSkinDialog(session: session, dataDir: dataDir),
  );
}

class MsaSkinDialog extends StatefulWidget {
  const MsaSkinDialog({
    super.key,
    required this.session,
    required this.dataDir,
  });

  final MsaSession session;

  /// 数据目录，用来定位本地皮肤库（与「皮肤管理」同一份）。
  final String dataDir;

  @override
  State<MsaSkinDialog> createState() => _MsaSkinDialogState();
}

class _MsaSkinDialogState extends State<MsaSkinDialog> {
  late MsaSession _session = widget.session;
  MsaSkinProfile? _profile;
  Uint8List? _skinBytes;
  Uint8List? _capeBytes;

  bool _loading = true;
  bool _busy = false;
  String? _error;
  String _msg = '';

  /// 上传时使用的手臂模型。PNG 本身不记录粗细，这是账号属性。
  SkinModel _uploadModel = SkinModel.classic;

  /// 用户手动改过模型后，刷新 profile 不再覆盖他的选择。
  bool _modelTouched = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 拉取前先续期：面板开着时 token 可能刚好过期，直接请求会拿到 401。
  Future<MsaSession> _freshSession() async {
    final clientId =
        _session.clientId.isNotEmpty ? _session.clientId : kMsaClientId;
    final next = await MsaAuthService.ensureFresh(
      clientId: clientId,
      session: _session,
    );
    if (!identical(next, _session)) {
      // refresh_token 会轮换，续出来的新凭据必须落盘，否则下次启动失效。
      await SecureMsaTokenStore().write(next);
      _session = next;
    }
    return _session;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _msg = '';
    });
    try {
      final s = await _freshSession();
      final p = await MsaSkinService.fetch(s);
      if (!mounted) return;
      setState(() {
        _session = s;
        _profile = p;
        _loading = false;
        if (!_modelTouched) _uploadModel = p.model;
      });
      await _loadTextures(p);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$e';
      });
    }
  }

  /// 纹理只是预览，拉不到不影响改皮肤，所以失败只静默降级。
  Future<void> _loadTextures(MsaSkinProfile p) async {
    Uint8List? skin;
    Uint8List? cape;
    if (p.skinUrl.isNotEmpty) {
      try {
        skin = await MsaSkinService.downloadTexture(p.skinUrl);
      } catch (_) {
        skin = null;
      }
    }
    final active = p.activeCape;
    if (active != null && active.url.isNotEmpty) {
      try {
        cape = await MsaSkinService.downloadTexture(active.url);
      } catch (_) {
        cape = null;
      }
    }
    if (!mounted) return;
    setState(() {
      _skinBytes = skin;
      _capeBytes = cape;
    });
  }

  void _applyProfile(MsaSkinProfile p, String msg) {
    if (!mounted) return;
    setState(() {
      _profile = p;
      _msg = msg;
      _error = null;
      if (!_modelTouched) _uploadModel = p.model;
      _skinBytes = null;
      _capeBytes = null;
    });
    unawaited(_loadTextures(p));
  }

  Future<void> _run(Future<void> Function() task) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _msg = '';
    });
    try {
      await task();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 上传一律用面板上选定的 [_uploadModel]：从库里挑的皮肤也允许临时
  /// 改成 Alex / Steve，不必回「皮肤管理」重存一份。
  Future<void> _uploadBytes(List<int> bytes, {required String okText}) async {
    await _run(() async {
      final s = await _freshSession();
      final p = await MsaSkinService.uploadSkin(s, bytes, model: _uploadModel);
      _applyProfile(p, okText);
    });
  }

  Future<void> _pickFromLibrary() async {
    final lib = SkinLibrary.shared(widget.dataDir);
    await lib.load();
    if (!mounted) return;
    if (lib.entries.isEmpty) {
      setState(() => _error = '本地皮肤库还是空的。可以先去「皮肤管理」导入，'
          '或直接用下面的「选择 PNG 文件」上传。');
      return;
    }
    final entry = await showDialog<SkinEntry>(
      context: context,
      builder: (_) => _SkinLibraryPicker(
        entries: lib.entries,
        rootDir: lib.rootDir,
      ),
    );
    if (entry == null || !mounted) return;
    if (!_modelTouched) {
      setState(() => _uploadModel = entry.model);
    }
    final path = '${lib.rootDir}${Platform.pathSeparator}${entry.fileName}';
    final file = File(path);
    if (!file.existsSync()) {
      setState(() => _error = '皮肤文件已丢失：${entry.fileName}');
      return;
    }
    final bytes = await file.readAsBytes();
    await _uploadBytes(bytes, okText: '已换上皮肤「${entry.name}」');
  }

  Future<void> _pickFile() async {
    try {
      final r = await FilePicker.platform.pickFiles(
        dialogTitle: '选择皮肤 PNG（64×64 或 64×32）',
        type: FileType.custom,
        allowedExtensions: const ['png'],
      );
      final path = r?.files.singleOrNull?.path;
      if (path == null) return;
      final bytes = await File(path).readAsBytes();
      await _uploadBytes(bytes,
          okText: '已上传本地文件 ${r!.files.singleOrNull!.name}');
    } catch (e) {
      if (mounted) setState(() => _error = '选择文件失败：$e');
    }
  }

  Future<void> _saveToLibrary() async {
    final p = _profile;
    if (p == null || !p.hasSkin) return;
    await _run(() async {
      final skin = _skinBytes ?? await MsaSkinService.downloadTexture(p.skinUrl);
      final cape = _capeBytes;
      final lib = SkinLibrary.shared(widget.dataDir);
      await lib.load();
      final entry = await lib.importBytes(
        skin,
        name: '${p.name.isEmpty ? _session.name : p.name} 正版皮肤',
        model: p.model,
        source: 'msa',
        capeBytes: cape,
      );
      if (!mounted) return;
      setState(() {
        _msg = '已存入本地皮肤库「${entry.name}」'
            '${cape == null ? '' : '（含披风）'}，'
            '可在「皮肤管理」给离线账号用';
      });
    });
  }

  Future<void> _toggleCape(MsaCapeItem cape) async {
    final off = cape.active;
    await _run(() async {
      final s = await _freshSession();
      final p = await MsaSkinService.setCape(s, off ? '' : cape.id);
      _applyProfile(p, off ? '已取下披风' : '已换上披风「${cape.displayName}」');
    });
  }

  Future<void> _resetSkin() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复默认皮肤？'),
        content: const Text('会把账号皮肤还原成默认的 Steve / Alex。'
            '当前皮肤如果还想留着，先点「存入本地皮肤库」。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(() async {
      final s = await _freshSession();
      final p = await MsaSkinService.resetSkin(s);
      _applyProfile(p, '已恢复默认皮肤');
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      title: Row(
        children: [
          Icon(Icons.checkroom_outlined, size: 18, color: c.grass),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '皮肤与披风',
              style: TextStyle(fontSize: 15, color: c.text),
            ),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          IconButton(
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.close, size: 18),
            tooltip: '关闭',
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 540),
          child: _loading
              ? _loadingView(c)
              : ListView(
                  shrinkWrap: true,
                  children: [
                    if (_error != null) _errorBox(c),
                    if (_msg.isNotEmpty) _msgBox(c),
                    _previewCard(c),
                    const SizedBox(height: 10),
                    _actionRow(c),
                    const SizedBox(height: 6),
                    _modelRow(c),
                    const SizedBox(height: 10),
                    _capeCard(c),
                    const SizedBox(height: 10),
                    Text(
                      '改动立即写到 Mojang 账号，重启游戏或在世界里重新进入即可看到。'
                      '披风只能使用官方发放的，不能上传自制披风；'
                      '想给离线账号用同一套外观，点「存入本地皮肤库」。',
                      style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
                    ),
                  ],
                ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _loadingView(McColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 12),
          Text(
            '正在向 Mojang 拉取账号皮肤…',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _errorBox(McColors c) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: c.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.red.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, size: 14, color: c.red),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(fontSize: 11, color: c.red, height: 1.5),
            ),
          ),
          TextButton(
            onPressed: _busy ? null : _load,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('重试', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _msgBox(McColors c) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: c.grass.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.grass.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.check_circle_outline, size: 14, color: c.grass),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _msg,
              style: TextStyle(fontSize: 11, color: c.text2, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _previewCard(McColors c) {
    final p = _profile ?? MsaSkinProfile.empty;
    final activeCape = p.activeCape;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 92,
            height: 150,
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2),
            ),
            alignment: Alignment.center,
            child: SkinFigure(
              bytes: _skinBytes,
              cacheKey: p.skinUrl,
              model: p.model,
              width: 64,
              height: 128,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _session.name,
                  style: TextStyle(
                    fontSize: 13,
                    color: c.text,
                    fontWeight: FontWeight.w600,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  '正版账号 · ${p.model.label}',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 10),
                Text(
                  '当前披风',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    _CapeView(
                      bytes: _capeBytes,
                      cacheKey: activeCape?.url ?? '',
                      height: 44,
                      colors: c,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        activeCape == null ? '未佩戴' : activeCape.displayName,
                        style: TextStyle(fontSize: 11.5, color: c.text2),
                        overflow: TextOverflow.ellipsis,
                      ),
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

  Widget _actionRow(McColors c) {
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        FilledButton.icon(
          onPressed: _busy ? null : _pickFromLibrary,
          icon: const Icon(Icons.folder_open, size: 15),
          label: const Text('从本地皮肤库上传', style: TextStyle(fontSize: 12)),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pickFile,
          icon: const Icon(Icons.upload_file, size: 15),
          label: const Text('选择 PNG 文件', style: TextStyle(fontSize: 12)),
        ),
        TextButton.icon(
          onPressed: _busy || !(_profile?.hasSkin ?? false)
              ? null
              : _saveToLibrary,
          icon: const Icon(Icons.save_alt, size: 15),
          label: const Text('存入本地皮肤库', style: TextStyle(fontSize: 12)),
        ),
        TextButton(
          onPressed: _busy ? null : _resetSkin,
          style: TextButton.styleFrom(foregroundColor: c.muted),
          child: const Text('恢复默认皮肤', style: TextStyle(fontSize: 12)),
        ),
      ],
    );
  }

  Widget _modelRow(McColors c) {
    return Row(
      children: [
        Text('手臂模型', style: TextStyle(fontSize: 11.5, color: c.muted)),
        const SizedBox(width: 8),
        for (final m in SkinModel.values) ...[
          ChoiceChip(
            label: Text(m.label, style: const TextStyle(fontSize: 11)),
            selected: _uploadModel == m,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() {
              _uploadModel = m;
              _modelTouched = true;
            }),
          ),
          const SizedBox(width: 6),
        ],
        Expanded(
          child: Text(
            '按皮肤实际粗细选，上传后生效',
            style: TextStyle(fontSize: 10.5, color: c.muted),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _capeCard(McColors c) {
    final capes = _profile?.capes ?? const <MsaCapeItem>[];
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '官方披风',
                style: TextStyle(
                  fontSize: 12,
                  color: c.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                capes.isEmpty ? '' : '共 ${capes.length} 件，点击切换',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (capes.isEmpty)
            Text(
              '这个账号还没有官方披风。披风由 Mojang 活动发放，'
              '第三方程序无法上传自制披风；皮肤可以随意换。',
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.55),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final cape in capes)
                  _capeChip(c, cape),
              ],
            ),
        ],
      ),
    );
  }

  Widget _capeChip(McColors c, MsaCapeItem cape) {
    final selected = cape.active;
    return InkWell(
      onTap: _busy ? null : () => _toggleCape(cape),
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
        decoration: BoxDecoration(
          color: selected ? c.grass.withValues(alpha: 0.12) : c.card,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: selected ? c.grass : c.line2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.check_circle : Icons.circle_outlined,
              size: 13,
              color: selected ? c.grass : c.muted,
            ),
            const SizedBox(width: 6),
            Text(
              selected ? '${cape.displayName}（已佩戴）' : cape.displayName,
              style: TextStyle(
                fontSize: 11,
                color: selected ? c.text : c.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 本地皮肤库选择器：与「皮肤管理」共用同一份库，直接列已导入的皮肤。
class _SkinLibraryPicker extends StatelessWidget {
  const _SkinLibraryPicker({required this.entries, required this.rootDir});

  final List<SkinEntry> entries;
  final String rootDir;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return AlertDialog(
      title: const Text('选择本地皮肤'),
      content: SizedBox(
        width: 480,
        height: 360,
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 108,
            childAspectRatio: 0.62,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
          ),
          itemCount: entries.length,
          itemBuilder: (_, i) {
            final e = entries[i];
            final path = '$rootDir${Platform.pathSeparator}${e.fileName}';
            return InkWell(
              onTap: () => Navigator.pop(context, e),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line),
                ),
                padding: const EdgeInsets.all(6),
                child: Column(
                  children: [
                    Expanded(
                      child: SkinFigure(
                        filePath: path,
                        model: e.model,
                        width: 40,
                        height: 80,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      e.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.text2),
                    ),
                    Text(
                      e.model.label,
                      style: TextStyle(fontSize: 9.5, color: c.muted),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 披风缩略图：官方披风纹理是 64×32 展开图，直接缩放看着像两块布，
/// 所以只裁背面 (1,1,10,16) 画一件「穿在身上」的样子。
class _CapeView extends StatefulWidget {
  const _CapeView({
    required this.bytes,
    required this.cacheKey,
    required this.height,
    required this.colors,
  });

  final Uint8List? bytes;
  final String cacheKey;
  final double height;
  final McColors colors;

  @override
  State<_CapeView> createState() => _CapeViewState();
}

class _CapeViewState extends State<_CapeView> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(covariant _CapeView old) {
    super.didUpdateWidget(old);
    if (old.cacheKey != widget.cacheKey || old.bytes != widget.bytes) {
      _image = null;
      _decode();
    }
  }

  Future<void> _decode() async {
    final bytes = widget.bytes;
    if (bytes == null || bytes.isEmpty) {
      if (mounted) setState(() => _image = null);
      return;
    }
    final img = await SkinPreviewImages.fromBytes(bytes, widget.cacheKey);
    if (!mounted) return;
    setState(() => _image = img);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.colors;
    final w = widget.height * 10 / 16;
    final img = _image;
    return Container(
      width: w,
      height: widget.height,
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: img == null
          ? Icon(Icons.checkroom, size: 16, color: c.muted)
          : CustomPaint(painter: _CapePainter(img)),
    );
  }
}

class _CapePainter extends CustomPainter {
  const _CapePainter(this.image);

  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    // 披风背面区域：(1,1) 起 10×16。
    const src = Rect.fromLTWH(1, 1, 10, 16);
    canvas.drawImageRect(
      image,
      src,
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.none,
    );
  }

  @override
  bool shouldRepaint(covariant _CapePainter old) => old.image != image;
}
