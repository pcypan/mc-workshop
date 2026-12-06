/// 离线皮肤核心服务：皮肤库 CRUD + PNG 校验 + 内置本地 Yggdrasil 服务。
///
/// 设计对齐 HMCL 的 OfflineAccount + YggdrasilServer，但完全用 Dart 实现：
/// - 皮肤文件落在 `<dataDir>/skins/`，元数据在 `library.json`，纳入配置备份白名单。
/// - 启动时开一个仅监听 127.0.0.1 的随机端口 HTTP 服务，实现 Yggdrasil 最小路由；
///   游戏进程退出后立刻关闭，不留后台服务。
/// - profile textures 用内置固定 RSA 密钥对做 SHA1withRSA 签名（离线皮肤无安全需求，
///   固定密钥可接受；避免每次启动生成密钥的开销与不确定性）。
///
/// 纯逻辑（PNG 校验、库 CRUD、签名、元数据/响应构造）都是静态函数或可注入实例，
/// 单测不碰真实网络与磁盘。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';
import 'package:pointycastle/asn1.dart';

import '../core/http_client.dart' show newHttpClient;
import 'default_skin_assets.dart' show alexSkinBytes, steveSkinBytes;
import 'launch_plan.dart' show offlineUuid;

/// 内置固定 RSA 密钥对（2048 位，DER Base64）。
/// 生成方式：`openssl genrsa 2048` → `openssl rsa -outform DER -traditional | base64`。
/// 公钥本体是 X.509 SubjectPublicKeyInfo DER 的 Base64；下发 API root 时必须包成
/// PEM（带 BEGIN/END PUBLIC KEY 头尾）——authlib-injector 的 KeyUtils.decodePEMPublicKey
/// 要求 PEM 格式，直接给裸 Base64 会报 "Bad signature public key" 导致游戏崩溃。
const String kSkinPrivateKeyDerBase64 =
    'MIIEowIBAAKCAQEAtnocZubsizXB26qdSdaQ4X4otYLGb68okxQgFAH09Nd0nECzYAvWknFWX1e2R0RNltrvW+zFEq0CzcHsvwEEGBYVtK25RXL8ZBa3SDC+a5DWFph4pdlNbOa0qsd2qLEUVwUpwrxFXZTLY3Y82CCqXxKZUzhDwPGmKTq6xcHCss7niBzYHxckzRj9JGpDRsx33HfIzDkdjLSgycrOi/Qg0S8XYxf4+vGZ58CbfiZBTKgippLQBZe6sdubeviCroJS7i790us45WRlLpDJ2ZvE8rhlEqA6+MHuIv3W/LT5jmcUdmM4xyX78JE3jKnSg4H8rvlmZilWqsLlVmpFoA4kAQIDAQABAoIBABWFCMTGlqkuMaAHGsiNR4XIRo3Cups2OXSVoC4r3ZMNtmCtAq/LhZu8m6vfy2J+jCCZI4xK5neMNB3xhkraQvzXhz9zvhCSKHC3UG3GOIFf/IIqq2PHtj6nEIcUFzV6uK7bMDBuhUcC2ApGnz36euJ+bjA8ckUWr9AB7z/eLhNpvywr+ZLvFwMBmet6W6tb4z2w0N5yGRQab0delcKZbq+IbvT0+r3YN8pIeWjj2jqONTorFdFXOxmg7rPBP7IWtZ1BosdwwJz6yeAr38u00wVj38yE7PxT7WeIWM9P8Ydgv/w2vjCppyVcxiB2T/tdCSEBDWPx0LLal/y4tFnSrW8CgYEA4HeUnLJndVVgtiYTUodHqY1QncKdqIfWUeBw88QgsaGTrQloSeaEoVX6R4UpMoTZKFOP39g4x5qKZ1Td2+qbX8rd34gnqpYJsFGfw40TQX59kBm3H2VtyruC4eRPwG0q/3s9gFNwhfjWfL+QFuj0AdfcUBXj9RBGn9rHbhy+BR8CgYEA0Bx0/DZ9+FLLmIiUQbnaV45dpyw+YabxZXgU0SnRkev7rQkYY6jfPAByDrNwTH2+ICS6ix3iaPwqoeOmh8Mh5sde9mM+/dDBy3LUgczE+LOMIBkhrPb+BzDFEbasy6uwgeDzZMrqRTGofvlFjO76c5UT1TYA34qe+m7YKVjkkt8CgYEAsSdPP7hBlMXUNQ2p1El2Eme4RzoQibDjQe1b19djYi2+SiORjjmDVX1wsL90ey2D4aLJewXAEjByqQi+rFDlXV3TbBaeD7CoZuKUr5YIq3j0CiVxdDLtysHgkv1Iv/qoo8eVC1FPDj0MspnRU3N5GHdPplkQdxnoU0MsgEfo5EsCgYApRyuxBwHvakS1yYlWjA2RxkwvJ2hsKBfDX5EJd7j4r4zo4l/zDIDSvufgoJjKozo91+skQtYwqquuFqBmVz73Ll5YkpDg+TInL2yVHk+HYN2PVEzIqOjz9ilwfQJDF5fX+w1r1Y+oD9Ry8vBnptMIb+5SIPcFX9Juq+O2N8qGkwKBgEiwL72c7OWMiOO3rJG+HIsi9QvO/oj+7GU6QvQVvLUnm4VFnLz2Chcl8m1vK3KhuOxq3EcNEOc4X28lIrZLcLUAwnjQJ7/raErcCCmNAy7svbjF77HeXjT+nUmZGm5bHGODxuWgTUeOYjG2Kd6Zf22DChy0LdUIy0IupG058piv';

