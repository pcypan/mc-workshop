part of 'launcher_settings_panel.dart';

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
  static void _openPath(String path) {
    try {
      Process.start('explorer', [path]);
    } catch (_) {}
  }
}
