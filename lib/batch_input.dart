// ignore_for_file: invalid_use_of_protected_member
part of 'batch_tab.dart';

extension _BatchInput on BatchTabState {
  /// 处理一次拖放：文件夹展开成 jar 清单，单个文件直接加入。
  /// 支持一次拖入「多个文件夹 + 多个 jar」的混合情况。
  Future<void> _handleDrop(List<String> paths) async {
    final files = <String>[];
    final dirs = <String>[];
    for (final path in paths) {
      if (path.isEmpty) continue;
      if (FileSystemEntity.isDirectorySync(path)) {
        dirs.add(path);
      } else {
        files.add(path);
      }
    }
    if (!mounted) return;
    if (files.isNotEmpty) _addPaths(files);
    for (final dir in dirs) {
      if (!mounted) return;
      await _addFolder(dir);
    }
  }

  /// 把一个 mods 文件夹里的 jar 全部加入批量列表。
  Future<void> _addFolder(String dirPath) async {
    final r = await collectJarsFromDir(dirPath);
    if (!mounted) return;
    final parts = dirPath
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    final label = parts.isEmpty ? dirPath : parts.last;
    if (r.jars.isEmpty) {
      widget.onWarn(
        '文件夹「$label」里没有可汉化的 .jar'
        '${r.skippedDisabled > 0 ? '（有 ${r.skippedDisabled} 个 .jar.disabled 已禁用文件）' : ''}',
      );
      return;
    }
    _addPaths(r.jars, source: label);
    if (r.skippedLocalized > 0) {
      widget.onLog('已跳过 ${r.skippedLocalized} 个旧版汉化产物 *_zh_cn.jar（避免二次汉化）');
    }
    if (r.skippedDisabled > 0) {
      widget.onLog('已跳过 ${r.skippedDisabled} 个 .jar.disabled（PCL 已禁用的 mod）');
    }
    if (r.truncated) {
      widget.onWarn('「$label」条目过多，只扫描了前 ${r.scanned} 个条目');
    }
  }

  Future<void> _pickFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 mods 文件夹（自动添加其中的 .jar）',
    );
    if (dir == null || !mounted) return;
    await _addFolder(dir);
  }

  /// 把一批路径加入列表（过滤 .jar、去重；与「添加文件夹」一致地跳过
  /// 旧版汉化产物 *_zh_cn.jar、PCL 禁用文件 *.jar.disabled（含序号备份
  /// *.jar.disabled.N），以及**无语言文件的
  /// 库/优化/工具类 mod**——后者加进批量必然「未找到语言文件」失败，从源头跳过）。
  void _addPaths(List<String> paths, {String? source}) {
    var added = 0;
    var skippedNoLang = 0;
    var skippedBad = 0;
    for (final p in paths) {
      final name = p.split(Platform.pathSeparator).last;
      final lower = name.toLowerCase();
      if (lower.isEmpty) continue;
      if (lower.endsWith('_zh_cn.jar')) {
        widget.onWarn('已忽略旧版汉化产物（避免二次汉化）：$name');
        continue;
      }
      // 禁用判断要放在 .jar 判断之前：.jar.disabled.N 并不以 .jar 结尾，
      // 否则会被当成「非 jar 文件」报出误导性提示。
      if (isDisabledModFileName(name)) {
        widget.onWarn('已忽略禁用 / 备份文件（PCL 已禁用）：$name');
        continue;
      }
      if (!lower.endsWith('.jar')) {
        widget.onWarn('已忽略非 jar 文件：$name');
        continue;
      }
      if (_items.any((e) => e.path == p)) continue;
      // 探测是否含可汉化语言文件：库/优化/工具类 mod 没有语言文件，
      // 加入后必定「未找到语言文件」失败，这里从源头排除。
      List<String> langs;
      try {
        langs = findLangFiles(p);
      } catch (_) {
        skippedBad++;
        continue;
      }
      if (langs.isEmpty) {
        skippedNoLang++;
        continue;
      }
      final item = _JarItem(p);
      try {
        item.sizeBytes = File(p).lengthSync();
      } catch (_) {}
      _items.add(item);
      added++;
    }
    setState(() {});
    widget.onCountChanged?.call(_items.length);
    if (added > 0) {
      widget.onLog(
        source == null
            ? '已添加 $added 个 jar 到批量列表'
            : '从「$source」添加了 $added 个 jar',
      );
    }
    if (skippedNoLang > 0) {
      widget.onLog(
        '已跳过 $skippedNoLang 个无语言文件的 jar'
        '（库/优化/工具类 mod，无需汉化）',
      );
    }
    if (skippedBad > 0) {
      widget.onWarn('已忽略 $skippedBad 个无法读取的 jar（可能损坏）');
    }
  }

  Future<void> _pickJars() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择多个 Minecraft mod (.jar)',
      type: FileType.custom,
      allowedExtensions: ['jar'],
      allowMultiple: true,
    );
    if (result == null) return;
    _addPaths([for (final f in result.files) f.path ?? '']);
  }

  /// 页面内快捷切换输出模式，与设置页共用同一份配置。
  void _setOutputMode(String? value) {
    if (value == null || value == widget.cfg.outputMode) return;
    setState(() => widget.cfg.outputMode = value);
    widget.cfg.saveConfig();
    widget.onLog(
      value == 'resourcePack'
          ? '批量输出模式：标准资源包（原 JAR 不动）'
          : '批量输出模式：就地替换（原版另存 .disabled）',
    );
  }

  void _togglePause() {
    _pauseGate.toggle();
    if (!mounted) return;
    setState(() {
      _phase = _pauseGate.isPaused ? '已暂停（已完成批次已自动保存）' : '继续执行…';
    });
    widget.onLog(_pauseGate.isPaused ? '批量翻译已暂停' : '批量翻译已恢复');
  }

  void _clear() {
    setState(() {
      _items.clear();
      _done = 0;
      _lastSummary = null;
    });
    widget.onCountChanged?.call(0);
  }

  /// 复制失败清单到剪贴板，就地卡与 SnackBar 共用同一份明细。
  void _copyFailedList() {
    final failed = _items.where((e) => e.status == '失败').toList();
    final lines = failed
        .map((e) {
          final name = e.path.split(RegExp(r'[\\/]')).last;
          return '$name：${e.detail.isEmpty ? '未知错误' : e.detail}';
        })
        .join('\n');
    final detailed = _failureQueue.toText();
    final text = detailed.isEmpty
        ? '批量汉化失败清单：\n$lines'
        : '批量汉化失败清单：\n$lines\n\n词条级失败：\n$detailed';
    Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('失败清单已复制，可粘贴到日志或反馈中'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  String _fmtSize(int bytes) {
    if (bytes <= 0) return '—';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
