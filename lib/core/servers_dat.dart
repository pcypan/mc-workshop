/// 把联机房主世界写入实例的 `servers.dat`（多人游戏服务器列表）。
///
/// 背景：原版每次「对局域网开放」端口随机，房客端靠伪造 224.0.2.60:4445
/// LAN 广播让多人列表出现房主世界。但整合包（如 DeceasedCraft）自带几十个
/// 官方服务器条目，LAN 世界排在列表最底部；FancyMenu 等模组也可能接管
/// 多人界面，导致房主世界「广播发出去了但列表里看不到」。
///
/// 这里在房客点击「加入房主世界」时，直接把房主地址写到 `servers.dat` 的
/// `servers` 列表顶部（同名条目只保留一条并覆盖 IP），这样多人游戏界面
/// 一打开就能在服务器列表最上方看到并点击加入，不依赖 LAN 世界渲染。
///
/// `servers.dat` 是未压缩的 NBT 文件；这里实现一个只服务于 NBT 通用树的
/// 最小读写器，保留既有服务器的全部字段（图标、hidden 等），不认识的标签
/// 也原样写回。
library;

import 'dart:io';
import 'dart:typed_data';

import 'lan_announcer.dart' show kLanAnnouncerMotd;

/// 写入 `servers.dat` 的服务器条目默认名称（与 LAN 世界显示名一致）。
const String kLanServerListEntryName = kLanAnnouncerMotd;

const int _tagEnd = 0;
const int _tagByte = 1;
const int _tagShort = 2;
const int _tagInt = 3;
const int _tagLong = 4;
const int _tagFloat = 5;
const int _tagDouble = 6;
const int _tagByteArray = 7;
const int _tagString = 8;
const int _tagList = 9;
const int _tagCompound = 10;
const int _tagIntArray = 11;
const int _tagLongArray = 12;

/// 一个带类型标记的 NBT 值。
class NbtValue {
  const NbtValue(this.type, this.value);

  final int type;
  final Object? value;

  factory NbtValue.byte(int v) => NbtValue(_tagByte, v);
  factory NbtValue.string(String v) => NbtValue(_tagString, v);
  factory NbtValue.compound(Map<String, NbtValue> v) =>
      NbtValue(_tagCompound, v);
  factory NbtValue.list(int elementType, List<NbtValue> items) =>
      NbtValue(_tagList, NbtList(elementType, items));
}

class NbtList {
  NbtList(this.elementType, this.items);

  final int elementType;
  final List<NbtValue> items;
}

/// 解析 `servers.dat` 字节，返回根 Compound。
Map<String, NbtValue> readServersDat(Uint8List bytes) {
  final reader = _NbtReader(bytes);
  final type = reader.u8();
  if (type != _tagCompound) {
    throw const FormatException('servers.dat 根标签不是 Compound');
  }
  reader.readString(); // 根名称为空
  return reader.readCompoundPayload();
}

/// 序列化根 Compound 为 `servers.dat` 字节。
Uint8List writeServersDat(Map<String, NbtValue> root) {
  final writer = _NbtWriter();
  writer.u8(_tagCompound);
  writer.writeString('');
  writer.writeCompoundPayload(root);
  return writer.toBytes();
}

/// 在 `servers.dat` 字节里新增/更新一个服务器条目，返回新字节。
///
/// [existing] 为 null 或空时创建全新的服务器列表。既有条目全部保留；
/// 同名的旧条目会被移除，新条目固定插入到列表最顶部。
Uint8List upsertServerEntryBytes(
  Uint8List? existing, {
  required String name,
  required String hostPort,
}) {
  final root = existing == null || existing.isEmpty
      ? <String, NbtValue>{}
      : readServersDat(existing);

  final serversValue = root['servers'];
  NbtList servers;
  if (serversValue == null) {
    servers = NbtList(_tagCompound, <NbtValue>[]);
    root['servers'] = NbtValue(_tagList, servers);
  } else {
    final list = serversValue.value;
    if (serversValue.type != _tagList ||
        list is! NbtList ||
        list.elementType != _tagCompound) {
      throw const FormatException('servers.dat 的 servers 不是 Compound 列表');
    }
    servers = list;
  }

  // 去掉所有同名旧条目，保证同名只保留一条且位于顶部。
  servers.items.removeWhere((item) {
    final map = item.value;
    if (item.type != _tagCompound || map is! Map<String, NbtValue>) {
      return false;
    }
    return map['name']?.value == name;
  });

  final entry = <String, NbtValue>{
    'name': NbtValue.string(name),
    'ip': NbtValue.string(hostPort),
  };
  servers.items.insert(0, NbtValue.compound(entry));
  return writeServersDat(root);
}