const String kSkinPublicKeyDerBase64 =
    'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAtnocZubsizXB26qdSdaQ4X4otYLGb68okxQgFAH09Nd0nECzYAvWknFWX1e2R0RNltrvW+zFEq0CzcHsvwEEGBYVtK25RXL8ZBa3SDC+a5DWFph4pdlNbOa0qsd2qLEUVwUpwrxFXZTLY3Y82CCqXxKZUzhDwPGmKTq6xcHCss7niBzYHxckzRj9JGpDRsx33HfIzDkdjLSgycrOi/Qg0S8XYxf4+vGZ58CbfiZBTKgippLQBZe6sdubeviCroJS7i790us45WRlLpDJ2ZvE8rhlEqA6+MHuIv3W/LT5jmcUdmM4xyX78JE3jKnSg4H8rvlmZilWqsLlVmpFoA4kAQIDAQAB';

/// authlib-injector 要求的 PEM 公钥：BEGIN/END 头尾 + 裸 Base64 内容。
/// 必须用它作为 API root 的 signaturePublickey（详见上方注释）。
const String kSkinPublicKeyPem =
    '-----BEGIN PUBLIC KEY-----\n$kSkinPublicKeyDerBase64\n-----END PUBLIC KEY-----';

/// 皮肤模型（textures metadata.model）。
enum SkinModel { classic, slim }

extension SkinModelX on SkinModel {
  /// 本地持久化值（library.json）：保持不变，兼容已落盘的旧库。
  String get wire => this == SkinModel.slim ? 'slim' : 'classic';
  String get label => this == SkinModel.slim ? 'Alex 模型' : 'Steve 模型';

  /// Yggdrasil textures metadata.model 的协议值。
  /// 规范只认 `slim`（Alex 细臂）与 `default`（Steve 宽臂）；`classic` 是
  /// 非协议值，客户端可能当未知模型处理导致皮肤不生效。
  String get textureModel => this == SkinModel.slim ? 'slim' : 'default';

  static SkinModel fromWire(String? v) =>
      v == 'slim' ? SkinModel.slim : SkinModel.classic;
}

/// 离线角色性别：男 → Steve（classic 模型），女 → Alex（slim 模型）。
/// 这既是默认皮肤选择，也是「皮肤与角色是否一致」的判定基准。
enum CharacterGender { male, female }

extension CharacterGenderX on CharacterGender {
  String get wire => this == CharacterGender.female ? 'female' : 'male';
  String get label => this == CharacterGender.female ? '女' : '男';

  /// 角色期望的皮肤模型：男 classic / 女 slim。
  SkinModel get expectedModel =>
      this == CharacterGender.female ? SkinModel.slim : SkinModel.classic;

  String get defaultSkinName =>
      this == CharacterGender.female ? 'Alex' : 'Steve';

  static CharacterGender fromWire(String? v) =>
      v == 'female' ? CharacterGender.female : CharacterGender.male;
}

