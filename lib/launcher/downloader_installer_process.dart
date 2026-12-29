part of 'downloader.dart';

/// 把 installer 日志提炼成可操作的一句话。
///
/// Forge installer 启动时会先打印 7 行 Host 诊断，真正的失败原因在后面。
/// 旧代码取前 8 行，导致用户只看到 Host 列表、看不到原因（例如
/// "There is no minecraft launcher profile ... you need to run the launcher first"）。
/// 这里倒序找第一条真正的错误行，并附可操作提示。
String forgeInstallerFailure(String log, int exitCode) {
  final lines = log
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  // 从后往前找第一行"具体错误"语句，跳过 Host/JVM 诊断头与笼统收尾行。
  // Forge 日志末尾常有 "There was an error during installation" 这种无信息量的
  // 总结行，真正原因在它上面一行，不能拿总结行当原因。
  String? cause;
  for (var i = lines.length - 1; i >= 0; i--) {
    final l = lines[i];
    if (l.startsWith('Host:') ||
        l.startsWith('JVM info:') ||
        l.startsWith('Current Time:') ||
        l == 'java.net.preferIPv4Stack=true' ||
        l == 'There was an error during installation' ||
        l.startsWith('Target Directory:') ||
        l.startsWith('Data kindly mirrored')) {
      continue;
    }
    final lower = l.toLowerCase();
    if (lower.contains('exception') ||
        lower.contains('error') ||
        lower.contains('failed') ||
        lower.contains('unknown') ||
        lower.contains('need to') ||
        lower.contains('cannot') ||
        lower.contains('missing')) {
      cause = l;
      break;
    }
  }
  cause ??= lines.isEmpty ? '无输出' : lines.last;

  String hint = '';
  final lower = log.toLowerCase();
  if (lower.contains('you need to run the launcher first') ||
      lower.contains('no minecraft launcher profile')) {
    hint = '（游戏目录缺少官方启动器配置，请重试，工坊会自动补齐）';
  } else if (lower.contains('unrecognized option') ||
      lower.contains('could not find main class') ||
      lower.contains('unsupported class version')) {
    hint = '（Java 版本不兼容，试试 Java 17）';
  } else if (lower.contains('outofmemory') ||
      lower.contains('java heap space')) {
    hint = '（内存不足，重启工坊后重试）';
  } else if (lower.contains('accessdenied') ||
      lower.contains('permission denied')) {
    hint = '（文件被占用，关闭游戏与资源管理器后重试）';
  } else if (lower.contains('unknownhost') ||
      lower.contains('timeout') ||
      lower.contains('connect')) {
    hint = '（网络不通，Forge 安装器需要联网下载依赖，请检查代理或换网络）';
  }
  return '安装器退出码 $exitCode$hint：$cause';
}

/// 安装器进程连续多久没有任何输出就判定为挂死。
///
/// 实测常见挂法：Java 安装器连 maven.minecraftforge.net 的 TCP 已建立，
/// 但对方一个字节都不回；Java 默认没有读超时，[Process.run] 也没有超时，
/// 于是进程能 27 分钟零输出、CPU 几乎不动地一直挂着。安装器每做一个步骤
/// 都会往 stdout 打日志，超过这个时长完全无输出基本就是死连接。
const Duration installerIdleTimeout = Duration(minutes: 3);

/// 安装器无输出被终止时给用户看的原因。
String installerStalledMessage(Duration idle) =>
    '${idle.inMinutes > 0 ? '${idle.inMinutes} 分钟' : '${idle.inSeconds} 秒'}'
    '没有任何输出，安装器疑似网络挂死已终止（常见于连 maven.minecraftforge.net 卡住）；'
    '已下载的依赖会保留，直接重试即可';

/// [runInstallerProcess] 的结果。
class InstallerProcessResult {
  /// 进程退出码；被看门狗终止或读取不到时为 -1。
  final int exitCode;

  /// stdout + stderr 全文。
  final String log;

  /// 因长时间无输出被看门狗终止。
  final bool idleTimedOut;

  /// 被调用方取消。
  final bool cancelled;

  const InstallerProcessResult({
    required this.exitCode,
    required this.log,
    this.idleTimedOut = false,
    this.cancelled = false,
  });
}

