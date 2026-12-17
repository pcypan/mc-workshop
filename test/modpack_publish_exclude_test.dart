// 分享包「垃圾产物」剔除回归：
// 汉化流水线会在工作目录留下 *.bak / *.disabled / *.tmp_ds，原包若来自
// 玩过的游戏目录还会带 logs / saves / usercache.json。这些都不该进包。
//
// 覆盖：
// - 单元判定 isPackPublishExcludedDir / isPackPublishExcludedFile
// - zip 完整包与 mrpack 两种形态下的实际归档内容
// - 跳过数量进进度回调与返回消息
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_publish'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  Directory buildWorkDir() {
    final root = Directory(p('work'))..createSync();
    void put(String rel, [String body = 'x']) {
      final f = File('${root.path}${Platform.pathSeparator}'
          '${rel.replaceAll('/', Platform.pathSeparator)}');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(body);
    }

    // 应当保留
    put('mods/a.jar');
    // 作者/玩家刻意禁用的 Mod：不是流水线产物，必须原样带进包。
    put('mods/I18nUpdateMod-3.6.2-all.jar.disabled');
    put('config/a.cfg');
    put('config/ftbquests/quests/q.snbt');
    put('kubejs/server_scripts/s.js');
    put('shaderpacks/p.zip');
    put('options.txt');
    // 汉化中间产物
    put('config/ftbquests/quests/q.snbt.bak');
    put('kubejs/server_scripts/s.js.bak');
    put('assets/m/patchouli_books/b/en_us/zh_cn.json.bak');
    put('shaders/foo.lang.disabled');
    put('mods/a.jar.tmp_ds');
    // 原包带来的日志 / 截图 / 存档 / 账号缓存
    put('logs/latest.log');
    put('crash-reports/crash-1.txt');
    put('screenshots/s1.png');
    put('saves/新的世界/level.dat');
    put('local/some-cache.dat');
    put('usercache.json');
    put('servers.dat');
    put('launcher_profiles.json');
    put('launcher_accounts.json');
    return root;
  }

  Set<String> archiveNames(String path) {
    final archive = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
    return archive.files.where((f) => f.isFile).map((f) => f.name).toSet();
  }

  test('判定函数：目录只看顶层语义词，文件按后缀/名单', () {
    for (final d in ['logs', 'crash-reports', 'screenshots', 'saves', 'local']) {
      expect(isPackPublishExcludedDir(d), isTrue, reason: d);
    }
    expect(isPackPublishExcludedDir('mods'), isFalse);
    expect(isPackPublishExcludedDir('config'), isFalse);

    for (final f in [
      'a.jar.bak',
      'zh_cn.json.bak',
      'foo.lang.disabled',
      'a.jar.tmp_ds',
      'latest.log',
      'usercache.json',
      'servers.dat',
      'mods.zip',
    ]) {
      expect(isPackPublishExcludedFile(f), isTrue, reason: f);
    }
    expect(isPackPublishExcludedFile('a.jar'), isFalse);
    expect(isPackPublishExcludedFile('options.txt'), isFalse);
    expect(isPackPublishExcludedFile('q.snbt'), isFalse);

    // `.disabled` 分目录：mods 下是「刻意禁用的 Mod」必须保留，
    // 其它目录（config/shaderpacks）是流水线备份，仍要剔除。
    expect(
      isPackPublishExcludedFile('a.jar.disabled',
          packRelPath: 'mods/a.jar.disabled'),
      isFalse,
      reason: 'mods 下的禁用 Mod 必须保留',
    );
    expect(
      isPackPublishExcludedFile('I18nUpdateMod-3.6.2-all.jar.disabled',
          packRelPath: 'mods/I18nUpdateMod-3.6.2-all.jar.disabled'),
      isFalse,
    );
    expect(
      isPackPublishExcludedFile('foo.lang.disabled',
          packRelPath: 'shaderpacks/foo.lang.disabled'),
      isTrue,
      reason: '光影备份仍应剔除',
    );
    expect(
      isPackPublishExcludedFile('q.snbt.disabled',
          packRelPath: 'config/ftbquests/quests/q.snbt.disabled'),
      isTrue,
      reason: '任务书备份仍应剔除',
    );
    // 一级目录形式（清单在 MyPack/ 下）也要认出 mods。
    expect(
      isPackPublishExcludedFile('a.jar.disabled',
          packRelPath: 'MyPack/mods/a.jar.disabled'),
      isFalse,
    );
    // 只传文件名（旧调用口径）→ 维持「剔除」旧行为。
    expect(isPackPublishExcludedFile('a.jar.disabled'), isTrue);
  });

  test('完整包（zip）：备份、日志、存档、账号缓存都不进包', () async {
    final root = buildWorkDir();
    final out = p('full.zip');
    var skipped = 0;
    final (path, msg) = await packModpack(
      root.path,
      out,
      kind: 'zip',
      progressCb: (done, total, phase) {
        if (done == 0 && phase.contains('已跳过')) {
          skipped = int.parse(RegExp(r'已跳过 (\d+)').firstMatch(phase)![1]!);
        }
      },
    );
    expect(path, isNotNull, reason: msg);
    expect(skipped, greaterThanOrEqualTo(10), reason: msg);
    expect(msg, contains('已跳过'));

    final names = archiveNames(out);
    expect(names, contains('mods/a.jar'));
    expect(names, contains('config/a.cfg'));
    expect(names, contains('config/ftbquests/quests/q.snbt'));
    expect(names, contains('kubejs/server_scripts/s.js'));
    expect(names, contains('shaderpacks/p.zip'));
    expect(names, contains('options.txt'));
    // 刻意禁用的 Mod 必须随包带走（回归：曾被 .disabled 规则误删）。
    expect(names, contains('mods/I18nUpdateMod-3.6.2-all.jar.disabled'));

    for (final name in names) {
      expect(name.endsWith('.bak'), isFalse, reason: name);
      expect(name.endsWith('.tmp_ds'), isFalse, reason: name);
      // mods 下的 .disabled 例外，其余目录的仍要剔除。
      if (!name.startsWith('mods/')) {
        expect(name.endsWith('.disabled'), isFalse, reason: name);
      }
      expect(name.startsWith('logs/'), isFalse, reason: name);
      expect(name.startsWith('saves/'), isFalse, reason: name);
      expect(name.startsWith('screenshots/'), isFalse, reason: name);
      expect(name.startsWith('crash-reports/'), isFalse, reason: name);
    }
    expect(names, isNot(contains('usercache.json')));
    expect(names, isNot(contains('servers.dat')));
    expect(names, isNot(contains('launcher_profiles.json')));
    expect(names, isNot(contains('launcher_accounts.json')));
  });

  test('mrpack：内容落 overrides，中间产物同样被剔除', () async {
    final root = buildWorkDir();
    final out = p('pack.mrpack');
    final (path, msg) = await packModpack(root.path, out, kind: 'mrpack');
    expect(path, isNotNull, reason: msg);

    final names = archiveNames(out);
    expect(names, contains('modrinth.index.json'));
    expect(names, contains('overrides/mods/a.jar'));
    expect(names, contains('overrides/config/ftbquests/quests/q.snbt'));
    // mrpack 同样保留刻意禁用的 Mod。
    expect(
      names,
      contains('overrides/mods/I18nUpdateMod-3.6.2-all.jar.disabled'),
    );
    for (final name in names) {
      expect(name.endsWith('.bak'), isFalse, reason: name);
      expect(name.contains('/logs/'), isFalse, reason: name);
      expect(name.contains('/saves/'), isFalse, reason: name);
      // overrides/mods 下的 .disabled 例外。
      if (!name.contains('/mods/')) {
        expect(name.endsWith('.disabled'), isFalse, reason: name);
      }
    }
  });
}
