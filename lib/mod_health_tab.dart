/// Mod 健康诊断页：启动前静态体检——缺前置 / 版本不符 / 加载器不符 / 重复安装。
library;

import 'dart:io';
import 'dart:isolate';

import 'package:material_ui/material_ui.dart';

import 'core/mod_health.dart';
import 'launcher/instance.dart';
import 'launcher/mod_manager.dart';
import 'launcher_panels.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 每条体检记录顶部的两行标注文本：[实例名, mod 文件名（可能为空）]。
/// 抽成顶层纯函数便于测试与复用；UI 直接渲染这两行。
List<String> modIssueContextLabels(String instanceLabel, String modFileName) => [
      '实例：$instanceLabel',
      if (modFileName.isNotEmpty) 'mod 文件：$modFileName',
    ];

class ModHealthTab extends StatefulWidget {
  const ModHealthTab({
    super.key,
    required this.minecraftDir,
    required this.instance,
    required this.onLog,
    required this.onWarn,
    this.onSearchMod,
    this.autoScan = true,
    this.isolation = kIsolationAuto,
  });

  final String minecraftDir;
  final InstanceInfo? instance;

  /// 版本隔离档位（PCL 五档）。默认档与启动器一致，否则「体检读的 mods
  /// 目录」会跟「启动时真正加载的 mods 目录」不是同一个。
  final int isolation;

  /// 挂载时是否自动体检。默认 true；纯渲染冒烟测试可传 false，
  /// 避免真实 isolate + 转圈动画导致 pumpAndSettle 不收敛。
  final bool autoScan;

  /// 带关键词跳到 Mod 下载（由 main 协调）。
  final void Function(String query)? onSearchMod;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  @override
  State<ModHealthTab> createState() => ModHealthTabState();
}

/// 一次扫描的完整结果：体检报告 + 依赖关系图。
class ModScanResult {
  const ModScanResult(this.report, this.graph);
  final ModHealthReport report;
  final ModDependencyGraph graph;
}

/// 在独立 isolate 里完成 Mod 体检的重活（列目录 + 逐 jar 读前置 + 分析）。
///
/// 闭包在顶层函数中创建、只捕获 [modsDir]/[mcVersion]/[loader]（均为 String，
/// 可发送），不会连带捕获 State 持有的 WidgetsFlutterBinding。
Future<ModScanResult> _scanHealthInIsolate(
  String modsDir,
  String mcVersion,
  String loader,
) =>
    Isolate.run(() {
      final mods =
          modsDir.isEmpty ? <ModEntry>[] : listMods(modsDir, readMeta: true);
      final reqs = <String, ModRequirements>{};
      for (final m in mods) {
        if (!m.enabled) continue;
        reqs[m.path] = readModRequirements(m.path);
      }
      final healthMods = mods
          .map((m) => HealthMod(
                fileName: m.fileName,
                path: m.path,
                enabled: m.enabled,
                modId: m.modId,
                modName: m.modName,
                loaderKind: m.loaderKind,
              ))
          .toList();
      return ModScanResult(
        analyzeMods(
          healthMods,
          mcVersion: mcVersion,
          loader: loader,
          requirements: reqs,
        ),
        buildDependencyGraph(healthMods, requirements: reqs),
      );
    });

/// 公开给实例工作台「诊断 → Mod 体检」复用的 isolate 扫描入口。
Future<ModScanResult> scanModHealthInIsolate(
  String modsDir,
  String mcVersion,
  String loader,
) =>
    _scanHealthInIsolate(modsDir, mcVersion, loader);

