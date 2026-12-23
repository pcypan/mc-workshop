/// 存档管理页：扫描当前游戏目录的存档，一键 zip 备份 / 还原 / 移除。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/cancel_tasks.dart';
import 'core/cancellable_isolate.dart';
import 'core/backup/instance_backup.dart';
import 'core/backup/saves_manager.dart';
import 'launcher_panels.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 存档管理页展示的「备份文件使用方法」步骤，抽成常量便于测试与复用。
const List<String> saveBackupHowTo = <String>[
  '备份：在下方每条存档右侧点「备份」并选择保存位置，生成带世界名和时间戳的标准 zip，可直接拷走。',
  '还原：点右上角「还原备份」选中 zip，工具按包内世界目录自动识别，导入到当前游戏目录的 saves/。',
  '换机 / 换实例：先把 zip 拷到新电脑，用「选择游戏目录」指向目标 .minecraft，再点「还原备份」；同名旧世界会改名保留，不会覆盖。',
  '配置与模组：上方「备份配置 / 备份模组」生成整目录 zip，用对应的「还原配置 / 还原模组」导入，旧目录自动改名保留。',
  '移除的存档在 saves/.mcworkshop_trash，可手动拖回 saves/ 找回。',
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
      if (path != null && base.isNotEmpty && base != save.dirName) {
        try {
          final f = File(path);
          if (f.existsSync()) {
            f.renameSync(out.endsWith('.zip') ? out : '$out.zip');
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

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final totalBytes = _saves.fold<int>(0, (s, e) => s + e.sizeBytes);
    final locked = _saves.where((s) => s.locked).length;
    final totalMb = totalBytes / 1024 / 1024;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McPageHead(
          title: '存档管理',
          desc: '备份 / 还原世界存档，移除的存档可从回收目录找回 —— 所有操作只动 saves 目录',
          actions: [
            smallBtn(
              context,
              label: '选择游戏目录',
              icon: Icons.folder_open,
              onTap: _pickDir,
            ),
            const SizedBox(width: 8),
            smallBtn(
              context,
              label: '还原备份',
              icon: Icons.settings_backup_restore,
              primary: true,
              onTap: _restore,
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              McKpiStrip(
                items: [
                  ('存档数量', '${_saves.length}', '个'),
                  (
                    '占用空间',
                    totalMb >= 1024
                        ? (totalMb / 1024).toStringAsFixed(2)
                        : totalMb.toStringAsFixed(0),
                    totalMb >= 1024 ? 'GB' : 'MB',
                  ),
                  ('游戏占用中', '$locked', '个'),
                  (
                    '游戏目录',
                    _dir.isEmpty ? '未设置' : _dir.split(RegExp(r'[\\/]')).last,
                    '',
                  ),
                ],
              ),
              const SizedBox(height: 12),
              // 备份文件使用方法：常驻说明，避免用户拿到 zip 后不知道如何还原/迁移。
              McPanel(
                title: '备份文件使用方法',
                icon: Icons.help_outline,
                note: '备份 zip 的还原、换机迁移与找回',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < saveBackupHowTo.length; i++) ...[
                      if (i > 0) const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${i + 1}.',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: c.diamond,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              saveBackupHowTo[i],
                              style: TextStyle(
                                fontSize: 11,
                                color: c.text2,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              // 最近一次操作的就地结果：成功/失败一眼可见，不必切到日志页。
              if (_lastResult.isNotEmpty && !_busy)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: (_lastResultOk ? c.grass : c.red).withValues(
                      alpha: 0.08,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: (_lastResultOk ? c.grass : c.red).withValues(
                        alpha: 0.4,
                      ),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _lastResultOk
                            ? Icons.check_circle_outline
                            : Icons.error_outline,
                        size: 16,
                        color: _lastResultOk ? c.grass : c.red,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _lastResult,
                          style: TextStyle(
                            fontSize: 12,
                            color: _lastResultOk ? c.grass : c.red,
                          ),
                        ),
                      ),
                      if (_lastResultOk && _lastResultDir != null)
                        TextButton.icon(
                          onPressed: _openResultDir,
                          icon: const Icon(Icons.folder_open, size: 14),
                          label: const Text(
                            '打开目录',
                            style: TextStyle(fontSize: 11),
                          ),
                        ),
                      IconButton(
                        onPressed: () => setState(() => _lastResult = ''),
                        tooltip: '关闭',
                        icon: const Icon(Icons.close, size: 14),
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              if (locked > 0)
                const McNote(
                  '有存档带 session.lock（游戏正在使用）。备份通常仍可读取，但还原前请先关闭游戏，避免文件被覆盖。',
                ),
              const SizedBox(height: 10),
              // 配置 / 模组一键备份还原：与存档备份并列，覆盖整个实例目录。
              McPanel(
                title: '配置与模组备份',
                icon: Icons.settings_backup_restore_outlined,
                note: '整目录 zip 备份，还原前自动保留旧目录',
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final part in BackupPart.values) ...[
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _backupPart(part),
                        icon: const Icon(Icons.backup_outlined, size: 14),
                        label: Text(
                          '备份${part.label}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => _restorePart(part),
                        icon: const Icon(Icons.restore_outlined, size: 14),
                        label: Text(
                          '还原${part.label}',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _busy
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(),
                      const SizedBox(height: 12),
                      Text(
                        _opStatus,
                        style: TextStyle(fontSize: 12, color: c.muted),
                      ),
                      if (_task != null) ...[
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () {
                            _task?.cancel();
                            if (mounted) {
                              setState(() => _opStatus = '正在取消…');
                            }
                          },
                          icon: const Icon(
                            Icons.stop_circle_outlined,
                            size: 15,
                          ),
                          label: const Text('取消'),
                        ),
                      ],
                    ],
                  ),
                )
              : _saves.isEmpty
              ? McEmpty(
                  '没有找到存档\n当前游戏目录的 saves/ 下没有带 level.dat 的世界。\n启动游戏创建一个世界，或用上方「选择游戏目录」切换到正确的 .minecraft。',
                  icon: Icons.map_outlined,
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                  itemCount: _saves.length,
                  itemBuilder: (ctx, i) => _saveTile(c, _saves[i]),
                ),
        ),
      ],
    );
  }

  Widget _saveTile(McColors c, SaveInfo s) {
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: c.diamond.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(Icons.terrain_outlined, size: 21, color: c.diamond),
          ),
          const SizedBox(width: 13),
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
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: c.text,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (s.locked) ...[
                      const SizedBox(width: 8),
                      McPill('占用中', tone: McTone.warn),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  '${s.sizeLabel}  ·  修改于 ${_fmtDate(s.lastModified)}  ·  ${s.dirName}',
                  style: TextStyle(fontSize: 11, color: c.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          smallBtn(
            context,
            label: '打开目录',
            icon: Icons.folder_open_outlined,
            onTap: () => _openSaveDir(s),
          ),
          const SizedBox(width: 6),
          smallBtn(
            context,
            label: '备份',
            icon: Icons.backup_outlined,
            onTap: () => _backup(s),
          ),
          const SizedBox(width: 6),
          smallBtn(
            context,
            label: '移除',
            icon: Icons.delete_outline,
            danger: true,
            onTap: () => _remove(s),
          ),
        ],
      ),
    );
  }

  String _fmtDate(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}
