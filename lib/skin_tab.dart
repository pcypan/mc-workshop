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

part 'skin_tab_import.dart';
part 'skin_tab_actions.dart';
part 'skin_tab_ui_header.dart';
part 'skin_tab_ui_library.dart';
part 'skin_tab_ui_tiles.dart';
part 'skin_tab_widgets.dart';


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

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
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

  /// 披风标识徽章：叠在卡片预览左上角，和右上角的预览按钮不冲突。
  /// 内置皮肤看 `cape` 字段，本地皮肤看 `capeFileName`。
  static bool hasCapeBadge(String? capeName) =>
      capeName != null && capeName.isNotEmpty;
}
