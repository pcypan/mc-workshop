/// 整合包「一键汉化」流水线的阶段定义与进度展示逻辑。
///
/// 纯 Dart、无 Flutter 依赖，便于单测。流水线固定四步（PCL 式自动补下）：
///   ① 解包整合包 → ② 补下依赖与 Mod → ③ 扫描并汉化 → ④ 重打包
///
/// 每一步都有独立的进度区间（占整体进度的比例），子进度 [0,1] 映射成
/// 整体进度后驱动顶部总进度条；步骤状态（等待 / 进行中 / 完成 / 失败）
/// 由当前阶段与失败标记推导，驱动步骤条 UI。
library;

/// 一键汉化的四个步骤（顺序即执行顺序）。
enum PackPipelinePhase { unpack, fetch, localize, repack }

/// 步骤状态。
enum PackStepState { pending, running, done, failed }

/// 单个步骤的展示数据。
class PackStepView {
  const PackStepView({
    required this.phase,
    required this.title,
    required this.hint,
    required this.state,
    required this.progress,
    required this.detail,
  });

  final PackPipelinePhase phase;
  final String title;
  final String hint;
  final PackStepState state;

  /// 本步骤内部进度 0~1；等待为 0，完成为 1。
  final double progress;

  /// 本步骤当前细分动作说明（如「释放文件 12/300」）。
  final String detail;
}

/// 四步的静态定义：标题 + 一句话说明。
const List<({PackPipelinePhase phase, String title, String hint})>
    kPackPipelineStepDefs = [
  (
    phase: PackPipelinePhase.unpack,
    title: '解包整合包',
    hint: '读取 .mrpack / .zip，释放 Mod 与配置到工作目录',
  ),
  (
    phase: PackPipelinePhase.fetch,
    title: '补下依赖与 Mod',
    hint: '按清单自动下载 Minecraft / 加载器与缺失 Mod，可对照下方逐文件进度',
  ),
  (
    phase: PackPipelinePhase.localize,
    title: '扫描并汉化',
    hint: '扫描 Mod 语言文件、Patchouli 手册与 FTB 任务书并翻译',
  ),
  (
    phase: PackPipelinePhase.repack,
    title: '重打包',
    hint: '把译文打进整合包，生成可直接安装的产物',
  ),
];

/// 每步占整体进度的区间 [start, end]。
const Map<PackPipelinePhase, ({double start, double end})>
    kPackPhaseRanges = {
  PackPipelinePhase.unpack: (start: 0.0, end: 0.15),
  PackPipelinePhase.fetch: (start: 0.15, end: 0.45),
  PackPipelinePhase.localize: (start: 0.45, end: 0.9),
  PackPipelinePhase.repack: (start: 0.9, end: 1.0),
};

/// 把某步骤的内部进度 [0,1] 映射为整体进度。
double packPhaseToOverall(PackPipelinePhase phase, double ratio) {
  final r = kPackPhaseRanges[phase]!;
  final p = ratio.clamp(0.0, 1.0);
  return r.start + (r.end - r.start) * p;
}

/// 根据当前执行阶段推导某一步的状态。
///
/// - [finished] 为 true 时全部完成；
/// - [failedPhase] 命中的步骤标记失败，其后的步骤保持等待；
/// - 执行中的步骤标记 running，已越过的步骤标记 done，未到标记 pending。
PackStepState packStepState(
  PackPipelinePhase step,
  PackPipelinePhase? current, {
  bool finished = false,
  bool cancelled = false,
  PackPipelinePhase? failedPhase,
}) {
  if (finished) return PackStepState.done;
  if (failedPhase == step) {
    return cancelled ? PackStepState.pending : PackStepState.failed;
  }
  if (current == null) return PackStepState.pending;
  if (step.index < current.index) return PackStepState.done;
  if (step == current) return PackStepState.running;
  return PackStepState.pending;
}

/// 生成三步的展示数据。
///
/// [phaseProgress] 给出各步骤内部进度（缺项按 0/1 处理：已越过=1，未到=0），
/// [detail] 是当前步骤的细分说明，只挂在 running/failed 的那一步上。
List<PackStepView> buildPackStepViews({
  PackPipelinePhase? current,
  required Map<PackPipelinePhase, double> phaseProgress,
  String detail = '',
  bool finished = false,
  bool cancelled = false,
  PackPipelinePhase? failedPhase,
}) {
  return kPackPipelineStepDefs.map((def) {
    final state = packStepState(
      def.phase,
      current,
      finished: finished,
      cancelled: cancelled,
      failedPhase: failedPhase,
    );
    final p = phaseProgress[def.phase];
    final ratio = p ?? (state == PackStepState.done ? 1.0 : 0.0);
    final isCurrent = def.phase == current || def.phase == failedPhase;
    return PackStepView(
      phase: def.phase,
      title: def.title,
      hint: def.hint,
      state: state,
      progress: ratio.clamp(0.0, 1.0),
      detail: isCurrent && !finished ? detail : '',
    );
  }).toList(growable: false);
}
