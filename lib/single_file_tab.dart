import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/async_env.dart';
import '../core/backend_factory.dart';
import '../core/cancellable_isolate.dart';
import '../core/jar_utils.dart';
import '../core/lang_parser.dart';
import '../core/localizer.dart';
import '../core/long_tail_jar.dart';
import '../core/offline.dart';
import '../core/openai_translate.dart';
import '../core/pause_gate.dart';
import '../core/resource_pack_export.dart';
import '../core/stats/stats.dart';
import '../core/task_registry.dart';
import '../core/diagnostics/translate_diagnostics.dart';
import '../core/workshop_localizer.dart'
    show workshopPackFormatForVersion, WorkshopTranslateBackend;
import '../main.dart';
import 'preview_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'untranslated_report_dialog.dart';

/// 顶层后台任务入口：closure 只捕获可发送的字符串/纯数据对象，
/// 避免从 State 方法里直接传 closure 导致整个 State / AppConfig 被捕获进 isolate。
Future<JarLongTailScan> _scanJarLongTailInBackground(String path) {
  return runCpuTask(() => scanJarLongTail(path));
}

Future<JarLongTailApplyResult> _applyJarLongTailInBackground(
  JarLongTailScan scan, {
  required bool writePatchouliIntoJar,
  required JarBackupMode backupMode,
}) {
  return runCpuTask(
    () => applyJarLongTail(
      scan,
      writePatchouliIntoJar: writePatchouliIntoJar,
      backupMode: backupMode,
    ),
  );
}

/// 单文件汉化 tab：选/拖 jar → 提取 → 翻译 → 写回重打包
class SingleFileTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final String log;
  /// 共享失败队列；不传时每页自建一份（兼容旧调用与测试）。
  final FailureQueue? failureQueue;
  final void Function()? onFailuresChanged;
  final void Function()? onOpenDiagnostics;
  const SingleFileTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.log = '',
    this.failureQueue,
    this.onFailuresChanged,
    this.onOpenDiagnostics,
  });

  @override
  State<SingleFileTab> createState() => _SingleFileTabState();
}

class _SingleFileTabState extends State<SingleFileTab> {
  String? _jarPath;
  /// 选 jar 的递增序号：连续选两次 jar 时丢弃前一次晚到的扫描结果。
  int _loadSeq = 0;
  String? _sourceEntry;
  // 最近一次汉化输出（就地替换后即原 jar 路径，文件名保持不变）
  String? _outputPath;
  int _totalKeys = 0;
  /// 本 jar 内可处理的长尾资产（Patchouli 手册 / 服务器插件文案）。
  /// 与 `assets/*/lang/` 独立：插件 jar 往往一条语言文件都没有。
  JarLongTailScan? _longTail;
  /// 「同时处理手册类」开关：默认开，已有内容时才有意义。
  bool _withLongTail = true;
  int _longTailPending = 0;
  bool _running = false;
  String _status = '';
  /// 仅机翻阶段有真实百分比；准备/预览/打包等阶段为 null（不确定态），
  /// 不伪造进度——「冲到 90% 再卡住」比没有进度条更糟。
  double? _progress;
  /// 协作式取消：翻译阶段的 progressCb 检查此标志，抛异常真停后续批次。
  /// （打包在 isolate 里同步跑，无法安全中断，故打包阶段不提供取消。）
  bool _cancelled = false;
  bool get _canCancel => _running && _progress != null;
  /// 协作式暂停：门闸挂在每个翻译批次之前，暂停后已完成结果保留，
  /// 恢复后接着跑；与取消正交（暂停中被取消，醒来照常抛异常终止）。
  final PauseGate _pauseGate = PauseGate();
  bool get _isPaused => _pauseGate.isPaused;
  // 最近一次任务的结果摘要（右栏面板展示用，不参与业务流程）
  int _glossaryHits = 0;
  int _translatedKeys = 0;
  int _untranslatedCount = 0;
  bool _signedRemoved = false;
  // ETA 估计（豆包 B4）：翻译阶段按最近进度推算剩余时间
  final List<int> _transTimes = [];
  late final FailureQueue _failureQueue = widget.failureQueue ??
      FailureQueue(
        '${widget.cfg.dataDir}${Platform.pathSeparator}failed_translations.json',
      );

  void _recordFailure(
    String key,
    String source,
    String reason,
    String kind, {
    String? jarPath,
  }) {
    _failureQueue.enqueue(
      FailureEntry(
        key: key,
        source: source,
        reason: reason,
        kind: failureKindFromName(kind),
        jarPath: jarPath ?? _jarPath,
      ),
    );
    widget.onFailuresChanged?.call();
  }

  @override
  void initState() {
    super.initState();
    if (widget.cfg.lastJarPath.isNotEmpty &&
        File(widget.cfg.lastJarPath).existsSync()) {
      unawaited(_loadJar(widget.cfg.lastJarPath));
    }
  }

