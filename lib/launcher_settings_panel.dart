/// split file
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        FilteringTextInputFormatter,
        LengthLimitingTextInputFormatter,
        TextInputFormatter;

import 'core/web_launcher.dart' show openWebUrl;
import 'launcher/skin_service.dart' show CharacterGender, CharacterGenderX;

import 'launcher/byte_token_bucket.dart' show DownloadLimiter;
import 'launcher/instance.dart';
import 'launcher/java_installer.dart';
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/launch_plan.dart'
    show kAccountMicrosoft, kAccountOffline, offlineUuid;
import 'launcher/memory_recommend.dart';
import 'launcher/msa_auth.dart';
import 'launcher/player_identity.dart' show formatPlayerUuid;
import 'launcher/msa_token_store.dart';
import 'launcher/version_components.dart';
import 'ui/launcher_common.dart';
import 'ui/msa_skin_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 离线用户名的输入限制：1–16 字符，且不含路径 / 控制类非法字符。
///
/// 与 UI 提示「离线模式用户名（1–16 字符）」对齐——此前只有提示没有校验，
/// 超长或带 `\ / : * ? " < > |` 的名字会写进 launcher.json，导致换名后
/// 存档身份错乱、皮肤同步路径越界。用 inputFormatters 从源头拦住。
List<TextInputFormatter> offlineUsernameFormatters() => [
  LengthLimitingTextInputFormatter(16),
  FilteringTextInputFormatter.deny(RegExp(r'[\\/:*?"<>|\r\n\t]')),
];

class ComponentManagerDialog extends StatefulWidget {
  const ComponentManagerDialog({
    super.key,
    required this.c,
    required this.jsonPath,
    required this.onChanged,
    this.onRepair,
  });

  final McColors c;
  final String jsonPath;
  final VoidCallback onChanged;
  final VoidCallback? onRepair;

  @override
  State<ComponentManagerDialog> createState() => _ComponentManagerDialogState();
}