/// 一次启动实际生效的皮肤来源。
///
/// - [entry]：皮肤库里选中的皮肤；为空表示用内置默认皮肤。
/// - [bytes]/[model]：真正交给 Yggdrasil 返回的纹理与模型。
/// - [mismatch]：玩家选了皮肤但与角色性别不一致，已回退到默认皮肤。
class EffectiveSkin {
  final SkinEntry? entry;
  final List<int> bytes;
  final SkinModel model;
  final bool mismatch;

  /// 随皮肤一起生效的披风 PNG 字节（64×32）；为空表示没有披风。
  final List<int>? capeBytes;

  const EffectiveSkin({
    this.entry,
    required this.bytes,
    required this.model,
    this.mismatch = false,
    this.capeBytes,
  });

  bool get isDefault => entry == null;
  String get displayName =>
      entry?.name ?? (model == SkinModel.slim ? 'Alex（默认）' : 'Steve（默认）');
}

/// 按角色性别解析实际生效皮肤。
///
/// 规则：
/// 1. 未选皮肤 → 男用 Steve、女用 Alex 内置默认皮肤；
/// 2. 选中皮肤的模型与角色性别一致 → 用该皮肤；
/// 3. 选中皮肤的模型与角色性别不一致 → 回退默认皮肤，并标记 [mismatch]。
EffectiveSkin resolveEffectiveSkin(
  CharacterGender gender,
  SkinEntry? current, {
  String currentPath = '',
}) {
  final expected = gender.expectedModel;
  if (current == null) {
    final bytes =
        gender == CharacterGender.female ? alexSkinBytes() : steveSkinBytes();
    return EffectiveSkin(bytes: bytes, model: expected);
  }
  final file = currentPath.isEmpty ? null : File(currentPath);
  final readable = file != null && file.existsSync();
  if (current.model == expected && readable) {
    // 披风是随皮肤一起的可选 PNG；文件丢失只降级为无披风，不影响皮肤本身。
    List<int>? capeBytes;
    final capeName = current.capeFileName;
    if (capeName.isNotEmpty) {
      final capeFile = File('${file.parent.path}${Platform.pathSeparator}$capeName');
      if (capeFile.existsSync()) capeBytes = capeFile.readAsBytesSync();
    }
    return EffectiveSkin(
      entry: current,
      bytes: file.readAsBytesSync(),
      model: current.model,
      capeBytes: capeBytes,
    );
  }
  // 不一致（或选中的文件已丢失）：回退到角色性别对应的默认皮肤。
  final bytes =
      gender == CharacterGender.female ? alexSkinBytes() : steveSkinBytes();
  return EffectiveSkin(
    bytes: bytes,
    model: expected,
    mismatch: current.model != expected,
  );
}

/// PNG 校验结果。
class SkinPngInfo {
  final int width;
  final int height;
  final SkinModel model;
  const SkinPngInfo({
    required this.width,
    required this.height,
    this.model = SkinModel.classic,
  });

  bool get valid => width == 64 && (height == 32 || height == 64 || height == 128);
}

/// 皮肤库里的一条记录。
class SkinEntry {
  final String id;
  final String name;
  final String fileName;
  final SkinModel model;
  final String source;

  /// 随皮肤一起保存的披风 PNG 文件名（空串表示无披风）。
  final String capeFileName;

  const SkinEntry({
    required this.id,
    required this.name,
    required this.fileName,
    required this.model,
    this.source = 'local',
    this.capeFileName = '',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'fileName': fileName,
        'model': model.wire,
        'source': source,
        'capeFileName': capeFileName,
      };

  factory SkinEntry.fromJson(Map<String, dynamic> j) => SkinEntry(
        id: (j['id'] as String?) ?? '',
        name: (j['name'] as String?) ?? '',
        fileName: (j['fileName'] as String?) ?? '',
        model: SkinModelX.fromWire(j['model'] as String?),
        source: (j['source'] as String?) ?? 'local',
        capeFileName: (j['capeFileName'] as String?) ?? '',
      );
}

/// 校验 PNG：文件头 + IHDR 尺寸，返回 [SkinPngInfo]；非法时抛 [FormatException]。
///
/// 模型从 [preferredModel] 入参决定（PNG 本身不编码 slim/classic，这是 textures
/// metadata 的事）；导入时由 UI 让用户选，默认 classic。
SkinPngInfo validateSkinPng(
  List<int> bytes, {
  SkinModel preferredModel = SkinModel.classic,
}) {
  const sig = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < 24) throw const FormatException('文件过小，不是有效 PNG');
  for (var i = 0; i < sig.length; i++) {
    if (bytes[i] != sig[i]) throw const FormatException('不是 PNG 文件');
  }
  if (ascii.decode(bytes.sublist(12, 16)) != 'IHDR') {
    throw const FormatException('PNG 缺少 IHDR 块');
  }
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  final w = data.getUint32(16, Endian.big);
  final h = data.getUint32(20, Endian.big);
  final info = SkinPngInfo(width: w, height: h, model: preferredModel);
  if (!info.valid) {
    throw FormatException('皮肤尺寸必须是 64×32 / 64×64 / 64×128，当前是 $w×$h');
  }
  return info;
}

