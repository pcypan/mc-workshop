import 'package:mc_localizer_flutter/core/modpack_pipeline_steps.dart';
import 'package:test/test.dart';

void main() {
  group('packPhaseToOverall 阶段进度映射到整体进度', () {
    test('解包阶段占 0~0.15', () {
      expect(packPhaseToOverall(PackPipelinePhase.unpack, 0), 0);
      expect(packPhaseToOverall(PackPipelinePhase.unpack, 0.5), closeTo(0.075, 1e-9));
      expect(packPhaseToOverall(PackPipelinePhase.unpack, 1), closeTo(0.15, 1e-9));
    });

    test('补下阶段占 0.15~0.45', () {
      expect(packPhaseToOverall(PackPipelinePhase.fetch, 0), closeTo(0.15, 1e-9));
      expect(packPhaseToOverall(PackPipelinePhase.fetch, 1), closeTo(0.45, 1e-9));
    });

    test('汉化阶段占 0.45~0.9', () {
      expect(packPhaseToOverall(PackPipelinePhase.localize, 0), closeTo(0.45, 1e-9));
      expect(packPhaseToOverall(PackPipelinePhase.localize, 1), closeTo(0.9, 1e-9));
    });

    test('重打包阶段占 0.9~1.0', () {
      expect(packPhaseToOverall(PackPipelinePhase.repack, 0), closeTo(0.9, 1e-9));
      expect(packPhaseToOverall(PackPipelinePhase.repack, 1), 1);
    });

    test('越界比率被夹在 0~1', () {
      expect(packPhaseToOverall(PackPipelinePhase.unpack, -1), 0);
      expect(packPhaseToOverall(PackPipelinePhase.repack, 2), 1);
    });
  });

  group('packStepState 步骤状态推导', () {
    test('未开始时全部等待', () {
      for (final p in PackPipelinePhase.values) {
        expect(packStepState(p, null), PackStepState.pending);
      }
    });

    test('进行到某步时：之前的完成、当前运行中、之后的等待', () {
      expect(
        packStepState(PackPipelinePhase.unpack, PackPipelinePhase.localize),
        PackStepState.done,
      );
      expect(
        packStepState(PackPipelinePhase.localize, PackPipelinePhase.localize),
        PackStepState.running,
      );
      expect(
        packStepState(PackPipelinePhase.repack, PackPipelinePhase.localize),
        PackStepState.pending,
      );
    });

    test('完成标记下全部完成', () {
      for (final p in PackPipelinePhase.values) {
        expect(packStepState(p, null, finished: true), PackStepState.done);
      }
    });

    test('失败阶段标记失败', () {
      expect(
        packStepState(
          PackPipelinePhase.localize,
          PackPipelinePhase.localize,
          failedPhase: PackPipelinePhase.localize,
        ),
        PackStepState.failed,
      );
    });

    test('取消时失败阶段退回等待', () {
      expect(
        packStepState(
          PackPipelinePhase.repack,
          PackPipelinePhase.repack,
          failedPhase: PackPipelinePhase.repack,
          cancelled: true,
        ),
        PackStepState.pending,
      );
    });
  });

  group('buildPackStepViews 四步展示数据', () {
    test('固定四步且顺序为解包→补下→汉化→重打包', () {
      final views = buildPackStepViews(
        current: PackPipelinePhase.unpack,
        phaseProgress: const {},
      );
      expect(views.length, 4);
      expect(views.map((v) => v.phase).toList(), PackPipelinePhase.values);
      expect(views[0].title, '解包整合包');
      expect(views[1].title, '补下依赖与 Mod');
      expect(views[3].title, '重打包');
    });

    test('当前步骤挂细分说明，其它步骤说明为空', () {
      final views = buildPackStepViews(
        current: PackPipelinePhase.localize,
        phaseProgress: const {PackPipelinePhase.localize: 0.4},
        detail: '翻译 40/100',
      );
      expect(views[0].detail, '');
      expect(views[2].detail, '翻译 40/100');
      expect(views[3].detail, '');
      expect(views[2].state, PackStepState.running);
      expect(views[2].progress, closeTo(0.4, 1e-9));
    });

    test('已完成步骤即使未给进度也视为 1', () {
      final views = buildPackStepViews(
        current: PackPipelinePhase.repack,
        phaseProgress: const {},
      );
      expect(views[0].state, PackStepState.done);
      expect(views[0].progress, 1);
      expect(views[1].progress, 1);
      expect(views[2].progress, 1);
      expect(views[3].progress, 0);
    });

    test('完成后全部状态为 done、无细分说明', () {
      final views = buildPackStepViews(
        current: null,
        phaseProgress: const {},
        detail: '旧的说明',
        finished: true,
      );
      expect(views.every((v) => v.state == PackStepState.done), isTrue);
      expect(views.every((v) => v.detail.isEmpty), isTrue);
    });
  });
}
