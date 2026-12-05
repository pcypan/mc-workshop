/// 应用内帮助库：单一数据源。
///
/// 纯 Dart（无 Flutter 依赖），可在 package:test 下直接检索测试。
/// 设置页「使用教程」和帮助中心页都从这里读取，避免文案两处维护漂移。
library;

/// 帮助分类。
enum HelpCategory { gettingStarted, translation, gameCenter, resources, faq }

/// 帮助条目可跳转的目标页签索引。
///
/// 与 main.dart 的 `_titles` / `_goTab` 索引保持一致；集中在此避免
/// 数字散落到各条目正文。新增或调整页签时需同步这里。
class HelpNav {
  static const int settings = 7;
  static const int game = 9;
  static const int workshop = 10;
  static const int vanillaDownload = 11;
  static const int resourceDownload = 12;
  static const int modHealth = 17;
  static const int ftb = 18;
  static const int patchouli = 19;
  static const int dashboard = 22;
  static const int downloadManager = 23;
}

/// 一条帮助条目。[icon] 是图标名，由 UI 层映射到 IconData。
class HelpEntry {
  final String id;
  final String title;
  final HelpCategory category;
  final String icon;
  final String body;
  final List<String> keywords;
  final bool highlight;
  /// 展开区可点击跳转的页签索引（null 表示无跳转）。
  final int? navTab;
  /// 跳转按钮文案。
  final String? navLabel;

  const HelpEntry({
    required this.id,
    required this.title,
    required this.category,
    required this.icon,
    required this.body,
    this.keywords = const [],
    this.highlight = false,
    this.navTab,
    this.navLabel,
  });
}

const Map<HelpCategory, String> kHelpCategoryLabels = {
  HelpCategory.gettingStarted: '快速上手',
  HelpCategory.translation: '汉化工具',
  HelpCategory.gameCenter: '游戏中心',
  HelpCategory.resources: '资源与整合包',
  HelpCategory.faq: '常见问题',
};