/// 校验披风 PNG：必须 64×32（Java 版披风纹理尺寸）。
void validateCapePng(List<int> bytes) {
  const sig = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < 24) throw const FormatException('披风文件过小');
  for (var i = 0; i < sig.length; i++) {
    if (bytes[i] != sig[i]) throw const FormatException('披风不是 PNG 文件');
  }
  if (ascii.decode(bytes.sublist(12, 16)) != 'IHDR') {
    throw const FormatException('披风 PNG 缺少 IHDR 块');
  }
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  final w = data.getUint32(16, Endian.big);
  final h = data.getUint32(20, Endian.big);
  if (w != 64 || h != 32) {
    throw FormatException('披风尺寸必须是 64×32，当前是 $w×$h');
  }
}

/// 从字节构造 Yggdrasil profile 响应里的 textures property（未签名 value）。
String buildTexturesJson({
  required String skinHash,
  required String apiRoot,
  SkinModel model = SkinModel.classic,
  String? capeHash,
  String? profileId,
  String? profileName,
}) {
  final texture = <String, dynamic>{
    'SKIN': {
      'url': '$apiRoot/textures/$skinHash',
      // 协议只认 default/slim，不能用本地持久化值 classic。
      'metadata': {'model': model.textureModel},
    },
  };
  if (capeHash != null && capeHash.isNotEmpty) {
    texture['CAPE'] = {'url': '$apiRoot/textures/$capeHash'};
  }
  final payload = <String, dynamic>{
    'timestamp': DateTime.now().millisecondsSinceEpoch,
    'textures': texture,
  };
  // profileId / profileName 是 textures payload 的可选标准字段，部分客户端
  // 与服务端会校验它与 profile 响应一致；带上可最大化兼容性。
  if (profileId != null && profileId.isNotEmpty) payload['profileId'] = profileId;
  if (profileName != null && profileName.isNotEmpty) {
    payload['profileName'] = profileName;
  }
  return jsonEncode(payload);
}

/// 解析 PKCS#1 DER 私钥（openssl rsa -outform DER -traditional 产物）。
RSAPrivateKey parseSkinPrivateKey(String derBase64) {
  final parser = ASN1Parser(base64.decode(derBase64));
  final seq = parser.nextObject() as ASN1Sequence;
  final ints = (seq.elements ?? <ASN1Object>[])
      .whereType<ASN1Integer>()
      .map((e) => e.integer!)
      .toList();
  if (ints.length < 9) throw const FormatException('RSA 私钥结构不完整');
  // PKCS#1 顺序：version, n, e, d, p, q, dP, dQ, qInv；pointycastle 只需 n/d/p/q。
  return RSAPrivateKey(ints[1], ints[3], ints[4], ints[5]);
}

/// 用内置 RSA 私钥对 [value]（Base64 的 textures JSON 字符串）签名，返回 Base64 签名。
/// 对应 authlib-injector 的 SHA1withRSA 验签（RSASigner.generateSignature 返回 RSASignature）。
String signTextures(String value) {
  final priv = parseSkinPrivateKey(kSkinPrivateKeyDerBase64);
  final signer = Signer('SHA-1/RSA')
    ..init(true, PrivateKeyParameter<RSAPrivateKey>(priv));
  final sig = signer.generateSignature(utf8.encode(value)) as RSASignature;
  return base64.encode(sig.bytes);
}

