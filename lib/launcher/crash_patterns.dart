/// 崩溃特征库：把 crash-report / 日志文本里的典型错误翻译成「人话原因 + 可执行建议」。
///
/// 纯数据、无副作用。规则设计原则：
/// - 宁可少报也不误报：每条正则都锁定明确特征，避免泛泛的 `Exception` 命中。
/// - [priority] 越大越优先展示（同一次崩溃命中多条时按优先级排序）。
/// - [id] 用于去重：同一原因可能被多条日志行命中，只展示一次。
/// - [tags] 供 UI / 动作映射做分类，不参与归因。
library;

class CrashPattern {
  final String id;
  final RegExp pattern;
  final String title;
  final String suggestion;
  final int priority;
  final List<String> tags;

  const CrashPattern({
    required this.id,
    required this.pattern,
    required this.title,
    required this.suggestion,
    this.priority = 0,
    this.tags = const [],
  });
}

/// 全部特征规则。新增规则只需往这里追加一条 CrashPattern。
/// 顺序不必刻意排列，analyzeCrash 会按 priority 降序展示。
final List<CrashPattern> crashPatterns = [
  // ---- 内存 / JVM ----
  CrashPattern(
    id: 'oom_heap',
    pattern: RegExp(r'java\.lang\.OutOfMemoryError', caseSensitive: false),
    title: '内存不足（OutOfMemoryError）',
    suggestion:
        '把「最大内存」调到 4096–8192 MB；确认用的是 64 位 Java；整合包 mod 多时优先 6144 MB 以上。',
    priority: 100,
    tags: const ['memory'],
  ),
  CrashPattern(
    id: 'oom_gc',
    pattern: RegExp(r'GC overhead limit exceeded', caseSensitive: false),
    title: 'GC 占用过高（内存快耗尽）',
    suggestion:
        'JVM 花大量时间回收却收不回内存，等同于内存不足。调高最大内存，或排查是否有 mod 内存泄漏。',
    priority: 95,
    tags: const ['memory'],
  ),
  CrashPattern(
    id: 'oom_native_thread',
    pattern: RegExp(r'unable to create new native thread', caseSensitive: false),
    title: '无法创建原生线程',
    suggestion:
        '系统线程数达到上限或内存不足。减少分配内存给 JVM（给系统留余量），关闭多余程序后重启电脑。',
    priority: 90,
    tags: const ['memory'],
  ),
  CrashPattern(
    id: 'stack_overflow',
    pattern: RegExp(r'java\.lang\.StackOverflowError', caseSensitive: false),
    title: '调用栈溢出',
    suggestion:
        '通常是 mod 递归调用或数据包循环引用。按堆栈里重复出现的 mod 包名定位，禁用可疑 mod。',
    priority: 70,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'unsupported_class',
    pattern: RegExp(r'UnsupportedClassVersionError', caseSensitive: false),
    title: 'Java 版本过低',
    suggestion:
        '该版本需要更高版本的 Java（1.20.5+ 用 Java 21，1.18–1.20.4 用 Java 17）。在启动设置里重新选择 Java。',
    priority: 100,
    tags: const ['java'],
  ),
  CrashPattern(
    id: 'unsupported_major_minor',
    pattern: RegExp(r'Unsupported major\.minor version', caseSensitive: false),
    title: 'Java 版本过低（旧格式报错）',
    suggestion: '这是老版本 JVM 的经典报错，说明 class 文件由更高版本 Java 编译。换用更高版本 Java。',
    priority: 95,
    tags: const ['java'],
  ),
  CrashPattern(
    id: 'jvm_fatal',
    pattern: RegExp(
      r'A fatal error has been detected by the Java Runtime Environment|'
      r'EXCEPTION_ACCESS_VIOLATION|SIGSEGV',
      caseSensitive: false,
    ),
    title: 'JVM 底层崩溃（访问冲突）',
    suggestion:
        '多为显卡驱动或本地库（natives）问题：更新驱动、重启启动器让它自动清理过期 natives；仍崩可换一个 Java 版本。',
    priority: 90,
    tags: const ['java', 'driver'],
  ),
  // hs_err_pid*.log 里 `Problematic frame` 指向 OpenGL/显卡驱动 DLL 时，
  // 结论比笼统的「JVM 底层崩溃」精确得多，优先级也要更高。
  CrashPattern(
    id: 'gpu_driver_crash',
    pattern: RegExp(
      r'Problematic frame:[\s\S]{0,240}?'
      r'(atio6axx|atioglxx|nvoglv|nvd3dum|ig\d*icd|opengl32|glfw|libGL)',
      caseSensitive: false,
    ),
    title: '显卡驱动崩溃（OpenGL 调用出错）',
    suggestion:
        '到显卡官网更新驱动（NVIDIA / AMD / Intel 最新正式版）；笔记本双显卡请强制独显运行 java.exe；'
        '关掉光影、降低画质后重试。若装了 Sodium / Embeddium 等渲染优化 mod，确认版本与 MC 完全匹配。',
    priority: 92,
    tags: const ['driver'],
  ),

  // ---- Mod 依赖 / 冲突 ----
  // JPMS 冲突发生在 JVM 模块解析阶段，早于 Forge 加载 mod，优先级高于
  // 前置缺失（95）：日志里往往同时出现 Mandatory dependencies 缺失，但那是
  // 上一次启动或历史日志，真正让本次启动中止的是 ResolutionException。
  CrashPattern(
    id: 'jpms_module_conflict',
    pattern: RegExp(
      r'java\.lang\.module\.ResolutionException|'
      r'Module\s+\S+\s+contains\s+package\s+\S+[\s\S]{0,200}?exports\s+package',
      caseSensitive: false,
    ),
    title: '模组模块（JPMS）冲突',
    suggestion:
        'JVM 在模块解析阶段发现两个模块提供同一个包，启动在加载 mod 之前就中止了。'
        '先看报错里的两个模块名：出现 `_1_20_1` 这类下划线数字名，说明版本 jar 进了模块路径'
        '（实例目录多了一份 <mcVersion>.jar，或 Forge 的 client-extra 同时进了 -p）；'
        '两个都是库名则多半是同一个库被打进了多个 mod。'
        '点「定位 JPMS 冲突来源」会读本次启动的 -p 并列出实际文件。'
        '这不是游戏文件缺失，点「补全游戏文件」没用。',
    priority: 97,
    tags: const ['mod', 'java'],
  ),
  CrashPattern(
    id: 'mod_missing_dep',
    pattern: RegExp(
      r'Missing or unsupported mandatory dependencies|'
      r'Mod ID:\s*\S+.*Requested by',
      caseSensitive: false,
    ),
    title: '缺少前置模组 / 模组依赖不满足',
    suggestion:
        '按崩溃报告里 "Mod ID ... Requested by" 的提示补齐前置模组，并确认所有 mod 都是同一 MC 版本 + 同一加载器。',
    priority: 95,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_fabric_requires',
    pattern: RegExp(
      r"Mod '\S+' requires '[^']+'|required mod.*is missing",
      caseSensitive: false,
    ),
    title: 'Fabric/Quilt 前置模组缺失',
    suggestion: '按日志里 requires 后面的 modId 下载并安装对应前置（注意 Fabric 与 Forge 版本不要混装）。',
    priority: 90,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_duplicate',
    pattern: RegExp(r'Duplicate mods|DuplicateModsFoundException', caseSensitive: false),
    title: '模组重复安装',
    suggestion:
        '同一个 mod 存在多个版本。在「模组」列表里删掉旧版本，只留一个（.jar.disabled 是禁用状态，不算重复）。',
    priority: 85,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_mixin_fail',
    pattern: RegExp(
      r'Mixin apply failed|MixinTransformerError|InvalidMixinException|MixinApplyError',
      caseSensitive: false,
    ),
    title: 'Mixin 注入失败（模组之间冲突）',
    suggestion:
        '通常是两个 mod 改了同一个类。按崩溃报告里的 mixin 名定位，逐个禁用可疑 mod 二分排查。',
    priority: 85,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_load_failed',
    pattern: RegExp(r'ModLoadingException|Failed to load mod|mod .* failed to load', caseSensitive: false),
    title: 'Mod 加载失败',
    suggestion: '找到日志中具体失败的 mod 名，确认它的 MC 版本和加载器与实例一致，或换一个版本。',
    priority: 80,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_version_mismatch',
    pattern: RegExp(
      r'java\.lang\.NoSuchMethodError|java\.lang\.NoSuchFieldError|'
      r'java\.lang\.NoClassDefFoundError|ClassNotFoundException|AbstractMethodError',
      caseSensitive: false,
    ),
    title: '模组与游戏/加载器版本不匹配',
    suggestion:
        '某个 mod 是按别的 MC 或加载器版本编译的。检查它的 mod 页面标注的版本范围，换成对应版本。',
    priority: 80,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_optifine_sodium',
    pattern: RegExp(r'OptiFine.*Sodium|Sodium.*OptiFine|Rubidium.*OptiFine', caseSensitive: false),
    title: 'OptiFine 与 Sodium/Rubidium 冲突',
    suggestion: '这几类渲染优化 mod 不能同时装。二选一：要么留 OptiFine，要么留 Sodium + Iris。',
    priority: 85,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'mod_api_missing',
    pattern: RegExp(r'NoClassDefFoundError:\s*net/fabricmc|fabric-api is not installed', caseSensitive: false),
    title: '缺少 Fabric API',
    suggestion: '很多 Fabric mod 依赖 Fabric API，下载对应 MC 版本的 Fabric API 放进 mods 即可。',
    priority: 80,
    tags: const ['mod'],
  ),

  // ---- 加载器 / 环境 ----
  CrashPattern(
    id: 'loader_forge_mismatch',
    pattern: RegExp(
      r'Forge.*requires Minecraft|This mod requires Forge|wrong Forge version',
      caseSensitive: false,
    ),
    title: 'Forge 加载器版本不匹配',
    suggestion: '按 mod 要求安装对应 Forge 版本；老 Forge（1.14–1.16）只能用 Java 8。',
    priority: 75,
    tags: const ['loader'],
  ),
  // 注意：BootstrapLauncher 是 Forge 1.17+ 的正常主类，启动器自身也会打印
  // "[启动器] 主类: cpw.mods.bootstraplauncher.BootstrapLauncher"。裸匹配类名
  // 会让每次 Forge 崩溃都误报「引导失败」。这里要求「引导类名」与「失败语义」
  // 出现在同一行，既保留真实引导失败，又不会把主类回显当成错误。
  CrashPattern(
    id: 'loader_bootstrap',
    pattern: RegExp(
      r'(?:failed|failure|could\s+not|unable\s+to|error|exception)[^\n]{0,160}'
      r'(?:bootstrap\s*launcher|fmlloader)|'
      r'(?:bootstrap\s*launcher|fmlloader)[^\n]{0,160}'
      r'(?:failed|failure|could\s+not|unable\s+to|error|exception)',
      caseSensitive: false,
    ),
    title: '加载器引导失败',
    suggestion:
        '新式 Forge/NeoForge 的引导库未正确加载。先确认加载器版本与 MC 版本匹配；'
        '若版本 json 里的 libraries 缺失，可重装对应加载器。'
        '注意：mod 前置缺失或 mod 冲突也会让引导类中止，请优先看排在前面的原因。',
    priority: 75,
    tags: const ['loader'],
  ),
  CrashPattern(
    id: 'env_prereq',
    pattern: RegExp(
      r'The program can.t start because.*dll is missing|0xc0000135|0xc000007b',
      caseSensitive: false,
    ),
    title: '系统运行库缺失（VC/DirectX/.NET）',
    suggestion: '安装微软 Visual C++ 运行库与 DirectX 后重试；崩溃面板已提供官方下载入口。',
    priority: 90,
    tags: const ['env'],
  ),
  CrashPattern(
    id: 'env_java_home',
    pattern: RegExp(r'JAVA_HOME.*wrong|JAVA_TOOL_OPTIONS', caseSensitive: false),
    title: 'Java 环境变量干扰',
    suggestion: '系统 JAVA_HOME / JAVA_TOOL_OPTIONS 可能注入了错误参数。启动器已尝试清除，仍异常可在系统设置里移除这些变量。',
    priority: 60,
    tags: const ['env'],
  ),

  // ---- 显卡 / 显示 / 音频 ----
  CrashPattern(
    id: 'gl_opengl',
    pattern: RegExp(
      r'Pixel format not accelerated|Failed to create display|'
      r'GLFW error|OpenGL.*not supported|WGL: Failed',
      caseSensitive: false,
    ),
    title: '显卡驱动 / OpenGL 初始化失败',
    suggestion: '更新显卡驱动；笔记本确认游戏用的是独显；远程桌面/虚拟机里常出现，需本机运行。',
    priority: 85,
    tags: const ['driver'],
  ),
  CrashPattern(
    id: 'gl_shader',
    pattern: RegExp(r'shader compilation failed|Invalid shaders|Shader compile error', caseSensitive: false),
    title: '光影着色器编译失败',
    suggestion: '当前光影包与显卡/驱动不兼容。换一个光影包，或更新显卡驱动；集成显卡建议用低配光影。',
    priority: 70,
    tags: const ['driver'],
  ),
  CrashPattern(
    id: 'audio_device',
    pattern: RegExp(r'No line matching interface|Audio device|OpenAL.*failed', caseSensitive: false),
    title: '音频设备初始化失败',
    suggestion: '检查系统声音设备是否正常，禁用后再启用；多数情况下不影响游戏运行，可忽略。',
    priority: 40,
    tags: const ['env'],
  ),

  // ---- 文件 / 存档 ----
  CrashPattern(
    id: 'file_access',
    pattern: RegExp(
      r'java\.io\.FileNotFoundException|AccessDeniedException|The process cannot access the file',
      caseSensitive: false,
    ),
    title: '文件被占用或无权限',
    suggestion:
        '关掉同时打开该目录的软件（压缩软件、杀毒、另一个启动器）；不要把游戏装在需要管理员权限的目录。',
    priority: 75,
    tags: const ['file'],
  ),
  CrashPattern(
    id: 'file_corrupt_level',
    pattern: RegExp(r'Corrupted level\.dat|Failed to load level|Error reading level data', caseSensitive: false),
    title: '存档数据损坏',
    suggestion: '用存档目录里的 level.dat_old 覆盖 level.dat 尝试恢复；或在游戏里新建存档测试。',
    priority: 75,
    tags: const ['file', 'world'],
  ),
  CrashPattern(
    id: 'file_chunk',
    pattern: RegExp(r'Error loading chunk|Corrupted chunk|Chunk.*could not be loaded', caseSensitive: false),
    title: '区块数据损坏',
    suggestion: '进入存档前先备份；可用 MCA Selector 工具删除损坏区块，或从备份恢复该存档。',
    priority: 65,
    tags: const ['file', 'world'],
  ),
  CrashPattern(
    id: 'file_json_broken',
    pattern: RegExp(r'JsonParseException|com\.google\.gson\.JsonSyntaxException|Malformed.*json', caseSensitive: false),
    title: '配置文件格式损坏',
    suggestion: '某个 json 配置（版本 json / 数据包 / mod 配置）格式错误。删除对应文件让启动器重新生成。',
    priority: 60,
    tags: const ['file'],
  ),
  CrashPattern(
    id: 'file_download',
    pattern: RegExp(
      r'Failed to download|Couldn.t download|Missing asset|Unable to download',
      caseSensitive: false,
    ),
    title: '资源/依赖下载不完整',
    suggestion: '在启动器里点「补全依赖」，或把下载源切到 BMCLAPI 镜像后重试。',
    priority: 70,
    tags: const ['file', 'network'],
  ),
  CrashPattern(
    id: 'file_main_class',
    pattern: RegExp(r'Could not find or load main class|ClassNotFoundException: net\.minecraft', caseSensitive: false),
    title: '主类/客户端 jar 缺失',
    suggestion: '客户端 jar 或 classpath 配置损坏。用「补全依赖」重新下载该版本的 jar 与库文件。',
    priority: 85,
    tags: const ['file'],
  ),

  // ---- 网络 / 联机 ----
  CrashPattern(
    id: 'net_port',
    pattern: RegExp(r'Address already in use|Failed to bind to port', caseSensitive: false),
    title: '端口被占用',
    suggestion: '关掉残留的 java.exe 进程（任务管理器）后重试。',
    priority: 70,
    tags: const ['network'],
  ),
  CrashPattern(
    id: 'net_auth',
    pattern: RegExp(r'Failed to authenticate|Invalid session|Authentication failed', caseSensitive: false),
    title: '账号认证失败',
    suggestion: '离线模式无需认证；若使用正版登录，请检查网络与账号状态后重试。',
    priority: 50,
    tags: const ['network'],
  ),
  CrashPattern(
    id: 'net_timeout',
    pattern: RegExp(r'Connection timed out|Read timed out|SocketTimeoutException', caseSensitive: false),
    title: '网络连接超时',
    suggestion: '网络不稳定或被防火墙拦截。检查代理/防火墙设置后重试。',
    priority: 45,
    tags: const ['network'],
  ),

  // ---- 数据 / 逻辑 ----
  CrashPattern(
    id: 'data_null',
    pattern: RegExp(r'java\.lang\.NullPointerException', caseSensitive: false),
    title: '空指针异常（mod 内部错误）',
    suggestion: '按堆栈最上方的 mod 包名定位到具体 mod，更新或禁用它；老版本 mod 在新 MC 上常见。',
    priority: 30,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'data_number_format',
    pattern: RegExp(r'java\.lang\.NumberFormatException', caseSensitive: false),
    title: '数值配置错误',
    suggestion: '某个配置文件里本应是数字的位置写成了文本。检查最近修改的 mod 配置文件。',
    priority: 35,
    tags: const ['file'],
  ),
  CrashPattern(
    id: 'data_concurrent',
    pattern: RegExp(r'ConcurrentModificationException', caseSensitive: false),
    title: '并发修改异常',
    suggestion: '多为 mod 在多线程下修改了同一集合。记录当时正在做的操作，禁用可疑 mod 后重现排查。',
    priority: 35,
    tags: const ['mod'],
  ),
  CrashPattern(
    id: 'data_entity',
    pattern: RegExp(r'Entity being ticked|Description: Ticking entity', caseSensitive: false),
    title: '实体逻辑崩溃',
    suggestion: '某个生物/实体崩了。进存档前先备份，尝试移除附近实体或禁用新增的生物 mod。',
    priority: 40,
    tags: const ['world'],
  ),
];
