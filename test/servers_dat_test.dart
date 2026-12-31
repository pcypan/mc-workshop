/// servers.dat 服务器列表写入回归：房主世界必须出现在服务器列表最顶部，
/// 且不能破坏整合包自带的官方服务器条目与图标。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/servers_dat.dart';

List<Map<String, NbtValue>> _servers(Uint8List bytes) {
  final root = readServersDat(bytes);
  final list = (root['servers']!.value as NbtList).items;
  return list
      .map((e) => e.value as Map<String, NbtValue>)
      .toList(growable: false);
}

void main() {
  test('空列表写入房主条目到顶部', () {
    final bytes = upsertServerEntryBytes(
      null,
      name: 'MC汉化启动器 · 房主世界',
      hostPort: '10.126.126.1:52341',
    );
    final servers = _servers(bytes);
    expect(servers.length, 1);
    expect(servers.first['name']!.value, 'MC汉化启动器 · 房主世界');
    expect(servers.first['ip']!.value, '10.126.126.1:52341');
  });

  test('保留官方服务器全部字段，房主条目插到最顶部', () {
    final original = writeServersDat(<String, NbtValue>{
      'DataVersion': NbtValue(_intTag, 3465),
      'servers': NbtValue.list(_compoundTag, [
        NbtValue.compound(<String, NbtValue>{
          'name': NbtValue.string('DC - Cluck MC'),
          'ip': NbtValue.string('dc-beta.cluckmc.net'),
          'icon': NbtValue.string('iVBORw0KGgoAAAANSUhEUg=='),
          'hidden': NbtValue.byte(1),
        }),
        NbtValue.compound(<String, NbtValue>{
          'name': NbtValue.string('DC - Modded MC Server'),
          'ip': NbtValue.string('deceasedcraft.moddedmc.net'),
          'acceptTextures': NbtValue.byte(1),
        }),
      ]),
    });
    final bytes = upsertServerEntryBytes(
      original,
      name: 'MC汉化启动器 · 房主世界',
      hostPort: '10.126.126.1:25565',
    );
    final servers = _servers(bytes);
    expect(servers.map((e) => e['name']!.value).toList(), [
      'MC汉化启动器 · 房主世界',
      'DC - Cluck MC',
      'DC - Modded MC Server',
    ]);
    expect(servers[1]['icon']!.value, 'iVBORw0KGgoAAAANSUhEUg==');
    expect(servers[1]['hidden']!.value, 1);
    expect(servers[2]['acceptTextures']!.value, 1);

    final root = readServersDat(bytes);
    expect(root['DataVersion']!.value, 3465);
  });

  test('同名条目只保留一条、更新 IP 并移到顶部', () {
    var bytes = upsertServerEntryBytes(
      null,
      name: '其他服务器',
      hostPort: 'example.com:25565',
    );
    bytes = upsertServerEntryBytes(
      bytes,
      name: 'MC汉化启动器 · 房主世界',
      hostPort: '10.126.126.1:50001',
    );
    bytes = upsertServerEntryBytes(
      bytes,
      name: 'MC汉化启动器 · 房主世界',
      hostPort: '10.126.126.1:50002',
    );
    final servers = _servers(bytes);
    expect(servers.length, 2);
    expect(servers.first['ip']!.value, '10.126.126.1:50002');
    expect(servers.last['name']!.value, '其他服务器');
  });

  test('servers.dat 损坏时抛异常，不返回破坏后的数据', () {
    expect(
      () => upsertServerEntryBytes(
        Uint8List.fromList([0x01, 0x02, 0x03]),
        name: 'x',
        hostPort: '1.2.3.4:25565',
      ),
      throwsFormatException,
    );
  });

  test('真实整合包 servers.dat 能完整解析并保留全部官方服务器', () {
    const realPath =
        r'D:\MCWorkshop\.minecraft\versions\亡者之路 DeceasedCraft 5.11.22 联机包\servers.dat';
    final file = File(realPath);
    if (!file.existsSync()) {
      return; // CI 无本机整合包：跳过
    }
    final original = file.readAsBytesSync();
    final before = _servers(original);
    // 原样读入再原样写回必须逐字节一致：确保 NBT 编解码与 MC 原文件完全兼容，
    // 插入的新条目尾部结构同样合法。
    expect(writeServersDat(readServersDat(original)), original);
    final bytes = upsertServerEntryBytes(
      original,
      name: 'MC汉化启动器 · 房主世界',
      hostPort: '10.126.126.1:25565',
    );
    final after = _servers(bytes);
    // upsert 语义：同名旧条目先移除再插顶部。真实文件里若启动器已经写
    // 入过房主条目（跑过联机），长度不 +1，这里按有没有同名条目相对断言。
    final hadSameName = before.any(
      (e) => e['name']!.value == 'MC汉化启动器 · 房主世界',
    );
    expect(after.length, before.length + (hadSameName ? 0 : 1));
    expect(after.first['name']!.value, 'MC汉化启动器 · 房主世界');
    // 同名条目存在时 after[1] 是原来的第一条；不存在时原来的第一条
    // 整体后移到 after[1]（位置不会更靠后，因为只移除的是同名项）。
    final officialFirst = hadSameName
        ? before.firstWhere(
            (e) => e['name']!.value != 'MC汉化启动器 · 房主世界',
          )
        : before.first;
    expect(after[1]['name']!.value, officialFirst['name']!.value);
    if (officialFirst['icon'] != null) {
      expect(after[1]['icon']!.value, officialFirst['icon']!.value);
    }
  });

  test('文件版：不存在时创建，已存在时保留原条目', () {
    final dir = Directory.systemTemp.createTempSync('servers_dat_test_');
    try {
      final p = '${dir.path}${Platform.pathSeparator}servers.dat';
      upsertServerEntryFile(p, hostPort: '10.126.126.1:50001');
      upsertServerEntryFile(p, hostPort: '10.126.126.1:50002');
      final servers = _servers(File(p).readAsBytesSync());
      expect(servers.length, 1);
      expect(servers.first['ip']!.value, '10.126.126.1:50002');
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}

const int _intTag = 3;
const int _compoundTag = 10;