/// 构造 API root 元数据 JSON（prefetched 与 GET / 共用）。
String buildApiRootMetadata() => jsonEncode({
      'meta': {
        'serverName': 'MC 汉化启动器',
        'implementationName': 'MCWorkshopOfflineSkin',
        'implementationVersion': '1.0',
        'feature': {'non_email_login': true},
      },
      'skinDomains': ['127.0.0.1', 'localhost'],
      'signaturePublickey': kSkinPublicKeyPem,
    });

/// 构造 profile 响应（properties 带签名）。
/// 同时用于 `/sessionserver/session/minecraft/profile/{uuid}` 与
/// `/sessionserver/session/minecraft/hasJoined`：两者都要求返回带签名
/// textures 属性的完整 profile，否则联机时其他玩家看不到皮肤。
String buildProfileJson({
  required String username,
  required String texturesValue,
  required String signature,
}) =>
    jsonEncode({
      'id': offlineUuid(username).replaceAll('-', ''),
      'name': username,
      'properties': [
        {'name': 'textures', 'value': texturesValue, 'signature': signature},
      ],
    });

/// 由生效皮肤构造带签名的 textures property（value + signature）。
/// profile 与 hasJoined 两个端点共用，确保下发的纹理与签名完全一致。
({String value, String signature}) buildSignedTexturesProperty({
  required EffectiveSkin effective,
  required String apiRoot,
  required String username,
}) {
  final profileId = offlineUuid(username).replaceAll('-', '');
  final value = base64.encode(utf8.encode(buildTexturesJson(
    skinHash: skinHash(effective.bytes),
    apiRoot: apiRoot,
    model: effective.model,
    capeHash: effective.capeBytes != null && effective.capeBytes!.isNotEmpty
        ? skinHash(effective.capeBytes!)
        : null,
    profileId: profileId,
    profileName: username,
  )));
  return (value: value, signature: signTextures(value));
}

/// 构造 textures 文件的 sha256 文件名（用于 URL 去重与缓存）。
String skinHash(List<int> bytes) => sha256.convert(bytes).toString();

/// 皮肤库（落盘 CRUD）。所有写操作先校验，失败不留残文件。
class SkinLibrary {
  final String rootDir;
  final Map<String, SkinEntry> _entries = {};
  String _currentId = '';

  /// 进程内共享实例：皮肤管理页与启动器读写同一份库，避免两份状态不一致。
  static SkinLibrary? _shared;
  static SkinLibrary shared(String dataDir) {
    final dir = '$dataDir${Platform.pathSeparator}skins';
    final s = _shared;
    if (s != null && s.rootDir == dir) return s;
    final next = SkinLibrary(dir);
    _shared = next;
    return next;
  }
  static void resetSharedForTesting() => _shared = null;

  SkinLibrary(this.rootDir);

  String get libraryPath => '$rootDir${Platform.pathSeparator}library.json';
  String get currentId => _currentId;
  SkinEntry? get current => _currentId.isEmpty ? null : _entries[_currentId];
  List<SkinEntry> get entries => List.unmodifiable(_entries.values);

  Future<void> load() async {
    _entries.clear();
    _currentId = '';
    final f = File(libraryPath);
    if (!f.existsSync()) return;
    try {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      final list = j['entries'];
      if (list is List) {
        for (final e in list) {
          if (e is! Map<String, dynamic>) continue;
          final entry = SkinEntry.fromJson(e);
          if (entry.id.isNotEmpty) _entries[entry.id] = entry;
        }
      }
      _currentId = (j['currentId'] as String?) ?? '';
      if (!_entries.containsKey(_currentId)) _currentId = '';
    } catch (_) {
      // 库元数据损坏时按空库处理，不让启动器打不开。
    }
  }

  Future<void> _save() async {
    final dir = Directory(rootDir)..createSync(recursive: true);
    final tmp = File('${dir.path}${Platform.pathSeparator}library.json.tmp');
    await tmp.writeAsString(jsonEncode({
      'version': 1,
      'currentId': _currentId,
      'entries': [for (final e in _entries.values) e.toJson()],
    }));
    if (File(libraryPath).existsSync()) await File(libraryPath).delete();
    await tmp.rename(libraryPath);
  }

