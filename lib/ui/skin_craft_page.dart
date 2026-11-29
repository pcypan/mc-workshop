/// 皮肤生成器：把图片做成皮肤，或用 AI 生成角色图再做皮肤。
///
/// 两种来源：
/// - 图片制作（原有，全程离线）：选本地图片 → 三种处理方式 → 64×64 皮肤贴图。
/// - AI 生成（新增）：文生图 / 图生图 → AI 出图 → 复用同一套转换流程。
///
/// 两条路最后都走 craftSkinFromImage + 皮肤库导入，保存逻辑完全共用。
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/app_config.dart';
import '../core/api_key_store.dart';
import '../core/image_api.dart';
import '../core/skin_prompt.dart';
import '../launcher/skin_craft_service.dart';
import '../launcher/skin_service.dart';
import 'skin_tutorial.dart';
import 'theme.dart';

enum _Source { image, ai }

enum _AiMode { text, image }

class SkinCraftPage extends StatefulWidget {
  const SkinCraftPage({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onSaved,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 保存成功后通知皮肤管理页刷新。
  final VoidCallback onSaved;

  @override
  State<SkinCraftPage> createState() => _SkinCraftPageState();
}

class _SkinCraftPageState extends State<SkinCraftPage> {
  _Source _source = _Source.image;
  Uint8List? _sourceImage; // 用户选的参考图（图片模式 / 图生图模式）
  Uint8List? _aiImage; // AI 生成的原图
  Uint8List? _skinPng;
  ui.Image? _skinImage;
  SkinCraftMode _mode = SkinCraftMode.cover;
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _promptCtrl = TextEditingController();
  final TextEditingController _refPromptCtrl = TextEditingController();
  bool _busy = false;
  String _status = '';

  // AI 配置临时态（点保存配置才写回 cfg + 凭据库）
  late String _provider;
  late TextEditingController _baseCtrl;
  late TextEditingController _t2iCtrl;
  late TextEditingController _i2iCtrl;
  late TextEditingController _keyCtrl;
  bool _showKey = false;

  @override
  void initState() {
    super.initState();
    _provider = widget.cfg.imageApiProvider.isEmpty
        ? 'siliconflow'
        : widget.cfg.imageApiProvider;
    _baseCtrl = TextEditingController(text: widget.cfg.imageApiBaseUrl);
    _t2iCtrl = TextEditingController(text: widget.cfg.imageApiT2iModel);
    _i2iCtrl = TextEditingController(text: widget.cfg.imageApiI2iModel);
    _keyCtrl = TextEditingController(text: widget.cfg.imageApiKey);
  }

  @override
  void dispose() {
    _skinImage?.dispose();
    _nameCtrl.dispose();
    _promptCtrl.dispose();
    _refPromptCtrl.dispose();
    _baseCtrl.dispose();
    _t2iCtrl.dispose();
    _i2iCtrl.dispose();
    _keyCtrl.dispose();
    super.dispose();
  }

  ImageApiConfig get _aiConfig {
    final preset = imagePresetById(_provider);
    final base = _baseCtrl.text.trim().isEmpty
        ? (preset?.baseUrl ?? '')
        : _baseCtrl.text.trim();
    final t2i = _t2iCtrl.text.trim().isEmpty
        ? (preset?.t2iModel ?? '')
        : _t2iCtrl.text.trim();
    final i2i = _i2iCtrl.text.trim().isEmpty
        ? (preset?.i2iModel ?? '')
        : _i2iCtrl.text.trim();
    return ImageApiConfig(
      provider: _provider,
      baseUrl: base,
      t2iModel: t2i,
      i2iModel: i2i,
      apiKey: _keyCtrl.text.trim(),
    );
  }

  ImageApiPreset? get _preset => imagePresetById(_provider);

  // ===== 图片制作（原逻辑，完整保留）=====

  Future<void> _pickImage() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
      dialogTitle: '选择一张图片（PNG / JPG / WEBP）',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    try {
      final bytes = await File(path).readAsBytes();
      final base = path.split(Platform.pathSeparator).last;
      final name = base.replaceFirst(RegExp(r'\.[^.]+$'), '');
      setState(() {
        _sourceImage = bytes;
        if (_nameCtrl.text.trim().isEmpty) _nameCtrl.text = name;
        _status = '';
      });
      await _craftFrom(bytes);
    } catch (e) {
      widget.onWarn('读取图片失败：$e');
    }
  }

  Future<void> _craftFrom(Uint8List bytes) async {
    setState(() {
      _busy = true;
      _status = '正在转换…';
    });
    try {
      final png = await craftSkinFromImage(bytes, _mode);
      await _applySkinPng(png);
      setState(() => _status = '转换完成：64×64 皮肤贴图');
    } catch (e) {
      widget.onWarn('图片转皮肤失败：$e');
      setState(() => _status = '转换失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ===== AI 生成 =====

  Future<void> _pickRef() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
      dialogTitle: '选择参考图',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    try {
      final bytes = await File(path).readAsBytes();
      setState(() {
        _sourceImage = bytes;
        _status = '已选择参考图 · ${bytes.length ~/ 1024} KB';
      });
    } catch (e) {
      widget.onWarn('读取参考图失败：$e');
    }
  }

  Future<void> _generateAi({required bool edit}) async {
    final cfg = _aiConfig;
    if (!cfg.configured) {
      widget.onWarn('请先填写图像 API Key 和接口地址（下方「API 设置」）。');
      return;
    }
    if (edit && _sourceImage == null) {
      widget.onWarn('图生图需要先选择一张参考图。');
      return;
    }
    final prompt = edit
        ? buildSkinEditPrompt(_refPromptCtrl.text)
        : buildSkinPrompt(_promptCtrl.text);
    setState(() {
      _busy = true;
      _status = edit ? '正在让 AI 重绘（图生图，约 10–60 秒）…' : '正在让 AI 生成角色图（约 10–60 秒）…';
    });
    try {
      final client = ImageApiClient();
      final bytes = edit
          ? await client.imageToImage(cfg, prompt, _sourceImage!)
          : await client.textToImage(cfg, prompt, negativePrompt: kSkinNegativePrompt);
      setState(() {
        _aiImage = bytes;
        if (_nameCtrl.text.trim().isEmpty) _nameCtrl.text = 'AI 皮肤';
      });
      widget.onLog('AI 出图成功，正在转换为皮肤贴图…');
      await _craftFrom(bytes);
    } on ImageApiException catch (e) {
      widget.onWarn('AI 生成失败：${e.message}');
      setState(() => _status = '生成失败：${e.message}');
    } catch (e) {
      widget.onWarn('AI 生成失败：$e');
      setState(() => _status = '生成失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAiConfig() async {
    widget.cfg
      ..imageApiProvider = _provider
      ..imageApiBaseUrl = _baseCtrl.text.trim()
      ..imageApiT2iModel = _t2iCtrl.text.trim()
      ..imageApiI2iModel = _i2iCtrl.text.trim()
      ..imageApiKey = _keyCtrl.text.trim();
    final ok = await saveApiKeys(widget.cfg);
    if (!ok) {
      widget.onWarn('API Key 未能安全保存，请重试；配置未写入。');
      return;
    }
    widget.cfg.saveConfig();
    setState(() => _status = 'API 设置已保存（Key 存系统凭据库，不写配置文件）。');
    widget.onLog('皮肤生成器 API 设置已保存：$provider');
  }

  String get provider {
    final p = _preset;
    return p?.label ?? _provider;
  }

  // ===== 共用：应用贴图 / 保存 =====

  Future<void> _applySkinPng(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    _skinImage?.dispose();
    if (!mounted) return;
    setState(() {
      _skinPng = png;
      _skinImage = frame.image;
    });
  }

  Future<void> _save() async {
    final png = _skinPng;
    if (png == null || _busy) return;
    setState(() => _busy = true);
    try {
      final lib = SkinLibrary.shared(widget.cfg.dataDir);
      await lib.load();
      final name = _nameCtrl.text.trim().isEmpty
          ? '自制皮肤'
          : _nameCtrl.text.trim();
      final entry = await lib.importBytes(
        png,
        name: name,
        model: SkinModel.classic,
        source: 'craft',
      );
      await lib.setCurrent(entry.id);
      widget.onLog('已制作并启用皮肤：$name（下次启动生效）');
      widget.onSaved();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      widget.onWarn('保存皮肤失败：$e');
      setState(() => _status = '保存失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('皮肤生成器'),
        actions: [
          IconButton(
            tooltip: '制作教程',
            icon: const Icon(Icons.help_outline),
            onPressed: () => SkinCraftTutorial.show(context),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.auto_awesome_outlined, size: 20, color: c.grass),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '把图片变成皮肤，或让 AI 帮你设计一个',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '图片制作全程离线；AI 生成会调用你配置的图像接口。两种方式的成品都会转成 64×64 皮肤贴图，导入皮肤库并启用。',
                      style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // 来源切换
          Container(
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _sourceTab(c, _Source.image, Icons.image_outlined, '图片制作'),
                ),
                Expanded(
                  child: _sourceTab(c, _Source.ai, Icons.smart_toy_outlined, 'AI 生成'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          if (_source == _Source.image) ...[
            _buildImageSource(c),
          ] else ...[
            _buildAiSource(c),
          ],

          const SizedBox(height: 20),

          // 预览（两条路共用）
          _sectionLabel(c, Icons.visibility_outlined, '预览'),
          const SizedBox(height: 10),
          _buildPreview(c),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(_status, style: TextStyle(fontSize: 12, color: c.muted)),
          ],
          const SizedBox(height: 20),

          // 保存（共用）
          _sectionLabel(c, Icons.save_outlined, '保存并启用'),
          const SizedBox(height: 10),
          TextField(
            key: const Key('skin_craft_name'),
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: '皮肤名称',
              hintText: '例如：我的骑士',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('skin_craft_save'),
            onPressed: _busy || _skinPng == null ? null : _save,
            icon: const Icon(Icons.check, size: 18),
            label: const Text('保存并启用皮肤'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(double.infinity, 44),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '本地皮肤只有自己能看到（单机可见），联机时其他玩家看到的仍是默认皮肤。皮肤版权归原作者，请仅个人使用。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget _sourceTab(McColors c, _Source s, IconData icon, String label) {
    final selected = _source == s;
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Material(
        color: selected ? c.card : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _busy
              ? null
              : () => setState(() {
                  _source = s;
                  _status = '';
                }),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: selected ? c.grass : c.muted),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    color: selected ? c.text : c.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ===== 图片制作区（原逻辑）=====

  Widget _buildImageSource(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(c, Icons.image_outlined, '1 · 选择图片'),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('skin_craft_pick'),
            onPressed: _busy ? null : _pickImage,
            icon: const Icon(Icons.folder_open, size: 18),
            label: const Text('选择本地图片（PNG / JPG / WEBP）'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          if (_sourceImage != null) ...[
            const SizedBox(height: 8),
            Text(
              '已选择图片 · ${_sourceImage!.length ~/ 1024} KB',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ],
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.tune, '2 · 处理方式'),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              for (final mode in SkinCraftMode.values)
                ChoiceChip(
                  key: Key('skin_craft_mode_${mode.name}'),
                  label: Text(mode.label),
                  selected: _mode == mode,
                  onSelected: _busy
                      ? null
                      : (_) {
                          setState(() => _mode = mode);
                          if (_sourceImage != null) _craftFrom(_sourceImage!);
                        },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            _mode.description,
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
          ),
          if (_mode == SkinCraftMode.head)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '推荐：图片只占头部，身体是默认配色，进游戏后效果最清楚。',
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5),
              ),
            ),
        ],
      );

  // ===== AI 生成区 =====

  Widget _buildAiSource(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel(c, Icons.tune, '1 · 生成方式'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('文生图（输入描述出图）'),
              selected: _aiMode == _AiMode.text,
              onSelected: _busy ? null : (_) => setState(() => _aiMode = _AiMode.text),
            ),
            ChoiceChip(
              label: const Text('图生图（参考图重绘）'),
              selected: _aiMode == _AiMode.image,
              onSelected: _busy ? null : (_) => setState(() => _aiMode = _AiMode.image),
            ),
          ],
        ),
        const SizedBox(height: 20),

        _sectionLabel(
          c,
          Icons.edit_outlined,
          _aiMode == _AiMode.text ? '2 · 描述角色' : '2 · 参考图 + 修改要求',
        ),
        const SizedBox(height: 10),
        if (_aiMode == _AiMode.text)
          TextField(
            key: const Key('skin_ai_prompt'),
            controller: _promptCtrl,
            maxLines: 3,
            decoration: InputDecoration(
              hintText: '例如：a knight in red armor holding a sword',
              helperText: kSkinPromptHint,
              helperMaxLines: 3,
              border: const OutlineInputBorder(),
            ),
          )
        else ...[
          OutlinedButton.icon(
            key: const Key('skin_ai_ref'),
            onPressed: _busy ? null : _pickRef,
            icon: const Icon(Icons.folder_open, size: 18),
            label: Text(_sourceImage == null ? '选择参考图' : '重新选择参考图'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 44),
            ),
          ),
          if (_sourceImage != null) ...[
            const SizedBox(height: 8),
            Text(
              '已选择参考图 · ${_sourceImage!.length ~/ 1024} KB',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 120,
              child: Center(
                child: Image.memory(
                  _sourceImage!,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            key: const Key('skin_ai_ref_prompt'),
            controller: _refPromptCtrl,
            maxLines: 2,
            decoration: const InputDecoration(
              hintText: '例如：改成蓝色盔甲的骑士（可留空）',
              helperText: '描述你想怎么改；留空则自动重绘成皮肤风格。',
              border: OutlineInputBorder(),
            ),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('skin_ai_generate'),
          onPressed: _busy ? null : () => _generateAi(edit: _aiMode == _AiMode.image),
          icon: const Icon(Icons.auto_awesome, size: 18),
          label: Text(_aiMode == _AiMode.text ? '生成角色图' : '重绘参考图'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 44),
          ),
        ),
        if (_aiImage != null) ...[
          const SizedBox(height: 8),
          Text(
            'AI 原图已生成，已自动套用下方处理方式转皮肤；可切换处理方式重新转换。',
            style: TextStyle(fontSize: 12, color: c.grass, height: 1.5),
          ),
        ],
        const SizedBox(height: 20),

        _sectionLabel(c, Icons.tune, '3 · 转成皮肤的方式'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          children: [
            for (final mode in SkinCraftMode.values)
              ChoiceChip(
                key: Key('skin_craft_mode_${mode.name}'),
                label: Text(mode.label),
                selected: _mode == mode,
                onSelected: _busy || _aiImage == null
                    ? null
                    : (_) {
                        setState(() => _mode = mode);
                        _craftFrom(_aiImage!);
                      },
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'AI 出图后默认用「${_mode.label}」：${_mode.description}。推荐用「只做头像」进游戏效果最清楚。',
          style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
        ),
        const SizedBox(height: 20),
        _buildApiSettings(c),
      ],
    );
  }

  _AiMode _aiMode = _AiMode.text;

  Widget _buildApiSettings(McColors c) {
    return ExpansionTile(
      key: const Key('skin_ai_settings'),
      initiallyExpanded: !_aiConfig.configured,
      leading: Icon(Icons.settings_outlined, size: 18, color: c.grass),
      title: Text(
        'API 设置 · $provider',
        style: TextStyle(fontSize: 13, color: c.text),
      ),
      subtitle: Text(
        _aiConfig.configured ? '已配置' : '未配置，需填写后才能生成',
        style: TextStyle(fontSize: 11, color: _aiConfig.configured ? c.grass : c.gold),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '供应商',
                style: TextStyle(fontSize: 12, color: c.text2),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  for (final p in kImageApiPresets)
                    ChoiceChip(
                      label: Text(p.label.split('（').first),
                      selected: _provider == p.id,
                      onSelected: _busy
                          ? null
                          : (_) {
                              setState(() {
                                _provider = p.id;
                                _baseCtrl.text = p.baseUrl;
                                _t2iCtrl.text = p.t2iModel;
                                _i2iCtrl.text = p.i2iModel;
                              });
                            },
                    ),
                ],
              ),
              if (_preset?.note.isNotEmpty ?? false) ...[
                const SizedBox(height: 8),
                Text(
                  _preset!.note,
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _keyCtrl,
                obscureText: !_showKey,
                decoration: InputDecoration(
                  labelText: 'API Key',
                  hintText: 'sk-...',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showKey ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _showKey = !_showKey),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _baseCtrl,
                decoration: const InputDecoration(
                  labelText: '接口地址（可留空用预设）',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _t2iCtrl,
                      decoration: const InputDecoration(
                        labelText: '文生图模型',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: _i2iCtrl,
                      decoration: const InputDecoration(
                        labelText: '图生图模型',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Key 存系统凭据管理器，不写 config.json；生成图片会消耗你账户的额度。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('skin_ai_save_config'),
                onPressed: _busy ? null : _saveAiConfig,
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('保存 API 设置'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPreview(McColors c) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.line2),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _previewBox(
              c,
              label: _source == _Source.ai && _aiImage != null
                  ? 'AI 原图'
                  : '原图',
              child: _displaySource == null
                  ? Icon(Icons.image_outlined, size: 32, color: c.muted)
                  : Image.memory(
                      _displaySource!,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.medium,
                    ),
            ),
            const SizedBox(width: 14),
            _previewBox(
              c,
              label: '皮肤贴图 64×64',
              child: _skinPng == null
                  ? Icon(Icons.grid_on, size: 32, color: c.muted)
                  : Image.memory(
                      _skinPng!,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.none,
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                children: [
                  Text(
                    '游戏内效果（正面）',
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    width: 80,
                    height: 160,
                    child: CustomPaint(
                      key: const Key('skin_craft_figure'),
                      painter: _FigurePainter(_skinImage),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Uint8List? get _displaySource =>
      _source == _Source.ai && _aiImage != null ? _aiImage : _sourceImage;

  Widget _previewBox(McColors c, {required String label, required Widget child}) =>
      SizedBox(
        width: 112,
        child: Column(
          children: [
            Container(
              width: 100,
              height: 100,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.line2),
              ),
              clipBehavior: Clip.antiAlias,
              child: child,
            ),
            const SizedBox(height: 6),
            Text(label, style: TextStyle(fontSize: 11, color: c.muted)),
          ],
        ),
      );

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 16, color: c.grass),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.text),
          ),
        ],
      );
}

/// 用 64×64 皮肤贴图拼出正面小人（5 倍放大）。
class _FigurePainter extends CustomPainter {
  const _FigurePainter(this.skin);

  final ui.Image? skin;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0x08000000),
    );
    final img = skin;
    if (img == null) return;

    const double s = 5;
    void part(int sx, int sy, int sw, int sh, double dx, double dy) {
      canvas.drawImageRect(
        img,
        ui.Rect.fromLTWH(sx.toDouble(), sy.toDouble(), sw.toDouble(), sh.toDouble()),
        ui.Rect.fromLTWH(dx, dy, sw * s, sh * s),
        Paint()..filterQuality = ui.FilterQuality.none,
      );
    }

    part(8, 8, 8, 8, 20, 0); // 头（正面）
    part(20, 20, 8, 12, 20, 40); // 身体（正面）
    part(44, 20, 4, 12, 0, 40); // 右臂（屏幕左）
    part(36, 52, 4, 12, 60, 40); // 左臂（屏幕右）
    part(4, 20, 4, 12, 20, 100); // 右腿（屏幕左）
    part(20, 52, 4, 12, 40, 100); // 左腿（屏幕右）
  }

  @override
  bool shouldRepaint(covariant _FigurePainter old) => old.skin != skin;
}
