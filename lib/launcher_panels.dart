/// 启动器各子面板：设置 / 模组 / 日志 / 下载安装 / 崩溃诊断。
///
/// 只做展示与回调，不持有全局状态（状态都在 LauncherTabState 里），
/// 这样主页面刷新时各面板可以按需重建而不丢正在进行的操作。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import 'core/app_config.dart';
import 'launcher/crash_analyzer.dart';
import 'launcher/downloader.dart';
import 'launcher/game_process.dart';
import 'launcher/instance.dart';
import 'launcher/java_installer.dart';
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/mod_manager.dart';
import 'launcher/prereq_components.dart';
import 'launcher/mod_center.dart' show ModpackMissingFile;
import 'launcher/selfcontained_modpack.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 路径只显示末尾几段，避免 java.exe 的超长路径把窄窗口撑破。
/// 完整路径放在 Tooltip 里。
String shortPath(String p, {int keep = 3}) {
  final sep = Platform.pathSeparator;
  final parts = p.split(RegExp(r'[\\/]'));
  if (parts.length <= keep) return p;
  return '…$sep${parts.sublist(parts.length - keep).join(sep)}';
}

/// 统一的「标签 + 控件」行。
Widget kvLine(
  McColors c,
  String label,
  Widget child, {
  double labelWidth = 96,
}) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: labelWidth,
          child: Text(label, style: TextStyle(fontSize: 12, color: c.muted)),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

Widget smallBtn(
  BuildContext context, {
  required String label,
  IconData? icon,
  VoidCallback? onTap,
  bool primary = false,
  bool danger = false,
}) {
  final c = McColors.of(context);
  final color = danger ? c.red : (primary ? c.grass : c.text2);
  return InkWell(
    borderRadius: BorderRadius.circular(5),
    onTap: onTap,
    child: Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 11),
      decoration: BoxDecoration(
        color: primary ? c.grassSoft : Colors.transparent,
        border: Border.all(color: primary ? c.grassDeep : c.line),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 6),
          ],
          Text(label, style: TextStyle(fontSize: 11.5, color: color)),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// 设置面板
// ---------------------------------------------------------------------------

class LaunchSettingsPanel extends StatelessWidget {
  final McColors c;
  final LauncherStore store;
  final List<JavaInfo> javas;
  final InstanceInfo? instance;
  final int requiredJava;
  final bool probingJava;
  final VoidCallback onChanged;
  final VoidCallback onProbeJava;
  final ValueChanged<String> onJavaPicked;
  final VoidCallback onDownloadJava;

  const LaunchSettingsPanel({
    super.key,
    required this.c,
    required this.store,
    required this.javas,
    required this.instance,
    required this.requiredJava,
    required this.probingJava,
    required this.onChanged,
    required this.onProbeJava,
    required this.onJavaPicked,
    required this.onDownloadJava,
  });

