/// 下载管理页的调度：把缺文件补全包装成 [DownloadSession]，
/// 提供暂停 / 恢复 / 取消，并把字节进度喂给 [DownloadRegistry]。
///
/// 设计原则：不重写 net_engine 的下载逻辑，只是在既有 [fetchFile] 调用上
/// 插一个协作式的暂停门 + 进度回调；既有调用方不传这些参数时行为不变。
library;

import 'dart:async';

import 'byte_token_bucket.dart' show DownloadLimiter;
import 'download_coordinator.dart' show DownloadCoordinator;
import 'downloader.dart' show DownloadSource, MissingLaunchFile, fetchFile,
    resolveMissingLaunchFileUrls, DownloadCancelledError, DownloadTaskProgress;
import 'download_registry.dart';
import 'net_engine.dart' show NetCancelled, NetFile, NetProgress, NetTask;

/// 阶段型下载的进度跟踪器。
///
/// 安装原版 / 加载器 / Java 这类流程是「多步骤事务」：既有网络下载，也有
/// 解压、跑 installer 等本地步骤，无法拆成逐文件 NetFile。这里把它们登记成
/// 一个按阶段展示的会话，阶段进度来自各流程原有的 onProgress 回调。
class StagedDownloadTracker {
  final DownloadRegistry registry;
  final DownloadSession session;
  /// 整个阶段型流程的协作式暂停门：各下载函数收到作为 `gate` 后，
  /// 暂停期间会卡在分块/下一个请求前，恢复或取消时放行。
  final DownloadGate gate;
  final Map<String, DownloadItem> _byStage = {};

  StagedDownloadTracker._(this.registry, this.session, Iterable<String> stages,
      this.gate) {
    for (final s in stages) {
      final item = DownloadItem(id: 'stage:$s', label: s);
      _byStage[s] = item;
      session.items.add(item);
    }
    registry.notifyNow();
  }

  /// 下载管理页点「取消」后，原流程的 cancel 回调应读取这里。
  bool get cancelled => session.cancelled;

  /// 把原流程的阶段进度转发到会话。未知阶段会动态补一项。
  void report(DownloadTaskProgress p) {
    final item = _byStage.putIfAbsent(p.stage, () {
      final created = DownloadItem(id: 'stage:${p.stage}', label: p.stage);
      session.items.add(created);
      return created;
    });
    registry.progress(
      session,
      item,
      p.done,
      p.total,
      stage: p.message,
    );
    if (p.total > 0 && p.done >= p.total) {
      registry.markDone(session, item);
    }
  }

  /// 流程正常结束：尚未完成的阶段全部标完成。
  void finish() {
    for (final item in session.items) {
      if (item.isActive) registry.markDone(session, item);
    }
    session.refreshStatus();
    registry.notifyNow();
  }

  /// 流程失败：把未完成阶段标失败，并在会话上留下原因。
  void fail(Object error) {
    session.error = '$error';
    for (final item in session.items) {
      if (item.isActive) registry.markFailed(session, item, error);
    }
    session.refreshStatus();
    registry.notifyNow();
  }
}

/// 单个下载项的暂停门：pause 时阻塞 [gate]，resume / cancel 时放行。
class DownloadGate {
  Completer<void>? _waiter;
  bool _paused = false;
  bool _cancelled = false;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  void pause() {
    _paused = true;
    _waiter ??= Completer<void>();
  }

  void resume() {
    _paused = false;
    final w = _waiter;
    _waiter = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  void cancel() {
    _cancelled = true;
    resume();
  }

  /// 重试前重置：清掉取消/暂停状态并放行已挂起的门。
  /// 不重置的话，取消过的会话重试时 gate.gate() 会立即返回 cancel 状态，
  /// 而 net_engine 的 cancel 回调仍读到 _cancelled=true，导致重试秒失败。
  void reset() {
    _cancelled = false;
    resume();
  }

  /// 传给 net_engine 的 gate：暂停时在这里挂起。
  Future<void> gate() async {
    while (_paused && !_cancelled) {
      final w = _waiter ??= Completer<void>();
      await w.future;
    }
  }
}

/// 下载管理调度器：把「补全缺失文件」和任意 NetFile 批量下载都登记成会话，
/// 提供暂停 / 恢复 / 取消，并把字节进度喂给 [DownloadRegistry]。
class DownloadManager {
  final DownloadRegistry registry;
  /// 同路径下载 single-flight：避免后台刷新与补全同时写同一文件。
  final DownloadCoordinator coordinator = DownloadCoordinator();
  DownloadManager({DownloadRegistry? registry})
      : registry = registry ?? DownloadRegistry.instance;

