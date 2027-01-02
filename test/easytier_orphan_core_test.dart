import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart';

void main() {
  const portal = '127.0.0.1:15888';

  group('识别命令行里的 RPC 端口', () {
    test('标准参数命中', () {
      expect(
        EasyTierController.commandLineUsesRpcPortal(
          '"C:\\easytier-core.exe" -d --rpc-portal 127.0.0.1:15888 '
          '--hostname mc-workshop',
          portal,
        ),
        isTrue,
      );
    });

    test('带引号的值也命中', () {
      expect(
        EasyTierController.commandLineUsesRpcPortal(
          'easytier-core.exe --rpc-portal "127.0.0.1:15888" -d',
          portal,
        ),
        isTrue,
      );
    });

    test('不同 RPC 端口不算同一个 core', () {
      expect(
        EasyTierController.commandLineUsesRpcPortal(
          'easytier-core.exe --rpc-portal 127.0.0.1:15889',
          portal,
        ),
        isFalse,
      );
    });

    test('没有 --rpc-portal 参数不算', () {
      expect(
        EasyTierController.commandLineUsesRpcPortal(
          'easytier-core.exe --instance-name mc-15888 --hostname mc-workshop',
          portal,
        ),
        isFalse,
      );
    });
  });

  group('从进程列表 JSON 定位遗留 core', () {
    String jsonOf(List<Map<String, Object?>> rows) =>
        '[${rows.map((r) => '{"Name":${_q(r['Name'])},'
            '"ProcessId":${r['ProcessId']},'
            '"CommandLine":${_q(r['CommandLine'])}}').join(',')}]';

    test('多个进程时只认镜像名与端口都匹配的那个', () {
      final raw = jsonOf([
        {
          'Name': 'easytier-core.exe',
          'ProcessId': 111,
          'CommandLine': 'easytier-core.exe --rpc-portal 127.0.0.1:15889',
        },
        {
          'Name': 'java.exe',
          'ProcessId': 222,
          'CommandLine': 'java.exe --rpc-portal 127.0.0.1:15888',
        },
        {
          'Name': 'easytier-core.exe',
          'ProcessId': 46480,
          'CommandLine': 'easytier-core.exe --rpc-portal 127.0.0.1:15888 '
              '--hostname scaffolding-mc-server-50587',
        },
      ]);
      expect(EasyTierController.findCorePidInProcessJson(raw, portal), 46480);
    });

    test('单元素时 ConvertTo-Json 输出对象而非数组，也能解析', () {
      const raw = '{"Name":"easytier-core.exe","ProcessId":321,'
          '"CommandLine":"easytier-core.exe --rpc-portal 127.0.0.1:15888"}';
      expect(EasyTierController.findCorePidInProcessJson(raw, portal), 321);
    });

    test('字符串形式的 PID 也能解析', () {
      const raw = '[{"Name":"easytier-core.exe","ProcessId":"654",'
          '"CommandLine":"easytier-core.exe --rpc-portal 127.0.0.1:15888"}]';
      expect(EasyTierController.findCorePidInProcessJson(raw, portal), 654);
    });

    test('镜像名不符或端口不符都返回 null（不误杀用户的 EasyTier）', () {
      final otherName = jsonOf([
        {
          'Name': 'easy-tier-core.exe',
          'ProcessId': 1,
          'CommandLine': 'easy-tier-core.exe --rpc-portal 127.0.0.1:15888',
        },
      ]);
      final otherPort = jsonOf([
        {
          'Name': 'easytier-core.exe',
          'ProcessId': 2,
          'CommandLine': 'easytier-core.exe --rpc-portal 127.0.0.1:9000',
        },
      ]);
      expect(EasyTierController.findCorePidInProcessJson(otherName, portal),
          isNull);
      expect(EasyTierController.findCorePidInProcessJson(otherPort, portal),
          isNull);
    });

    test('空输出或坏 JSON 返回 null 而不是抛异常', () {
      expect(EasyTierController.findCorePidInProcessJson('', portal), isNull);
      expect(EasyTierController.findCorePidInProcessJson('not json', portal),
          isNull);
    });
  });

  group('提权看不到 CommandLine 时按节点信息认工坊实例', () {
    test('hostname mc-workshop 或 scaffolding-mc-server-* 命中', () {
      expect(
        EasyTierController.isWorkshopNodeJson(
          '{"hostname":"mc-workshop","config":"network_name = \\"my-net\\""}',
        ),
        isTrue,
      );
      expect(
        EasyTierController.isWorkshopNodeJson(
          '{"hostname":"scaffolding-mc-server-50587"}',
        ),
        isTrue,
      );
    });

    test('网络名前缀 scaffolding-mc- 命中', () {
      expect(
        EasyTierController.isWorkshopNodeJson(
          '{"hostname":"pc","config":"network_name = \\"scaffolding-mc-K2HN-TSYY\\""}',
        ),
        isTrue,
      );
    });

    test('用户自己开的 EasyTier 或坏 JSON 不命中', () {
      expect(
        EasyTierController.isWorkshopNodeJson(
          '{"hostname":"my-pc","config":"network_name = \\"my-home\\""}',
        ),
        isFalse,
      );
      expect(EasyTierController.isWorkshopNodeJson(''), isFalse);
      expect(EasyTierController.isWorkshopNodeJson('not json'), isFalse);
    });
  });

  group('退出房间定点清理 core', () {
    test('kill 脚本按 PID 结束并回传 taskkill 退出码，不按镜像名误杀', () {
      final script = EasyTierController.buildKillPidScript(46480);
      expect(script, contains("'/PID', '46480'"));
      expect(script, contains("'/F'"));
      expect(script, contains("'/T'"));
      expect(script, contains('exit \$proc.ExitCode'));
      expect(script, isNot(contains("'/IM'")));
    });
  });

  group('只清工坊自己的 core，不误杀用户 EasyTier', () {
    const workshop =
        '"C:\\Users\\asus\\AppData\\Local\\MCWorkshop\\easytier\\2.6.4\\'
        'easytier-core.exe" -d --network-name scaffolding-mc-91DJ-DV2P '
        '--network-secret FJSJ-E0CB --rpc-portal 127.0.0.1:15888 '
        '--hostname scaffolding-mc-server-50587';
    const userOwn =
        '"C:\\Program Files\\EasyTier\\easytier-core.exe" -d '
        '--network-name my-home --rpc-portal 127.0.0.1:15888 '
        '--hostname my-pc';

    test('工坊特征识别：网络名前缀 / hostname / 运行目录都算', () {
      expect(EasyTierController.isWorkshopCoreCommandLine(workshop), isTrue);
      expect(
        EasyTierController.isWorkshopCoreCommandLine(
          'easytier-core.exe --rpc-portal 127.0.0.1:15888 --hostname mc-workshop',
        ),
        isTrue,
      );
      expect(
        EasyTierController.isWorkshopCoreCommandLine(
          'easytier-core.exe --rpc-portal 127.0.0.1:15888 --hostname pc',
        ),
        isFalse,
      );
      expect(EasyTierController.isWorkshopCoreCommandLine(userOwn), isFalse);
    });

    test('同 RPC 端口下只命中有工坊特征的那个进程', () {
      final raw = '[{"Name":"easytier-core.exe","ProcessId":900,'
          '"CommandLine":${_q(userOwn)}},'
          '{"Name":"easytier-core.exe","ProcessId":46480,'
          '"CommandLine":${_q(workshop)}}]';
      expect(
        EasyTierController.findCorePidInProcessJson(
          raw,
          portal,
          requireWorkshopFeature: true,
        ),
        46480,
      );
    });

    test('只有用户自己的 EasyTier 时不返回 PID', () {
      final raw = '[{"Name":"easytier-core.exe","ProcessId":900,'
          '"CommandLine":${_q(userOwn)}}]';
      expect(
        EasyTierController.findCorePidInProcessJson(
          raw,
          portal,
          requireWorkshopFeature: true,
        ),
        isNull,
      );
    });

    test('宽松模式保持旧行为：只看镜像名与端口', () {
      final raw = '[{"Name":"easytier-core.exe","ProcessId":900,'
          '"CommandLine":${_q(userOwn)}}]';
      expect(EasyTierController.findCorePidInProcessJson(raw, portal), 900);
    });
  });
}

String _q(Object? v) =>
    '"${v.toString().replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
