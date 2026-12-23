// 用真实上游签名 jar（Ding / ReAuth / ThaumcraftFix）做回归：
// 汉化链路必须「一个字节都不动它」，否则 1.12 Forge 抛指纹违规、Ding NPE 崩服。
//
// 样本路径不写死本机目录：通过环境变量 `MCW_SIGNED_JAR_SAMPLES`
// （多个路径用 `;` 分隔）提供；不设或路径不存在时整组跳过（不下载、不清空环境）。
// 这样 CI / 别的开发者机器上跑全量测试时不会因为「找不到 D:\ 下的 jar」而失败。
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/hardcoded_scan.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/modpack_hardcoded.dart';

/// 从环境变量取真实签名 jar 样本路径（`;` 分隔），不设则为空。
List<String> _samplePaths() {
  final raw = Platform.environment['MCW_SIGNED_JAR_SAMPLES'] ?? '';
  return raw
      .split(';')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
}

String sha1Of(String path) => sha1.convert(File(path).readAsBytesSync()).toString();

void main() {
  final existing = _samplePaths().where((p) => File(p).existsSync()).toList();

  test('样本 jar 确实带签名（前置条件）', () {
    if (existing.isEmpty) {
      markTestSkipped('未找到真实签名 jar 样本，跳过');
      return;
    }
    for (final p in existing) {
      expect(hasSignature(p), isTrue, reason: '$p 应是签名 jar');
    }
  });

  test('真实签名 jar：整合包硬编码阶段整包跳过，SHA1 不变、无 .disabled 备份', () async {
    if (existing.isEmpty) {
      markTestSkipped('未找到真实签名 jar 样本，跳过');
      return;
    }
    final tmp = Directory.systemTemp.createTempSync('real_sig_');
    try {
      final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
        ..createSync();
      final shas = <String, String>{};
      for (final src in existing) {
        final name = src.split(Platform.pathSeparator).last;
        final copy = '${mods.path}${Platform.pathSeparator}$name';
        File(src).copySync(copy);
        shas[name] = sha1Of(copy);
      }

      final r = await applyModpackHardcodedTexts(
        modsDir: mods.path,
        backend: (m) async => (
          {for (final k in m.keys) k: '测试译文'},
          <String>[]
        ),
      );

      expect(r.translated, 0, reason: '签名 jar 一条都不该写');
      expect(r.warnings.any((w) => w.contains('签名')), isTrue,
          reason: '应留下「已跳过」告警：${r.warnings}');
      shas.forEach((name, before) {
        expect(sha1Of('${mods.path}${Platform.pathSeparator}$name'), before,
            reason: '$name 必须逐字节不变');
        expect(
          File('${mods.path}${Platform.pathSeparator}$name.disabled')
              .existsSync(),
          isFalse,
          reason: '$name 不该产生备份（没写就不备份）',
        );
      });
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('真实签名 jar：硬编码回写被拒，SHA1 不变', () async {
    if (existing.isEmpty) {
      markTestSkipped('未找到真实签名 jar 样本，跳过');
      return;
    }
    final tmp = Directory.systemTemp.createTempSync('real_sig_hc_');
    try {
      final src = existing.first;
      final copy =
          '${tmp.path}${Platform.pathSeparator}${src.split(Platform.pathSeparator).last}';
      File(src).copySync(copy);
      final before = sha1Of(copy);

      final r = applyHardcodedRewrites(
        copy,
        [
          HardcodedHit(
            jarEntry: 'pack.mcmeta',
            kind: HardcodedKind.json,
            field: 'description',
            source: 'x',
            jsonPath: const ['pack', 'description'],
          ),
        ],
        const {'x': '演示'},
      );
      expect(r.ok, isFalse);
      expect(r.msg, contains('签名'));
      expect(sha1Of(copy), before);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
