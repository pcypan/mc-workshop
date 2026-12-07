/// 实例目录判定：`…/versions` 是「放各个包根的父目录」，既不是游戏根也不是
/// 实例目录。汉化页的补依赖 / 导出都以实例目录为单位，误用它会在 versions 里
/// 长出 assets、libraries、versions 三份孤儿目录。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';

void main() {
  test('versions 目录能被识别（两种分隔符、大小写不敏感、容忍尾斜杠）', () {
    expect(isVersionsDirPath(r'D:\MC 模组工坊\.minecraft\versions'), isTrue);
    expect(isVersionsDirPath('D:/MC/.minecraft/Versions/'), isTrue);
  });

  test('游戏根与实例目录不算 versions 目录', () {
    expect(isVersionsDirPath(r'D:\MC 模组工坊\.minecraft'), isFalse);
    expect(
      isVersionsDirPath(r'D:\MC 模组工坊\.minecraft\versions\26.3'),
      isFalse,
    );
    expect(isVersionsDirPath(''), isFalse);
  });

  group('defaultWorkDirFor', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('workdir_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('有当前实例就用实例目录', () {
      final sep = Platform.pathSeparator;
      final root = [tmp.path, '.minecraft'].join(sep);
      final inst = [root, 'versions', '26.3'].join(sep);
      Directory(inst).createSync(recursive: true);
      expect(defaultWorkDirFor(root, '26.3'), inst);
    });

    test('实例不存在时退回游戏根，不返回 versions 父目录', () {
      final sep = Platform.pathSeparator;
      final root = [tmp.path, '.minecraft'].join(sep);
      Directory(root).createSync(recursive: true);
      final d = defaultWorkDirFor(root, '已删除的实例');
      expect(d, root);
      expect(isVersionsDirPath(d), isFalse);
    });

    test('没有游戏目录时用 fallback', () {
      expect(defaultWorkDirFor('', '', fallback: r'D:\fallback'), r'D:\fallback');
    });
  });
}
