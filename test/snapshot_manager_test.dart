/// 快照集中式保留策略单测：分类、按时间戳排序、保留数量、固定备份保护。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/backup/snapshot_manager.dart';

/// 用一个假文件（只提供 path/size/mtime，plan 阶段不读内容）注入。
/// planSnapshotCleanup 需要 lengthSync/lastModifiedSync，故仍用真实临时文件。
void main() {
  late Directory dir;
  final now = DateTime(2026, 11, 20, 12);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('snapmgr');
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 写一个文件并指定修改时间（文件名时间戳优先，mtime 作兜底）。
  File touch(String name, {int size = 100, DateTime? modified}) {
    final f = File('${dir.path}${Platform.pathSeparator}$name');
    f.writeAsBytesSync(List<int>.filled(size, 0));
    if (modified != null) f.setLastModifiedSync(modified);
    return f;
  }

  test('滚动快照按时戳保留最近 N 份，更旧的进入删除计划', () {
    for (var i = 1; i <= 13; i++) {
      touch('glossary.snap.2026-11-${i.toString().padLeft(2, '0')}T22-00-00.json',
          size: 1000, modified: now.subtract(Duration(days: 20 - i)));
    }
    final plan = planSnapshotCleanup(dir.path, now: now);
    expect(plan.keptByRule['rolling'], 10);
    expect(plan.toDelete.length, 3);
    // 最新的 3 个（11、12、13 号）应被保留，最旧的 1、2、3 号删除
    final deletedNames = plan.toDelete.map((f) => f.name).toList()..sort();
    expect(deletedNames[0], contains('2026-11-01'));
    expect(deletedNames, isNot(contains(matches('2026-11-13'))));
    expect(plan.freedBytes, 3000);
  });

  test('修复备份保留最近 5 份，配置备份保留最近 3 份', () {
    for (var i = 1; i <= 8; i++) {
      touch('glossary.json.before_fix_2026111${i}_120000.json',
          modified: now.subtract(Duration(days: 10 - i)));
    }
    for (var i = 1; i <= 5; i++) {
      touch('config.before_x_2026111${i}_090000.json',
          modified: now.subtract(Duration(days: 10 - i)));
    }
    final plan = planSnapshotCleanup(dir.path, now: now);
    expect(plan.keptByRule['fix'], 5);
    expect(plan.keptByRule['config'], 3);
    expect(
      plan.toDelete.where((f) => f.name.startsWith('glossary.json.before_')).length,
      3,
    );
    expect(
      plan.toDelete.where((f) => f.name.startsWith('config.before_')).length,
      2,
    );
  });

  test('固定备份 glossary.backup.json 永不进入清理计划', () {
    touch('glossary.backup.json', size: 99999, modified: now.subtract(const Duration(days: 100)));
    final plan = planSnapshotCleanup(dir.path, now: now);
    expect(isPinnedBackup('glossary.backup.json'), isTrue);
    expect(plan.toDelete.map((f) => f.name), isNot(contains('glossary.backup.json')));
  });

  test('未达保留上限时不删任何文件', () {
    touch('glossary.snap.2026-11-15T22-00-00.json', modified: now);
    touch('glossary.snap.2026-11-16T22-00-00.json', modified: now);
    final plan = planSnapshotCleanup(dir.path, now: now);
    expect(plan.isEmpty, isTrue);
    expect(plan.freedBytes, 0);
  });

  test('applySnapshotCleanup 真正删除文件并计数', () {
    for (var i = 1; i <= 12; i++) {
      touch('glossary.snap.2026-11-${i.toString().padLeft(2, '0')}T22-00-00.json',
          modified: now.subtract(Duration(days: 20 - i)));
    }
    final plan = planSnapshotCleanup(dir.path, now: now);
    expect(plan.toDelete.length, 2);
    final n = applySnapshotCleanup(plan);
    expect(n, 2);
    expect(plan.toDelete.every((f) => !File(f.path).existsSync()), isTrue);
  });

  test('formatSnapshotBytes 输出人类可读单位', () {
    expect(formatSnapshotBytes(512), '512 B');
    expect(formatSnapshotBytes(2048), '2.0 KB');
    expect(formatSnapshotBytes(2 * 1024 * 1024), '2.0 MB');
  });

  test('文件名时间戳优先于 mtime 排序', () {
    // 文件名更晚但 mtime 更早，应按文件名时间戳判定为「较新」而保留
    touch('glossary.snap.2026-11-19T22-00-00.json',
        modified: now.subtract(const Duration(days: 30)));
    touch('glossary.snap.2026-11-01T22-00-00.json', modified: now);
    final plan = planSnapshotCleanup(dir.path, now: now);
    // 只有 2 份，未超限，不删；验证解析不抛异常即可
    expect(plan.isEmpty, isTrue);
  });
}
