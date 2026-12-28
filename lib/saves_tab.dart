/// 存档管理页（效果图 26「备份与迁移」）：扫描当前游戏目录的存档，
/// 一键 zip 备份 / 还原 / 移除，并集成实例 config / mods 的整目录备份。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/backup/instance_backup.dart';
import 'core/backup/saves_manager.dart';
import 'core/cancel_tasks.dart';
import 'core/cancellable_isolate.dart';
import 'ui/theme.dart';

/// 兼容旧版：备份 zip 的完整使用说明（5 步）。
const List<String> saveBackupHowTo = <String>[
  '备份：在下方每条存档右侧点「备份」并选择保存位置，生成带世界名和时间戳的标准 zip，可直接拷走。',
  '还原：点右上角「还原备份」选中 zip，工具按包内世界目录自动识别，导入到当前游戏目录的 saves/。',
  '换机 / 换实例：先把 zip 拷到新电脑，用「选择游戏目录」指向目标 .minecraft，再点「还原备份」；同名旧世界会改名保留，不会覆盖。',
  '配置与模组：上方「备份配置 / 备份模组」生成整目录 zip，用对应的「还原配置 / 还原模组」导入，旧目录自动改名保留。',
  '移除的存档在 saves/.mcworkshop_trash，可手动拖回 saves/ 找回。',
];

/// 迁移与还原规则（效果图 26 右栏）。
const List<String> saveBackupRules = <String>[
  '备份产物是标准 zip，可直接拷贝到新电脑。',
  '换机后先选择目标实例目录，再点「从 zip 还原」。',
  '所有还原都会保留旧目录，并在完成后提供打开目录或撤销。',
];

class SavesTab extends StatefulWidget {
  const SavesTab({
    super.key,
    required this.minecraftDir,
    required this.onLog,
    required this.onWarn,
    this.openDirectory,
  });

  /// 当前游戏根目录（.minecraft），与下载中心 / 启动器共用同一来源。
  final String minecraftDir;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 打开本地目录；默认用 explorer（结构化参数，不经 shell）。测试可注入。
  final void Function(String path)? openDirectory;

  @override
  State<SavesTab> createState() => SavesTabState();
}

class SavesTabState extends State<SavesTab> {
  List<SaveInfo> _saves = const [];
  String _dir = '';
  bool _loaded = false;
  bool _busy = false;
  String _opStatus = ''; // 后台操作阶段文字
  /// 可取消的后台任务句柄；取消时真 kill isolate。
  CancellableTask<dynamic>? _task;

  /// 最近一次备份/还原的就地结果（成功或失败），不再只写全局日志。
  String _lastResult = '';
  bool _lastResultOk = true;
  String? _lastResultDir; // 备份成功时产物所在目录，用于「打开目录」
  String _lastBackupName = '暂无';
  String _lastRestoreName = '暂无';

  void _setResult(String msg, bool ok, {String? dir, Stopwatch? sw}) {
    if (!mounted) return;
    // 完成汇总补耗时：仅传入 sw 的操作追加，撤销等即时动作不追加。
    final text = sw == null
        ? msg
        : '$msg · 耗时 ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒';
    setState(() {
      _lastResult = text;
      _lastResultOk = ok;
      _lastResultDir = dir;
    });
  }