  Future<void> _loadJar(String path) async {
    final seq = ++_loadSeq;
    try {
      // 长尾资产先扫：插件 jar / 纯手册 jar 没有 lang 文件，属于合法输入。
      final longTail = await _scanJarLongTailInBackground(path);
      if (!mounted || seq != _loadSeq) return;
      final langs = findLangFiles(path);
      if (langs.isEmpty) {
        if (longTail.isEmpty) {
          widget.onWarn('jar 中未找到语言文件（assets/*/lang/），也没有可翻的手册/插件文案');
          return;
        }
        setState(() {
          _jarPath = path;
          _sourceEntry = null;
          _outputPath = null;
          _totalKeys = 0;
          _longTail = longTail;
          _longTailPending = longTail.patchouliPending + longTail.pluginPending;
          _status = '无语言文件，检测到 ${longTail.label} · 可只做手册类汉化';
        });
        widget.cfg.lastJarPath = path;
        widget.cfg.saveConfig();
        return;
      }
      String? src;
      for (final f in langs) {
        if (getLangCode(f).toLowerCase() == 'en_us') {
          src = f;
          break;
        }
      }
      src ??= langs.first;
      final bytes = readEntry(path, src);
      final parsed = parseLangBytes(bytes, src.endsWith('.json'));
      final extra = longTail.isEmpty ? '' : ' · 另含 ${longTail.label}';
      setState(() {
        _jarPath = path;
        _sourceEntry = src;
        _outputPath = null;
        _totalKeys = parsed.flat.length;
        _longTail = longTail;
        _longTailPending = longTail.patchouliPending + longTail.pluginPending;
        _status = '已提取：$src（${parsed.flat.length} 条）$extra';
      });
      widget.cfg.lastJarPath = path;
      widget.cfg.saveConfig();
    } catch (e) {
      if (mounted && seq == _loadSeq) widget.onWarn('读取 jar 失败：$e');
    }
  }