class ModHealthTabState extends State<ModHealthTab> {
  ModHealthReport? _report;
  ModDependencyGraph? _graph;
  /// 0 = 问题列表，1 = 依赖关系图。
  int _view = 0;
  bool _scanning = false;
  String _scanStage = '';
  String _dir = '';
  String _mcVersion = '';
  String _loader = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.autoScan && _report == null && _dir.isEmpty) {
      _syncFromWidget();
      scan();
    }
  }

  @override
  void didUpdateWidget(covariant ModHealthTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.minecraftDir != widget.minecraftDir ||
        oldWidget.instance?.id != widget.instance?.id) {
      _syncFromWidget();
      scan();
    }
  }

  void _syncFromWidget() {
    _dir = widget.minecraftDir;
    _mcVersion = widget.instance?.mcVersion ?? '';
    _loader = widget.instance?.loader ?? '';
  }

  /// 供外部（如 main 启动前体检）调用，也供 UI 按钮调用。
  Future<ModHealthReport> scan() async {
    if (!mounted) {
      return analyzeMods(const [], mcVersion: _mcVersion, loader: _loader);
    }
    // 保持对外签名：未挂载时返回空报告（main 启动前体检走此分支）。
    setState(() {
      _syncFromWidget();
      _scanning = true;
      _scanStage = '后台扫描中（读取 jar 元数据）…';
    });

    final modsDir = _dir.isEmpty
        ? ''
        : (widget.instance == null
            ? '$_dir${Platform.pathSeparator}mods'
            : modsDirFor(_dir, widget.instance!, isolation: widget.isolation));
    // 重活搬进独立 isolate：转圈与按钮禁用态能先画出，UI 不再假死。
    // main 启动前体检走 !mounted 分支（上方），保持同步返回空报告的语义。
    final result = await _scanHealthInIsolate(
      modsDir,
      _mcVersion,
      _loader,
    );
    if (mounted) {
      setState(() {
        _report = result.report;
        _graph = result.graph;
        _scanning = false;
        _scanStage = '';
      });
      widget.onLog('Mod 体检完成：${result.report.enabledMods} 个 mod，'
          '${result.report.errors} 项错误 / ${result.report.warnings} 项警告');
    }
    return result.report;
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final report = _report;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McPageHead(
          title: 'Mod 健康诊断',
          desc: '启动前静态体检：缺前置 / 版本不符 / 加载器不符 / 重复安装 —— 只读分析，不改 mod 文件',
          actions: [
            if (_graph != null)
              smallBtn(
                context,
                label: _view == 0 ? '关系图' : '问题列表',
                icon: _view == 0 ? Icons.account_tree_outlined : Icons.list_alt,
                onTap: () => setState(() => _view = _view == 0 ? 1 : 0),
              ),
            smallBtn(
              context,
              label: '重新体检',
              icon: Icons.health_and_safety_outlined,
              primary: true,
              onTap: _scanning ? null : () => scan(),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              McKpiStrip(items: [
                ('已扫描 mod', '${report?.totalMods ?? 0}', '个'),
                ('启用', '${report?.enabledMods ?? 0}', '个'),
                ('严重问题', '${report?.errors ?? 0}', '项'),
                ('警告', '${report?.warnings ?? 0}', '项'),
              ]),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '实例：$_instanceLabel · '
                  'MC ${_mcVersion.isEmpty ? '未知' : _mcVersion} · '
                  '加载器 ${_loader.isEmpty ? '未知' : _loader}',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _view == 1 && _graph != null
              ? _dependencyGraphView(c, _graph!)
              : _scanning
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 12),
                          Text(_scanStage,
                              style: TextStyle(fontSize: 12, color: c.muted)),
                        ],
                      ),
                    )
                  : report == null
                      ? const McEmpty('尚未体检', icon: Icons.health_and_safety_outlined)
                      : report.healthy
                          ? Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.verified_outlined, size: 52, color: c.grass),
                                  const SizedBox(height: 14),
                                  Text('未发现明显问题',
                                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: c.text)),
                                  const SizedBox(height: 7),
                                  Text('扫描 ${report.enabledMods} 个 mod，版本与前置检查均通过',
                                      style: TextStyle(fontSize: 12, color: c.muted)),
                                ],
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.fromLTRB(24, 4, 24, 18),
                              itemCount: report.issues.length,
                              itemBuilder: (ctx, i) => _issueTile(c, report.issues[i]),
                            ),
        ),
      ],
    );
  }

  /// 依赖关系图视图：每个 mod 一张卡，列出它依赖的前置、依赖它的 mod、缺失前置。
  Widget _dependencyGraphView(McColors c, ModDependencyGraph graph) {
    if (graph.nodes.isEmpty) {
      return const McEmpty('没有可分析的 mod', icon: Icons.account_tree_outlined);
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 18),
      itemCount: graph.nodes.length + (graph.uninstalledDependencies.isEmpty ? 0 : 1),
      itemBuilder: (ctx, i) {
        if (i == graph.nodes.length) {
          final missing = graph.uninstalledDependencies.entries.toList()
            ..sort((a, b) => a.key.compareTo(b.key));
          return Container(
            margin: const EdgeInsets.only(bottom: 9),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: c.card,
              border: Border.all(color: c.line),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.download_for_offline_outlined, size: 17, color: c.red),
                    const SizedBox(width: 9),
                    Text('未安装的前置（${missing.length}）',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: c.text)),
                  ],
                ),
                const SizedBox(height: 8),
                ...missing.map((e) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${e.key}  ←  ${e.value.join('、')}',
                              style: TextStyle(fontSize: 11.5, color: c.text2),
                            ),
                          ),
                          if (widget.onSearchMod != null)
                            smallBtn(
                              context,
                              label: '下载',
                              icon: Icons.search,
                              onTap: () => widget.onSearchMod!(e.key),
                            ),
                        ],
                      ),
                    )),
              ],
            ),
          );
        }
        final node = graph.nodes[i];
        return Container(
          margin: const EdgeInsets.only(bottom: 9),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: c.card,
            border: Border.all(color: c.line),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    node.enabled ? Icons.extension : Icons.extension_off,
                    size: 17,
                    color: node.enabled ? c.grass : c.muted,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      node.displayName,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: node.enabled ? c.text : c.muted,
                      ),
                    ),
                  ),
                  if (node.missingDependencies.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: c.red.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text('缺 ${node.missingDependencies.length}',
                          style: TextStyle(fontSize: 10, color: c.red)),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text('文件：${node.fileName}',
                  style: McColors.mono.copyWith(fontSize: 10.5, color: c.muted)),
              if (node.dependencies.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text('依赖：${node.dependencies.keys.join('、')}',
                    style: TextStyle(fontSize: 11, color: c.text2)),
              ],
              if (node.dependedBy.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text('被依赖：${node.dependedBy.join('、')}',
                    style: TextStyle(fontSize: 11, color: c.text2)),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _issueTile(McColors c, ModIssue issue) {
    final (tone, icon) = switch (issue.level) {
      ModIssueLevel.error => (McTone.err, Icons.error_outline),
      ModIssueLevel.warning => (McTone.warn, Icons.warning_amber_outlined),
      ModIssueLevel.info => (McTone.neutral, Icons.info_outline),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 9),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 17, color: _toneColor(c, tone)),
              const SizedBox(width: 9),
              Expanded(
                child: Text(issue.title,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
              ),
              McPill(_levelLabel(issue.level), tone: tone),
            ],
          ),
          const SizedBox(height: 7),
          // 每条都标明属于哪个实例、哪个 mod 文件，避免多实例/多 mod 时分不清。
          // 用可换行文本而非固定高度胶囊：重复安装的 mod 文件名可能很长。
          for (final label in modIssueContextLabels(_instanceLabel, issue.modFileName)) ...[
            Text(label, style: TextStyle(fontSize: 11, color: c.muted)),
            const SizedBox(height: 2),
          ],
          const SizedBox(height: 8),
          Text(issue.detail, style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.5)),
          const SizedBox(height: 6),
          Text('建议：${issue.suggestion}', style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5)),
          if (issue.searchQuery.isNotEmpty && widget.onSearchMod != null) ...[
            const SizedBox(height: 9),
            smallBtn(
              context,
              label: '去下载：${issue.searchQuery}',
              icon: Icons.download_outlined,
              primary: true,
              onTap: () => widget.onSearchMod!(issue.searchQuery),
            ),
          ],
        ],
      ),
    );
  }

  /// 每条标注用的实例名：优先版本文件夹名（用户认识的整合包名，与版本管理口径一致），
  /// id 为空时回退 displayName；未选实例时给出明确兜底。
  String get _instanceLabel {
    final inst = widget.instance;
    if (inst == null) return '未选择实例';
    final id = inst.id.trim();
    return id.isNotEmpty ? id : inst.displayName;
  }

  Color _toneColor(McColors c, McTone tone) => switch (tone) {
        McTone.err => c.red,
        McTone.warn => c.gold,
        McTone.ok => c.grass,
        McTone.run => c.diamond,
        McTone.neutral => c.muted,
      };

  String _levelLabel(ModIssueLevel level) => switch (level) {
        ModIssueLevel.error => '严重',
        ModIssueLevel.warning => '警告',
        ModIssueLevel.info => '提示',
      };
}