  static final DownloadManager instance = DownloadManager();

  /// 把待补全文件列表登记成一个会话并执行。
  ///
  /// 每条独立暂停门，UI 可对单条 pause/resume；整场取消通过 [session.cancelled]
  /// 与各自的门传播到 net_engine 的 cancel 回调。
  Future<DownloadSession> repair({
    required String mcDir,
    required String versionId,
    required List<MissingLaunchFile> files,
    DownloadSource source = const DownloadSource(),
    int concurrency = 6,
    /// 同步转发按文件计数的阶段进度，供原调用页保留自己的进度条。
    void Function(DownloadTaskProgress)? onProgress,
    /// 原调用页自己的取消开关，与会话取消合并。
    bool Function()? cancel,
  }) async {
    // 残缺 version json（PCL 整合包常见）先补齐下载地址。
    await resolveMissingLaunchFileUrls(
      mcDir,
      versionId,
      source,
      files,
      cancel: cancel,
      onLookup: () => onProgress?.call(
        const DownloadTaskProgress('补全', 0, 1, '查询下载地址…'),
      ),
    );
    final items = [
      for (final f in files)
        DownloadItem(
          id: f.path,
          label: f.label.isNotEmpty ? f.label : lastPathPart(f.path),
          path: f.path,
          url: f.url,
          expectedBytes: f.size,
        ),
    ];
    final gates = <String, DownloadGate>{
      for (final f in files) f.path: DownloadGate(),
    };
    late final DownloadSession session;

    Future<void> runOne(MissingLaunchFile f) async {
      final item = items.firstWhere((e) => e.id == f.path);
      final gate = gates[f.path]!;
      if (f.url == null || f.url!.isEmpty) {
        registry.markFailed(session, item, '没有可下载地址，请在游戏中心重装该版本');
        return;
      }
      registry.progress(session, item, 0, f.size > 0 ? f.size : 1);
      try {
        await coordinator.runExclusive(f.path, () => fetchFile(
          source,
          f.url!,
          f.path,
          expectSize: f.size,
          hash: f.hash,
          cancel: () =>
              gate.isCancelled ||
              session.cancelled ||
              (cancel?.call() ?? false),
          gate: gate.gate,
          throttle: DownloadLimiter.instance.take,
          onBytes: (done, total) {
            registry.progress(session, item, done, total);
          },
        ));
        registry.markDone(session, item);
        onProgress?.call(DownloadTaskProgress(
          '补全',
          session.doneFiles,
          files.length,
          '补全 ${session.doneFiles}/${files.length}',
        ));
      } on NetCancelled {
        registry.markFailed(session, item, '已取消');
      } on DownloadCancelledError {
        registry.markFailed(session, item, '已取消');
      } catch (e) {
        registry.markFailed(session, item, e);
      }
    }

    // 单条重试：registry 已把该项置为 queued 并清空 session.cancelled，
    // 这里只需重置它的门（否则取消态门会立即让 net_engine 判失败）再重下。
    Future<void> retryOne(String itemId) async {
      // 找不到对应文件时直接返回：旧实现的 orElse: files.first 会静默
      // 重下第一个文件，用户点 A 的重试却在下 B，且门没重置照样失败。
      if (!files.any((e) => e.path == itemId)) return;
      final f = files.firstWhere((e) => e.path == itemId);
      gates[itemId]?.reset();
      await runOne(f);
    }

    // 全部重试：registry 已把所有 failed/cancelled 项置为 queued，
    // 逐个重置门并重下（串行，避免瞬时打满并发）。
    Future<void> retryAll() async {
      for (final f in files) {
        final item = items.firstWhere((e) => e.id == f.path);
        if (item.status != DownloadItemStatus.queued) continue;
        gates[f.path]?.reset();
        await runOne(f);
      }
      session.refreshStatus();
      registry.notifyNow();
    }

    session = registry.start(
      '补全 $versionId 的缺失文件',
      items: items,
      retryItem: retryOne,
      retryAll: retryAll,
    );
    _gates[session.id] = gates;

    var next = 0;
    Future<void> lane() async {
      while (next < files.length) {
        if (session.cancelled || (cancel?.call() ?? false)) return;
        final i = next++;
        await runOne(files[i]);
      }
    }

    await Future.wait([
      for (var i = 0; i < concurrency && i < files.length; i++) lane(),
    ]);
    session.refreshStatus();
    registry.notifyNow();
    return session;
  }