  Future<void> _pickJar() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择 Minecraft mod (.jar)',
      type: FileType.custom,
      allowedExtensions: ['jar'],
    );
    if (result != null && result.files.single.path != null) {
      unawaited(_loadJar(result.files.single.path!));
    }
  }

  Future<void> _exportOffline() async {
    if (_jarPath == null) return;
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出待翻译 JSON',
      fileName: 'translations.json',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (out == null) return;
    try {
      exportOffline(_currentFlat(), out);
      widget.onLog('已导出离线翻译文件：$out');
    } catch (e) {
      widget.onWarn('导出失败：$e');
    }
  }

  Map<String, String> _currentFlat() {
    if (_jarPath == null || _sourceEntry == null) return const {};
    final bytes = readEntry(_jarPath!, _sourceEntry!);
    final parsed = parseLangBytes(bytes, _sourceEntry!.endsWith('.json'));
    return parsed.flat;
  }

  Future<void> _importOffline() async {
    if (_jarPath == null) return;
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择翻译好的 JSON',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (result == null || result.files.single.path == null) return;
    try {
      final imported = importOffline(result.files.single.path!);
      setState(() => _status = '已导入 ${imported.length} 条译文，可直接打包');
      await _runLocalize(imported);
    } catch (e) {
      widget.onWarn('导入失败：$e');
    }
  }

  Future<void> _machineTranslate() async {
    if (_jarPath == null) return;
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    if (!engine.isConfigured) {
      widget.onWarn('后端「${engine.name}」未配置，请先到「设置」填写所需信息');
      return;
    }
    final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
    _transTimes.clear();
    final backend = engineToBackend(
      engine,
      widget.cfg.engine,
      cache: cache,
      useCache: widget.cfg.useCache,
      progressCb: (done, total) {
        // 真取消：停止派发后续翻译批次（与 batch_tab 的取消同款机制）。
        if (_cancelled) throw const IsolateCancelled();
        if (!mounted) return;
        _transTimes.add(DateTime.now().millisecondsSinceEpoch);
        if (_transTimes.length > 20) _transTimes.removeAt(0);
        // 估算剩余分钟：用最近 20 次回调的均速
        var etaText = '';
        if (total > 0 && _transTimes.length >= 2 && done < total) {
          final span =
              _transTimes.last - _transTimes.first;
          if (span > 0) {
            final perSec = done / (span / 1000.0);
            if (perSec > 0) {
              final remainSec = (total - done) / perSec;
              final mins = remainSec ~/ 60;
              final secs = (remainSec % 60).round();
              etaText = mins > 0
                  ? '剩余约 $mins 分 $secs 秒'
                  : '剩余约 $secs 秒';
            }
          }
        }
        setState(() {
          _progress = total == 0 ? 0 : done / total;
          _status = '翻译中：$done/$total'
              '${etaText.isNotEmpty ? ' · $etaText' : ''}';
        });
        TaskRegistry.instance.updateProgress(
          'single_file_translate',
          total == 0 ? null : (done / total).clamp(0.0, 1.0),
        );
      },
      // 暂停门闸：每批翻译前 await，暂停时挂起、恢复后继续。
      waitBeforeNext: _pauseGate.wait,
      // 失败条目逐条写入队列，后续可在「失败与诊断」页统一查看/重试。
      onFailure: _recordFailure,
    );
    if (_sourceEntry == null) {
      // 插件 / 纯手册 jar：没有语言文件可翻，只走长尾链路。
      await _runLongTailOnly(backend);
      return;
    }
    await _runLocalize(null, backend: backend);
  }

  /// 没有语言文件、只有手册类内容的 jar（典型是服务器插件）：只跑长尾链路。
  Future<void> _runLongTailOnly(WorkshopTranslateBackend backend) async {
    final scan = _longTail;
    if (scan == null || scan.isEmpty) return;
    final stopwatch = Stopwatch()..start();
    final jarName = _jarPath!.split(Platform.pathSeparator).last;
    setState(() {
      _running = true;
      _cancelled = false;
      _status = '正在翻译手册类（${scan.label}）…';
      _progress = null;
    });
    TaskRegistry.instance.register(
      id: 'single_file_translate',
      label: '单文件汉化：$jarName（手册类）',
      cancel: () {
        if (mounted) setState(() => _cancelled = true);
      },
    );
    try {
      final lt = await translateJarLongTail(
        scan,
        backend,
        glossary: await widget.cfg.effectiveGlossaryAsync(),
        useFuzzy: widget.cfg.useFuzzy,
        termTypes: widget.cfg.fuzzyTermTypes,
      );
      final writePatchouliIntoJar = !widget.cfg.useResourcePackOutput;
      final backupMode = widget.cfg.jarBackupMode;
      final applied = await _applyJarLongTailInBackground(
        scan,
        writePatchouliIntoJar: writePatchouliIntoJar,
        backupMode: backupMode,
      );
      // 资源包模式：这个 jar 没有语言文件，zip 里就只有手册条目 —— 但仍然要产出，
      // 否则界面显示「完成」而磁盘上什么都没变（旧实现的静默失败）。
      String outPath = _jarPath!;
      if (widget.cfg.useResourcePackOutput && scan.hasPatchouli) {
        // 带上 applied.patchouliEntries：写不进 jar（签名跳过）或本来就不写
        // jar 时，手册译文就在这份条目里，必须并进同一个资源包，不能丢掉。
        final packPath = await exportLongTailResourcePack(
          scan,
          defaultSinglePackPath(widget.cfg.dataDir),
          packFormat: workshopPackFormatForVersion(
            widget.cfg.workshopMcVersion,
          ),
          extraEntries: applied.patchouliEntries,
        );
        // 有手册却没导出成 zip：宁可报失败，也不要在界面上假装完成。
        if (packPath == null) {
          throw Exception(
            '资源包模式下没有可导出的手册条目（${applied.warnings.join('；')}）',
          );
        }
        outPath = packPath;
      }
      // 插件文案不认资源包：只要写了就说明原 jar 被就地改过，必须如实告知。
      if (applied.pluginTextsWritten > 0) {
        widget.onWarn(
          '服务器插件文案无法走资源包，已就地写回 ${scan.jarName}'
          '（${applied.pluginTextsWritten} 条，原版见 .disabled 备份）',
        );
      }
      final rescannedJarPath = _jarPath!;
      final rescanned = await _scanJarLongTailInBackground(rescannedJarPath);
      if (!mounted) return;
      setState(() {
        _progress = 1;
        _outputPath = outPath;
        _translatedKeys = lt.appliedTexts;
        // 重扫而不是硬写 0：部分条目被占位符校验拒绝时，待译数要如实反映。
        _longTail = rescanned;
        _longTailPending = rescanned.patchouliPending + rescanned.pluginPending;
        _status = '完成！手册类 ${lt.appliedTexts} 条'
            '${applied.pluginTextsWritten > 0 ? '（其中插件文案 ${applied.pluginTextsWritten} 条）' : ''}'
            '${widget.cfg.useResourcePackOutput ? '，输出：$outPath' : ''}';
      });
      widget.onLog('手册类汉化完成：$jarName · ${scan.label}');
      widget.onLog('已处理 ${lt.appliedTexts} 条'
          '${lt.rejectedTexts > 0 ? '，${lt.rejectedTexts} 条因占位符不一致保留原文' : ''}');
      for (final w in [...lt.warnings, ...applied.warnings]) {
        widget.onWarn(w);
      }
      stopwatch.stop();
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: 1,
              keys: lt.appliedTexts + lt.rejectedTexts,
              translated: lt.appliedTexts,
              glossaryHit: lt.prefilledTexts,
              durationMs: stopwatch.elapsedMilliseconds,
              source: 'single',
              detail: '$jarName（手册类）',
            ),
          );
    } catch (e) {
      widget.onWarn('手册类汉化失败：$e');
    } finally {
      TaskRegistry.instance.finish(
        'single_file_translate',
        status: TaskStatus.done,
      );
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _runLocalize(
    Map<String, String>? imported, {
    Future<(Map<String, String>, List<String>)> Function(Map<String, String>)?
    backend,
  }) async {
    if (_jarPath == null) return;
    final stopwatch = Stopwatch()..start();
    final jarName = _jarPath!.split(Platform.pathSeparator).last;
    setState(() {
      _running = true;
      _cancelled = false;
      _status = '正在提取语言文件并预填术语…';
      _progress = null; // 准备阶段无百分比，用不确定态 + 阶段文字
      _outputPath = null;
    });
    // 登记到全局任务中心：Esc / 任务中心的取消入口等价于按本页「取消」按钮。
    TaskRegistry.instance.register(
      id: 'single_file_translate',
      label: '单文件汉化：$jarName',
      cancel: () {
        // 暂停中被取消：先 resume 让挂起的 worker 醒来检查取消标志。
        _pauseGate.resume();
        if (mounted) setState(() => _cancelled = true);
      },
    );
    try {
      // 后端：导入的翻译 → 直接当结果；否则用 machine backend
      final effectiveBackend =
          backend ?? ((flat) async => (imported ?? {}, <String>[]));
      // 1) 准备（提取+解析+术语表预填）：放后台 isolate，大包解析时不占主线程。
      final outcome = await prepareLocalizationInIsolate(
        _jarPath!,
        glossary: await widget.cfg.effectiveGlossaryAsync(),
        useFuzzy: widget.cfg.useFuzzy,
        termTypes: widget.cfg.fuzzyTermTypes,
      );
      final preps = outcome.preps;
      if (preps.isEmpty) {
        throw Exception(
          (outcome.error ?? '解析失败')
              .replaceFirst(RegExp(r'^Exception:\s*'), ''),
        );
      }
      // 次要命名空间解析失败等非致命告警：提示用户，但不打断汉化。
      for (final w in outcome.warnings) {
        widget.onWarn('汉化提示：$w');
      }
      // 2) 翻译剩余词条。机翻有真实进度（progressCb 里更新 _progress）；
      // 导入译文是瞬时操作，保持不确定态，不伪造百分比。
      // 多命名空间 JAR 的全部语言目标合并成一次后端调用。
      final pendingTotal = preps.fold<int>(
        0,
        (sum, p) => sum + p.remaining.length,
      );
      if (mounted) {
        setState(() => _status = backend == null
            ? '译文已就绪…'
            : '正在翻译 $pendingTotal 条词条…');
      }
      final translated = await translateLocalizationTargets(
        preps,
        backend: effectiveBackend,
        // 单文件页的后端自带在线词典/缓存逻辑，这里不再重复查社区词典
        // （与改动前直接调 effectiveBackend(prep.remaining) 保持一致）。
        useOnlineDict: false,
      );
      final warnings1 = translated.warnings;
      final mergedByPrep = translated.mergedByPrep;
      // 2.5) 手册类（jar 内 Patchouli 手册 / 服务器插件文案）：
      // 与语言文件共用同一后端、同一术语表，产物写回 jar 或并进资源包。
      var longTailTexts = 0;
      var longTailRejected = 0;
      final longTailWarnings = <String>[];
      final longTailActive =
          _withLongTail && _longTail != null && _longTail!.hasPending;
      if (longTailActive) {
        if (mounted) {
          setState(() => _status = '正在翻译手册类（${_longTail!.label}）…');
        }
        final lt = await translateJarLongTail(
          _longTail!,
          effectiveBackend,
          glossary: await widget.cfg.effectiveGlossaryAsync(),
          useFuzzy: widget.cfg.useFuzzy,
          termTypes: widget.cfg.fuzzyTermTypes,
        );
        longTailTexts = lt.appliedTexts;
        longTailRejected = lt.rejectedTexts;
        longTailWarnings.addAll(lt.warnings);
      }
      // 3) 预览对话框（可修改）——设置里可关闭
      if (mounted) setState(() => _status = '等待预览确认…');
      List<Map<String, String>> confirmedByPrep;
      if (widget.cfg.showPreview) {
        final previewed = await _showPreview(
          preps,
          mergedByPrep,
          backend: backend,
        );
        if (!mounted) return;
        if (previewed == null) {
          setState(() {
            _status = '已取消，未打包';
            _running = false;
          });
          return;
        }
        confirmedByPrep = previewed;
      } else {
        confirmedByPrep = mergedByPrep;
      }
      // 4) 确认后打包（repack 在 isolate 里跑，不冻结界面）
      if (mounted) {
        setState(() {
          _progress = null; // 打包阶段无细分进度，回到不确定态
          _status = widget.cfg.useResourcePackOutput
              ? '正在导出标准资源包…'
              : '正在写回并重打包…';
        });
      }
      late final String outPath;
      late final int totalKeys;
      late final int prefilledKeys;
      late final int translatedKeys;
      late final List<UntranslatedEntry> finalUntranslated;
      late final Map<String, String>? finalGlossary;
      late final List<String> finalWarnings;
      // 签名 jar 跳过写回（不是「移除签名」）：没写回就没产物，提示改走资源包。
      var signedSkipped = false;
      if (widget.cfg.useResourcePackOutput) {
        // 资源包模式：原 JAR 完全不动，也不产生 .disabled 备份。
        // 手册译文作为附加条目并进同一个 zip（与原 JAR 不动不冲突）；
        // 服务器插件无法走资源包，仍按 .disabled 口径就地写回。
        var extraEntries = const <String, List<int>>{};
        if (longTailActive) {
          final ltForApply = _longTail!;
          final backupMode = widget.cfg.jarBackupMode;
          final applied = await _applyJarLongTailInBackground(
            ltForApply,
            writePatchouliIntoJar: false,
            backupMode: backupMode,
          );
          extraEntries = applied.patchouliEntries;
          longTailWarnings.addAll(applied.warnings);
          if (applied.pluginTextsWritten > 0) {
            longTailWarnings.add(
              '服务器插件文案无法走资源包，已就地写回 ${_longTail!.jarName}'
              '（${applied.pluginTextsWritten} 条，原版见 .disabled 备份）',
            );
          }
        }
        final packOutcome = await exportTranslationResourcePack(
          [
            // 多命名空间 JAR：每个语言目标各生成一份 zh_cn 条目进同一个资源包
            for (var i = 0; i < preps.length; i++)
              ResourcePackExportItem(
                jarPath: _jarPath!,
                prep: preps[i],
                translations: confirmedByPrep[i],
              ),
          ],
          defaultSinglePackPath(widget.cfg.dataDir),
          packFormat: workshopPackFormatForVersion(
            widget.cfg.workshopMcVersion,
          ),
          glossary: await widget.cfg.effectiveGlossaryAsync(),
          mergeBackToGlossary: widget.cfg.mergeBack,
          extraEntries: extraEntries,
        );
        outPath = packOutcome.path;
        totalKeys = packOutcome.totalKeys;
        prefilledKeys = packOutcome.prefilledKeys;
        translatedKeys = packOutcome.translatedKeys;
        finalUntranslated = packOutcome.untranslated;
        finalGlossary = packOutcome.mergedGlossary;
        finalWarnings = packOutcome.warnings;
      } else {
        final result = await packLocalizationTargets(
          _jarPath!,
          preps,
          confirmedByPrep,
          mergeBackToGlossary: widget.cfg.mergeBack,
          glossary: await widget.cfg.effectiveGlossaryAsync(),
          warnings: warnings1,
          backupMode: widget.cfg.jarBackupMode,
          // 就地模式：汉化产物直接占用原文件名，原版另存 .disabled。
          inPlace: true,
        );
        outPath = result.outPath;
        final skippedSigned = result.signedSkipped;
        signedSkipped = skippedSigned;
        // 就地模式：语言文件已随重打包写入，手册类再补一次条目写回
        // （备份仍复用同一个 .disabled，原版不会被二次覆盖）。
        // 签名 jar 没写进 jar，手册也不再回写（否则又会破签名）。
        if (longTailActive && !skippedSigned) {
          final ltForApply = _longTail!;
          final backupMode = widget.cfg.jarBackupMode;
          final applied = await _applyJarLongTailInBackground(
            ltForApply,
            writePatchouliIntoJar: true,
            backupMode: backupMode,
          );
          longTailWarnings.addAll(applied.warnings);
        } else if (longTailActive && skippedSigned) {
          longTailWarnings
              .add('该 jar 带签名，语言文件已跳过写回，请改用资源包模式导出');
        }
        totalKeys = result.totalKeys;
        prefilledKeys = result.prefilledKeys;
        translatedKeys = result.translatedKeys;
        finalUntranslated = result.untranslated;
        finalGlossary = result.mergedGlossary;
        finalWarnings = result.warnings1;
      }
      if (finalGlossary != null) {
        final added = widget.cfg.mergeBackGlossary(finalGlossary);
        if (added > 0) {
          final onLog = widget.onLog;
          unawaited(
            widget.cfg.persistGlossaryInBackground().catchError((Object e) {
              onLog('词库后台保存失败：$e');
            }),
          );
        }
      }
      if (mounted) {
        setState(() {
          _progress = 1;
          _outputPath = outPath;
          _glossaryHits = prefilledKeys;
          _translatedKeys = translatedKeys;
          _untranslatedCount = finalUntranslated.length;
          _signedRemoved = signedSkipped;
          final remaining = totalKeys - prefilledKeys - translatedKeys;
          _status = signedSkipped
              ? '未写回：该 jar 带签名（就地改写会触发 Forge 指纹校验崩溃），'
                  '请切到「资源包」模式重新导出'
              : (remaining > 0
                  ? '完成！$remaining 条未翻译。输出：$outPath'
                  : '完成！输出：$outPath');
        });
      }
      widget.onLog(
        '汉化完成：${widget.cfg.useResourcePackOutput ? '资源包模式' : '就地模式'} · '
        '$totalKeys 条（术语表命中 $prefilledKeys，翻译 $translatedKeys）',
      );
      if (!signedSkipped) widget.onLog('输出：$outPath');
      if (longTailActive) {
        widget.onLog('手册类（${_longTail!.label}）：$longTailTexts 条已处理'
            '${longTailRejected > 0 ? '，$longTailRejected 条因占位符不一致被保留原文' : ''}');
        for (final w in longTailWarnings) {
          widget.onWarn(w);
        }
      }
      // 未翻译键报告（导出/打包时已计算）
      final untranslated = finalUntranslated;
      if (untranslated.isNotEmpty) {
        widget.onLog('⚠ ${untranslated.length} 个键仍是英文/为空');
        if (mounted) {
          await showUntranslatedReportDialog(
            context,
            title: jarName,
            entries: untranslated,
            jarName: jarName,
          );
        }
      } else {
        widget.onLog('全部键已翻译 ✓');
      }
      stopwatch.stop();
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: 1,
              keys: totalKeys,
              translated: translatedKeys,
              glossaryHit: prefilledKeys,
              durationMs: stopwatch.elapsedMilliseconds,
              source: 'single',
              detail: jarName,
            ),
          );
      if (signedSkipped) {
        widget.onLog(
          '⚠ 原 jar 含签名：为避免 Forge 指纹校验触发崩溃，本次**未写回**任何文件'
          '（原 jar 字节未动），请切到「资源包」模式重新导出',
        );
      }
      for (final w in [...warnings1, ...finalWarnings]) {
        widget.onWarn(w);
      }
      for (final u in finalUntranslated) {
        _recordFailure(
          u.key,
          u.source,
          '打包后仍未翻译，保留原文',
          'general',
          jarPath: _jarPath,
        );
      }
    } on IsolateCancelled {
      if (mounted) setState(() => _status = '已取消翻译');
      widget.onLog('汉化已取消');
    } catch (e) {
      widget.onWarn('汉化失败：$e');
      _recordFailure(
        _jarPath?.split(Platform.pathSeparator).last ?? 'single',
        '',
        '汉化失败：$e',
        'general',
        jarPath: _jarPath,
      );
    } finally {
      TaskRegistry.instance.finish(
        'single_file_translate',
        status: _cancelled ? TaskStatus.cancelled : TaskStatus.done,
      );
      _pauseGate.resume(); // 清掉可能残留的暂停态，避免影响下一轮
      if (mounted) setState(() => _running = false);
    }
  }

  /// 页面内快捷切换输出模式，与设置页共用同一份配置。
  void _setOutputMode(String? value) {
    if (value == null || value == widget.cfg.outputMode) return;
    setState(() => widget.cfg.outputMode = value);
    widget.cfg.saveConfig();
    widget.onLog(
      value == 'resourcePack'
          ? '输出模式：标准资源包（原 JAR 不动）'
          : '输出模式：就地替换（原版另存 .disabled）',
    );
  }

  void _togglePause() {
    _pauseGate.toggle();
    if (!mounted) return;
    setState(() {
      _status = _pauseGate.isPaused
          ? '已暂停（已完成批次已自动保存）'
          : '翻译中：继续执行…';
    });
    widget.onLog(_pauseGate.isPaused ? '翻译已暂停' : '翻译已恢复');
  }

  /// 弹出翻译结果预览对话框；返回用户确认后的最终译文（与 [preps] 等长），
  /// 取消返回 null。
  ///
  /// 多命名空间 JAR：各语言目标合并展示，键加「命名空间 · 」前缀区分，
  /// 确认后按前缀拆回各自的译文表；单语言目标保持原样（不加前缀）。
  Future<List<Map<String, String>>?> _showPreview(
    List<LocalizationPrep> preps,
    List<Map<String, String>> mergedByPrep, {
    Future<(Map<String, String>, List<String>)> Function(Map<String, String>)?
    backend,
  }) async {
    if (!mounted) return null;
    final glossary = await widget.cfg.effectiveGlossaryAsync();
    if (!mounted) return null;
    final multiple = preps.length > 1;
    final source = <String, String>{};
    final translation = <String, String>{};
    final rawKeyByDisplay = <String, String>{};
    final prepIndexByDisplay = <String, int>{};
    for (var i = 0; i < preps.length; i++) {
      final prep = preps[i];
      final namespace =
          langNamespaceOfEntry(prep.sourceEntry) ?? prep.sourceEntry;
      mergedByPrep[i].forEach((key, zh) {
        final displayKey = multiple ? '$namespace · $key' : key;
        rawKeyByDisplay[displayKey] = key;
        prepIndexByDisplay[displayKey] = i;
        source[displayKey] = prep.baseFlat[key] ?? key;
        translation[displayKey] = zh;
      });
    }
    final jarName = _jarPath!.split(Platform.pathSeparator).last;
    return showDialog<List<Map<String, String>>>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PreviewDialog(
        title: multiple
            ? '翻译预览：$jarName（${preps.length} 个语言目标）'
            : '翻译预览：$jarName',
        source: source,
        translation: translation,
        glossary: glossary,
        onConfirm: (finalTranslations) {
          // 合并视图拆回每个语言目标自己的译文表。
          final out = [for (final _ in preps) <String, String>{}];
          finalTranslations.forEach((displayKey, zh) {
            final raw = rawKeyByDisplay[displayKey] ?? displayKey;
            final index = prepIndexByDisplay[displayKey] ?? 0;
            out[index][raw] = zh;
          });
          Navigator.of(context).pop(out);
        },
        // 单条重译：只把当前条目喂给同一 backend（自带缓存回填），不整批重跑。
        onRetranslate: backend == null
            ? null
            : (displayKey, sourceText) async {
                final raw = rawKeyByDisplay[displayKey] ?? displayKey;
                final (tr, _) = await backend({raw: sourceText});
                return tr[raw];
              },
        // 人工改过的词条写回用户词库，后续重跑不会被机翻覆盖。
        onEdited: (edited) {
          var saved = 0;
          edited.forEach((displayKey, zh) {
            final en = rawKeyByDisplay[displayKey] ?? displayKey;
            // 人工校对结果优先于机翻与内置：同键覆盖写入我的词库。
            if (zh.isNotEmpty) {
              widget.cfg.glossary[en] = zh;
              saved++;
            }
          });
          if (saved > 0) {
            final onLog = widget.onLog;
            unawaited(
              widget.cfg.persistGlossaryInBackground().catchError((Object e) {
                onLog('词库后台保存失败：$e');
              }),
            );
            onLog('校对工作台：$saved 条人工译文已存入我的词库（后续重跑不再覆盖）');
          }
        },
      ),
    );
  }

  /// 一键还原备份：优先从 `jarPath`.disabled 覆盖回原 jar，兼容
  /// 同名避让的 `jarPath`.disabled.N 与旧版 `jarPath`.backup
  Future<void> _restoreBackup() async {
    if (_jarPath == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      // 还原是「备份移回原名」的消耗语义：备份文件本身会被移走。
      // 先快照还原前的汉化字节，撤销时把当前字节写回 .disabled、快照写回原 jar。
      final previousBytes = File(_jarPath!).readAsBytesSync();
      final (ok, msg) = restoreBackup(_jarPath!);
      if (ok) {
        setState(() => _status = '已还原备份');
        unawaited(_loadJar(_jarPath!));
        widget.onLog(msg);
        messenger.showSnackBar(
          SnackBar(
            content: const Text('已还原原版 jar'),
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: '撤销',
              onPressed: () {
                final (undoOk, undoMsg) =
                    undoRestoreBackup(_jarPath!, previousBytes);
                if (undoOk && mounted) {
                  setState(() => _status = undoMsg);
                  unawaited(_loadJar(_jarPath!));
                }
                widget.onLog(undoMsg);
              },
            ),
          ),
        );
      } else {
        widget.onWarn(msg);
      }
    } catch (e) {
      widget.onWarn('还原失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final jarName = _jarPath?.split(Platform.pathSeparator).last ?? '';
    final outName = _outputPath?.split(Platform.pathSeparator).last ?? '';
    final finished = _outputPath != null;
    final backendName = switch (widget.cfg.backend) {
      BackendKind.freeOnline => '免费聚合',
      BackendKind.openai => 'OpenAI 兼容',
      BackendKind.ollama => '本地 Ollama',
      BackendKind.baidu => '百度翻译',
      BackendKind.deepl => 'DeepL',
    };
    final steps = <McStepData>[
      McStepData(
        '提取语言文件',
        _jarPath != null
            ? '${_sourceEntry ?? '-'} · $_totalKeys 条键值'
            : '等待放入 mod',
        _jarPath != null ? McStepState.done : McStepState.now,
      ),
      McStepData(
        '翻译词条',
        _running ? _status : (finished ? '本次新译 $_translatedKeys 条' : '等待开始'),
        finished
            ? McStepState.done
            : (_running ? McStepState.now : McStepState.todo),
        progress: (_running || finished) ? _progress : null,
      ),
      McStepData(
        '写回并重打包',
        finished ? '已输出到原 jar 同目录' : '等待翻译完成 · 输出到原目录',
        finished ? McStepState.done : McStepState.todo,
      ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 940;
          final stage = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _DropZone(
                jarPath: _jarPath,
                outputPath: _outputPath,
                running: _running,
                totalKeys: _totalKeys,
                translatedKeys: _translatedKeys,
                onPick: _pickJar,
                onDrop: _loadJar,
                onOpenOutput: _openOutputDir,
              ),
              const SizedBox(height: 14),
              if (_longTail != null && !_longTail!.isEmpty) ...[
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                  decoration: BoxDecoration(
                    color: c.card2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.line),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.menu_book_outlined, size: 16, color: c.text2),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${_longTail!.label}'
                          '${_longTailPending > 0
                              ? ' · 待译 $_longTailPending 条'
                              : (_longTailPending == 0 && _longTail!.patchouliWithZh > 0
                                  ? ' · ${_longTail!.skipReason}'
                                  : ' · 已全译')}',
                          style: TextStyle(fontSize: 12, color: c.text2),
                        ),
                      ),
                      Text('同时汉化',
                          style: TextStyle(fontSize: 12, color: c.text2)),
                      Switch(
                        value: _withLongTail,
                        onChanged: _running
                            ? null
                            : (v) => setState(() => _withLongTail = v),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],
              McMetaStrip(
                cells: [
                  ('源语言文件', _sourceEntry ?? '—'),
                  ('词条数', '$_totalKeys 条'),
                  ('术语表命中', '$_glossaryHits 条'),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: (_running || _jarPath == null)
                        ? null
                        : _machineTranslate,
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text('AI 翻译并打包'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_running || _jarPath == null)
                        ? null
                        : _exportOffline,
                    icon: const Icon(Icons.file_download_outlined),
                    label: const Text('导出离线翻译'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_running || _jarPath == null)
                        ? null
                        : _importOffline,
                    icon: const Icon(Icons.file_upload_outlined),
                    label: const Text('导入译文并打包'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_running ||
                            _jarPath == null ||
                            widget.cfg.useResourcePackOutput)
                        ? null
                        : _restoreBackup,
                    icon: const Icon(Icons.restore),
                    label: const Text('还原备份'),
                  ),
                ],
              ),
              if (_running) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: _progress),
                if (_canCancel) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      spacing: 4,
                      alignment: WrapAlignment.end,
                      children: [
                        TextButton.icon(
                          onPressed: _togglePause,
                          icon: Icon(
                            _isPaused ? Icons.play_arrow : Icons.pause,
                            size: 15,
                          ),
                          label: Text(_isPaused ? '继续翻译' : '暂停翻译'),
                        ),
                        TextButton.icon(
                          onPressed: () {
                            _pauseGate.resume();
                            setState(() {
                              _cancelled = true;
                              _status = '正在取消（停止后续翻译批次）…';
                            });
                          },
                          icon: const Icon(
                            Icons.stop_circle_outlined,
                            size: 15,
                          ),
                          label: const Text('取消翻译'),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
              if (_status.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(_status, style: TextStyle(fontSize: 12, color: c.text2)),
              ],
              if (_failureQueue.unresolvedCount > 0) ...[
                const SizedBox(height: 14),
                McPanel(
                  title: '失败条目',
                  note: '${_failureQueue.unresolvedCount} 条 · 已自动落盘',
                  icon: Icons.error_outline,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ..._failureQueue.unresolved.take(3).map(
                        (e) => Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            '· $e',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: c.red),
                          ),
                        ),
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          key: const Key('single_open_failures'),
                          onPressed: widget.onOpenDiagnostics,
                          icon: const Icon(Icons.open_in_new, size: 14),
                          label: const Text('查看全部'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              McPanel(
                title: '运行日志',
                note: '最近几条 · 完整日志见「日志」页',
                icon: Icons.terminal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 15,
                  vertical: 10,
                ),
                child: SizedBox(
                  height: 150,
                  child: McLogLines(widget.log, expand: true, maxLines: 40),
                ),
              ),
            ],
          );
          final side = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              McPanel(
                title: '本次任务',
                note: _running ? '进行中' : (finished ? '已完成' : '待开始'),
                icon: Icons.show_chart,
                child: McSteps(steps: steps),
              ),
              const SizedBox(height: 14),
              McPanel(
                title: '运行参数',
                icon: Icons.tune,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    McKvRow('后端', backendName),
                    McKvRow(
                      '缓存',
                      widget.cfg.useCache ? '已开启' : '已关闭',
                      highlight: widget.cfg.useCache,
                    ),
                    McKvRow('模糊匹配', widget.cfg.useFuzzy ? '已开启' : '已关闭'),
                    McKvRow('打包前预览', widget.cfg.showPreview ? '已开启' : '已关闭'),
                    DropdownButtonFormField<String>(
                      key: const Key('single_output_mode'),
                      initialValue: widget.cfg.outputMode,
                      decoration: const InputDecoration(
                        labelText: '输出模式',
                        isDense: true,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'inPlace',
                          child: Text('就地替换 JAR'),
                        ),
                        DropdownMenuItem(
                          value: 'resourcePack',
                          child: Text('标准资源包 ZIP'),
                        ),
                      ],
                      onChanged: _running ? null : _setOutputMode,
                    ),
                    McKvRow('并发', '${widget.cfg.engine.maxWorkers}'),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              McPanel(
                title: '输出与备份',
                icon: Icons.folder_outlined,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    McKvRow(
                      '模式',
                      widget.cfg.useResourcePackOutput ? '资源包 ZIP' : '就地替换',
                    ),
                    McKvRow('输出', outName.isEmpty ? '—' : outName, mono: true),
                    McKvRow(
                      '原版',
                      widget.cfg.useResourcePackOutput
                          ? '未改动（移除资源包即恢复）'
                          : (jarName.isEmpty
                              ? '—'
                              : '$jarName.disabled（翻译时自动保留）'),
                      mono: true,
                    ),
                    McKvRow(
                      '签名',
                      _signedRemoved ? '带签名 · 已跳过写回（原 jar 未改动）' : '未检测到签名',
                    ),
                    McKvRow(
                      '未翻译',
                      '$_untranslatedCount 条',
                      highlight: finished && _untranslatedCount == 0,
                    ),
                  ],
                ),
              ),
            ],
          );
          return SingleChildScrollView(
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: stage),
                      const SizedBox(width: 16),
                      SizedBox(width: 326, child: side),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [stage, const SizedBox(height: 14), side],
                  ),
          );
        },
      ),
    );
  }

  /// 点击产出格打开输出所在目录（预览稿里的交互）。
  void _openOutputDir() {
    final out = _outputPath;
    if (out == null || !File(out).existsSync()) return;
    try {
      Process.start('explorer', [File(out).parent.path]);
    } catch (_) {}
  }
}

