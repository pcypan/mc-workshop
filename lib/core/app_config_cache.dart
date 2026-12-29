// 翻译缓存指纹与有效词库/索引缓存。
part of 'app_config.dart';

mixin _AppConfigCache on _AppConfigState {
  /// 翻译缓存的配置指纹：任何会改变译文的因素变化时都换一个缓存文件，
  /// 避免「切成日文 / 换模型 / 改提示词」后仍命中旧配置的译文（缓存串味）。
  /// 纳入：后端、模型、接口地址、目标语言、系统提示词、上下文提示词开关、
  /// 模糊模式。不纳入 API Key（Key 变化不该让已翻过的文案重翻）。
  String get cacheFingerprint {
    final raw = [
      backendKindName(backend),
      engine.model,
      engine.baseUrl,
      normalizeTargetLanguage(engine.targetLanguage),
      engine.systemPrompt,
      useContextPrompt.toString(),
      fuzzyTermMode,
    ].join('\u001f');
    return sha1.convert(utf8.encode(raw)).toString().substring(0, 12);
  }

  /// 缓存文件路径按配置指纹分区：老版本固定的 translate_cache.json 不再使用，
  /// 旧缓存自然隔离（不会被新配置误命中），也无需迁移/删除旧文件。
  String get cachePath =>
      '$dataDir${Platform.pathSeparator}translate_cache_$cacheFingerprint.json';

  /// 清空当前配置分区的翻译缓存（设置页「清除翻译缓存」入口调用）。
  /// 返回是否成功删除（文件本就不存在也算成功）。
  bool clearTranslationCache() {
    if (!File(cachePath).existsSync()) return true;
    // 删不掉不能报成功：用户会以为缓存已清，实际下一轮还在命中旧译文。
    return deleteFileVerified(cachePath) == DeleteOutcome.deleted;
  }

  /// 翻译时实际生效的术语表（内置 + 用户，去掉忽略）。
  ///
  /// 实测（内置 46 万 + 用户 18.3 万条）：合并复制约 1.1s，紧接着模糊索引重建
  /// 再约 0.8s；旧实现每次访问都重新合并，扫描 Mod、开始翻译、一键汉化各调一次，
  /// 主 isolate 会反复冻结近 2 秒，表现出来就是切页时窗口「未响应」。
  /// 这里按内容指纹缓存合并结果：命中时只剩 ~11ms 的指纹遍历，且模糊索引按
  /// Map 实例 identity 缓存，也能稳定复用。
  Map<String, String>? _effectiveGlossaryCache;
  int _effectiveGlossaryFingerprint = 0;
  Future<void>? _glossaryWarm;
  // 术语索引增量合并缓存：每次翻译收尾 mergeBackGlossary 都重建 18 万条索引
  // （约 130ms）。缓存按内容指纹校验，命中时只把本次新词增量写入索引。
  Map<String, String>? _termIndexCache;
  int _termIndexFingerprint = 0;

  /// 启动后在后台预先合并生效词库（内置五层 + 用户词 - 忽略）。
  ///
  /// 内置五层预合并首次构建约 0.8~1.0s，叠加用户词约 0.2s，放主线程会让
  /// 首次扫描/翻译时窗口冻结一秒多。这里丢给后台 isolate，主 isolate 只在
  /// 结果回来时接收一次拷贝（实测 62 万条约 85ms），之后直接命中缓存。
  void prewarmEffectiveGlossary() {
    if (!useBuiltinGlossary) return;
    _glossaryWarm ??= _warmEffectiveGlossary();
  }

  Future<void> _warmEffectiveGlossary() async {
    final fp = _glossaryFingerprint();
    try {
      final merged = await getEffectiveGlossaryInIsolate(
        glossary,
        ignore: glossaryIgnore,
      );
      // 后台合并期间词库又被改动（用户编辑 / 翻译自学习）：指纹对不上就丢弃，
      // 绝不把旧结果写进缓存。
      if (_glossaryFingerprint() == fp) {
        _effectiveGlossaryCache = merged;
        _effectiveGlossaryFingerprint = fp;
      }
    } catch (_) {
      // 预热失败不影响功能：后续同步访问会走原来的主线程合并。
    }
  }

  /// 等待后台预热完成后取生效词库（供扫描 / 翻译等可 await 的路径使用）。
  ///
  /// 与同步 [effectiveGlossary] 的区别：缓存未命中时不在主线程合并，而是
  /// 在后台 isolate 里合并，主线程只承担一次回传拷贝。
  Future<Map<String, String>> effectiveGlossaryAsync() async {
    final warm = _glossaryWarm;
    if (warm != null) await warm;
    if (!useBuiltinGlossary) return glossary;
    final fp = _glossaryFingerprint();
    final cached = _effectiveGlossaryCache;
    if (cached != null && _effectiveGlossaryFingerprint == fp) return cached;
    final merged = await getEffectiveGlossaryInIsolate(
      glossary,
      ignore: glossaryIgnore,
    );
    if (_glossaryFingerprint() == fp) {
      _effectiveGlossaryCache = merged;
      _effectiveGlossaryFingerprint = fp;
      return merged;
    }
    // 合并期间词库又变了（极少见）：按最新状态同步兜底。
    return effectiveGlossary;
  }

  /// 用户词库 + 忽略集的廉价内容指纹（FNV 风格累加，只读不拷贝）。
  int _glossaryFingerprint() {
    var h = 0xcbf29ce484222325;
    for (final e in glossary.entries) {
      h ^= e.key.hashCode;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
      h ^= e.value.hashCode;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    for (final k in glossaryIgnore) {
      h ^= k.hashCode;
      h = (h * 0x100000001b3) & 0x7fffffffffffffff;
    }
    h ^= useBuiltinGlossary ? 1 : 0;
    return h;
  }

  Map<String, String> get effectiveGlossary {
    if (!useBuiltinGlossary) return glossary;
    final fp = _glossaryFingerprint();
    final cached = _effectiveGlossaryCache;
    if (cached != null && _effectiveGlossaryFingerprint == fp) return cached;
    final merged = getEffectiveGlossary(glossary, ignore: glossaryIgnore);
    _effectiveGlossaryCache = merged;
    _effectiveGlossaryFingerprint = fp;
    return merged;
  }

  /// 仅在缓存当前有效时同步返回生效词库，未命中返回 null（不在主线程合并）。
  ///
  /// 供「点击后必须同步恢复」的路径使用：命中时零等待，未命中再走
  /// [effectiveGlossaryAsync] 到后台 isolate 合并，避免主线程冻结一秒多。
  Map<String, String>? get warmEffectiveGlossary {
    if (!useBuiltinGlossary) return glossary;
    final fp = _glossaryFingerprint();
    final cached = _effectiveGlossaryCache;
    if (cached != null && _effectiveGlossaryFingerprint == fp) return cached;
    return null;
  }

  /// 模糊替换参与的词条类型；null = 全部（默认，等价于旧行为）。
  Set<GlossaryTermType>? get fuzzyTermTypes => switch (fuzzyTermMode) {
    'phrase' => {GlossaryTermType.phrase},
    'word' => {GlossaryTermType.word},
    _ => null,
  };

  /// 打包层用的备份模式；老 config.json 没这个键时默认 copyDisabled。
  JarBackupMode get jarBackupMode => backupMode == 'disable'
      ? JarBackupMode.disableOriginal
      : JarBackupMode.copyDisabled;

  /// 是否输出标准资源包（非就地改写 JAR）。
  bool get useResourcePackOutput => outputMode == 'resourcePack';
}