const List<HelpEntry> kHelpEntries = [
  HelpEntry(
    id: 'quickstart',
    title: '快速上手：推荐工作流',
    category: HelpCategory.gettingStarted,
    icon: 'bolt',
    highlight: true,
    keywords: ['入门', '工作流', '第一次', '新手'],
    navTab: HelpNav.settings,
    navLabel: '去设置翻译后端',
    body: '1) 「设置 → 翻译后端」选好并填好 API（本地 Ollama 或在线接口均可）。\n'
        '2) 「汉化工坊」扫描 mod / mods 文件夹 → 勾选要译的条目 → 翻译并导出资源包。\n'
        '3) 想直接改进单个 mod：用「单文件汉化」拖入 jar，译后自动放同目录。\n'
        '4) 「资源下载」找齐前置与依赖 → 回「游戏中心」启动验证。',
  ),
  HelpEntry(
    id: 'translation-modes',
    title: '汉化工坊 / 单文件 / 批量',
    category: HelpCategory.translation,
    icon: 'construction',
    keywords: ['jar', '资源包', '增量', '覆盖重译'],
    navTab: HelpNav.workshop,
    navLabel: '打开汉化工坊',
    body: '汉化工坊：扫描整个 mods 文件夹，按「扫描 → 翻译 → 质检 → 导出」步骤条推进；'
        '支持增量合并 / 覆盖重译 / 仅重试失败等模式。\n'
        '单文件：拖入一个 .jar，译后中文版直接占用原文件名，原版自动另存 '
        '.jar.disabled（PCL 显示为已禁用），随时可一键还原。\n'
        '批量：一次处理多个 jar，逐个就地替换，失败项单独标记可重试。',
  ),
  HelpEntry(
    id: 'ftb-quests',
    title: 'FTB 任务翻译',
    category: HelpCategory.translation,
    icon: 'quiz',
    keywords: ['snbt', '任务书', 'Better Quests'],
    navTab: HelpNav.ftb,
    navLabel: '打开 FTB 任务翻译',
    body: '针对 FTB Quests / Better Quests 任务书：选择游戏实例根目录'
        '（含 config/ftbquests/quests），扫描 .snbt 里的 title / description，'
        '预览编辑后写回，原文件自动备份为 .disabled。与 jar 内汉化互不干扰。',
  ),
  HelpEntry(
    id: 'patchouli',
    title: 'Patchouli 手册翻译',
    category: HelpCategory.translation,
    icon: 'menu_book',
    keywords: ['指南书', 'en_us', 'zh_cn'],
    navTab: HelpNav.patchouli,
    navLabel: '打开 Patchouli 手册翻译',
    body: '针对 Patchouli 指南书：选择含手册的 mod .jar，扫描 '
        'assets/*/patchouli_books/ 的 en_us JSON（书名 / 分类 / 条目 / 页面文本），'
        '翻译后写入 zh_cn 条目并重打包，原 en_us 与 jar 都保留备份。'
        r'手册里的 $(l:...) 跳转宏会自动保护，不会被译坏。',
  ),
  HelpEntry(
    id: 'resources-modpack',
    title: '资源下载 / 整合包',
    category: HelpCategory.resources,
    icon: 'download',
    keywords: ['Modrinth', 'CurseForge', 'MC百科', 'mrpack'],
    navTab: HelpNav.resourceDownload,
    navLabel: '打开资源下载',
    body: '资源下载：从 Modrinth / CurseForge / MC百科检索，支持中文检索与中英互换解析；'
        '勾选多个可加入购物车一键批量安装，安装前可看依赖并补齐前置。\n'
        '整合包汉化：导入 .mrpack / zip / 文件夹，解包 → 汉化 → 重打包 → 安装 → 分享。',
  ),
  HelpEntry(
    id: 'game-center',
    title: '游戏中心 / 存档 / 体检 / 备份',
    category: HelpCategory.gameCenter,
    icon: 'health',
    keywords: ['Java', '实例', '启动', '崩溃'],
    navTab: HelpNav.game,
    navLabel: '打开游戏中心',
    body: '游戏中心：管理实例与 Java，汉化后一键启动验证。\n'
        '存档管理：世界 zip 备份 / 还原 / 移除，另可整目录备份配置与 mods。\n'
        'Mod 体检：启动前查缺前置 / 版本不符 / 重复安装，一键跳转下载；'
        '翻译后按汉化文件名兜底识别 modId，主动禁用的 .jar.disabled 仍如实报缺失。',
  ),
  HelpEntry(
    id: 'shortcuts',
    title: '键盘快捷键',
    category: HelpCategory.gettingStarted,
    icon: 'keyboard',
    keywords: ['Ctrl', 'F1', 'Esc'],
    body: 'Ctrl + 1~9：快速切换到 9 个常用页面（固定一组，不是按菜单顺序逐个排列）。\n'
        'Ctrl + K：跳到资源下载页搜索；F1：打开帮助中心；'
        'Esc：先取消输入焦点，若有任务正在运行会一并全部取消。\n'
        '窗口位置与大小会自动记住，下次打开保持上次的布局。',
  ),
  HelpEntry(
    id: 'faq-api-key',
    title: 'API Key 存在哪里？会随配置备份泄露吗？',
    category: HelpCategory.faq,
    icon: 'key',
    keywords: ['密钥', '凭据', '隐私', '备份'],
    navTab: HelpNav.settings,
    navLabel: '去设置页',
    body: '从 v2.7 起 API Key 存在 Windows 凭据管理器，不写进 config.json；'
        '配置里只留占位符。诊断包和配置备份都做了脱敏，可以安全分享或网盘同步。\n'
        '换机恢复备份后需要在设置页重新填一次 Key（凭据库不可跨机迁移）。',
  ),
  HelpEntry(
    id: 'faq-missing-files',
    title: '启动提示缺文件 / 补到了空目录？',
    category: HelpCategory.faq,
    icon: 'build',
    keywords: ['缺失', '补全', '.minecraft', 'PCL'],
    navTab: HelpNav.game,
    navLabel: '去游戏中心补全',
    body: '软件会先读 PCL 的 Setup.ini（LaunchFolderSelect）定位真实游戏目录，'
        '而不是往空壳 .minecraft 里补文件。若仍提示缺失，可在游戏中心手动选择'
        '含 versions 文件夹的 .minecraft 根目录，再对具体版本执行「补全文件」。\n'
        '缺文件弹窗保留且不会硬拦启动——真缺文件时交给 JVM 报错，由崩溃分析给出原因。',
  ),
  HelpEntry(
    id: 'faq-disabled-mod',
    title: '为什么禁用的前置仍被体检报缺失？',
    category: HelpCategory.faq,
    icon: 'health',
    keywords: ['disabled', '禁用', '前置', '误报'],
    navTab: HelpNav.modHealth,
    navLabel: '打开 Mod 健康诊断',
    body: '这是刻意保留的语义：.jar.disabled 不参与 modId 兜底识别，'
        '因为前缀匹配会掩盖「用户主动禁用了某个前置」这个真实原因。'
        'Jar-in-Jar 内嵌的前置会自动计入已安装，不会误报。',
  ),
  HelpEntry(
    id: 'faq-cfpa',
    title: '内置词库的授权与非商业约束',
    category: HelpCategory.faq,
    icon: 'gavel',
    keywords: ['CFPA', '授权', 'CC BY-NC-SA', '商用'],
    body: '软件内置 CFPA 标准词库并按 CC BY-NC-SA 4.0 署名共享。'
        '该数据要求非商业使用、相同方式共享并保留署名；若要把软件用于商业用途，'
        '必须先移除内置词库文件或另行取得授权。详见随包分发的 THIRD_PARTY_DATA.md。',
  ),
  HelpEntry(
    id: 'faq-download-manager',
    title: '下载管理页能看到哪些任务？',
    category: HelpCategory.faq,
    icon: 'cloud',
    keywords: ['下载', '暂停', '限速', '分块'],
    navTab: HelpNav.downloadManager,
    navLabel: '打开下载管理',
    body: '原版 / 加载器安装、Java 下载、Mod 与资源下载、整合包文件、'
        '启动前补全缺失文件都会登记到「下载管理」页。支持单条暂停/恢复、'
        '整场取消、全局限速与断点续传；各页面原有进度条仍保留。',
  ),
];

/// 按关键词检索帮助条目：标题与关键词权重高于正文。
/// 空查询返回全部条目（按原顺序）。
List<HelpEntry> searchHelpEntries(
  String query, {
  HelpCategory? category,
}) {
  final q = query.trim().toLowerCase();
  final scored = <HelpEntry, int>{};
  for (final e in kHelpEntries) {
    if (category != null && e.category != category) continue;
    if (q.isEmpty) {
      scored[e] = 0;
      continue;
    }
    var score = 0;
    if (e.title.toLowerCase().contains(q)) score += 10;
    for (final k in e.keywords) {
      if (k.toLowerCase().contains(q)) score += 6;
    }
    if (e.body.toLowerCase().contains(q)) score += 2;
    if (score > 0) scored[e] = score;
  }
  final list = scored.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return list.map((e) => e.key).toList();
}

/// 图标名 → IconData 的映射放在 UI 层；这里只提供稳定的名字常量检查用。
bool isKnownHelpIcon(String name) => const {
      'bolt',
      'construction',
      'quiz',
      'menu_book',
      'download',
      'health',
      'keyboard',
      'key',
      'build',
      'gavel',
      'cloud',
    }.contains(name);