  String _baseName(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  /// 打开本地目录：测试可注入 [SavesTab.openDirectory]，默认 explorer。
  void _openPath(String path) {
    if (path.isEmpty) return;
    final opener = widget.openDirectory;
    if (opener != null) {
      opener(path);
      return;
    }
    try {
      Process.start('explorer', [path]);
    } catch (_) {}
  }

  void _openResultDir() {
    final dir = _lastResultDir;
    if (dir == null || dir.isEmpty) return;
    _openPath(dir);
  }

  /// 打开单条存档所在的世界目录，方便直接查看/整理该世界的 region、level.dat。
  void _openSaveDir(SaveInfo save) => _openPath(save.path);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _dir = widget.minecraftDir;
      refresh();
    }
  }

  @override
  void didUpdateWidget(covariant SavesTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.minecraftDir != widget.minecraftDir) {
      _dir = widget.minecraftDir;
      refresh();
    }
  }

  void refresh() {
    if (!mounted) return;
    setState(() => _saves = listSaves(_dir));
  }

  Future<void> _pickDir() async {
    final picked = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 .minecraft 游戏目录',
    );
    if (picked == null || picked.isEmpty) return;
    setState(() => _dir = picked);
    refresh();
  }

  Future<void> _backup(SaveInfo save) async {
    final defaultName = '${save.dirName}_备份.zip';
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '保存存档备份',
      fileName: defaultName,
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    if (out == null || out.isEmpty) return;
    final sw = Stopwatch()..start();
    setState(() {
      _busy = true;
      _opStatus = '后台压缩「${save.displayName}」中…';
    });
    final backupDir = Directory(out).parent.path;
    final base = out
        .substring(backupDir.length)
        .replaceAll(Platform.pathSeparator, '')
        .replaceAll(RegExp(r'\.zip$', caseSensitive: false), '');
    try {
      final task = await backupSaveCancellable(save, backupDir);
      _task = task;
      final (path, msg) = await task.future;
      // backupSave 用时间戳命名，若用户给了文件名则重命名到用户指定路径。
      var finalOut = path;
      if (path != null && base.isNotEmpty && base != save.dirName) {
        try {
          final f = File(path);
          if (f.existsSync()) {
            finalOut = out.endsWith('.zip') ? out : '$out.zip';
            f.renameSync(finalOut);
          }
        } catch (_) {
          // 重命名失败不影响备份本身，保留时间戳文件名即可。
        }
      }
      if (path == null) {
        widget.onWarn(msg);
        _setResult(msg, false, sw: sw);
      } else {
        widget.onLog(msg);
        _setResult(msg, true, dir: backupDir, sw: sw);
        setState(() => _lastBackupName = _baseName(finalOut ?? out));
      }
    } on IsolateCancelled {
      _setResult('备份已取消', false, sw: sw);
    } catch (e) {
      widget.onWarn('备份失败：$e');
      _setResult('备份失败：$e', false, sw: sw);
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _opStatus = '';
        });
      }
    }
  }

  Future<void> _restore() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择存档备份 zip',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context); // await 前捕获
    final sw = Stopwatch()..start();
    setState(() {
      _busy = true;
      _opStatus = '后台解压存档中…';
    });
    try {
      final task = await restoreSaveCancellable(path, _dir);
      _task = task;
      final (msg, res) = await task.future;
      if (res.ok) {
        widget.onLog(msg);
        _setResult(msg, true, dir: _dir, sw: sw);
        setState(() => _lastRestoreName = _baseName(path));
        refresh();
        // 还原是可逆的（原存档改名保留），按 Nielsen #3 / Material 3：
        // 直接执行 + 撤销条，不再用确认框打断。
        messenger.showSnackBar(
          SnackBar(
            content: Text('已还原「${res.restoredName}」'),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: '撤销',
              onPressed: () {
                final (undoMsg, ok) = undoRestore(_dir, res);
                if (ok) {
                  refresh();
                  _setResult(undoMsg, true, dir: _dir);
                }
                widget.onLog(undoMsg);
              },
            ),
          ),
        );
      } else {
        widget.onWarn(msg);
        _setResult(msg, false, sw: sw);
      }
    } on IsolateCancelled {
      _setResult('还原已取消', false, sw: sw);
    } catch (e) {
      widget.onWarn('还原失败：$e');
      _setResult('还原失败：$e', false, sw: sw);
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _opStatus = '';
        });
      }
    }
  }

  /// 备份实例的 config/ 或 mods/ 目录到用户指定 zip。
  Future<void> _backupPart(BackupPart part) async {
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '保存${part.label}备份',
      fileName: '${part.dirName}_备份.zip',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    if (out == null || out.isEmpty) return;
    final sw = Stopwatch()..start();
    setState(() {
      _busy = true;
      _opStatus = '后台压缩${part.label}中…';
    });
    final sep = out.lastIndexOf(RegExp(r'[\\/]'));
    final dir = sep > 0 ? out.substring(0, sep) : Directory.current.path;
    try {
      final task = await backupPartCancellable(_dir, part, dir);
      _task = task;
      final r = await task.future;
      if (r.ok) {
        widget.onLog(r.message);
        _setResult(r.message, true, dir: dir, sw: sw);
        setState(() => _lastBackupName = _baseName(r.path));
      } else {
        widget.onWarn(r.message);
        _setResult(r.message, false, sw: sw);
      }
    } on IsolateCancelled {
      _setResult('备份已取消', false, sw: sw);
    } catch (e) {
      widget.onWarn('备份失败：$e');
      _setResult('备份失败：$e', false, sw: sw);
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _opStatus = '';
        });
      }
    }
  }

  /// 还原配置/模组备份：先把现有目录改名保留，再解压。需二次确认。
  Future<void> _restorePart(BackupPart part) async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择${part.label}备份 zip',
      type: FileType.custom,
      allowedExtensions: const ['zip'],
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    if (!mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('还原${part.label}备份'),
        content: Text(
          '将用备份覆盖当前实例的 ${part.dirName}/ 目录。\n'
          '现有目录会改名保留为 ${part.dirName}.before_时间戳，不会直接删除。\n\n确定继续吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('还原'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final sw = Stopwatch()..start();
    setState(() {
      _busy = true;
      _opStatus = '后台解压${part.label}中…';
    });
    try {
      final task = await restorePartCancellable(path, _dir, part);
      _task = task;
      final r = await task.future;
      if (r.ok) {
        widget.onLog(r.message);
        _setResult(r.message, true, dir: _dir, sw: sw);
        setState(() => _lastRestoreName = _baseName(path));
      } else {
        widget.onWarn(r.message);
        _setResult(r.message, false, sw: sw);
      }
    } on IsolateCancelled {
      _setResult('还原已取消', false, sw: sw);
    } catch (e) {
      widget.onWarn('还原失败：$e');
      _setResult('还原失败：$e', false, sw: sw);
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _opStatus = '';
        });
      }
    }
  }

  Future<void> _remove(SaveInfo save) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('移除存档'),
        content: Text(
          '确定移除「${save.displayName}」吗？\n\n不会直接删除，会移动到 saves/.mcworkshop_trash 目录，可随时找回。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    final (msg, ok) = removeSave(save);
    if (ok) {
      widget.onLog(msg);
      _setResult(msg, true);
      refresh();
    } else {
      widget.onWarn(msg);
      _setResult(msg, false);
    }
  }

  String _instanceLabel() {
    final parts = _dir
        .split(RegExp(r'[\\/]'))
        .where((e) => e.isNotEmpty)
        .toList();
    final vi = parts.indexOf('versions');
    if (vi >= 0 && vi + 1 < parts.length) return parts[vi + 1];
    final last = parts.isEmpty ? '' : parts.last;
    if (last.isEmpty) return '当前游戏目录';
    return last == '.minecraft' ? '默认游戏目录' : last;
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final locked = _saves.where((s) => s.locked).length;

    return LayoutBuilder(
      builder: (context, pageCons) {
        final wide = pageCons.maxWidth >= 980;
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
                '备份世界存档、实例配置和 Mod，或把整个实例安全迁移到另一台电脑。',
                style: TextStyle(fontSize: 12.5, color: c.muted),
              ),
            ],
          ),
        );
        final banners = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_lastResult.isNotEmpty && !_busy)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                child: _resultBanner(c),
              ),
            if (locked > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
                child: _noteBanner(
                  c,
                  Icons.info_outline,
                  '有存档带 session.lock（游戏正在使用）。备份通常仍可读取，但还原前请先关闭游戏，避免文件被覆盖。',
                  color: c.gold,
                ),
              ),
          ],
        );
        final body = wide
            ? Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 11, child: _savesCard(c, shrink: false)),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 9,
                      child: SingleChildScrollView(child: _rightColumn(c)),
                    ),
                  ],
                ),
              )
            : SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _savesCard(c, shrink: true),
                    const SizedBox(height: 14),
                    _rightColumn(c),
                  ],
                ),
              );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            banners,
            Expanded(child: body),
          ],
        );
      },
    );
  }

  Widget _resultBanner(McColors c) {
    final col = _lastResultOk ? c.grass : c.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: col.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(
            _lastResultOk ? Icons.check_circle_outline : Icons.error_outline,
            size: 16,
            color: col,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _lastResult,
              style: TextStyle(fontSize: 12, color: col),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (_lastResultOk && _lastResultDir != null)
            TextButton.icon(
              onPressed: _openResultDir,
              icon: const Icon(Icons.folder_open, size: 14),
              label: const Text('打开目录', style: TextStyle(fontSize: 11)),
            ),
          IconButton(
            onPressed: () => setState(() => _lastResult = ''),
            tooltip: '关闭',
            icon: const Icon(Icons.close, size: 14),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _noteBanner(McColors c, IconData icon, String text, {Color? color}) {
    final col = color ?? c.grass;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: col.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: col),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  Widget _savesCard(McColors c, {required bool shrink}) {
    final saveList = _buildSaveList(c, shrink: shrink);
    final card = Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 16, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '世界存档',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '当前实例: ${_instanceLabel()} · 自动识别隔离后的 saves 目录',
                        style: TextStyle(fontSize: 11, color: c.muted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _button(
                  c,
                  icon: Icons.settings_backup_restore,
                  label: '从 zip 还原',
                  primary: true,
                  onTap: _busy ? null : _restore,
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
              decoration: BoxDecoration(
                color: c.page.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2.withValues(alpha: 0.7)),
              ),
              child: Row(
                children: [
                  Text(
                    '游戏目录',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: c.text2,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _dir.isEmpty ? '未设置' : _dir,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.text2,
                        fontFamily: 'Consolas',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  InkWell(
                    onTap: _pickDir,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: Text(
                        '选择游戏目录',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: c.grass,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (shrink) saveList else Expanded(child: saveList),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.grass.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 15, color: c.grass),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '移除的存档会进入 saves/.mcworkshop_trash，可手动找回。还原同名世界前会保留旧目录，不会直接覆盖。',
                      style: TextStyle(
                        fontSize: 11,
                        color: c.text2,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return card;
  }

  Widget _buildSaveList(McColors c, {required bool shrink}) {
    if (_busy) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(_opStatus, style: TextStyle(fontSize: 12, color: c.muted)),
            if (_task != null) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () {
                  _task?.cancel();
                  if (mounted) {
                    setState(() => _opStatus = '正在取消…');
                  }
                },
                icon: const Icon(Icons.stop_circle_outlined, size: 15),
                label: const Text('取消'),
              ),
            ],
          ],
        ),
      );
    }
    if (_saves.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.map_outlined, size: 36, color: c.muted),
            const SizedBox(height: 8),
            Text(
              '没有找到存档',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: c.text2,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '当前游戏目录的 saves/ 下没有带 level.dat 的世界。\n启动游戏创建一个世界，或用上方「选择游戏目录」切换到正确的 .minecraft。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
            ),
          ],
        ),
      );
    }
    final rows = <Widget>[];
    for (var i = 0; i < _saves.length; i++) {
      if (i > 0) {
        rows.add(Divider(height: 1, color: c.line2, indent: 18, endIndent: 18));
      }
      rows.add(_saveTile(c, _saves[i]));
    }
    if (shrink) {
      return Column(children: rows);
    }
    return ListView(padding: const EdgeInsets.only(top: 2), children: rows);
  }

  Widget _saveTile(McColors c, SaveInfo s) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 11, 14, 11),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: c.grass.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.folder_outlined, size: 19, color: c.grass),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        s.displayName,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (s.locked) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: c.gold.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          '占用中',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                            color: c.gold,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '修改于 ${_fmtDate(s.lastModified)} · ${s.sizeLabel} · ${s.dirName}',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          TextButton(
            onPressed: () => _openSaveDir(s),
            style: TextButton.styleFrom(
              foregroundColor: c.text2,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('打开目录', style: TextStyle(fontSize: 11.5)),
          ),
          const SizedBox(width: 2),
          _button(
            c,
            label: '备份',
            primary: true,
            small: true,
            onTap: _busy ? null : () => _backup(s),
          ),
          const SizedBox(width: 2),
          TextButton(
            onPressed: _busy ? null : () => _remove(s),
            style: TextButton.styleFrom(
              foregroundColor: c.muted,
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('移除', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  Widget _rightColumn(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '实例配置与 Mod 备份',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '把整个 config/ 或 mods/ 打成标准 zip；还原前自动保留当前目录。',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _button(
                      c,
                      icon: Icons.backup_outlined,
                      label: '备份配置',
                      primary: true,
                      wide: true,
                      onTap: _busy
                          ? null
                          : () => _backupPart(BackupPart.config),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _button(
                      c,
                      icon: Icons.backup_outlined,
                      label: '备份模组',
                      primary: true,
                      wide: true,
                      onTap: _busy ? null : () => _backupPart(BackupPart.mods),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _button(
                      c,
                      icon: Icons.restore_outlined,
                      label: '还原配置',
                      wide: true,
                      onTap: _busy
                          ? null
                          : () => _restorePart(BackupPart.config),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _button(
                      c,
                      icon: Icons.restore_outlined,
                      label: '还原模组',
                      wide: true,
                      onTap: _busy ? null : () => _restorePart(BackupPart.mods),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '保存位置由文件保存对话框选择；还原前会自动保留旧目录。',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '迁移与还原规则',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < saveBackupRules.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 17,
                      height: 17,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.grass.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Text(
                        '${i + 1}',
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color: c.grass,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        saveBackupRules[i],
                        style: TextStyle(
                          fontSize: 11,
                          color: c.text2,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              Divider(height: 1, color: c.line2),
              const SizedBox(height: 10),
              _recentRow(c, '最近备份', _lastBackupName),
              const SizedBox(height: 9),
              Divider(height: 1, color: c.line2),
              const SizedBox(height: 9),
              _recentRow(c, '最近还原', _lastRestoreName),
            ],
          ),
        ),
      ],
    );
  }

  Widget _recentRow(McColors c, String label, String value) {
    final isEmpty = value == '暂无';
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: c.text2,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: isEmpty ? c.muted : c.text2,
              fontWeight: isEmpty ? FontWeight.w400 : FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _button(
    McColors c, {
    IconData? icon,
    required String label,
    VoidCallback? onTap,
    bool primary = false,
    bool small = false,
    bool wide = false,
  }) {
    final fg = onTap == null
        ? c.muted
        : primary
        ? c.grass
        : c.text2;
    final bg = primary ? c.grass.withValues(alpha: 0.11) : Colors.transparent;
    final borderColor = primary ? c.grass.withValues(alpha: 0.22) : c.line2;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: small ? 30 : 36,
          width: wide ? double.infinity : null,
          padding: EdgeInsets.symmetric(horizontal: small ? 12 : 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisSize: wide ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, size: small ? 14 : 15, color: fg),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: small ? 11.5 : 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmtDate(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