  String _slug(String name) {
    final cleaned = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
    return cleaned.isEmpty ? 'skin' : cleaned;
  }

  String _uniqueName(String base) {
    var candidate = base;
    var i = 2;
    while (_entries.values.any((e) => e.fileName == candidate)) {
      candidate = '${base}_$i';
      i++;
    }
    return candidate;
  }

  /// 校验并导入一张皮肤 PNG。返回新条目。
  ///
  /// [capeBytes] 是可选的 64×32 披风 PNG，会与皮肤同目录保存，并在 Yggdrasil
  /// profile 里下发 CAPE.url。传入非法披风字节时忽略（不影响皮肤导入）。
  Future<SkinEntry> importBytes(
    List<int> bytes, {
    required String name,
    SkinModel model = SkinModel.classic,
    String source = 'local',
    List<int>? capeBytes,
  }) async {
    final info = validateSkinPng(bytes, preferredModel: model);
    final base = '${_slug(name)}.png';
    final fileName = _uniqueName(base);
    final dir = Directory(rootDir)..createSync(recursive: true);
    await File('${dir.path}${Platform.pathSeparator}$fileName').writeAsBytes(bytes);
    // 披风改名与皮肤同名（_<skinBase>_cape.png），随皮肤一起落盘。
    var capeFileName = '';
    if (capeBytes != null && capeBytes.isNotEmpty) {
      try {
        validateCapePng(capeBytes);
        capeFileName = '${fileName.replaceAll('.png', '')}_cape.png';
        await File('${dir.path}${Platform.pathSeparator}$capeFileName')
            .writeAsBytes(capeBytes);
      } catch (_) {
        capeFileName = '';
      }
    }
    final entry = SkinEntry(
      id: skinHash(bytes),
      name: name.trim().isEmpty ? base : name.trim(),
      fileName: fileName,
      model: info.model,
      source: source,
      capeFileName: capeFileName,
    );
    _entries[entry.id] = entry;
    await _save();
    return entry;
  }

  /// 从 URL 下载皮肤并导入。仅接受 2xx 响应。
  Future<SkinEntry> download(String url, {required String name}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isAbsolute || !['http', 'https'].contains(uri.scheme)) {
      throw const FormatException('请输入有效的 http(s) 图片地址');
    }
    final client = newHttpClient();
    try {
      final resp = await client.get(uri);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw FormatException('下载失败，HTTP ${resp.statusCode}');
      }
      return await importBytes(resp.bodyBytes, name: name, source: 'download');
    } finally {
      client.close();
    }
  }

  /// 给已有条目补挂披风（升级后内置清单新增披风时用）。
  ///
  /// 老版本可能已把同一张皮肤导入过库，当时清单没有 cape 字段；直接按 SHA
  /// 去重返回旧条目会永远没有披风。这里只补元数据和文件，不改皮肤本体。
  Future<void> attachCape(String id, String capeFileName) async {
    final e = _entries[id];
    if (e == null || capeFileName.isEmpty) return;
    _entries[id] = SkinEntry(
      id: e.id,
      name: e.name,
      fileName: e.fileName,
      model: e.model,
      source: e.source,
      capeFileName: capeFileName,
    );
    await _save();
  }

  /// 设为当前使用；[id] 为空表示还原默认（Steve/Alex）。
  Future<void> setCurrent(String id) async {
    if (id.isNotEmpty && !_entries.containsKey(id)) {
      throw ArgumentError('皮肤不存在：$id');
    }
    _currentId = id;
    await _save();
  }

  /// 删除皮肤；若正在使用则先还原默认。返回被删文件名。
  Future<String> delete(String id) async {
    final entry = _entries.remove(id);
    if (entry == null) throw ArgumentError('皮肤不存在：$id');
    if (_currentId == id) _currentId = '';
    await _save();
    final f = File('$rootDir${Platform.pathSeparator}${entry.fileName}');
    if (f.existsSync()) await f.delete();
    if (entry.capeFileName.isNotEmpty) {
      final capeFile =
          File('$rootDir${Platform.pathSeparator}${entry.capeFileName}');
      if (capeFile.existsSync()) await capeFile.delete();
    }
    return entry.fileName;
  }

  /// 当前生效皮肤的本地文件路径（无皮肤时返回空串）。
  String currentPath() {
    final e = current;
    if (e == null) return '';
    return '$rootDir${Platform.pathSeparator}${e.fileName}';
  }
}

