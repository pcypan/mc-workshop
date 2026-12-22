// 端到端冒烟：一键汉化 → 重打包 → 按第三方启动器的方式解包。
//
// 验的是「包内自带启用行」这条链路真的成立，而不是只验单元函数：
//   1. runModpackOneClickLocalize 在解包根写出 options.txt（含 file/<包>.zip）；
//   2. packModpack(kind: mrpack/curseforge) 把它放进 overrides/；
//   3. 解 overrides 到空目录（= Prism/HMCL/PCL 的安装动作）后，
//      options.txt 里确有启用行，且 resourcepacks/ 下确有那个 zip；
//   4. 流水线备份 *.mcworkshop.bak 不会被打进包里。
//
// 用法：dart run tool\pack_options_smoke.dart
// 退出码：0 全通过 / 1 有断言失败 / 2 环境异常
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';

const String _packName = 'MC汉化启动器_整合包汉化包.zip';
const String _zhKey = 'item.demo.stone';
const String _zhVal = '石头';

int _fail = 0;

void _check(String name, bool ok, [String detail = '']) {
  stdout.writeln('${ok ? 'PASS' : 'FAIL'}  $name${detail.isEmpty ? '' : '  ($detail)'}');
  if (!ok) _fail++;
}

/// 造一个最小 jar：语言文件 + mods.toml 描述（模组列表里显示的那段）。
void _writeJar(String path, Map<String, String> lang) {
  final a = Archive()
    ..addFile(ArchiveFile.string('assets/demo/lang/en_us.json', jsonEncode(lang)))
    ..addFile(ArchiveFile.string(
      'META-INF/neoforge.mods.toml',
      'modLoader="javafml"\n[[mods]]\nmodId="demo"\n'
          'description="Adds stone blocks to the world"\n',
    ));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(a));
}

String _jarEntry(File jar, String name) {
  final f = ZipDecoder()
      .decodeBytes(jar.readAsBytesSync())
      .files
      .firstWhere((e) => e.name == name);
  return utf8.decode(f.content as List<int>);
}

Future<Directory> _makePack(String base, String tag) async {
  final root = Directory('$base${Platform.pathSeparator}$tag')..createSync(recursive: true);
  _writeJar('${root.path}${Platform.pathSeparator}mods${Platform.pathSeparator}demo.jar',
      {_zhKey: 'Stone'});
  // 作者 overrides 带来的 options.txt：有别的设置、有作者自己的包，但没有我们的。
  File('${root.path}${Platform.pathSeparator}options.txt').writeAsStringSync(
    'fullscreen:false\r\nlang:en_us\r\n'
    'resourcePacks:["vanilla","file/作者自带UI.zip"]\r\n',
  );
  return root;
}

Future<void> _oneClick(String root) async {
  final cfg = AppConfig(dataDir: '$root${Platform.pathSeparator}.cfg')
    ..useBuiltinGlossary = false;
  final r = await runModpackOneClickLocalize(
    cfg: cfg,
    unpackDir: root,
    gameVersion: '1.20.4',
    backend: (flat) async => (
      flat.map((k, v) => MapEntry(k, v == 'Stone' ? _zhVal : '译_$v')),
      const <String>[],
    ),
  );
  _check('一键汉化成功', r.ok, r.error ?? '');
  _check('至少译出 1 条', r.appliedKeys >= 1, '${r.appliedKeys}');
}

/// 解 overrides/（或完整包的根）到 [to]，模拟第三方启动器的安装动作。
void _extractOverrides(File packFile, Directory to, {required bool overrides}) {
  final arc = ZipDecoder().decodeBytes(packFile.readAsBytesSync());
  for (final f in arc.files) {
    if (!f.isFile) continue;
    var name = f.name;
    if (overrides) {
      const pre = 'overrides/';
      if (!name.startsWith(pre)) continue;
      name = name.substring(pre.length);
    }
    final out = File('${to.path}${Platform.pathSeparator}'
        '${name.replaceAll('/', Platform.pathSeparator)}');
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(f.content as List<int>);
  }
}

String _readOptions(Directory inst) =>
    File('${inst.path}${Platform.pathSeparator}options.txt').readAsStringSync();