  /// 把任意 [NetFile] 列表登记成一个下载会话并执行。
  ///
  /// 用于 Mod / 资源 / 整合包等「已有下载源与目标路径」的流程：不重写各流程
  /// 自己的业务逻辑，只把 NetTask 的逐文件进度接入 registry，使它们在同一个
  /// 下载管理页显示进度、支持单条暂停与整场取消。
  Future<DownloadSession> runNetTask(
    String label,
    List<NetFile> files, {
    int concurrency = 6,
    /// 同步转发引擎进度，供原调用页保留自己的进度条。
    void Function(NetProgress p)? onProgress,
    /// 原调用页自己的取消开关（如面板上的取消按钮），与会话取消合并。
    bool Function()? cancel,
    /// 外部暂停门（阶段型流程外层会话的暂停控制），每个文件下载前合并检查。
    Future<void> Function()? gate,
    /// 会话登记完成后立即回调，供页面拿住会话引用做暂停/继续等操作。
    void Function(DownloadSession session)? onSessionReady,
  }) async {
    final items = [
      for (final f in files)
        DownloadItem(
          id: f.localPath,
          label: lastPathPart(f.localPath),
          path: f.localPath,
          url: f.sources.isEmpty ? null : f.sources.first,
          expectedBytes: f.checker.actualSize > 0 ? f.checker.actualSize : 0,
        ),
    ];
    final gates = <String, DownloadGate>{
      for (final f in files) f.localPath: DownloadGate(),
    };
    late final DownloadSession session;

    /// 跑 [indices] 指定的文件子集。回调里的 j 是子集下标，映射回原始
    /// items/files 下标后写入 registry；重试时只传入失败项的下标。
    Future<void> runSubset(List<int> indices) async {
      final subset = [for (final i in indices) files[i]];
      final task = NetTask(subset);
      await task.run(
        concurrency: concurrency,
        cancel: () => session.cancelled || (cancel?.call() ?? false),
        gate: (j) async {
          await gates[subset[j].localPath]!.gate();
          if (gate != null) await gate();
        },
        throttle: DownloadLimiter.instance.take,
        onFileProgress: (j, p) {
          onProgress?.call(p);
          if (p.stage != '下载') return;
          registry.progress(
            session,
            items[indices[j]],
            p.done,
            p.total,
            pieceDone: p.pieces,
            stage: p.message,
          );
        },
        onFileDone: (j, skipped) {
          final item = items[indices[j]];
          // 本地已存在且校验通过时引擎只报 1/1，补满真实大小避免进度条回退。
          if (skipped) {
            final total = item.bytesTotal > 0
                ? item.bytesTotal
                : item.expectedBytes;
            if (total > 0) registry.progress(session, item, total, total);
          }
          registry.markDone(session, item);
        },
        onFileFailed: (j, e) {
          registry.markFailed(
            session,
            items[indices[j]],
            e is NetCancelled ? '已取消' : e,
          );
        },
      );
      // 原调用页自己的取消开关中断了 NetTask 时，同步会话状态，
      // 否则下载管理页会一直显示「进行中」。
      if (task.isCancelled && !session.cancelled) {
        registry.cancelSession(session);
      }
    }

    Future<void> retryOne(String itemId) async {
      final i = files.indexWhere((f) => f.localPath == itemId);
      if (i < 0) return;
      gates[itemId]?.reset();
      await runSubset([i]);
    }

    Future<void> retryAll() async {
      final indices = <int>[];
      for (var i = 0; i < files.length; i++) {
        if (items[i].status == DownloadItemStatus.queued) {
          gates[files[i].localPath]?.reset();
          indices.add(i);
        }
      }
      if (indices.isEmpty) return;
      await runSubset(indices);
    }

    session = registry.start(
      label,
      items: items,
      retryItem: retryOne,
      retryAll: retryAll,
    );
    _gates[session.id] = gates;
    onSessionReady?.call(session);

    await runSubset([
      for (var i = 0; i < files.length; i++) i,
    ]);
    session.refreshStatus();
    registry.notifyNow();
    return session;
  }