/// 文件版：读取并更新 [serversDatPath]。文件不存在时新建。
///
/// 解析失败会抛异常，绝不覆盖损坏的原文件（调用方只记日志即可）。
void upsertServerEntryFile(
  String serversDatPath, {
  required String hostPort,
  String name = kLanServerListEntryName,
}) {
  final file = File(serversDatPath);
  Uint8List? existing;
  if (file.existsSync()) {
    existing = file.readAsBytesSync();
  }
  final bytes = upsertServerEntryBytes(
    existing,
    name: name,
    hostPort: hostPort,
  );
  final parent = file.parent;
  if (!parent.existsSync()) {
    parent.createSync(recursive: true);
  }
  // 先写临时文件再替换，避免中途失败留下半个 servers.dat。
  final tmp = File('$serversDatPath.tmp_$pid');
  tmp.writeAsBytesSync(bytes, flush: true);
  try {
    tmp.renameSync(serversDatPath);
  } catch (_) {
    // Windows 上目标存在时 rename 可能失败，退回直接覆盖写。
    try {
      tmp.deleteSync();
    } catch (_) {}
    file.writeAsBytesSync(bytes, flush: true);
  }
}

// ---------------------------------------------------------------------------
// 读取/序列化 helpers
// ---------------------------------------------------------------------------

class _NbtReader {
  _NbtReader(this.bytes) : data = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final ByteData data;
  int offset = 0;

  int u8() {
    _need(1);
    return bytes[offset++];
  }

  int i16() {
    _need(2);
    final v = data.getInt16(offset, Endian.big);
    offset += 2;
    return v;
  }

  int u16() {
    _need(2);
    final v = data.getUint16(offset, Endian.big);
    offset += 2;
    return v;
  }

  int i32() {
    _need(4);
    final v = data.getInt32(offset, Endian.big);
    offset += 4;
    return v;
  }

  int i64() {
    _need(8);
    final v = data.getInt64(offset, Endian.big);
    offset += 8;
    return v;
  }

  double f32() {
    _need(4);
    final v = data.getFloat32(offset, Endian.big);
    offset += 4;
    return v;
  }

  double f64() {
    _need(8);
    final v = data.getFloat64(offset, Endian.big);
    offset += 8;
    return v;
  }

  void _need(int n) {
    if (offset + n > bytes.length) {
      throw const FormatException('servers.dat 数据不完整');
    }
  }

  String readString() {
    final len = u16();
    _need(len);
    final codeUnits = <int>[];
    final end = offset + len;
    while (offset < end) {
      final b = bytes[offset++];
      if ((b & 0x80) == 0) {
        codeUnits.add(b);
      } else if ((b & 0xE0) == 0xC0) {
        if (offset >= end) throw const FormatException('NBT 字符串损坏');
        final b2 = bytes[offset++];
        codeUnits.add(((b & 0x1F) << 6) | (b2 & 0x3F));
      } else if ((b & 0xF0) == 0xE0) {
        if (offset + 1 >= end) throw const FormatException('NBT 字符串损坏');
        final b2 = bytes[offset++];
        final b3 = bytes[offset++];
        codeUnits.add(
          ((b & 0x0F) << 12) | ((b2 & 0x3F) << 6) | (b3 & 0x3F),
        );
      } else {
        throw const FormatException('NBT 字符串含非法 UTF-8 字节');
      }
    }
    return String.fromCharCodes(codeUnits);
  }

  Map<String, NbtValue> readCompoundPayload() {
    final out = <String, NbtValue>{};
    while (true) {
      final type = u8();
      if (type == _tagEnd) break;
      final name = readString();
      out[name] = NbtValue(type, readPayload(type));
    }
    return out;
  }