/// 合成台：3×3 输入格 → 箭头 → 产出格（拖入 / 点击选择逻辑保持原样）。
class _DropZone extends StatefulWidget {
  final String? jarPath;
  final String? outputPath;
  final bool running;
  final int totalKeys;
  final int translatedKeys;
  final VoidCallback onPick;
  final void Function(String) onDrop;
  final VoidCallback onOpenOutput;
  const _DropZone({
    required this.jarPath,
    required this.outputPath,
    required this.running,
    required this.totalKeys,
    required this.translatedKeys,
    required this.onPick,
    required this.onDrop,
    required this.onOpenOutput,
  });

  @override
  State<_DropZone> createState() => _DropZoneState();
}

class _DropZoneState extends State<_DropZone> {
  bool _over = false;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final hasJar = widget.jarPath != null;
    final hasOut = widget.outputPath != null;
    final outName = hasOut
        ? widget.outputPath!.split(Platform.pathSeparator).last
        : '等待产出';
    return DropTarget(
      onDragEntered: (_) => setState(() => _over = true),
      onDragExited: (_) => setState(() => _over = false),
      onDragDone: (details) {
        setState(() => _over = false);
        if (widget.running) return;
        if (details.files.isNotEmpty) {
          widget.onDrop(details.files.first.path);
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(
            color: _over ? c.grass : c.line,
            width: _over ? 2 : 1,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        clipBehavior: Clip.antiAlias,
        child: McGridBackground(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 18),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _side(
                    c,
                    '放入 mod',
                    McGrid9(
                      filled: hasJar,
                      onTap: widget.running ? null : widget.onPick,
                    ),
                    InkWell(
                      onTap: widget.running ? null : widget.onPick,
                      child: Text.rich(
                        TextSpan(
                          text: '拖入 .jar 或 ',
                          style: TextStyle(fontSize: 12.5, color: c.text2),
                          children: [
                            TextSpan(
                              text: '点击选择',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: c.text,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    '自动识别 assets/*/lang 下的 en_us',
                  ),
                  const SizedBox(width: 18),
                  const McBenchArrow(),
                  const SizedBox(width: 18),
                  _side(
                    c,
                    '产出',
                    McResultSlot(
                      label: outName,
                      ready: hasOut,
                      onTap: hasOut ? widget.onOpenOutput : null,
                    ),
                    Text(
                      hasOut
                          ? '已译 ${widget.translatedKeys} / ${widget.totalKeys} 条'
                          : (hasJar ? '${widget.totalKeys} 条待翻译' : '等待开始'),
                      style: TextStyle(fontSize: 12.5, color: c.text2),
                    ),
                    hasOut ? '已写入 lang 与 pack.mcmeta' : '输出到原 jar 同目录',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _side(
    McColors c,
    String caption,
    Widget slot,
    Widget line1,
    String line2,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          caption,
          style: TextStyle(fontSize: 11, color: c.muted, letterSpacing: 0.4),
        ),
        const SizedBox(height: 10),
        slot,
        const SizedBox(height: 12),
        line1,
        const SizedBox(height: 4),
        Text(
          line2,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
      ],
    );
  }
}