Future<int> main() async {
  final base = Directory.systemTemp.createTempSync('mcw_pack_smoke_');
  try {
    for (final kind in ['mrpack', 'curseforge', 'zip']) {
      stdout.writeln('\n=== kind=$kind ===');
      final root = await _makePack(base.path, 'pack_$kind');
      await _oneClick(root.path);

      // 模组元数据文案：改的是 jar 内的 toml，资源包盖不到这一层。
      final modJar = File('${root.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}demo.jar');
      _check(
          '[$kind] 模组描述已译（jar 内 mods.toml）',
          _jarEntry(modJar, 'META-INF/neoforge.mods.toml')
              .contains('译_Adds stone blocks'));
      _check('[$kind] 改写前已备份原版 jar',
          File('${modJar.path}.disabled').existsSync());

      // 1) 解包根 options.txt 已被写入，且作者设置仍在。
      final opt = _readOptions(root);
      _check('[$kind] 解包根 options.txt 已启用汉化包',
          opt.contains('file/$_packName'));
      _check('[$kind] 作者设置未被改写',
          opt.contains('fullscreen:false') && opt.contains('lang:en_us'));
      _check('[$kind] 作者自带包仍在列表里', opt.contains('file/作者自带UI.zip'));

      // 2) 重打包。
      final out = File('${base.path}${Platform.pathSeparator}out_$kind.zip');
      // packModpack 返回 (产物路径, 说明)，路径为 null 才算失败。
      final (packedPath, msg) = await packModpack(
        root.path,
        out.path,
        kind: kind,
        cfFileNames: const {},
      );
      _check('[$kind] 重打包成功', packedPath != null, msg);
      if (!out.existsSync()) {
        _check('[$kind] 产出 zip 存在', false);
        continue;
      }

      final names = ZipDecoder()
          .decodeBytes(out.readAsBytesSync())
          .files
          .map((f) => f.name)
          .toList();
      final expectOptions = kind == 'zip' ? 'options.txt' : 'overrides/options.txt';
      final expectPack = kind == 'zip'
          ? 'resourcepacks/$_packName'
          : 'overrides/resourcepacks/$_packName';
      _check('[$kind] 包内含 $expectOptions', names.contains(expectOptions));
      _check('[$kind] 包内含 $expectPack', names.contains(expectPack));
      _check('[$kind] 流水线备份未进包',
          !names.any((n) => n.endsWith('.mcworkshop.bak')));
      _check('[$kind] 汉化备份 jar 未进包',
          !names.any((n) => n.endsWith('demo.jar.disabled')));

      // 3) 模拟第三方安装：只解 overrides（zip 完整包解全部）。
      final inst = Directory('${base.path}${Platform.pathSeparator}inst_$kind')
        ..createSync(recursive: true);
      _extractOverrides(out, inst, overrides: kind != 'zip');
      final instOpt = _readOptions(inst);
      _check('[$kind] 装完 options.txt 即含启用行（无需任何按钮）',
          instOpt.contains('file/$_packName'));
      _check(
          '[$kind] 启用行指向的包真的存在',
          File('${inst.path}${Platform.pathSeparator}resourcepacks'
                  '${Platform.pathSeparator}$_packName')
              .existsSync());
      final instJar = File(
          '${inst.path}${Platform.pathSeparator}mods${Platform.pathSeparator}demo.jar');
      _check(
          '[$kind] 装完模组描述是中文',
          instJar.existsSync() &&
              _jarEntry(instJar, 'META-INF/neoforge.mods.toml').contains('译_'));
      _check('[$kind] 汉化文本已进包（lang 译出）', () {
        final z = ZipDecoder().decodeBytes(
            File('${inst.path}${Platform.pathSeparator}resourcepacks'
                    '${Platform.pathSeparator}$_packName')
                .readAsBytesSync());
        final f = z.files
            .where((e) => e.name == 'assets/demo/lang/zh_cn.json')
            .firstOrNull;
        return f != null && utf8.decode(f.content as List<int>).contains(_zhVal);
      }());
    }

    stdout.writeln(_fail == 0 ? '\n全部通过（$_fail 个失败）' : '\n有 $_fail 个失败');
    return _fail == 0 ? 0 : 1;
  } catch (e, st) {
    stderr.writeln('异常：$e\n$st');
    return 2;
  } finally {
    try {
      base.deleteSync(recursive: true);
    } catch (_) {}
  }
}
