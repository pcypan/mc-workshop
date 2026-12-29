part of 'launcher_settings_panel.dart';

extension _LaunchSettingsPanelHelpers on LaunchSettingsPanel {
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
}
