/// 工具 · 打包与分发（效果图 27）。
///
/// 左侧把当前实例导出为标准 mrpack 或完整包（含 libraries/versions/assets）；
/// 右侧导出好友分享包 / Modrinth 上传包，并与本地 mods 对比后应用增量。
library;

import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/game_instance_pack.dart';
import 'core/modpack_share.dart';
import 'core/modrinth_hash_lookup.dart' show lookupModrinthVersions;
import 'core/modrinth_pack_export.dart';
import 'launcher/instance.dart'
    show
        InstanceInfo,
        defaultWorkDirFor,
        isVersionsDirPath,
        scanInstancesInIsolate;
import 'launcher/launcher_store.dart';
import 'ui/theme.dart';


part 'pack_share_instance.dart';
part 'pack_share_export.dart';
part 'pack_share_share.dart';
part 'pack_share_ui_pack.dart';
part 'pack_share_ui_controls.dart';
part 'pack_share_ui_share.dart';

class PackShareTab extends StatefulWidget {
  const PackShareTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.openDirectory,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final void Function(String path)? openDirectory;

  @override
  State<PackShareTab> createState() => _PackShareTabState();
}

class _PackShareTabState extends State<PackShareTab> {
  String _mcDir = '';
  String _gameRoot = '';
  String _instanceName = '';
  String _mcVersion = '';
  String _loader = '';
  String _loaderVersion = '';
  int _modCount = 0;

  bool _initialized = false;

  /// 打包用途：standard = 标准 mrpack；full = 完整包。
  String _packMode = 'standard';
  bool _includeConfig = true;
  bool _includeResourcepacks = false;
  bool _includeShaderpacks = false;
  bool _includeSaves = false;
  String _exportPath = '';

  bool _busy = false;
  String _status = '';
  double? _progress;
  String _lastExportPath = '';
  bool _lastOk = true;

  // 分享 / 增量更新状态。
  ShareManifest? _incomingManifest;
  String? _incomingZipPath;
  ShareDiff? _shareDiff;
  bool _sharingBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadInstance());
  }
  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final busy = _busy || _sharingBusy;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '工具',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: c.text,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '从一个实例导出标准整合包、可直接运行的完整包、分享包或 Modrinth 上传包。',
            style: TextStyle(fontSize: 12.5, color: c.muted),
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, cons) {
        final wide = cons.maxWidth >= 980;
        if (wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 11, child: _packCard(c, busy)),
                      const SizedBox(width: 14),
                      Expanded(
                        flex: 9,
                        child: _shareCard(c, busy, shrink: false),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _packCard(c, busy),
                    const SizedBox(height: 14),
                    _shareCard(c, busy, shrink: true),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