class _ComponentManagerDialogState extends State<ComponentManagerDialog> {
  List<ComponentEntry> _entries = const [];
  String? _message;
  bool _isError = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    try {
      final list = listComponents(widget.jsonPath);
      if (mounted) setState(() => _entries = list);
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = '读取组件失败：$e';
          _isError = true;
        });
      }
    }
  }

  void _notify(String msg, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = msg;
      _isError = error;
    });
  }

  void _apply(ComponentEditResult Function() op) {
    final r = op();
    _notify(r.message, error: !r.ok);
    if (!r.ok) return;
    _reload();
    widget.onChanged();
  }

  Future<void> _add() async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加组件', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '输入 Maven 坐标 group:artifact:version，例如 org.example:modid:1.0。'
                '\n添加后 jar 不会自动下载，请用「补全文件」下载。',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'org.example:modid:1.0',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final coord = ctrl.text.trim();
    if (coord.isEmpty) return;
    _apply(() => addLibraryComponent(widget.jsonPath, {'name': coord}));
  }

  String? _latestBackup() {
    final dir = Directory(File(widget.jsonPath).parent.path);
    if (!dir.existsSync()) return null;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.startsWith('${widget.jsonPath}.components.bak.'))
        .toList();
    if (files.isEmpty) return null;
    files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return files.first.path;
  }

  Future<void> _restore() async {
    final backup = _latestBackup();
    if (backup == null) {
      _notify('没有可用备份', error: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('恢复备份', style: TextStyle(fontSize: 15)),
        content: Text(
          '将用 ${shortPath(backup)} 覆盖当前版本 json。当前内容会先自动备份。',
          style: const TextStyle(fontSize: 12, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final success = restoreVersionJsonBackup(widget.jsonPath, backup);
    _notify(success ? '已从备份恢复' : '恢复失败，请检查备份文件', error: !success);
    if (success) {
      _reload();
      widget.onChanged();
    }
  }

  Widget _row(ComponentEntry e, McColors c) {
    final denied = e.status == ComponentStatus.denied;
    final statusText = switch (e.status) {
      ComponentStatus.enabled => '启用',
      ComponentStatus.denied => '已屏蔽',
      ComponentStatus.otherPlatform => '其他平台',
    };
    final statusColor = denied
        ? c.muted
        : (e.status == ComponentStatus.enabled ? c.grass : c.muted);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Row(
        children: [
          Icon(
            denied ? Icons.block_outlined : Icons.extension_outlined,
            size: 16,
            color: denied ? c.muted : c.diamond,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.name,
                  style: TextStyle(
                    fontSize: 12,
                    color: denied ? c.muted : c.text,
                    decoration: denied ? TextDecoration.lineThrough : null,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  '${e.version.isEmpty ? '—' : e.version} · '
                  '${e.inherited ? '继承' : '本版本'} · $statusText'
                  '${e.relativePath == null ? '' : ' · ${shortPath(e.relativePath!, keep: 2)}'}',
                  style: TextStyle(fontSize: 10.5, color: statusColor),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          smallBtn(
            context,
            label: denied ? '恢复' : '移除',
            icon: denied ? Icons.restore_outlined : Icons.delete_outline,
            danger: !denied,
            onTap: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(
                    denied ? '恢复组件' : '移除组件',
                    style: const TextStyle(fontSize: 15),
                  ),
                  content: Text(
                    denied
                        ? '将删除 ${e.name} 的屏蔽规则，父版本中的库会重新生效。'
                        : '将从当前版本 json 中移除 ${e.name}。若该库来自父版本，'
                              '会写入屏蔽规则而不改动父版本（屏蔽对同坐标的所有版本生效，'
                              '包括平台规则互斥的版本）。操作前自动备份。',
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(denied ? '恢复' : '移除'),
                    ),
                  ],
                ),
              );
              if (ok != true || !mounted) return;
              _apply(
                () => removeLibraryComponent(
                  widget.jsonPath,
                  e.key,
                  name: e.name,
                  unblock: denied,
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.account_tree_outlined, size: 18, color: c.grass),
          const SizedBox(width: 8),
          const Text('版本组件管理', style: TextStyle(fontSize: 15)),
        ],
      ),
      content: SizedBox(
        width: 620,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '直接修改 ${shortPath(widget.jsonPath)}；移除继承库只写屏蔽规则，'
              '不改父版本。每次改动都会自动备份。',
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
            ),
            if (_message != null) ...[
              const SizedBox(height: 6),
              Text(
                _message!,
                style: TextStyle(
                  fontSize: 11.5,
                  color: _isError ? c.red : c.grass,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: c.line),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: _entries.isEmpty
                    ? const Center(
                        child: Text('没有组件', style: TextStyle(fontSize: 12)),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        itemCount: _entries.length,
                        itemBuilder: (_, i) => _row(_entries[i], c),
                      ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        smallBtn(context, label: '添加组件', icon: Icons.add, onTap: () => _add()),
        smallBtn(
          context,
          label: '补全文件',
          icon: Icons.download_outlined,
          onTap: widget.onRepair,
        ),
        smallBtn(
          context,
          label: '恢复备份',
          icon: Icons.history,
          onTap: () => _restore(),
        ),
        const SizedBox(width: 8),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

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

  /// 组件增删后下载 jar：复用主界面的「补全文件」流程。
  final VoidCallback? onRepairComponents;

  /// 版本隔离档位变化：宿主需重算模组页扫描目录，
  /// 否则游戏中心下载的 Mod 会落在旧档位的目录里。
  final VoidCallback? onIsolationChanged;

  /// 账号卡片「皮肤管理 ›」跳转全局皮肤管理页（tab 25）。
  final VoidCallback? onOpenSkinManager;

  /// 只渲染工作台实例设置里的某一个分类（0 Java 与内存、1 性能与窗口、
  /// 2 版本隔离与启动命令、3 实例覆盖、4 版本组件）。null = 旧版完整列表。
  final int? onlySection;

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
    this.onRepairComponents,
    this.onIsolationChanged,
    this.onOpenSkinManager,
    this.onlySection,
  });

  /// 按当前实例的模组数给一条内存建议，可一键套用。
  /// 玩家对「这个整合包该给多少内存」几乎没有判断力，默认值给多少就用多少；
  /// 分配不足的后果是进游戏就 OOM，排查成本很高。
  Widget _memoryRecommendRow(McColors c) {
    final inst = instance!;
    final rec = recommendMemoryMb(modCount: inst.modsEnabled);
    final same = rec == store.maxMemoryMb;
    final desc = inst.modsEnabled <= 0
        ? '原版/未统计到模组'
        : '${inst.modsEnabled} 个模组';
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 2),
      child: Row(
        children: [
          Icon(
            same ? Icons.check_circle_outline : Icons.tips_and_updates_outlined,
            size: 13,
            color: same ? c.grass : c.gold,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              same
                  ? '按$desc，$rec MB 合适'
                  : '按$desc 推荐 $rec MB（当前 ${store.maxMemoryMb} MB）',
              style: TextStyle(fontSize: 10.5, color: same ? c.muted : c.gold),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!same)
            TextButton(
              onPressed: () {
                store.maxMemoryMb = rec;
                saveSettingsSoon(store, 'maxMemoryMb');
                onChanged();
              },
              style: TextButton.styleFrom(
                minimumSize: Size.zero,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('应用', style: TextStyle(fontSize: 11)),
            ),
        ],
      ),
    );
  }

  /// 自动选择时的 Java 优先级列表：可勾选纳入、上下调整顺序。
  /// 对齐 PCL 2.13「Java 列表排序」，自动模式下按此顺序挑第一个兼容项。
  Widget _javaPriorityEditor(BuildContext context) {
    final priority = List<String>.from(store.javaPriority);
    void commit() {
      store.javaPriority = priority;
      store.save();
      onChanged();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text('自动选择优先级', style: TextStyle(fontSize: 12, color: c.text)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                priority.isEmpty ? '默认策略（精确优先 → 更高的最小可用）' : '靠前的优先',
                style: TextStyle(fontSize: 11, color: c.muted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ...javas.map((j) {
          final idx = priority.indexOf(j.path);
          final inList = idx >= 0;
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 1),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    color: inList ? c.grass : c.muted,
                    icon: Icon(
                      inList ? Icons.check_box : Icons.check_box_outline_blank,
                    ),
                    tooltip: inList ? '移出优先级' : '加入优先级',
                    onPressed: () {
                      if (inList) {
                        priority.remove(j.path);
                      } else {
                        priority.add(j.path);
                      }
                      commit();
                    },
                  ),
                ),
                Expanded(
                  child: Text(
                    'Java ${j.major} · ${j.version}${j.arch.isNotEmpty ? ' (${j.arch})' : ''}',
                    style: TextStyle(fontSize: 11, color: c.text2),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (inList) ...[
                  IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    icon: const Icon(Icons.arrow_upward),
                    tooltip: '上移',
                    onPressed: idx == 0
                        ? null
                        : () {
                            final t = priority.removeAt(idx);
                            priority.insert(idx - 1, t);
                            commit();
                          },
                  ),
                  IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    icon: const Icon(Icons.arrow_downward),
                    tooltip: '下移',
                    onPressed: idx == priority.length - 1
                        ? null
                        : () {
                            final t = priority.removeAt(idx);
                            priority.insert(idx + 1, t);
                            commit();
                          },
                  ),
                ],
              ],
            ),
          );
        }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final matches = javas.where((j) => j.path == store.javaPath).toList();
    final picked = matches.isEmpty ? null : matches.first;
    final auto = javas.isEmpty ? null : pickJava(javas, requiredJava);
    final effective = store.javaPath.isNotEmpty ? picked : auto;
    final ok = effective != null && effective.major >= requiredJava;
    final section = onlySection;
    if (section == 4) return _componentsSection(context);

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        if (section == null) ...[
          AccountSection(
            c: c,
            store: store,
            onChanged: onChanged,
            onOpenSkinManager: onOpenSkinManager,
          ),
          const SizedBox(height: 10),
        ],
        if (section == null || section == 0 || section == 1) ...[
          if (section == null || section == 0) ...[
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
                '来源',
                DropdownButtonFormField<JavaScope>(
                  initialValue: store.javaScopeFor(
                    instance?.id ?? '',
                    root: instance?.gameRoot ?? '',
                  ),
                  isExpanded: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    for (final s in JavaScope.values)
                      DropdownMenuItem(
                        value: s,
                        child: Text(
                          s.label,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    if (instance != null) {
                      store
                          .overrideFor(instance!.id, root: instance!.gameRoot)
                          .javaScope = v
                          .index;
                    } else {
                      store.javaScope = v.index;
                    }
                    store.save();
                    onChanged();
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '自动=按版本选最优；全局/版本独立=用下面选的路径；'
                  '版本文件夹=用 versions/<版本>/java/ 自带的 Java。',
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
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
              const SizedBox(height: 8),
              _javaPriorityEditor(context),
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
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 170,
                    child: DropdownButtonFormField<JavaVendor>(
                      initialValue: store.javaFlavor.vendor,
                      isDense: true,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final v in JavaVendor.values)
                          DropdownMenuItem(
                            value: v,
                            child: Text(
                              switch (v) {
                                JavaVendor.temurin => 'Temurin',
                                JavaVendor.microsoft => 'Microsoft',
                                JavaVendor.zulu => 'Zulu',
                                JavaVendor.mojang => 'Mojang',
                              },
                              style: const TextStyle(fontSize: 11),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        if (v == null) return;
                        store.javaFlavor = store.javaFlavor.copyWith(vendor: v);
                        store.save();
                        onChanged();
                      },
                    ),
                  ),
                  SizedBox(
                    width: 96,
                    child: DropdownButtonFormField<bool>(
                      initialValue: store.javaFlavor.jre,
                      isDense: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: false,
                          child: Text('JDK', style: TextStyle(fontSize: 11)),
                        ),
                        DropdownMenuItem(
                          value: true,
                          child: Text('JRE', style: TextStyle(fontSize: 11)),
                        ),
                      ],
                      onChanged: (v) {
                        if (v == null) return;
                        store.javaFlavor = store.javaFlavor.copyWith(jre: v);
                        store.save();
                        onChanged();
                      },
                    ),
                  ),
                ],
              ),
              if (!ok && !probingJava) ...[
                const SizedBox(height: 10),
                McNote(
                  '当前没有满足要求的 Java $requiredJava。点「下载 Java」自动安装 ${store.javaFlavor.vendor.label} '
                  '（约 180–300 MB），或手动指定已装的 java.exe。',
                ),
              ],
            ],
          ),
        ),
          ],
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
                          saveSettingsSoon(store, 'maxMemoryMb');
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
              if (instance != null) _memoryRecommendRow(c),
              kvLine(
                c,
                '初始内存',
                Row(
                  children: [
                    SizedBox(
                      width: 120,
                      child: TextFormField(
                        initialValue: '${store.minMemoryMb}',
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          isDense: true,
                          labelText: 'MB',
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) {
                          final n = int.tryParse(v);
                          if (n == null) return;
                          // 初始内存不超过最大内存，且不小于 128 MB。
                          store.minMemoryMb = n.clamp(128, store.maxMemoryMb);
                          saveSettingsSoon(store, 'minMemoryMb');
                          onChanged();
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '启动时预留（Xms），大整合包可调高',
                        style: TextStyle(fontSize: 11, color: c.text2),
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
                          saveSettingsSoon(store, 'width');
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
                          saveSettingsSoon(store, 'height');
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
                'JVM 参数头',
                TextFormField(
                  initialValue: store.jvmArgsHead,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '版本自带 JVM 参数之前，例：--add-opens ...',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    store.jvmArgsHead = v;
                    saveSettingsSoon(store, 'jvmArgsHead');
                  },
                ),
              ),
              kvLine(
                c,
                'JVM 参数尾',
                TextFormField(
                  initialValue: store.jvmArgsTail,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '版本自带 JVM 参数之后，例：-XX:+UseG1GC',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    store.jvmArgsTail = v;
                    saveSettingsSoon(store, 'jvmArgsTail');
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
                    saveSettingsSoon(store, 'gameArgs');
                  },
                ),
              ),
            ],
          ),
        ),
          ],
        if (section == null || section == 2) ...[
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('版本隔离与启动命令'),
              const SizedBox(height: 4),
              kvLine(
                c,
                '版本隔离',
                isolationField(store.versionIsolation, (v) {
                  if (v == null) return;
                  store.versionIsolation = v;
                  store.save();
                  onChanged();
                  onIsolationChanged?.call();
                }),
              ),
              kvLine(
                c,
                '资源索引更新',
                assetIndexField(store.assetIndexPolicy, (v) {
                  if (v == null) return;
                  store.assetIndexPolicy = v;
                  store.save();
                  onChanged();
                }),
              ),
              kvLine(
                c,
                '启动前命令',
                TextFormField(
                  initialValue: store.preLaunchCommand,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '例：net use Z: \\\\nas\\mods（留空不执行）',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    store.preLaunchCommand = v;
                    saveSettingsSoon(store, 'preLaunchCommand');
                  },
                ),
              ),
              _check(context, '等待命令执行完成后再启动', store.preLaunchWait, (v) {
                store.preLaunchWait = v;
                store.save();
                onChanged();
              }),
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
              const SizedBox(height: 8),
              kvLine(
                c,
                '下载限速',
                SizedBox(
                  width: 160,
                  child: TextFormField(
                    initialValue: store.downloadSpeedLimitKbps.toString(),
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '0 = 不限速',
                      suffixText: 'KB/s',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) {
                      final n = int.tryParse(v.trim()) ?? 0;
                      store.downloadSpeedLimitKbps = n < 0 ? 0 : n;
                      DownloadLimiter.instance.setLimitKbps(
                        store.downloadSpeedLimitKbps,
                      );
                      store.save();
                    },
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '限制下载管理器中任务的总速度，避免占满带宽；改完立即生效。'
                  'Java、皮肤等独立下载不受此限制。',
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
              ),
            ],
          ),
        ),
        ],
        if (instance != null && (section == null || section == 3)) ...[
          const SizedBox(height: 10),
          _instanceOverrideCard(context, instance!),
        ],
      ],
    );
  }

  /// 版本组件分类：单独管理 library 组件或重新补全文件。
  Widget _componentsSection(BuildContext context) {
    final inst = instance;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        McCardBox(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('版本组件'),
              const SizedBox(height: 6),
              Text(
                inst == null
                    ? '先在右上角选择当前实例，再管理它的 library 组件。'
                    : '管理 ${inst.id} 的 library 组件；缺失的组件可以重新补全文件。',
                style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.6),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (inst != null)
                    smallBtn(
                      context,
                      label: '管理 library 组件',
                      icon: Icons.account_tree_outlined,
                      primary: true,
                      onTap: () => showDialog<void>(
                        context: context,
                        builder: (_) => ComponentManagerDialog(
                          c: c,
                          jsonPath: inst.jsonPath,
                          onChanged: onChanged,
                          onRepair: onRepairComponents,
                        ),
                      ),
                    ),
                  if (onRepairComponents != null)
                    smallBtn(
                      context,
                      label: '补全缺失文件',
                      icon: Icons.build_circle_outlined,
                      onTap: onRepairComponents,
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// PCL 风格的「本版本设置」：留空 / 默认即继承全局，写值只影响当前实例。
  Widget _instanceOverrideCard(BuildContext context, InstanceInfo inst) {
    final id = inst.id;
    final o = store.peekOverride(id, root: inst.gameRoot);
    final auto = javas.isEmpty ? null : pickJava(javas, requiredJava);
    final manual = o?.javaPath ?? '';
    return McCardBox(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              McSectionLabel('本实例设置 · $id'),
              const Spacer(),
              smallBtn(
                context,
                label: '清除覆盖',
                icon: Icons.restore_outlined,
                onTap: o == null
                    ? null
                    : () {
                        store.overrides.remove(id);
                        store.save();
                        onChanged();
                      },
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '这里只覆盖当前版本的启动设置；留空或默认值表示继承上面的全局设置。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 6),
          kvLine(
            c,
            'Java',
            DropdownButtonFormField<String>(
              initialValue: javas.any((j) => j.path == manual) ? manual : '',
              isExpanded: true,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(
                    auto == null ? '继承全局（自动选择）' : '继承全局（${auto.label}）',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                for (final j in javas)
                  DropdownMenuItem(
                    value: j.path,
                    child: Text(
                      '${j.label} · Java ${j.major}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              onChanged: (v) {
                store.overrideFor(id, root: inst.gameRoot).javaPath = v ?? '';
                store.save();
                onJavaPicked(v ?? '');
              },
            ),
          ),
          kvLine(
            c,
            'Java 版本范围',
            TextFormField(
              initialValue: o?.javaVersionRange ?? '',
              decoration: const InputDecoration(
                isDense: true,
                hintText: '留空自动 · 如 21 / 17-21 / >=17',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) {
                store.overrideFor(id, root: inst.gameRoot).javaVersionRange = v
                    .trim();
                saveSettingsSoon(store, 'override.$id.javaVersionRange');
                onChanged();
              },
            ),
          ),
          kvLine(
            c,
            '最大内存',
            TextFormField(
              initialValue: o?.maxMemoryMb?.toString() ?? '',
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                isDense: true,
                hintText: '留空继承（${store.maxMemoryMb} MB）',
                suffixText: 'MB',
                border: const OutlineInputBorder(),
              ),
              onChanged: (v) {
                final n = int.tryParse(v.trim());
                store.overrideFor(id, root: inst.gameRoot).maxMemoryMb = n
                    ?.clamp(512, 65536);
                saveSettingsSoon(store, 'override.$id.maxMemoryMb');
                onChanged();
              },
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
                    initialValue: o?.width?.toString() ?? '',
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: '宽',
                      hintText: '${store.width}',
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) {
                      store.overrideFor(id, root: inst.gameRoot).width =
                          int.tryParse(v.trim());
                      saveSettingsSoon(store, 'override.$id.width');
                      onChanged();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 86,
                  child: TextFormField(
                    initialValue: o?.height?.toString() ?? '',
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: '高',
                      hintText: '${store.height}',
                      border: const OutlineInputBorder(),
                    ),
                    onChanged: (v) {
                      store.overrideFor(id, root: inst.gameRoot).height =
                          int.tryParse(v.trim());
                      saveSettingsSoon(store, 'override.$id.height');
                      onChanged();
                    },
                  ),
                ),
                const SizedBox(width: 10),
                const Flexible(
                  child: Text('留空 = 继承全局设置', style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
          ),
          kvLine(
            c,
            'JVM 头',
            TextFormField(
              initialValue: o?.jvmArgsHead ?? '',
              decoration: const InputDecoration(
                isDense: true,
                hintText: '留空继承全局',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) {
                store.overrideFor(id, root: inst.gameRoot).jvmArgsHead = v;
                saveSettingsSoon(store, 'override.$id.jvmArgsHead');
              },
            ),
          ),
          kvLine(
            c,
            'JVM 尾',
            TextFormField(
              initialValue: o?.jvmArgsTail ?? '',
              decoration: const InputDecoration(
                isDense: true,
                hintText: '留空继承全局',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) {
                store.overrideFor(id, root: inst.gameRoot).jvmArgsTail = v;
                saveSettingsSoon(store, 'override.$id.jvmArgsTail');
              },
            ),
          ),
          kvLine(
            c,
            '游戏参数',
            TextFormField(
              initialValue: o?.gameArgs ?? '',
              decoration: const InputDecoration(
                isDense: true,
                hintText: '留空继承全局',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) {
                store.overrideFor(id, root: inst.gameRoot).gameArgs = v;
                saveSettingsSoon(store, 'override.$id.gameArgs');
              },
            ),
          ),
          kvLine(
            c,
            '启动前命令',
            TextFormField(
              initialValue: o?.preLaunchCommand ?? '',
              decoration: const InputDecoration(
                isDense: true,
                hintText: '留空继承全局',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) {
                store.overrideFor(id, root: inst.gameRoot).preLaunchCommand = v;
                saveSettingsSoon(store, 'override.$id.preLaunchCommand');
              },
            ),
          ),
          _check(
            context,
            '启动前等待命令完成',
            o?.preLaunchWait ?? store.preLaunchWait,
            (v) {
              store.overrideFor(id, root: inst.gameRoot).preLaunchWait = v;
              store.save();
              onChanged();
            },
          ),
          kvLine(
            c,
            '本实例隔离',
            isolationField(o?.versionIsolation, (v) {
              store.overrideFor(id, root: inst.gameRoot).versionIsolation = v;
              store.save();
              onChanged();
              onIsolationChanged?.call();
            }, inherit: true),
          ),
          kvLine(
            c,
            '版本组件',
            smallBtn(
              context,
              label: '管理 library 组件',
              icon: Icons.account_tree_outlined,
              onTap: () => showDialog<void>(
                context: context,
                builder: (_) => ComponentManagerDialog(
                  c: c,
                  jsonPath: inst.jsonPath,
                  onChanged: onChanged,
                  onRepair: onRepairComponents,
                ),
              ),
            ),
          ),
        ],
      ),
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
