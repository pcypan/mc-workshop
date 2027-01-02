// 配置模型、目录清理与皮肤模型重置记录。
// part of 同一 library：共享 app_config.dart 的 import 与私有符号，行为不变。
part of 'app_config.dart';

/// 与 pubspec.yaml 的 version 保持一致（标题栏徽标 / 诊断信息用）。
const String kAppVersionShort = '1.10.46';

/// 启动时路径归一化的结果（两步各自的改动条数）。
class PathNormalizeResult {
  final int relocated;
  final int dropped;
  const PathNormalizeResult(this.relocated, this.dropped);
  bool get changed => relocated > 0 || dropped > 0;
}

/// 旧空目录清理结果：被删的目录和原因日志。
class EmptyDirCleanupResult {
  final List<String> removed;
  final List<String> logs;
  const EmptyDirCleanupResult({this.removed = const [], this.logs = const []});
  bool get changed => removed.isNotEmpty;
}

/// 清理「已知旧空壳目录」。
///
/// 白名单式——只处理 [candidates] 里明确列出的旧路径，不递归删任意空目录。
/// 一个候选只有同时满足才删：
/// 1. 目录存在；
/// 2. 递归后 0 个文件（允许嵌套空子目录，一并删除）；
/// 3. [referencedPaths] 里没有任何路径等于它或位于它之下（无配置引用）。
///
/// 任一候选不满足就静默跳过，不抛异常。纯 Dart，便于单测。
EmptyDirCleanupResult cleanEmptyLegacyDirs(
  Iterable<String> candidates,
  Iterable<String> referencedPaths,
) {
  final removed = <String>[];
  final logs = <String>[];
  final refs = referencedPaths
      .map((p) => p.trim().replaceAll('\\', '/'))
      .where((p) => p.isNotEmpty)
      .toList();
  for (final raw in candidates) {
    final dirPath = raw.trim();
    if (dirPath.isEmpty) continue;
    final dir = Directory(dirPath);
    if (!dir.existsSync()) continue;
    // 2. 递归计数：只要有任一文件就不碰。
    var hasFile = false;
    try {
      for (final ent in dir.listSync(recursive: true, followLinks: false)) {
        if (ent is File) {
          hasFile = true;
          break;
        }
      }
    } catch (_) {
      // 枚举失败（权限/占用）→ 保守跳过，不删。
      continue;
    }
    if (hasFile) continue;
    // 3. 无配置引用：没有引用等于该目录或以它为前缀。
    final norm = dirPath.replaceAll('\\', '/');
    final referenced = refs.any((r) {
      final rLower = r.toLowerCase();
      final nLower = norm.toLowerCase();
      return rLower == nLower || rLower.startsWith('$nLower/');
    });
    if (referenced) continue;
    try {
      dir.deleteSync(recursive: true);
      removed.add(dirPath);
      logs.add('已清理旧空目录：$dirPath（无文件、无配置引用）');
    } catch (_) {
      // 删除失败（占用/权限）静默跳过，不影响启动。
    }
  }
  return EmptyDirCleanupResult(removed: removed, logs: logs);
}

/// 「换供应商后皮肤相关模型被清空」的一次性记录。
///
/// 启动加载时 `normalizeImageProvider` 也会做同样的减法（老配置 / 手工改
/// config.json / 上次切供应商时程序没来得及落盘），但它没有设置页那套
/// SnackBar。为了让「模型怎么被清空了」可感知，把清掉的字段原样记下来，
/// 由启动流程写日志并弹一条警告，而不是静默重置用户的配置。
class SkinModelReset {
  const SkinModelReset({
    required this.provider,
    required this.t2i,
    required this.i2i,
    required this.expand,
    this.restored = false,
  });

  const SkinModelReset.none()
    : provider = '',
      t2i = '',
      i2i = '',
      expand = '',
      restored = false;

  /// `true` = 这次不是清空，而是把这家上次用的模型恢复了。
  ///
  /// 复用同一个记录类型是因为两者都是「供应商变更导致的槽位变化」，消息却
  /// 相反（一个说「已清空，请重选」，一个说「已恢复，不用重选」），必须能分开。
  final bool restored;

  /// 清空后对齐到的供应商（'' = 翻译接口还没填地址）。
  final String provider;
  final String t2i;
  final String i2i;