/// 内置本地 Yggdrasil 服务。仅监听 127.0.0.1，端口随机。
class LocalYggdrasilServer {
  HttpServer? _server;
  final String username;
  final SkinLibrary library;
  final CharacterGender gender;

  /// 启动时预解析的生效皮肤；为空时按当前库状态实时解析。
  final EffectiveSkin? _effectiveOverride;

  String get apiRoot => _server == null ? '' : 'http://127.0.0.1:${_server!.port}';
  bool get running => _server != null;

  LocalYggdrasilServer({
    required this.username,
    required this.library,
    this.gender = CharacterGender.male,
    EffectiveSkin? effectiveSkin,
  }) : _effectiveOverride = effectiveSkin;

  EffectiveSkin _effective() =>
      _effectiveOverride ??
      resolveEffectiveSkin(
        gender,
        library.current,
        currentPath: library.currentPath(),
      );

  Future<String> start() async {
    if (_server != null) return apiRoot;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
    return apiRoot;
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    if (s != null) await s.close(force: true);
  }

  Future<void> _respond(HttpRequest req,
    String body, {
    int status = HttpStatus.ok,
    ContentType? contentType,
  }) async {
    req.response.statusCode = status;
    req.response.headers.contentType = contentType ?? ContentType.json;
    req.response.headers.add('Cache-Control', 'no-store');
    req.response.write(body);
    await req.response.close();
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      final path = req.uri.path;
      final root = apiRoot;
      if (path == '/' || path == '/api/yggdrasil' || path == '/api/yggdrasil/') {
        await _respond(req, buildApiRootMetadata());
        return;
      }
      if (path == '/sessionserver/session/minecraft/hasJoined') {
        // 离线账户不校验密码，按用户名匹配即通过。
        // 必须返回带签名 textures 属性的完整 profile：联机时服务端通过
        // hasJoined 拿到的 profile 会被用来显示该玩家的皮肤，空 properties
        // 会让其他玩家看到默认皮肤。
        final prop = buildSignedTexturesProperty(
          effective: _effective(),
          apiRoot: root,
          username: username,
        );
        await _respond(req, buildProfileJson(
          username: username,
          texturesValue: prop.value,
          signature: prop.signature,
        ));
        return;
      }
      final profileMatch = RegExp(
        r'^/sessionserver/session/minecraft/profile/([0-9a-fA-F-]+)$',
      ).firstMatch(path);
      if (profileMatch != null) {
        // 始终返回纹理：无皮肤时按角色性别返回内置 Steve/Alex，
        // 这样「选女用 Alex 皮肤」才生效（游戏内建默认是 Steve）。
        // 客户端通过 authlib-injector 主动请求此端点加载皮肤，签名必须用
        // 内置私钥对 value 做 SHA1withRSA，与根元数据公钥配对。
        final prop = buildSignedTexturesProperty(
          effective: _effective(),
          apiRoot: root,
          username: username,
        );
        await _respond(req, buildProfileJson(
          username: username,
          texturesValue: prop.value,
          signature: prop.signature,
        ));
        return;
      }
      final texMatch = RegExp(r'^/textures/([0-9a-fA-F]{64})$').firstMatch(path);
      if (texMatch != null) {
        final hash = texMatch.group(1)!;
        final eff = _effective();
        // 同时接受皮肤哈希与披风哈希；命中哪个就返回哪张 PNG。
        List<int>? payload;
        if (skinHash(eff.bytes) == hash) {
          payload = eff.bytes;
        } else {
          final cape = eff.capeBytes;
          if (cape != null && cape.isNotEmpty && skinHash(cape) == hash) {
            payload = cape;
          }
        }
        if (payload == null) {
          await _respond(req, '{}', status: HttpStatus.notFound);
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.parse('image/png');
        req.response.headers.add('Cache-Control', 'no-store');
        req.response.add(payload);
        await req.response.close();
        return;
      }
      await _respond(req, '{}', status: HttpStatus.notFound);
    } catch (e) {
      try {
        await _respond(req, jsonEncode({'error': e.toString()}),
            status: HttpStatus.internalServerError);
      } catch (_) {
        // 响应已关闭（如流式中途断开），忽略二次写入异常。
      }
    }
  }
}