/// 运行 Forge/NeoForge 安装器，带「无输出看门狗」与取消支持。
///
/// 与 [Process.run] 的区别：
/// - 持续收集 stdout/stderr，每收到一行就重新计时；
/// - 超过 [idleTimeout] 没有任何输出 → 杀掉进程并标记 [InstallerProcessResult.idleTimedOut]；
/// - [cancel] 返回 true → 杀掉进程并标记 cancelled。
Future<InstallerProcessResult> runInstallerProcess(
  String executable,
  List<String> args, {
  required String workingDirectory,
  Duration idleTimeout = installerIdleTimeout,
  bool Function()? cancel,
}) async {
  final proc = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
  );
  final buf = StringBuffer();
  final done = Completer<int>();
  var idleTimedOut = false;
  var cancelled = false;
  Timer? idleTimer;
  Timer? cancelTimer;
  Timer? killTimer;

  void killAndGuard() {
    proc.kill();
    // 个别情况下进程卡在内核态杀不掉：exitCode 永不完成会又把主流程挂住。
    // 兜底定时器要留句柄，进程正常退出后必须撤销，否则它会一直等到 5 秒
    // 才释放，或者在 done 已完成后重复 complete。
    killTimer?.cancel();
    killTimer = Timer(const Duration(seconds: 5), () {
      if (!done.isCompleted) done.complete(-1);
    });
  }

  void armIdle() {
    idleTimer?.cancel();
    idleTimer = Timer(idleTimeout, () {
      if (done.isCompleted) return;
      idleTimedOut = true;
      killAndGuard();
    });
  }

  final outDone = Completer<void>();
  final errDone = Completer<void>();
  // 流可能「先 onError 再 onDone」，直接 complete 会二次完成抛
  // StateError（且发生在 stream 回调里，没人接得住）。统一走幂等收尾。
  void finish(Completer<void> c) {
    if (!c.isCompleted) c.complete();
  }

  proc.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen((s) {
    buf.write(s);
    armIdle();
  }, onDone: () => finish(outDone), onError: (_) => finish(outDone));
  proc.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen((s) {
    buf.write(s);
    armIdle();
  }, onDone: () => finish(errDone), onError: (_) => finish(errDone));

  proc.exitCode.then((code) {
    if (!done.isCompleted) done.complete(code);
  });
  armIdle();
  if (cancel != null) {
    cancelTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (done.isCompleted) return;
      if (cancel.call()) {
        cancelled = true;
        killAndGuard();
      }
    });
  }

  var code = await done.future;
  idleTimer?.cancel();
  cancelTimer?.cancel();
  killTimer?.cancel();
  // 等输出流收尾，避免日志截断；被杀进程的管道可能迟迟不关，限时等待。
  try {
    await Future.wait([outDone.future, errDone.future])
        .timeout(const Duration(seconds: 3));
  } catch (_) {}
  if (idleTimedOut && code == 0) code = -1;
  return InstallerProcessResult(
    exitCode: cancelled || idleTimedOut ? -1 : code,
    log: buf.toString(),
    idleTimedOut: idleTimedOut,
    cancelled: cancelled,
  );
}

/// [resolveInstallerJava] 的结果。
///
/// 失败时也带上 [need] 与 [found]，报错文案能直接说清「需要几、本机只有几」，
/// 而不是把「没指定」和「版本不对」混成一句话。
class InstallerJava {
  /// 能跑 installer 的 java.exe；空串表示本机没有可用运行时。
  final String path;

  /// 按 MC 版本推荐的 Java 大版本。
  final int need;

  /// 本机探测到的版本描述（如 `Java 21.0.5`），仅用于提示。
  final List<String> found;

  const InstallerJava({
    required this.path,
    required this.need,
    required this.found,
  });

  bool get ok => path.isNotEmpty;
}

/// 决定用哪个 Java 跑 Forge/NeoForge installer。
///
/// 用户显式指定的路径优先；没指定（或指定文件已被删除）时按 MC 版本推荐的
/// 大版本自动探测本机运行时。这条兜底必须放在安装链路里：启动流程本来就会
/// 自己探测 Java，安装流程却要求「先去设置里选」，两边不对称，用户看到的就是
/// 「游戏能启动，装包却报缺 Java」。
Future<InstallerJava> resolveInstallerJava(
  String mcDir,
  String mcVersion,
  String javaPath, {
  /// 测试注入用：默认真实扫描本机。返回的列表按版本倒序。
  Future<List<JavaInfo>> Function()? probe,
}) async {
  final need = recommendedJavaMajor(mcVersion);
  final given = javaPath.trim();
  if (given.isNotEmpty && File(given).existsSync()) {
    return InstallerJava(path: given, need: need, found: const []);
  }

  List<JavaInfo> javas;
  try {
    javas = await (probe ??
        () => findJavaRuntimesInIsolate(minecraftDir: mcDir))();
  } catch (_) {
    // 探测失败按「没有」处理：报错已经能引导用户手动指定。
    javas = const [];
  }
  final found = [for (final j in javas) 'Java ${j.version}'];
  if (javas.isEmpty) return InstallerJava(path: '', need: need, found: found);

  // ① 精确匹配：1.20.1 → 17、1.16.5 → 8，这是 installer 最稳的组合。
  for (final j in javas) {
    if (j.major == need) {
      return InstallerJava(path: j.path, need: need, found: found);
    }
  }
  // ② 老版本 installer 只认 Java 8。没有 8 就用最小的大版本试一次
  //    （有 8 的机器在 ① 就返回了），失败时 installer 自身会报清晰错误。
  if (need <= 8) {
    final asc = [...javas]..sort((a, b) => a.major.compareTo(b.major));
    return InstallerJava(path: asc.first.path, need: need, found: found);
  }
  // ③ 新版本允许更高的 JDK（用 21 跑 17 的 installer 没问题），取最小的那个，
  //    避免动辄拉最新大版本。
  final newer = javas.where((j) => j.major > need).toList()
    ..sort((a, b) => a.major.compareTo(b.major));
  if (newer.isNotEmpty) {
    return InstallerJava(path: newer.first.path, need: need, found: found);
  }
  // ④ 只有更老的 JDK：跑 installer 必然崩在字节码版本上，
  //    不如明确报「版本不满足」，让用户去装对应 JDK。
  return InstallerJava(path: '', need: need, found: found);
}