  Object? readPayload(int type) {
    switch (type) {
      case _tagByte:
        return u8();
      case _tagShort:
        return i16();
      case _tagInt:
        return i32();
      case _tagLong:
        return i64();
      case _tagFloat:
        return f32();
      case _tagDouble:
        return f64();
      case _tagByteArray:
        final len = i32();
        if (len < 0) throw const FormatException('NBT ByteArray 长度为负');
        _need(len);
        final out = Uint8List.fromList(bytes.sublist(offset, offset + len));
        offset += len;
        return out;
      case _tagString:
        return readString();
      case _tagList:
        final elementType = u8();
        final len = i32();
        if (len < 0) throw const FormatException('NBT List 长度为负');
        final items = <NbtValue>[];
        for (var i = 0; i < len; i++) {
          items.add(NbtValue(elementType, readPayload(elementType)));
        }
        return NbtList(elementType, items);
      case _tagCompound:
        return readCompoundPayload();
      case _tagIntArray:
        final len = i32();
        if (len < 0) throw const FormatException('NBT IntArray 长度为负');
        final out = <int>[];
        for (var i = 0; i < len; i++) {
          out.add(i32());
        }
        return out;
      case _tagLongArray:
        final len = i32();
        if (len < 0) throw const FormatException('NBT LongArray 长度为负');
        final out = <int>[];
        for (var i = 0; i < len; i++) {
          out.add(i64());
        }
        return out;
      default:
        throw FormatException('未知 NBT 标签类型 $type');
    }
  }
}

class _NbtWriter {
  final BytesBuilder _out = BytesBuilder(copy: false);

  void u8(int v) => _out.addByte(v & 0xFF);

  void i16(int v) {
    final b = ByteData(2)..setInt16(0, v, Endian.big);
    _out.add(b.buffer.asUint8List());
  }

  void i32(int v) {
    final b = ByteData(4)..setInt32(0, v, Endian.big);
    _out.add(b.buffer.asUint8List());
  }

  void i64(int v) {
    final b = ByteData(8)..setInt64(0, v, Endian.big);
    _out.add(b.buffer.asUint8List());
  }

  void f32(double v) {
    final b = ByteData(4)..setFloat32(0, v, Endian.big);
    _out.add(b.buffer.asUint8List());
  }

  void f64(double v) {
    final b = ByteData(8)..setFloat64(0, v, Endian.big);
    _out.add(b.buffer.asUint8List());
  }

  void writeString(String s) {
    final units = s.codeUnits;
    final encoded = BytesBuilder(copy: false);
    for (final cu in units) {
      if (cu >= 0x0001 && cu <= 0x007F) {
        encoded.addByte(cu);
      } else if (cu <= 0x07FF) {
        encoded.addByte(0xC0 | (cu >> 6));
        encoded.addByte(0x80 | (cu & 0x3F));
      } else {
        encoded.addByte(0xE0 | (cu >> 12));
        encoded.addByte(0x80 | ((cu >> 6) & 0x3F));
        encoded.addByte(0x80 | (cu & 0x3F));
      }
    }
    final bytes = encoded.toBytes();
    if (bytes.length > 0xFFFF) {
      throw const FormatException('NBT 字符串超过 65535 字节');
    }
    i16(bytes.length);
    _out.add(bytes);
  }

  void writeCompoundPayload(Map<String, NbtValue> map) {
    map.forEach((name, value) {
      u8(value.type);
      writeString(name);
      writePayload(value.type, value.value);
    });
    u8(_tagEnd);
  }

  void writePayload(int type, Object? value) {
    switch (type) {
      case _tagByte:
        u8((value as int?) ?? 0);
      case _tagShort:
        i16((value as int?) ?? 0);
      case _tagInt:
        i32((value as int?) ?? 0);
      case _tagLong:
        i64((value as int?) ?? 0);
      case _tagFloat:
        f32((value as num?)?.toDouble() ?? 0);
      case _tagDouble:
        f64((value as num?)?.toDouble() ?? 0);
      case _tagByteArray:
        final arr = value as Uint8List? ?? Uint8List(0);
        i32(arr.length);
        _out.add(arr);
      case _tagString:
        writeString(value as String? ?? '');
      case _tagList:
        final list = value as NbtList? ?? NbtList(_tagEnd, const []);
        u8(list.elementType);
        i32(list.items.length);
        for (final item in list.items) {
          writePayload(list.elementType, item.value);
        }
      case _tagCompound:
        writeCompoundPayload(
          (value as Map<String, NbtValue>?) ?? const <String, NbtValue>{},
        );
      case _tagIntArray:
        final arr = (value as List<int>?) ?? const <int>[];
        i32(arr.length);
        for (final v in arr) {
          i32(v);
        }
      case _tagLongArray:
        final arr = (value as List<int>?) ?? const <int>[];
        i32(arr.length);
        for (final v in arr) {
          i64(v);
        }
      default:
        throw FormatException('未知 NBT 标签类型 $type');
    }
  }

  Uint8List toBytes() => _out.toBytes();
}