  /// 皮肤生成模型（`imageApiExpandModel`）被清掉的旧值，空串 = 没动。
  final String expand;

  bool get isEmpty => t2i.isEmpty && i2i.isEmpty && expand.isEmpty;

  /// 多次清空合并成一条：字段取「先记下的非空值」，供应商取最新的。
  ///
  /// `loadFrom` 与 `saveConfig` 都会做减法，一次启动里可能连着清两次；合并
  /// 是为了不覆盖掉先清掉的那个名字（用户看到的是「到底丢了哪些」）。
  SkinModelReset merge(SkinModelReset other) => SkinModelReset(
    provider: other.provider.isNotEmpty ? other.provider : provider,
    t2i: t2i.isNotEmpty ? t2i : other.t2i,
    i2i: i2i.isNotEmpty ? i2i : other.i2i,
    expand: expand.isNotEmpty ? expand : other.expand,
  );

  /// 这家供应商到底卖不卖生图（不在清单里 / 清单为空 = 不支持）。
  bool get _providerSellsImages =>
      imagePresetById(provider) != null &&
      (kT2iModelOptions[provider] ?? const <T2iModelOption>[]).isNotEmpty;

  /// 用户能看懂的家名：内部 id `custom` 不能直接怼到脸上。
  String get _providerLabel {
    if (provider.isEmpty) return '';
    final preset = imagePresetById(provider);
    if (preset != null) return preset.label;
    return provider == 'custom' ? '自定义网关' : provider;
  }

  /// 给用户看的一句话：说清改了哪些槽、现在归哪家、去哪里重选。
  ///
  /// 分三种收尾，因为「去哪儿重选」的答案不一样：
  /// - 接口地址还没填：先补地址；
  /// - 这家不卖生图（如 DeepSeek 官方）：图像模型留空就是终态，别叫用户去
  ///   找不存在的东西，说清「皮肤仍能出」；
  /// - 其余：去设置页两个下拉里重选。
  String get message {
    final parts = <String>[
      if (t2i.isNotEmpty || i2i.isNotEmpty) '皮肤图像模型',
      if (expand.isNotEmpty) '皮肤生成模型',
    ];
    final which = parts.isEmpty ? '' : parts.join('与');
    // 恢复：不用重选，只要告诉用户「回来的还是你上次那套」。
    if (restored) {
      final names = <String>[
        if (expand.isNotEmpty) '生成模型 $expand',
        if (t2i.isNotEmpty) '图像模型 $t2i',
      ];
      return '检测到供应商变更：已恢复 $_providerLabel 上次用的皮肤模型'
          '（${names.join('、')}），不需要重新选择。';
    }
    if (provider.isEmpty) {
      return '检测到供应商变更：$which 已清空（当前翻译接口还没填地址），'
          '填写地址后到「设置 → 皮肤模型」的皮肤相关下拉里重新选择。';
    }
    if (!_providerSellsImages) {
      return '检测到供应商变更：$which 已清空（当前翻译供应商为 $_providerLabel，'
          '这家不提供生图接口）。图像模型留空即可，皮肤仍由配方模型出配方、'
          '本地渲染，照常能生成；要开图像取色请把翻译接口换一家。';
    }
    return '检测到供应商变更：$which 已清空（当前翻译供应商为 $_providerLabel），'
        '请到「设置 → 皮肤模型」的皮肤相关下拉里重新选择。';
  }
}

/// 某一家供应商上次用过的皮肤模型（三个槽原样存，空串 = 那槽没配）。
///
/// 只做「记住/恢复」，不参与请求；字段与 `AppConfig` 的同名配置一一对应，
/// 避免再引入第三套命名。
class SkinModelRec {
  const SkinModelRec({this.t2i = '', this.i2i = '', this.expand = ''});

  final String t2i;
  final String i2i;
  final String expand;

  bool get isEmpty => t2i.isEmpty && i2i.isEmpty && expand.isEmpty;

  Map<String, String> toJson() => {'t2i': t2i, 'i2i': i2i, 'expand': expand};

  static SkinModelRec fromJson(Object? raw) {
    if (raw is! Map) return const SkinModelRec();
    String read(String k) {
      final v = raw[k];
      return v is String ? v.trim() : '';
    }

    return SkinModelRec(
      t2i: read('t2i'),
      i2i: read('i2i'),
      expand: read('expand'),
    );
  }
}
