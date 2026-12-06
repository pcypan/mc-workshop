// EasyTier 运行目录（ASCII 安全路径）与旧位置迁移的测试。
//
// 背景：二进制放在含中文的安装目录下时，提权启动 core 会随机失败——
// 进程不出现或起来几秒就消失，TUN 网卡建不出来，虚拟 IP 拿不到。
// 这里锁住「换目录 + 一次性迁移」的行为，避免以后被顺手改回去。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart';

String _p(String a, String b) => '$a${Platform.pathSeparator}$b';

void main() {
  group('easyTierRunRoot', () {
    test('LOCALAPPDATA 是 ASCII 时用它', () {
      const env = {
        'LOCALAPPDATA': r'C:\Users\asus\AppData\Local',
        'ProgramData': r'C:\ProgramData',
      };
      expect(
        easyTierRunRoot(env: env),
        r'C:\Users\asus\AppData\Local\MCWorkshop',
      );
    });

    test('LOCALAPPDATA 含中文时退到 ProgramData', () {
      const env = {
        'LOCALAPPDATA': r'C:\Users\张三\AppData\Local',
        'ProgramData': r'C:\ProgramData',
      };
      expect(easyTierRunRoot(env: env), r'C:\ProgramData\MCWorkshop');
    });

    test('两个候选都含中文时返回空串（调用方回退原目录）', () {
      const env = {
        'LOCALAPPDATA': r'C:\用户\AppData\Local',
        'ProgramData': r'C:\程序数据',
      };
      expect(easyTierRunRoot(env: env), '');
    });

    test('环境变量缺失时返回空串', () {
      expect(easyTierRunRoot(env: const {}), '');
    });

    test('只有 ProgramData 可用时用它', () {
      const env = {'ProgramData': r'C:\ProgramData'};
      expect(easyTierRunRoot(env: env), r'C:\ProgramData\MCWorkshop');
    });

    test('数据目录本身是 ASCII 时不换目录', () {
      const env = {'LOCALAPPDATA': r'C:\Users\asus\AppData\Local'};
      expect(easyTierRunRoot(dataDir: r'D:\MCWorkshop\userdata', env: env), '');
    });

    test('数据目录含中文时才换到 ASCII 路径', () {
      const env = {'LOCALAPPDATA': r'C:\Users\asus\AppData\Local'};
      expect(
        easyTierRunRoot(dataDir: 'D:\\MC 汉化启动器\\userdata', env: env),
        r'C:\Users\asus\AppData\Local\MCWorkshop',
      );
    });
  });

  group('EasyTierBinaryRepo 运行目录', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('et_runroot_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    void writeFiles(String dir) {
      for (final name in kEasyTierRequiredFiles) {
        File(_p(dir, name))
          ..createSync(recursive: true)
          ..writeAsStringSync('stub');
      }
    }

    test('不传 runRoot 时行为与旧版一致（用 dataDir）', () {
      final dataDir = _p(tmp.path, 'data');
      final repo = EasyTierBinaryRepo(dataDir, bundledRoot: _p(tmp.path, 'b'));
      expect(repo.root, dataDir);
      expect(repo.versionDir, _p(_p(dataDir, 'easytier'), kEasyTierVersion));
      expect(repo.logDir, _p(_p(dataDir, 'easytier'), 'logs'));
    });

    test('传 runRoot 后二进制、zip、日志都落在 runRoot', () {
      final dataDir = _p(tmp.path, 'data');
      final runRoot = _p(tmp.path, 'run');
      final repo = EasyTierBinaryRepo(
        dataDir,
        bundledRoot: _p(tmp.path, 'b'),
        runRoot: runRoot,
      );
      expect(repo.root, runRoot);
      expect(repo.versionDir, _p(_p(runRoot, 'easytier'), kEasyTierVersion));
      expect(repo.corePath, endsWith('easytier-core.exe'));
      expect(repo.corePath, startsWith(runRoot));
      expect(repo.logDir, startsWith(runRoot));
      expect(repo.zipPath, startsWith(runRoot));
    });

    test('旧位置已有组件时自动迁移到 runRoot，不需要重下', () {
      final dataDir = _p(tmp.path, 'data');
      final runRoot = _p(tmp.path, 'run');
      writeFiles(_p(_p(dataDir, 'easytier'), kEasyTierVersion));

      final repo = EasyTierBinaryRepo(
        dataDir,
        bundledRoot: _p(tmp.path, 'b'),
        runRoot: runRoot,
      );
      final state = repo.inspect();

      expect(state.ready, isTrue);
      expect(state.directory, repo.versionDir);
      for (final name in kEasyTierRequiredFiles) {
        expect(File(_p(repo.versionDir, name)).existsSync(), isTrue,
            reason: '迁移后 $name 应存在');
      }
      // 旧目录保留（用户可能回退旧版本），只是不再使用。
      expect(Directory(repo.legacyVersionDir).existsSync(), isTrue);
    });

    test('新位置已就绪时不被旧位置覆盖', () {
      final dataDir = _p(tmp.path, 'data');
      final runRoot = _p(tmp.path, 'run');
      writeFiles(_p(_p(dataDir, 'easytier'), kEasyTierVersion));
      writeFiles(_p(_p(runRoot, 'easytier'), kEasyTierVersion));
      File(_p(_p(_p(runRoot, 'easytier'), kEasyTierVersion), 'easytier-core.exe'))
          .writeAsStringSync('new-build');

      final repo = EasyTierBinaryRepo(
        dataDir,
        bundledRoot: _p(tmp.path, 'b'),
        runRoot: runRoot,
      );
      repo.inspect();

      expect(
        File(_p(repo.versionDir, 'easytier-core.exe')).readAsStringSync(),
        'new-build',
      );
    });

    test('旧位置不完整时不迁移，仍判为未就绪', () {
      final dataDir = _p(tmp.path, 'data');
      final runRoot = _p(tmp.path, 'run');
      final legacy = _p(_p(dataDir, 'easytier'), kEasyTierVersion);
      Directory(legacy).createSync(recursive: true);
      File(_p(legacy, 'easytier-core.exe')).writeAsStringSync('stub');

      final repo = EasyTierBinaryRepo(
        dataDir,
        bundledRoot: _p(tmp.path, 'b'),
        runRoot: runRoot,
      );

      expect(repo.inspect().ready, isFalse);
    });

    test('迁移只搬必需文件，不搬历史残留', () {
      final dataDir = _p(tmp.path, 'data');
      final runRoot = _p(tmp.path, 'run');
      final legacy = _p(_p(dataDir, 'easytier'), kEasyTierVersion);
      writeFiles(legacy);
      File(_p(legacy, 'WinDivert64.sys')).writeAsStringSync('old');

      final repo = EasyTierBinaryRepo(
        dataDir,
        bundledRoot: _p(tmp.path, 'b'),
        runRoot: runRoot,
      );
      repo.inspect();

      expect(File(_p(repo.versionDir, 'WinDivert64.sys')).existsSync(), isFalse);
    });
  });
}