  /// 登记一个阶段型会话（安装 / 解压 / 跑 installer 等无法拆成单文件的事务）。
  StagedDownloadTracker startStaged(
    String label, {
    List<String> stages = const [],
  }) {
    final session = registry.start(label, items: <DownloadItem>[]);
    final gate = DownloadGate();
    _sessionGates[session.id] = gate;
    return StagedDownloadTracker._(registry, session, stages, gate);
  }

  /// 该条目是否支持暂停/继续（阶段占位条目只能整场会话级暂停）。
  bool itemPausable(DownloadSession session, DownloadItem item) =>
      _gates[session.id]?.containsKey(item.id) == true;

  /// 该会话是否有可用的暂停控制（逐文件下载或已接入暂停门的阶段流程）。
  bool sessionPausable(DownloadSession session) =>
      _gates.containsKey(session.id) || _sessionGates.containsKey(session.id);

  /// 会话当前是否处于暂停态：任一文件被暂停，或阶段会话门处于暂停。
  bool isSessionPaused(DownloadSession session) {
    final sg = _sessionGates[session.id];
    if (sg != null && sg.isPaused) return true;
    return session.items.any((i) => i.status == DownloadItemStatus.paused);
  }

  /// 单条暂停/恢复：切换状态并操作对应门。
  void togglePause(DownloadSession session, DownloadItem item) {
    if (!itemPausable(session, item)) return;
    registry.togglePause(session, item);
    final gate = _gates[session.id]?[item.id];
    if (item.status == DownloadItemStatus.paused) {
      gate?.pause();
    } else {
      gate?.resume();
    }
  }

  /// 整场会话暂停/继续：
  /// - 逐文件会话（下载管理/资源下载/整合包/补全）：暂停所有在跑/排队文件；
  /// - 阶段会话（原版安装/加载器/Java）：切换会话级暂停门。
  void toggleSessionPause(DownloadSession session) {
    final gates = _gates[session.id];
    if (gates != null && gates.isNotEmpty) {
      final anyPaused =
          session.items.any((i) => i.status == DownloadItemStatus.paused);
      for (final item in List<DownloadItem>.of(session.items)) {
        final g = gates[item.id];
        if (g == null) continue;
        if (!anyPaused) {
          if (item.status == DownloadItemStatus.running ||
              item.status == DownloadItemStatus.queued) {
            item.status = DownloadItemStatus.paused;
            g.pause();
          }
        } else if (item.status == DownloadItemStatus.paused) {
          item.status = DownloadItemStatus.running;
          g.resume();
        }
      }
      session.refreshStatus();
      registry.notifyNow();
      return;
    }
    final sg = _sessionGates.putIfAbsent(session.id, () => DownloadGate());
    if (sg.isPaused) {
      sg.resume();
    } else {
      sg.pause();
    }
    registry.notifyNow();
  }

  void cancelAll(DownloadSession session) {
    registry.cancelSession(session);
    _sessionGates[session.id]?.cancel();
    for (final g in _gates[session.id]?.values ?? const <DownloadGate>[]) {
      g.cancel();
    }
  }

  /// 取消所有在途/暂停中的会话（页面级取消按钮在暂停态也要能解开暂停门）。
  void cancelAllActive() {
    for (final s in List<DownloadSession>.of(registry.active)) {
      cancelAll(s);
    }
  }

  /// 会话 id → 各文件门。UI 关页后仍可 Mesh 恢复，不随 widget 销毁。
  final Map<String, Map<String, DownloadGate>> _gates = {};

  /// 阶段型会话 id → 整场暂停门。
  final Map<String, DownloadGate> _sessionGates = {};

  DownloadGate gateFor(DownloadSession session, DownloadItem item) =>
      _gates.putIfAbsent(session.id, () => {})[item.id] ??= DownloadGate();
}

String lastPathPart(String path) {
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? path : parts.last;
}