  @override
  Widget build(BuildContext context) {
    final matches = javas.where((j) => j.path == store.javaPath).toList();
    final picked = matches.isEmpty ? null : matches.first;
    final auto = javas.isEmpty ? null : pickJava(javas, requiredJava);
    final effective = store.javaPath.isNotEmpty ? picked : auto;
    final ok = effective != null && effective.major >= requiredJava;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const McSectionLabel('账号'),
                  const Spacer(),
                  McPill('仅离线登录', tone: McTone.neutral),
                ],
              ),
              const SizedBox(height: 8),
              kvLine(
                c,
                '玩家名',
                TextFormField(
                  initialValue: store.username,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '离线模式用户名（1–16 字符）',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    store.username = v;
                    store.save();
                    onChanged();
                  },
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '离线 UUID 由用户名 MD5 生成，和 PCL 一致；换名字等于换玩家身份，'
                '旧存档里的物品会留在原玩家名下。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const McSectionLabel('Java 运行时'),
                  const Spacer(),
                  if (instance != null)
                    McPill(
                      '该实例需要 Java ${instance!.javaMajor > 0 ? instance!.javaMajor : requiredJava}',
                      tone: McTone.neutral,
                    ),
                  const SizedBox(width: 6),
                  McPill(
                    probingJava ? '探测中' : (ok ? '可用' : '不可用'),
                    tone: probingJava
                        ? McTone.run
                        : (ok ? McTone.ok : McTone.err),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              kvLine(
                c,
                '选择',
                DropdownButtonFormField<String>(
                  initialValue: javas.any((j) => j.path == store.javaPath)
                      ? store.javaPath
                      : '',
                  isExpanded: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(
                        auto == null
                            ? '自动选择（当前没有可用 Java）'
                            : '自动选择（${auto.label}）',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    for (final j in javas)
                      DropdownMenuItem(
                        value: j.path,
                        child: Text(
                          '${j.label} · ${j.source} · Java ${j.major}',
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    store.javaPath = v ?? '';
                    store.save();
                    onJavaPicked(store.javaPath);
                  },
                ),
              ),
              kvLine(
                c,
                '路径',
                Tooltip(
                  message: effective?.path ?? '未找到',
                  child: Text(
                    effective == null ? '未找到' : shortPath(effective.path),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: McColors.mono.copyWith(
                      fontSize: 11.5,
                      color: c.text2,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  smallBtn(
                    context,
                    label: '重新探测',
                    icon: Icons.refresh,
                    onTap: onProbeJava,
                  ),
                  smallBtn(
                    context,
                    label: '下载 Java ${instance?.javaMajor ?? 21}',
                    icon: Icons.download,
                    onTap: onDownloadJava,
                  ),
                  smallBtn(
                    context,
                    label: '打开 Java 目录',
                    icon: Icons.folder_open,
                    onTap: effective == null
                        ? null
                        : () => _openPath(effective.home),
                  ),
                ],
              ),
              if (!ok && !probingJava) ...[
                const SizedBox(height: 10),
                McNote(
                  '当前没有满足要求的 Java $requiredJava。点「下载 Java」自动安装 Temurin '
                  '（约 180–300 MB），或手动指定已装的 java.exe。',
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('性能与窗口'),
              const SizedBox(height: 4),
              kvLine(
                c,
                '最大内存',
                Row(
                  children: [
                    Expanded(
                      child: Slider(
                        value: store.maxMemoryMb.clamp(1024, 16384).toDouble(),
                        min: 1024,
                        max: 16384,
                        divisions: 30,
                        label: '${store.maxMemoryMb} MB',
                        onChanged: (v) {
                          store.maxMemoryMb = (v / 512).round() * 512;
                          store.save();
                          onChanged();
                        },
                      ),
                    ),
                    SizedBox(
                      width: 84,
                      child: Text(
                        '${store.maxMemoryMb} MB',
                        textAlign: TextAlign.right,
                        style: TextStyle(fontSize: 12, color: c.text2),
                      ),
                    ),
                  ],
                ),
              ),
              kvLine(
                c,
                '窗口大小',
                Row(
                  children: [
                    SizedBox(
                      width: 86,
                      child: TextFormField(
                        initialValue: '${store.width}',
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: '宽',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          store.width = int.tryParse(v) ?? store.width;
                          store.save();
                          onChanged();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 86,
                      child: TextFormField(
                        initialValue: '${store.height}',
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: '高',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          store.height = int.tryParse(v) ?? store.height;
                          store.save();
                          onChanged();
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        '启动后游戏会按这个尺寸开窗',
                        maxLines: 2,
                        style: TextStyle(fontSize: 11, color: c.muted),
                      ),
                    ),
                  ],
                ),
              ),
              kvLine(
                c,
                '附加 JVM 参数',
                TextFormField(
                  initialValue: store.jvmArgs,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '例：-XX:+UseG1GC -XX:MaxGCPauseMillis=50',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    store.jvmArgs = v;
                    store.save();
                  },
                ),
              ),
              kvLine(
                c,
                '附加游戏参数',
                TextFormField(
                  initialValue: store.gameArgs,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '例：--fullscreen（一般留空）',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    store.gameArgs = v;
                    store.save();
                  },
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 18,
                runSpacing: 6,
                children: [
                  _check(context, '启动后最小化工坊', store.minimizeOnLaunch, (v) {
                    store.minimizeOnLaunch = v;
                    store.save();
                    onChanged();
                  }),
                  _check(
                    context,
                    '优先使用国内镜像下载',
                    store.downloadMirror == 'bmclapi',
                    (v) {
                      store.downloadMirror = v ? 'bmclapi' : 'official';
                      store.save();
                      onChanged();
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _check(
    BuildContext context,
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 24,
          width: 34,
          child: Switch(
            value: value,
            onChanged: onChanged,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(fontSize: 11.5, color: c.text2)),
      ],
    );
  }

  static void _openPath(String path) {
    try {
      Process.start('explorer', [path]);
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// 模组面板
// ---------------------------------------------------------------------------

class ModsPanel extends StatefulWidget {
  final McColors c;
  final List<ModEntry> mods;
  final bool loading;
  final String modsDir;
  final ValueChanged<ModEntry> onToggle;
  final ValueChanged<ModEntry> onTrash;
  final void Function(List<ModEntry> mods, bool enable)? onBatchToggle;
  final void Function(List<ModEntry> mods)? onBatchTrash;
  final VoidCallback onRefresh;
  final VoidCallback onOpenDir;

  const ModsPanel({
    super.key,
    required this.c,
    required this.mods,
    required this.loading,
    required this.modsDir,
    required this.onToggle,
    required this.onTrash,
    required this.onRefresh,
    required this.onOpenDir,
    this.onBatchToggle,
    this.onBatchTrash,
  });

  @override
  State<ModsPanel> createState() => _ModsPanelState();
}

class _ModsPanelState extends State<ModsPanel> {
  /// 是否处于多选模式。只有宿主提供批量回调时才允许开启。
  bool _multi = false;

  /// 选中的模组（按 path 标识；启用/禁用改名后 path 会变，但批量操作后退出多选）。
  final Set<String> _selected = <String>{};

  bool get _canMulti =>
      widget.onBatchToggle != null || widget.onBatchTrash != null;

  void _toggleMulti() {
    setState(() {
      _multi = !_multi;
      if (!_multi) _selected.clear();
    });
  }

  void _toggleSelected(ModEntry m) {
    setState(() {
      if (_selected.contains(m.path)) {
        _selected.remove(m.path);
      } else {
        _selected.add(m.path);
      }
    });
  }

  List<ModEntry> get _selectedMods =>
      widget.mods.where((m) => _selected.contains(m.path)).toList();

  void _batchEnable(bool enable) {
    final picked = _selectedMods;
    if (picked.isEmpty) return;
    widget.onBatchToggle?.call(picked, enable);
    setState(() {
      _multi = false;
      _selected.clear();
    });
  }

  void _batchTrash() {
    final picked = _selectedMods;
    if (picked.isEmpty) return;
    widget.onBatchTrash?.call(picked);
    setState(() {
      _multi = false;
      _selected.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final mods = widget.mods;
    final enabled = mods.where((m) => m.enabled).length;
    final zh = mods.where((m) => m.enabled && m.hasZhCn).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McToolbar(
          children: [
            McPill('$enabled 启用', tone: McTone.ok),
            McPill('${mods.length - enabled} 禁用', tone: McTone.neutral),
            McPill('$zh 个含中文', tone: McTone.run),
            // McToolbar 内部 Wrap 已有 8px 间距，这里只留一个分组间隔。
            const SizedBox(width: 12),
            smallBtn(
              context,
              label: '刷新',
              icon: Icons.refresh,
              onTap: widget.onRefresh,
            ),
            smallBtn(
              context,
              label: '打开 mods',
              icon: Icons.folder_open,
              onTap: widget.onOpenDir,
            ),
            if (_canMulti)
              smallBtn(
                context,
                label: _multi ? '退出多选' : '多选',
                icon: Icons.checklist,
                primary: _multi,
                onTap: _toggleMulti,
              ),
          ],
        ),
        Expanded(
          child: widget.loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : mods.isEmpty
              ? McEmpty(
                  widget.modsDir.isEmpty
                      ? '该实例没有 mods 目录'
                      : 'mods 目录是空的\n把 .jar 拖进去，或用汉化工坊批量汉化后再来看',
                  icon: Icons.inventory_2_outlined,
                  child: widget.modsDir.isEmpty
                      ? null
                      : Text(
                          widget.modsDir,
                          style: McColors.mono.copyWith(
                            fontSize: 11,
                            color: c.muted,
                          ),
                        ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: mods.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: c.line2),
                  itemBuilder: (ctx, i) => _modRow(context, mods[i]),
                ),
        ),
        // 多选工具条：勾选后常驻底部，提供一键启用/禁用/移除。
        if (_multi)
          Container(
            decoration: BoxDecoration(
              color: c.card,
              border: Border(top: BorderSide(color: c.line)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '已选 ${_selected.length} / ${mods.length}',
                  style: TextStyle(fontSize: 12, color: c.text2),
                ),
                smallBtn(context, label: '全选', onTap: () {
                  setState(() =>
                      _selected.addAll(mods.map((m) => m.path)));
                }),
                smallBtn(context, label: '取消全选', onTap: () {
                  setState(() => _selected.clear());
                }),
                if (widget.onBatchToggle != null)
                  smallBtn(
                    context,
                    label: '一键启用',
                    primary: true,
                    onTap: () => _batchEnable(true),
                  ),
                if (widget.onBatchToggle != null)
                  smallBtn(
                    context,
                    label: '一键禁用',
                    onTap: () => _batchEnable(false),
                  ),
                if (widget.onBatchTrash != null)
                  smallBtn(
                    context,
                    label: '一键移除',
                    danger: true,
                    onTap: _batchTrash,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _modRow(BuildContext context, ModEntry m) {
    final selected = _selected.contains(m.path);
    return InkWell(
      onTap: _multi ? () => _toggleSelected(m) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Row(
          children: [
            if (_multi) ...[
              SizedBox(
                width: 22,
                height: 22,
                child: Checkbox(
                  value: selected,
                  onChanged: (_) => _toggleSelected(m),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Icon(
              m.enabled ? Icons.extension : Icons.extension_off,
              size: 16,
              color: m.enabled ? widget.c.grass : widget.c.muted,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          m.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: m.enabled ? widget.c.text : widget.c.muted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (m.loaderKind != '未知')
                        Flexible(
                          child: Text(
                            m.loaderKind,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 10, color: widget.c.muted),
                          ),
                        ),
                      if (m.hasZhCn) ...[
                        const SizedBox(width: 6),
                        McPill('中文', tone: McTone.ok),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${m.fileName}'
                    '${m.modVersion.isNotEmpty ? '  ·  v${m.modVersion}' : ''}'
                    '  ·  ${(m.sizeBytes / 1024).toStringAsFixed(0)} KB',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: widget.c.muted),
                  ),
                ],
              ),
            ),
            if (!_multi) ...[
              const SizedBox(width: 8),
              smallBtn(
                context,
                label: m.enabled ? '禁用' : '启用',
                onTap: () => widget.onToggle(m),
              ),
              const SizedBox(width: 6),
              smallBtn(
                context,
                label: '移除',
                danger: true,
                onTap: () => widget.onTrash(m),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 日志面板
// ---------------------------------------------------------------------------

class LaunchLogPanel extends StatefulWidget {
  final McColors c;
  final GamePhase phase;
  final List<String> lines;
  final bool running;
  final VoidCallback onStop;
  final VoidCallback onOpenLog;
  final VoidCallback onClear;

  const LaunchLogPanel({
    super.key,
    required this.c,
    required this.phase,
    required this.lines,
    required this.running,
    required this.onStop,
    required this.onOpenLog,
    required this.onClear,
  });

  @override
  State<LaunchLogPanel> createState() => _LaunchLogPanelState();
}

class _LaunchLogPanelState extends State<LaunchLogPanel> {
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant LaunchLogPanel old) {
    super.didUpdateWidget(old);
    if (widget.lines.length != old.lines.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McToolbar(
          children: [
            McPill(
              widget.phase.label,
              tone: switch (widget.phase) {
                GamePhase.running => McTone.ok,
                GamePhase.starting || GamePhase.preparing => McTone.run,
                GamePhase.idle => McTone.neutral,
                GamePhase.exited => McTone.warn,
              },
            ),
            Text(
              '${widget.lines.length} 行',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
            // McToolbar 内部 Wrap 已有 8px 间距，这里只留一个分组间隔。
            const SizedBox(width: 12),
            if (widget.running)
              smallBtn(
                context,
                label: '结束游戏',
                icon: Icons.stop_circle_outlined,
                danger: true,
                onTap: widget.onStop,
              ),
            smallBtn(
              context,
              label: '打开 latest.log',
              icon: Icons.description_outlined,
              onTap: widget.onOpenLog,
            ),
            smallBtn(context, label: '清空', onTap: widget.onClear),
          ],
        ),
        Expanded(
          child: widget.lines.isEmpty
              ? McEmpty('还没有启动记录\n点上方「启动游戏」，这里会实时显示游戏输出', icon: Icons.terminal)
              : SelectionArea(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                    itemCount: widget.lines.length,
                    itemBuilder: (ctx, i) {
                      final line = widget.lines[i];
                      final warn =
                          line.contains('ERROR') ||
                          line.contains('Exception') ||
                          line.startsWith('[启动器] 游戏异常');
                      return Text(
                        line,
                        style: McColors.mono.copyWith(
                          fontSize: 11.5,
                          height: 1.5,
                          color: warn ? c.red : c.text2,
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 下载安装面板
// ---------------------------------------------------------------------------

class InstallPanel extends StatefulWidget {
  final McColors c;
  final LauncherStore store;
  final String dataDir;
  final AppConfig cfg;
  final InstanceInfo? instance;
  final List<JavaInfo> javas;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final VoidCallback onInstalled;
  final VoidCallback onJavaInstalled;

  /// 整合包安装成功后回调 (安装目录, 包名)，用于登记进版本管理。
  final void Function(String dir, String name)? onModpackInstalled;

  /// 从「整合包汉化 → 去游戏中心安装」带入的重打包产物；
  /// 有值时安装页顶部出现「汉化整合包待安装」卡片。
  final String? pendingModpackPath;

  const InstallPanel({
    super.key,
    required this.c,
    required this.store,
    required this.dataDir,
    required this.cfg,
    required this.instance,
    required this.javas,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    required this.onJavaInstalled,
    this.onModpackInstalled,
    this.pendingModpackPath,
  });

  @override
  State<InstallPanel> createState() => _InstallPanelState();
}

class _InstallPanelState extends State<InstallPanel> {
  final _mcVersionCtl = TextEditingController(text: '1.21.1');
  final _loaderVersionCtl = TextEditingController();
  List<RemoteVersion> _versions = [];
  bool _loadingList = false;
  bool _busy = false;
  String _stage = '';
  double _ratio = 0;
  String _message = '';
  String _tail = '';
  bool _cancel = false;

  // 从整合包汉化页带入的安装任务状态（与原版/加载器安装互相独立）。
  bool _modpackBusy = false;
  String _modpackMsg = '';
  /// 上次安装缺失的文件清单：安装完明确列出缺了什么，并提供重试入口。
  List<ModpackMissingFile> _lastMissing = const [];
  String _lastPackPath = '';

  /// 整合包安装目录（面板内自选，空 = 用设置页/默认安装路径）。
  String _modpackInstallDir = '';

  @override
  void initState() {
    super.initState();
    _modpackInstallDir = widget.cfg.modpackInstallDir;
  }

  /// 整合包安装目录：面板自选 > 设置页/默认安装路径 > 游戏目录兜底。
  String get _effectiveModpackInstallDir {
    final custom = _modpackInstallDir.trim();
    if (custom.isNotEmpty) return custom;
    final root = widget.cfg.modpackInstallRoot();
    return root.isNotEmpty ? root : widget.store.minecraftDir;
  }

  Future<void> _pickModpackInstallDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择整合包安装目录',
      );
      if (dir == null || !mounted) return;
      setState(() => _modpackInstallDir = dir);
      // 与新选路径立即持久化，下次打开仍在。
      widget.cfg.modpackInstallDir = dir;
      widget.cfg.saveConfig();
    } catch (e) {
      widget.onWarn('选择安装目录失败：$e');
    }
  }

  @override
  void dispose() {
    _mcVersionCtl.dispose();
    _loaderVersionCtl.dispose();
    super.dispose();
  }

  DownloadSource get _source =>
      DownloadSource(useMirror: widget.store.downloadMirror == 'bmclapi');

  void _progress(DownloadTaskProgress p) {
    if (!mounted) return;
    setState(() {
      _stage = p.stage;
      _ratio = p.ratio;
      _message = p.message;
    });
  }

  void _append(String s) {
    if (!mounted) return;
    setState(() {
      _tail = '$s\n$_tail';
      if (_tail.length > 6000) _tail = _tail.substring(0, 6000);
    });
  }

  /// 从本地自选整合包文件（.mrpack / CurseForge .zip）。
  Future<void> _pickLocalModpack() async {
    try {
      final r = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'mrpack'],
        dialogTitle: '选择整合包（.mrpack / CurseForge .zip）',
      );
      final path = r?.files.singleOrNull?.path;
      if (path != null) await _installModpackAt(path);
    } catch (e) {
      widget.onWarn('选择整合包失败：$e');
    }
  }

  /// 安装从「整合包汉化」带入的重打包产物。
  Future<void> _installPendingModpack() async {
    final path = widget.pendingModpackPath;
    if (path != null && path.isNotEmpty) await _installModpackAt(path);
  }

  /// 统一安装入口：确认目标目录后在其中建同名子目录，自动备齐游戏版本，
  /// 再装 mods/overrides，成功后登记到版本管理并刷新实例列表。
  Future<void> _installModpackAt(String path) async {
    final mc = _effectiveModpackInstallDir;
    if (mc.isEmpty) {
      widget.onWarn('请先设置整合包安装目录');
      return;
    }
    if (!Directory(mc).existsSync()) {
      try {
        Directory(mc).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建安装目录：$mc · $e');
        return;
      }
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('确认安装整合包'),
        content: Text(
          '将把\n$path\n\n安装到：\n$mc\\<整合包名>\n\n'
          '会在该目录下创建与整合包同名的独立文件夹，自动准备对应的游戏版本'
          '（优先用整合包自带 / 本地同版本，否则下载原版+加载器），'
          '装完即可在版本管理中启动。请确认目标目录无误。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(d).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(d).pop(true),
            child: const Text('开始安装'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _modpackBusy = true;
      _modpackMsg = '正在安装…';
      _lastMissing = const [];
      _lastPackPath = path;
    });
    try {
      // 本地游戏根：版本管理的 .minecraft + 游戏库里已收录的各 root，用于
      // 「完全相同版本」复制与依赖校验；加载器小版本不同则自动重新下载。
      final roots = <String>{
        widget.store.minecraftDir,
        for (final e in widget.store.gameLibrary) e.root,
      }..removeWhere((r) => r.trim().isEmpty);
      final javaPath = widget.store.javaPath.isNotEmpty
          ? widget.store.javaPath
          : (_pickJava()?.path ?? '');
      final result = await installSelfContainedModpack(
        path,
        mc,
        searchRoots: roots.toList(),
        javaPath: javaPath,
        source: _source,
        onProgress: (p) {
          if (mounted) {
            setState(() =>
                _modpackMsg = '${p.stage} ${(p.ratio * 100).round()}%');
          }
        },
        onFailures: (n) =>
            widget.onWarn('$n 个整合包文件下载失败，内容可能不完整'),
        onMissing: (missing) {
          if (mounted) setState(() => _lastMissing = missing);
        },
      );
      if (!mounted) return;
      final srcLabel = switch (result.source) {
        GameRootSource.bundled => '整合包自带版本',
        GameRootSource.copied => '复制本地同版本',
        GameRootSource.reused => '复用目标目录版本',
        GameRootSource.downloaded => '已下载原版+加载器',
      };
      setState(() =>
          _modpackMsg = '已安装 ${result.name}：${result.fileCount} 个文件（$srcLabel）'
              '${_lastMissing.isEmpty ? '' : '，缺 ${_lastMissing.length} 个'}');
      widget.onLog(
        '整合包 ${result.name} 已安装 ${result.fileCount} 个文件 → ${result.targetDir}（$srcLabel）',
      );
      if (_lastMissing.isNotEmpty) {
        widget.onWarn('整合包有 ${_lastMissing.length} 个文件缺失，游戏内可能少 mod');
        _showMissingDialog(result.name);
      }
      // 登记到版本管理：用带版本的同名子目录，条目才可直接启动。
      widget.onModpackInstalled?.call(result.targetDir, result.name);
      widget.onInstalled();
    } catch (e) {
      if (!mounted) return;
      setState(() => _modpackMsg = '安装失败：$e');
      widget.onWarn('整合包安装失败：$e');
    } finally {
      if (mounted) setState(() => _modpackBusy = false);
    }
  }

  /// 安装完列出缺失文件（PCL 同款：不静默、告诉用户缺了谁），并提供重试入口。
  Future<void> _showMissingDialog(String packName) async {
    final missing = _lastMissing;
    if (missing.isEmpty || !mounted) return;
    final retry = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('整合包缺少文件', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$packName 有 ${missing.length} 个文件没装上，游戏内可能少 mod：',
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final m in missing.take(40))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            '· ${m.path} · ${m.reason}',
                            style: const TextStyle(fontSize: 11, height: 1.5),
                          ),
                        ),
                      if (missing.length > 40)
                        Text('… 还有 ${missing.length - 40} 个',
                            style: const TextStyle(fontSize: 11)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '重试只会补下缺失文件，已装好的不会重复下载。',
                style: TextStyle(fontSize: 11),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('知道了'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('重试安装'),
          ),
        ],
      ),
    );
    if (retry == true && _lastPackPath.isNotEmpty && mounted) {
      await _installModpackAt(_lastPackPath);
    }
  }

  Future<void> _loadVersions() async {
    setState(() {
      _loadingList = true;
      _tail = '';
    });
    try {
      final list = await fetchVersionManifest(_source);
      if (!mounted) return;
      setState(() {
        _versions = list.where((v) => v.isRelease).take(120).toList();
        _loadingList = false;
      });
      widget.onLog('版本清单：${list.length} 个（正式版 ${_versions.length}）');
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingList = false);
      widget.onWarn('获取版本清单失败：$e');
    }
  }

  Future<void> _guard(Future<void> Function() job, String what) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _cancel = false;
      _stage = what;
      _ratio = 0;
      _message = '';
    });
    try {
      await job();
    } catch (e) {
      widget.onWarn('$what失败：$e');
      _append('✗ $what失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installVanilla(RemoteVersion v) async {
    await _guard(() async {
      _append('开始安装 ${v.id}');
      await installVanilla(
        widget.store.minecraftDir,
        v,
        _source,
        onProgress: _progress,
        cancel: () => _cancel,
      );
      _append('✓ ${v.id} 安装完成');
      widget.onInstalled();
    }, '安装原版 ${v.id}');
  }

  Future<void> _installLoader({
    required bool quilt,
    required bool forge,
    required bool neo,
  }) async {
    final mc = _mcVersionCtl.text.trim();
    if (mc.isEmpty) {
      widget.onWarn('先填 MC 版本号');
      return;
    }
    final loaderVer = _loaderVersionCtl.text.trim();
    await _guard(
      () async {
        if (forge || neo) {
          final java = _pickJava();
          if (java == null) {
            throw Exception('安装 Forge/NeoForge 需要 Java 8+，先在上面选择或下载 Java');
          }
          final id = await installForgeLike(
            widget.store.minecraftDir,
            mcVersion: mc,
            loaderVersion: loaderVer,
            javaPath: java.path,
            neoForge: neo,
            source: _source,
            onProgress: _progress,
            cancel: () => _cancel,
          );
          _append('✓ 已安装 $id');
        } else {
          final id = await installFabricLike(
            widget.store.minecraftDir,
            mcVersion: mc,
            quilt: quilt,
            loaderVersion: loaderVer,
            source: _source,
            onProgress: _progress,
            cancel: () => _cancel,
          );
          _append('✓ 已安装 $id');
        }
        widget.onInstalled();
      },
      forge || neo
          ? '安装 ${neo ? 'NeoForge' : 'Forge'}'
          : '安装 ${quilt ? 'Quilt' : 'Fabric'}',
    );
  }

  JavaInfo? _pickJava() {
    if (widget.javas.isEmpty) return null;
    return widget.javas.firstWhere(
      (j) => j.major >= 17,
      orElse: () => widget.javas.first,
    );
  }

  Future<void> _repair() async {
    final inst = widget.instance;
    if (inst == null) return;
    await _guard(() async {
      final (fixed, errors) = await repairInstance(
        widget.store.minecraftDir,
        inst.id,
        _source,
        onProgress: _progress,
        cancel: () => _cancel,
      );
      _append(
        '✓ 补全 $fixed 个依赖${errors.isEmpty ? '' : '，${errors.length} 个失败'}',
      );
      for (final e in errors.take(5)) {
        _append('  · $e');
      }
      if (errors.length > 5) _append('  · …另有 ${errors.length - 5} 条');
      widget.onInstalled();
    }, '补全依赖');
  }

  Future<void> _downloadJava() async {
    final major = widget.instance?.javaMajor ?? 21;
    await _guard(() async {
      final r = await downloadJava(
        major,
        '${widget.dataDir}${Platform.pathSeparator}java',
        onProgress: _progress,
        cancel: () => _cancel,
      );
      _append('✓ Java ${r.version} 已解压：${r.javaExe}');
      widget.onJavaInstalled();
    }, '下载 Java $major');
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        // 常驻整合包安装区：本地自选文件或从「整合包汉化」带入的产物，
        // 两者共用下方「安装目录」。
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.inventory_2_outlined, size: 16,
                      color: c.grassDeep),
                  const SizedBox(width: 6),
                  Text(
                    '整合包安装',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.text),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '选择本地整合包（.mrpack / CurseForge .zip）安装到下方目录，'
                '装完自动进入版本管理。默认在 MC 模组工坊安装路径下，可点「更改」自选。',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.install_desktop_outlined, size: 15,
                      color: c.text2),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '安装目录：$_effectiveModpackInstallDir',
                      style: TextStyle(fontSize: 11, color: c.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _modpackBusy ? null : _pickModpackInstallDir,
                    icon: const Icon(Icons.folder_open_outlined, size: 14),
                    label: const Text('更改',
                        style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
              // 从「汉化工具 → 整合包汉化 → 去游戏中心安装」带入的产物。
              if (widget.pendingModpackPath != null) ...[
                const SizedBox(height: 6),
                Text(
                  '待安装产物：${widget.pendingModpackPath}',
                  style: McColors.mono.copyWith(fontSize: 11, color: c.text2),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (_modpackMsg.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(_modpackMsg,
                    style: TextStyle(fontSize: 11, color: c.grassDeep)),
              ],
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _modpackBusy ? null : _pickLocalModpack,
                    icon: const Icon(Icons.upload_file_outlined, size: 16),
                    label: const Text('选择整合包文件…'),
                  ),
                  if (widget.pendingModpackPath != null) ...[
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _modpackBusy ? null : _installPendingModpack,
                      icon: const Icon(Icons.install_desktop, size: 15),
                      label: Text(_modpackBusy ? '安装中…' : '安装汉化产物'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        if (_busy || _tail.isNotEmpty)
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    McPill(
                      _busy ? '进行中：$_stage' : '已完成',
                      tone: _busy ? McTone.run : McTone.ok,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _message,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.text2),
                      ),
                    ),
                    if (_busy)
                      smallBtn(
                        context,
                        label: '取消',
                        danger: true,
                        onTap: () => setState(() => _cancel = true),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                McSegBar(progress: _ratio, segments: 20),
                if (_tail.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _tail,
                    style: McColors.mono.copyWith(
                      fontSize: 11,
                      color: c.muted,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (_busy || _tail.isNotEmpty) const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const McSectionLabel('安装游戏版本'),
                  const Spacer(),
                  smallBtn(
                    context,
                    label: _loadingList ? '加载中…' : '获取版本清单',
                    icon: Icons.cloud_download_outlined,
                    onTap: _loadingList ? null : _loadVersions,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_versions.isEmpty)
                McEmpty(
                  '点「获取版本清单」从 '
                  '${widget.store.downloadMirror == 'bmclapi' ? 'BMCLAPI 镜像' : 'Mojang 官方'} '
                  '拉取正式版列表，然后一键下载原版。',
                  icon: Icons.cloud_download_outlined,
                )
              else
                SizedBox(
                  height: 168,
                  child: ListView.separated(
                    itemCount: _versions.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: c.line2),
                    itemBuilder: (ctx, i) {
                      final v = _versions[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                v.id,
                                style: TextStyle(fontSize: 12, color: c.text),
                              ),
                            ),
                            Text(
                              v.releaseTime == null
                                  ? ''
                                  : '${v.releaseTime!.year}-'
                                        '${v.releaseTime!.month.toString().padLeft(2, '0')}-'
                                        '${v.releaseTime!.day.toString().padLeft(2, '0')}',
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                            ),
                            const SizedBox(width: 10),
                            smallBtn(
                              context,
                              label: '安装',
                              onTap: _busy ? null : () => _installVanilla(v),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('安装加载器'),
              const SizedBox(height: 8),
              Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: TextFormField(
                      controller: _mcVersionCtl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'MC 版本',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 150,
                    child: TextFormField(
                      controller: _loaderVersionCtl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '加载器版本（留空=最新）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  smallBtn(
                    context,
                    label: 'Fabric',
                    icon: Icons.layers_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: false,
                            forge: false,
                            neo: false,
                          ),
                  ),
                  smallBtn(
                    context,
                    label: 'Quilt',
                    icon: Icons.layers_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: true,
                            forge: false,
                            neo: false,
                          ),
                  ),
                  smallBtn(
                    context,
                    label: 'NeoForge',
                    icon: Icons.local_fire_department_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: false,
                            forge: false,
                            neo: true,
                          ),
                  ),
                  smallBtn(
                    context,
                    label: 'Forge',
                    icon: Icons.local_fire_department_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: false,
                            forge: true,
                            neo: false,
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Fabric/Quilt 需要先装同版本原版；Forge/NeoForge 会调用官方安装器，'
                '耗时 1–3 分钟且需要 Java。安装完回到实例列表刷新即可看到。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.7),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('修复与运行时'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  smallBtn(
                    context,
                    label: '补全当前实例依赖',
                    icon: Icons.build_outlined,
                    onTap: _busy ? null : _repair,
                  ),
                  smallBtn(
                    context,
                    label: '下载 Java ${widget.instance?.javaMajor ?? 21}',
                    icon: Icons.download,
                    onTap: _busy ? null : _downloadJava,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '「补全依赖」只下载缺失的库文件，不动已存在的东西；'
                'Java 会解压到 .minecraft 同级的 launcher_java 目录，探测能自动发现。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.7),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 崩溃诊断面板
// ---------------------------------------------------------------------------

class CrashPanel extends StatelessWidget {
  final McColors c;
  final CrashDiagnosis? diag;
  final VoidCallback onOpenReport;
  final VoidCallback onRerun;
  final VoidCallback onCopyDiagnostic;

  /// 用系统浏览器打开前置组件下载页。
  final void Function(String url) onOpenUrl;

  /// 带关键词跳到资源下载页（缺失的前置 mod 用）。
  final void Function(String query)? onSearchMod;

  const CrashPanel({
    super.key,
    required this.c,
    required this.diag,
    required this.onOpenReport,
    required this.onRerun,
    required this.onCopyDiagnostic,
    required this.onOpenUrl,
    this.onSearchMod,
  });

  @override
  Widget build(BuildContext context) {
    final d = diag;
    if (d == null) {
      return McEmpty(
        '还没有崩溃记录\n启动一次游戏后，这里会自动分析崩溃报告并给出可能原因',
        icon: Icons.healing_outlined,
      );
    }
    if (!d.crashed) {
      return McEmpty(
        d.headline,
        icon: Icons.check_circle_outline,
        child: smallBtn(
          context,
          label: '再启动一次',
          icon: Icons.play_arrow,
          primary: true,
          onTap: onRerun,
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        McNote(d.headline, icon: Icons.warning_amber_outlined),
        const SizedBox(height: 10),
        if (d.prereq != null) _prereqCard(context, d.prereq!, c),
        if (d.prereq != null) const SizedBox(height: 10),
        if (d.missingModIds.isNotEmpty) ...[
          _missingModsCard(context, d.missingModIds, c),
          const SizedBox(height: 10),
        ],
        for (final cause in d.causes) ...[
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cause.title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  cause.detail,
                  style: McColors.mono.copyWith(
                    fontSize: 11,
                    color: c.muted,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  cause.suggestion,
                  style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.7),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (d.keyLines.isNotEmpty)
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const McSectionLabel('关键日志行'),
                const SizedBox(height: 8),
                for (final l in d.keyLines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text(
                      l,
                      style: McColors.mono.copyWith(
                        fontSize: 11,
                        color: c.text2,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            smallBtn(
              context,
              label: '复制诊断信息',
              icon: Icons.copy_all_outlined,
              onTap: onCopyDiagnostic,
            ),
            smallBtn(
              context,
              label: '打开崩溃报告',
              icon: Icons.description_outlined,
              onTap: onOpenReport,
            ),
            smallBtn(
              context,
              label: '再启动一次',
              icon: Icons.refresh,
              primary: true,
              onTap: onRerun,
            ),
          ],
        ),
        if (d.excerpt.isNotEmpty) ...[
          const SizedBox(height: 10),
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const McSectionLabel('崩溃报告摘录'),
                const SizedBox(height: 8),
                SelectionArea(
                  child: Text(
                    d.excerpt,
                    style: McColors.mono.copyWith(
                      fontSize: 10.5,
                      color: c.muted,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// 缺失运行环境时的醒目引导卡片：说清缺哪个文件、属于哪个组件、为什么缺，
  /// 每个文件都能点，点了直接进官方下载页。
  Widget _prereqCard(BuildContext context, PrereqHint hint, McColors c) {
    final comp = hint.component;
    final files = hint.missingFiles;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: c.gold.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.gold.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_off_outlined, size: 17, color: c.gold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '缺失的运行环境：${comp.name}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            comp.reason,
            style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.6),
          ),
          const SizedBox(height: 4),
          Text(
            '识别依据：${hint.evidence}',
            style: McColors.mono.copyWith(fontSize: 10.5, color: c.muted),
          ),
          if (files.isNotEmpty) ...[
            const SizedBox(height: 10),
            const McSectionLabel('需要下载的文件（点击前往官方下载页）'),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final file in files)
                  smallBtn(
                    context,
                    label: file,
                    icon: Icons.download_outlined,
                    onTap: () => onOpenUrl(comp.url),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              smallBtn(
                context,
                label: '前往官方下载页',
                icon: Icons.open_in_new,
                primary: true,
                onTap: () => onOpenUrl(comp.url),
              ),
              smallBtn(
                context,
                label: '装好后重试',
                icon: Icons.refresh,
                onTap: onRerun,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 缺失前置模组卡片：日志里点名要求的 modId 列成按钮，带关键词跳资源下载页。
  Widget _missingModsCard(BuildContext context, List<String> ids, McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: c.gold.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.gold.withValues(alpha: 0.30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_off_outlined, size: 17, color: c.gold),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '缺失的前置模组（点击去资源下载页搜索安装）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final id in ids)
                smallBtn(
                  context,
                  label: '去下载：$id',
                  icon: Icons.download_outlined,
                  onTap: () => onSearchMod?.call(id),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
