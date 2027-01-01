# 更新日志

按版本倒序记录。v1.0.1 起采用语义化版本；`Output/` 中的 v1.5～v2.9 属于更早的序号版本线，产物按用户规则并存保留，不在此表重复列出。

整理依据：`docs/version.template.json` 的 notes、README、门面站 `site/index.html` 更新日志、`Output/` 产物时间线。v1.2.0 及更早条目仅依据产物时间线与已知功能迭代归纳，精确细节以当时发布说明为准。

## v1.10.41（2027-01-02）

**主题：版本管理安装入口 + 删除实例一步到位。**

- 修复版本管理删除自包含整合包需要删两次的问题：一行删除直接清理整个包根及包内记录，等待回收站句柄释放后同步清理健康缓存、扫描缓存与选中态并刷新列表
- 版本与实例抽屉底部新增「安装整合包」入口，点击后关闭抽屉并打开整合包安装窗口，装完自动登记到版本列表
- 抽屉底部操作按钮支持大字号自动换行（0.85～1.3 倍字号不再横向溢出），「实例设置」固定留在右侧
- 补充删除范围与抽屉安装入口、1.3 倍字号换行的回归测试

## v1.10.40（2027-01-01）

**主题：下载入口永久跟随最新版。**

- 设置页「下载安装包 / 下载便携版」默认打开 GitHub `releases/latest` 永久发布页，不再把某个具体版本的 `.exe` / `.zip` 地址编译进客户端
- 旧配置中程序自动保存的版本固定 GitHub 安装包链接、已失效夸克链接会迁移到 Latest 发布页；用户手动填写的其他下载地址保持不变
- 检查更新时不再把单次 `version.json` 返回的分享页或版本链接写回下载输入框；自动更新仍优先使用 `directUrl` / `directUrlFallback`
- 「最后更新」日期改为读取内置更新日志第一条，避免发版后仍显示旧的手动常量
- 补充 Latest 入口、旧链接识别、配置迁移和更新日期测试

## v1.10.39（2027-01-01）

**主题：多命名空间汉化 + 手绘页/安装体验优化。**

### 多命名空间汉化（同一 JAR 内多个语言目录全部覆盖）

- 扫描同一 JAR 的全部 `assets/<namespace>/lang/` 语言命名空间：Xaero 小地图等把多个命名空间放在同一 JAR 的模组不再只汉化第一个，各命名空间分别写入资源包/中文语言文件
- 工坊一键、实例一键、单文件汉化、批量汉化、启动器模组列表重译全部支持多语言目标；资源包导出与就地打包都会写入全部 zh_cn 文件
- 质检校对与修改回写改用「JAR 路径 + 语言条目」唯一键，同一 JAR 的多个命名空间不再串写、修改计数不重复
- 「汉化 N 个 Mod」计数三处链路统一按 JAR 去重，与扫描口径一致
- 同一 JAR 的多个语言目标共享一次 zip 解压，避免重复解码；次要命名空间解析失败改为显式告警而非静默跳过
- 批量合批翻译结果按 JAR + 语言条目分层回填；跨命名空间同名键按源文本去重、代表键避让，不串译

### 汉化质量

- 未翻译成功（与原文相同/为空）的词条不再写入 zh_cn 语言文件，避免以英文占坑覆盖资源包里的已有官方中文

### 其他优化

- 安装新游戏支持自选 Forge / NeoForge / Fabric 加载器版本
- 当前皮肤 2D 正反面按钮改为原地切换，编辑预览文案与 2D 行为保持一致
- 手绘页画布局部刷新提速，切换页面时释放后台 3D 资源并缓存棋盘底图
- 手绘页左侧工具栏支持折叠收起；宽屏下重设计为工作台布局
- 修复快速切换页面时 3D 皮肤舞台并发初始化导致 WebView 泄漏的问题

## v1.10.38（2026-12-30）

**主题：下载链接更稳 + 壁纸/外观细节。**

- 设置页「下载安装包/下载便携版」改用 GitHub Release 直链（kDefaultDownloadUrl/kPortableDownloadUrl，发版需同步版本号）；内置加速镜像
- 旧夸克分享链接自动迁移到 GitHub 直链（legacyDeadDownloadUrls）；新增夸克备用链接一键复制入口（kBackupDownloadUrl，网盘目录文件夹分享）
- 自定义壁纸 + 透明度遮罩（默认 0.18 对应历史固定遮罩 0.82）；重新选择壁纸时透明度为 0 自动恢复默认可见度
- 8 个页面根背景透明化（help_center/instance_localize/launcher_workspace/settings_layout/skin_tab/launch_home/localize_advanced_hub），壁纸与遮罩正确透出；无壁纸时由根层 shell 色兜底
- 外观设置配色选项按钮样式统一（删除 lowContrast 特殊分支，选中态统一用强调色）
- 下载安装包/便携版按钮样式统一并修正文案；设置页下载链接只读

## v1.10.37（2026-12-30）

**主题：代码结构优化（纯重构，无功能变化）。**

- 大型页面文件按职责拆分为独立模块：manual_skin_painter（5488 行）、settings_tab（4158 行）、mod_center（2405 行）、launcher_settings_panel（2240 行）等 28 个文件拆出 158 个模块，共迁移约 5.4 万行；拆分用 `part + extension`（私有成员互访不变）与独立库两种模式，行数守恒校验通过
- 启动首页配色完全跟随主题设置：删除硬编码颜色常量，3D 皮肤舞台背景随主题实时同步（WebView2 setBackgroundColor）
- 修复启动动画首帧短暂回退旧版绿色：启动阶段同步读取的配置直接用于首帧主题（复用恢复窗口位置的读取，零新增启动 IO）
- 官网（门面站）全新改版：新界面截图与文案
- 版本一致性工具适配拆分后结构（kAppVersionShort / kChangelog 首条移入 part 文件）

## v1.10.36（2026-12-29）

**主题：实例汉化 + 体验细节与已知 bug 修复。**

### 新增「实例汉化」页签（汉化 · 实例）

- 直接从启动器实例列表选择游戏实例（自动定位当前选中实例、支持版本隔离），勾选 Mod / Patchouli / FTB / BQ / 光影 / 脚本 / 服务器插件后一键汉化。
- 复用一键汉化链路：Mod 语言文件与 Patchouli 经 `resourcepacks/mcworkshop_zh/` 资源包生效、不改原 JAR；任务书 / 光影 / 脚本 / 插件就地写回并保留备份；未勾选类别零触碰。
- 实例目录解析与启动器 `gameDirectoryFor` 同口径（隔离档位 + 包根结构判定），避免资源包装进游戏不读的目录。

### 首页 3D 舞台生命周期

- 窗口最小化或游戏启动 / 运行中时自动释放 WebView2（暂停占位提示），恢复时按需重建；epoch 机制丢弃过期的异步初始化与脚本推送。

### 外观与窗口

- 新增「自定义」强调色：拾色器 + HEX 输入，按亮度派生配色，极暗 / 极亮输入自动修正可见度，顶栏前景自适应。
- 修复 Windows 窗口最大化后点「向下还原」没反应的问题（还原位置被改写时强制回默认居中尺寸）。
- 修复启动时恢复最大化状态丢失（首帧后再发最大化消息）。

### 其他

- Mod 列表显示 Mod 自带图标（Fabric icon / Forge logoFile / 常见路径兜底，限 1MB）。
- 皮肤工坊 / 编辑器导航意图化：「返回皮肤库」从任何入口打开都能直达皮肤库。
- 下载中心骨架屏加载态、页脚说明按分类显示；「设置 → 翻译接口 / 皮肤生成」等旧页签名文案对齐。

## v1.10.35（2026-12-28）

**主题：界面全量重构。**

### 各页签视觉统一翻新

- 设置、下载中心、皮肤库、批量汉化、存档、整合包、工坊等页签视觉重做，间距、卡片、按钮样式统一到一套设计语言。
- 顶栏按功能重新分组（主功能 / 工作台 / 任务 / 设置），图标与布局更清晰。

### 皮肤库 3D 预览升级

- 预览从自绘舞台升级为 WebView2 + skinview3d 实时 3D 舞台：可旋转缩放、行走/跑步动画、支持披风渲染。
- 顶栏配色改为跟随主题强调色（移除硬编码蓝色），随皮肤/主题切换。

### 交互修复

- 启动页「更换皮肤」「编辑外观」按钮直达对应页签，三按钮各归其位（皮肤工坊入口随实例翻译子页一并移除）。
- 任务中心悬浮按钮徽标改为白底 + 强调色数字，深浅主题下均清晰可读。
- 移除实例翻译子页（功能整合进主流程）。

## v1.10.34（2026-12-27）

**主题：联机发现修复（「进了房间但多人列表没有房主世界」）。**

### LAN 广播改为全候选网卡同时发送

- 根因修正：EasyTier 虚拟网卡启用后接口 metric 往往低于物理网卡，MC 的 `MulticastSocket` 会默认加入虚拟网卡上的组播组 `224.0.2.60`；此前只钉物理网卡发包，MC 收不到——表现就是「进了房间但多人列表没有世界」，而手动输入 IP 能进（那条路不依赖广播）。
- 新增 `collectLanInterfaceIpv4s`：收集全部候选网卡（物理私有网段优先、EasyTier 默认网段降权但保留、排除 169.254 与回环），广播器在每张卡上各起一个 UDP socket 并设 `IP_MULTICAST_IF` 同时发包；单卡绑定失败只跳过，全部失败退回系统默认路由。
- `pickLanInterfaceIpv4` 保留为首卡包装（测试/展示用），旧单卡参数 `multicastInterface` 仍兼容。

### 端口嗅探改回全卡监听

- `sniffLocalLanPort` 去掉 `interfaceIp` 钉卡参数，绑定 `0.0.0.0`（与 MC 加入组播的方式一致）：房主广播从虚拟网卡发出时不再漏嗅真实 LAN 端口。来源仍按「本机 IPv4」过滤，不会混入其他机器的世界——虚拟网卡上的本机广播也视为本机，这正是新语义需要的行为。

### 探测真实广播时校验来源

- `detectReachableLanBroadcast` 新增 `expectedHost`：要求广播包源地址等于房间码里的房主地址，避免同网段其他人的世界恰好同端口时被误判为「已可达」而跳过伪造广播兜底。

### 广播兜底路径崩溃修复

- `LanWorldAnnouncer._sendInterfaces` 曾初始化为 `const []`（不可变），逐卡记录发送网卡时抛 `UnsupportedError`：一般路径被 try/catch 吞掉导致自检文案永远显示「系统默认」；全部候选网卡绑定失败走兜底时该 add 无保护，会让广播启动直接崩溃。已改为可变列表，并补回归测试（强制 fallback 路径）。

## v1.10.33（2026-12-26）

**主题：3D 绘画体验升级。**

### 「3D 落点与涂画」入口突出显示

- 手绘页「3D 落点与涂画」从灰色 chip 改为实底强调色 `FilledButton.icon`：关闭态为取景框图标（view_in_ar），开启态为画笔图标（brush），一排按钮里一眼能找到。
- 皮肤页内置/本地皮肤卡的 3D 预览按钮同款主题色突出（浅底+描边+主题色图标），内置卡的 `_cardIcon` 新增 highlight 参数。

### 3D 绘画页滚轮独占

- 与手绘画布同款修复推广到 3D 视图：滚轮事件注册进 `pointerSignalResolver` 独占，鼠标在 3D 视图上滚动只缩放模型，页面不再跟着滚走，画布位置保持不动。
- WebView2 composition 模式插件直接转发滚轮不经 resolver，外包空注册 Listener 抢在 Scrollable 之前吃掉事件。

## v1.10.32（2026-12-26）

**主题：更新源测速、汉化体验与手绘画布滚轮。**

### 更新源竞速改吞吐量测速

- 探测从「首字节延迟」改为「实测吞吐量」：每源最多读 256 KiB / 2 秒，按字节/秒排序。
- 动机：gh-proxy 首字节 1s 但后续仅 ~19 KB/s，ghfast 首字节 3s、后续 ~345 KB/s；按首包延迟会把慢 18 倍的源排前面，且 19 KB/s 高于低速切源阈值不会自动换源，30 MB 更新包要下二十多分钟。
- 探测失败或超时的源仍留在列表末尾，最终下载失败由 NetFile 重试兜底。

### 安装卡片「将把原版覆盖成汉化版」提示

- 汉化重打包产物（文件名带 `_汉化`）内部 manifest 的 name 仍是原整合包名，装的时候会原地覆盖同名原版实例。安装确认框在「同名原版实例已存在且尚无汉化标记（`resourcepacks/mcworkshop_zh`）」时提示覆盖关系与保留原版的方法；读包失败宁可不提示，不阻塞安装。

### 汉化成功后的 warnings 不再 Toast 刷屏

- 一键汉化（modpack_tab）、工坊汉化（workshop_tab）、FTB 任务书（ftb_quests_tab）、Patchouli（patchouli_tab）写回成功后的 warnings（保留原文 / 跳过写回等，可能上百条）统一改为写运行日志（`⚠` 前缀），不再逐条弹 Toast；失败提示仍走 Toast。

### 手绘画布滚轮独占

- 画布滚轮处理注册进 `pointerSignalResolver`（同一事件全局只有一个回调生效）：鼠标停在画布上滚动时外层页面不再跟着滚走，画布位置保持不动，只缩放内容（0.25–6.0×）；缩放到边界也照常吃掉事件，页面不接盘。

## v1.10.31（2026-12-25）

**主题：翻译提速与两处修复。**

### 翻译性能（13 文件专项）

- 翻译并发默认 1→8（上限 24）；旧配置仅默认值 1 一次性迁移到 8，手动设置的低并发（如 4）不再被改动，超出上限夹到 24（`maxWorkersMigrated` 一次性标记）。
- 大批次请求超时自动拆半重试：`TimeoutException` 捕获后按顺序执行两半（避免供应商并发雪崩），单条超时另有一次补试。
- token 预算 6000→1200：长段落提前切批，常态请求不再贴着超时边缘。
- 逐 jar / 逐 Mod 串行请求合并为一次后端调用：合成 key（`__mcw_N__`）隔离同名不同译，术语注入按源文本匹配不受影响。
- 译文=原文不计成功：手册写回、Mod 词条、jar 元数据三处拦截，超时回填不再把英文当译文写进 SNBT。
- TranslateCache 闭包修复：闭包直接引用实例字段会把整个缓存对象捕获进 `Isolate.run` 导致跨 isolate 发送失败、后台落盘静默失效，改为局部变量。

### 启动器装 Mod 目录口径

- 自包含整合包安装外部 Mod、扫描模组列表、收集加载器线索统一走 `instanceModsDir`（首参为实例 gameRoot）：包根的 mods 不再误装到 `.minecraft/versions/<内部版本号>/mods`（列表和游戏都读不到）。与 `_loadMods` / 启动组装同口径。

### 皮肤手绘画布缩放

- 滚轮缩小放开下限 1.0→0.25×：画布容器固定尺寸，缩放只作用在内容上（缩小居中留白、放大裁边），不再出现「只能放大不能缩小」。
- `clampPan` 加 zoom≤1 保护（负可平移范围会触发 RangeError）。
- 「重置缩放」按钮从画布下方信息行移到画布右上角半透明药丸，非 1:1 时常驻可见。

## v1.10.30（2026-12-25）

**主题：修复汉化补下与整合包安装的重复下载。**

### 汉化补下链路（下载必要依赖）

- 依赖就绪判定改用与安装链路相同的 `hasManifestLoader`：Forge/NeoForge 实例的 client.jar 在 `inheritsFrom` 父版本目录时（官方 installer / HMCL 布局）不再误判「缺依赖」，不再每次一键汉化都去读 1–2 GB 的 zip 兜底或重复走下载流程。
- 补下前先复用本机资源：优先复制「MC 版本 + 加载器版本完全一致」的可启动实例（加载器版本按 `1.20.1-47.4.0` vs `47.4.0` 后缀口径比对），其次复用同 MC 版本实例或历史打开过的 `.minecraft` 里的 `assets/`、`libraries/`，免下 400–600 MB 原版资源；复用后按清单校验，缺什么才下什么（已存在且校验通过的文件直接跳过）。
- 搜索源与安装链路同口径：安装根、当前实例目录、游戏库、历史记录、扫盘发现的其它启动器游戏根（缓存 12 小时）。

### 安装链路

- 整棵复制继承型版本（Forge/NeoForge/Fabric）时按 `inheritsFrom` 链同时复制父版本目录，不再装出「缺原版 client.jar 的半残实例」随后又被判不就绪重新下载。
- 复用来源查找统一为 `findReusableVanillaSource`：可启动同版本实例优先，找不到时兜底覆盖「体检不可启动但 assets/libraries 完整」的 PCL 自包含包（资源在包根或版本目录下均可识别）。
- 复制成功后就绪判定改按清单 `hasManifestLoader`，与汉化链路一致。

### 资源报告

- 游戏根扫描（`_scanGameRoot`）识别 client.jar 时补查 `jar` 字段与 `inheritsFrom` 父版本目录，装好的 Forge 实例不再被资源报告误报「缺依赖」。

### 测试

- 新增 4 项：父版本目录 jar 判就绪、加载器版本前缀判等（含小版本区分）、不可启动自包含包仍可复用 assets/libraries、整棵复制带父版本目录。
- `flutter analyze` 无问题；全量 `flutter test` 3298 项通过。

## v1.10.29（2026-12-25）

**主题：修复整合包安装的版本识别与误联网问题。**

### 完整包版本识别重写

- `parseFullPackVersionText` 支持 JSON 解析与 `libraries` 依赖坐标识别：覆盖 MC 1.5–1.21 全版本、NeoForge / Fabric / Quilt / Cleanroom 加载器、1.17+ Forge 的 `fmlloader` 坐标；1.12.2 等老版本完整包不再识别失败。
- 文本兜底按出现次数统计选最优 MC 版本，避免把 `launchwrapper:1.12` 这类库版本误判为游戏版本。

### 安装误判修复

- 版本目录同时有原版与加载器版本 json（如 `1.21.1` 与 `1.21.1-NeoForge_21.1.119`）时，不再让原版 json 抢占加载器坑位，完整包正确识别为自带 Forge/NeoForge 环境。
- 新增 `normalizeBundledAssetIndexes`：PCL/HMCL 完整包版本 json 的 `assets` 字段留空时，按包内 `assets/indexes` 实际索引补齐（`assetIndex.id` → `inheritsFrom` 继承 → 唯一索引兜底），实例体检不再误判「环境不完整」而重新联网下载原版。

### 其他

- 版本管理选中强调色按实例真实根判断（`f6fc9bf`）。
- `normalizeBundledAssetIndexes` 的同步文件遍历走 `runCpuTask` 后台执行。

### 测试

- 新增断网安装测试：`HttpOverrides` 全局阻断网络，验证三类完整包（1.12.2 老版 / 1.20.1 fmlloader / assets 留空）安装全程零网络请求且识别为自带环境。
- `flutter analyze` 无问题；全量 `flutter test` 3294 项通过。

## v1.10.28（2026-12-24）

**主题：补齐 v1.10.27 后台化后的卡顿残留，词库页与翻译收尾全链路后台执行。**

### 词库页后台化

- 词库页 13 处同步落盘（撤销/新增/编辑/删除/复制为我的/清空/导入/CFPA 导入/加载文件/自动修复/批量翻译/试译入库/替换译词）全部改走后台排队写盘；需要备份时先在后台 isolate 备份旧词库，再覆盖，保证备份先于新内容落盘。
- 备份的两次同步 `copySync`、导入 `loadGlossary`、导出 `saveGlossary`、CFPA 资源包解析、首屏统计与建行全部移出主线程；`_pushUndo` 的 10 处备份调用一并受益。
- 大词库的统计与重排覆盖「我的 / 内置 / 全部」三种视图，统一放后台 isolate；后台重算被新编辑打断时以脏标记接力，不再沿用旧统计。

### 翻译收尾与缓存

- `mergeBackGlossary` 的术语索引改为按内容指纹缓存复用，每次翻译收尾不再重建 18 万条索引；词库页手动编辑复用同一增量索引（`beginGlossaryEdit` / `commitGlossaryEdit`）。
- 失败队列重试：缓存命中时同步返回保住点击即时恢复，缓存失效才后台合并，大词库下不再冻结一秒多。
- `TranslateCache` 新增 `loadAsync` 异步读盘与后台 JSON 解码，16 处翻译入口不再在构造时同步读几 MB 缓存。

### 长尾与写回后台化

- 单文件/批量页的长尾扫描（`scanJarLongTail`）与应用（`applyJarLongTail`）、选包预览、服务器插件 jar 回写、任务书写回、脚本批量写回全部移入后台 isolate。
- 资源包导出的逐条序列化与 zip 编码移入后台。

### 其他

- 整合包解包重试口径修正：明确为「共尝试 5 次（首次失败后最多重试 4 次，间隔 2/4/6/8 秒）」；「检查 Mod 缺失」路径的补解包补上「第 N 次重试」提示。
- 单文件页选包加序号防连选竞态；工坊质检回填词库补异常兜底。
- 新增 `runCpuTask` 统一重计算入口：生产走 isolate，测试环境自动同步回退。

### 测试

- `flutter analyze` 无问题；全量 `flutter test` 3286 项通过；`flutter build windows --release` 通过。

## v1.10.27（2026-12-24）

**主题：升级 Flutter 3.50.4，把汉化与安装链路的重活移出主线程，修复整合包解包被占用时的安装阻塞。**

### 框架升级

- Flutter 3.47.9 → 3.50.4（Dart 3.14.4）；按新 SDK 的拆分迁移界面层依赖：新增 `material_ui` / `cupertino_ui`，`lib` 与 `test` 中的 `flutter/material.dart`、`flutter/cupertino.dart` 导入全部迁移；CI 的 `quality.yml`、`release.yml` 同步钉到 `3.50.4`。

### 汉化链路优化（后台 isolate + 缓存）

- 生效词库：启动后在后台 isolate 预热「内置五层 + 用户词 − 忽略」并缓存，按内容指纹失效；生效词库的异步入口覆盖扫描、翻译、预览与重译，词库刚改完也不会在主线程重新合并 46 万条。
- 模糊索引：由「按首字符分桶、桶内逐条比对」改为先定位词尾边界、再按词表哈希直查，耗时只与文本长度有关；长词优先、词边界、大小写回退语义保持不变。
- 工坊扫描：JAR 解压、解析与词库预填整体放后台 worker，词库只传一次、模糊索引只建一次；新增逐包进度回调，坏包只影响自己，顺序与输入一致。
- 其他后台化：单文件/批量解析、导出资源包应用与安装收口接管（`applyWorkshopPackInIsolate` / `applyWorkshopPackAsFolderInIsolate`）、会话快照保存与恢复、翻译记忆/翻译缓存/词库落盘均不再占主线程；词库与缓存写盘排队合并，避免半截或互相覆盖。
- 单文件页、批量页与 FTB / Patchouli / 硬编码页的预览与重译改用异步生效词库；失败队列重试保留同步缓存读取，确保点击后立即恢复；翻译结束时回填词库改后台落盘。

### 安装与整合包修复

- 整合包解包改走 `unpackModpackWithRetry`（共尝试 5 次：首次失败后最多重试 4 次，间隔 2/4/6/8 秒递增，PCL 同款），文件被占用或临时 IO 失败时不再直接卡死安装；流水线阶段提示会显示第几次重试。
- Mod 中心安装：精简包在后台同一遍里解析并回传清单，主线程不再对几十 MB 的 overrides 整包 `decodeBytes`；本地 Mod 索引扫描、命中后的 jar 复用复制（批量后台复制、失败回退下载）、mrpack / CurseForge / MCBBS 的 overrides 解压落盘全部放 isolate。

### 测试

- 新增生效词库缓存与失效、后台扫描 worker 顺序与进度、模糊匹配语义、后台会话加载等用例；`flutter analyze` 无问题，全量 `flutter test` 通过，`flutter build windows --release` 通过。

## v1.10.26（2026-12-23）

**主题：修掉老版本整合包「汉化包装了但游戏不读」，以及导出时覆盖掉模组自带中文的两处问题。**

### 修复

- 1.12.2 / 1.18.1 等 1.19.3 之前的版本不认资源包 ID 的 `file/` 前缀，汉化包塞进了 `resourcepacks/` 却不在游戏的资源重载列表里，任务书整片英文。现在按实例 MC 版本决定写法（`<1.19.3` 裸名，`>=1.19.3` `file/<名>`），旧 `options.txt` 里的错误写法在重新应用或启动兜底时自动纠正；1.12.2、1.18.1、1.20.1、1.21.1 均已实测。
- 导出汉化包只写 `en_us` 的 key 集，整文件覆盖会冲掉模组 jar 自带 `zh_cn` 里多出来的键（如 DeceasedCraft 的 `hordes` 25 条尸潮提示、基因英雄的 `benstitans` 20 个泰坦名会回退英文）。现在导出会把 jar 自带 `zh_cn` 的额外中文并入产物，JSON 与 `.lang` 都支持，不覆盖已有译文。
- 启动计划无条件注入 `-Dlog4j.configurationFile=…/assets/log_configs/client-1.12.xml`，该文件在 1.12.2 实例里常缺失，导致 INFO 日志全丢、`logs/latest.log` 不生成、`launch-smoke` 误判未进主菜单。现在仅在文件存在时注入，缺失时交给 jar 自带配置。

### 测试

- 新增 `test/workshop_apply_old_version_test.dart`、`test/extra_zh_merge_test.dart`、`test/launch_plan_log4j_test.dart` 共 14 条。

## v1.10.24（2026-12-22）

**主题：收紧安装包校验口径，把门面站与更新清单的发布全部自动化。**

### 修复

- 设置页「校验安装包」在 SHA256 与官方值不符时，仍提示「GitHub 包哈希不一致属正常、可放心安装」。这条旧口径把「CI 重新编译导致哈希不同」的历史经验写成了放行话术，现在只要不一致一律按不可信处理，并提示重新获取官方安装包。

### 发布链路

- 更新清单收归主仓库 `docs/version.json`：CI 出包后取安装包**真实 SHA256** 重写清单，经 GitHub 内容 API 提交回 `main`（方案 B），哈希不再人工回填。旧独立仓库 `mc-workshop-update` 降为第一备源，兼容只认旧源的旧客户端。
- CI 写清单时校验更新说明中的版本号，写入遇并发冲突自动重试。
- `tools/release.ps1` 一键发版串起门面站同步与旧仓库同步；修掉门面站发布时子进程未拿到 `GITHUB_TOKEN`、Pages 实际没发出去的问题。
- `docs/UPDATE_HOSTING.md` 补「方案 B 现状」说明，写清主源、备源、过渡期与发版命令。

## v1.10.23（2026-12-22）

**主题：修掉「纯手册 jar + 导出资源包」的静默失败，补齐发布链的哈希校验。**

### 修复

- 单文件页 `_runLongTailOnly`：没有 `assets/*/lang/` 的纯手册 jar 在「导出资源包」模式下，`applyJarLongTail` 算出的 `patchouliEntries` 被丢弃，既不并包也不写回，界面却显示「完成！手册类 N 条」，磁盘上没有任何变化。现在真正写出一个只含手册 `zh_cn` 条目的资源包 zip（`exportLongTailResourcePack`），导不出时明确报错。
- 资源包模式下服务器插件文案仍必须就地改写原 JAR（插件不认资源包）。这条以前没有任何提示，现在单文件页与批量页都会在警告里如实说明，并指出 `.disabled` 备份。
- 长尾翻译完成后 `_longTailPending` 改为重扫得出，不再硬写 0 —— 被占位符校验拒绝的条目会如实留在待译数里。
- `docs/version.template.json` 与门面站的安装包 SHA256 此前写的是本地打包值（`38bfcb4f…`），而更新器实际下载的 GitHub 资产是 `665639ab…`，`auto_updater` 判 mismatch 会删包并报「安装包校验失败」，1.10.21 用户点更新必然失败。现改为以发布资产为唯一真源。
- `release.yml` 新增「安装包哈希 ↔ 声明值」交叉校验步骤：不符时在 Action Summary 里直接给出可粘贴的 `version.json`。

### 测试

- 新增 `test/long_tail_jar_test.dart` 2 项：纯长尾 jar 的资源包必须真的落盘并含 `pack.mcmeta` + 手册 `zh_cn`；无手册条目时返回 null 且不产生空 zip。

## v1.10.22（2026-12-22）

**主题：单文件 / 批量入口补齐 jar 内长尾格式（Patchouli 手册 + 服务器插件文案）。**

### 改动

- 新增 `lib/core/long_tail_jar.dart`：把「能在单个 jar 里闭环」的两类长尾格式（Patchouli 手册、服务器插件文案）补到单文件页与批量页；FTB / BQ / 脚本 / 光影属目录级，仍只走整合包。
- 单文件页：无 lang 文件的纯手册 / 纯插件 jar 也能进；新增 `_runLongTailOnly` 与「同时汉化」开关；资源包模式把手册条目并入同一 zip。
- 批量页：新增「含手册类」开关（默认开），逐 jar 跑长尾并把手册条目汇总进批量资源包。
- 服务器插件侧：颜色码开头不再整条丢弃；YAML 序列项（`- "..."`）抽取并原格式写回。
- `lang_parser`：严格 `jsonDecode` 失败后再宽容解析（注释 + 尾随逗号）。
- `remaining` 剔除 `baseTranslations`：已含官方中文的键不再计入待译。

### 修复

- `rewriteJarEntries`：备份必须排在读原包之后——`disableOriginal` 把原 jar 重命名走后，原顺序会 `PathNotFoundException` 并让长尾写回整段失败。
- 单文件页：已含官方中文的手册不再被说成「已全译」（改走 `skipReason`）；`applyJarLongTail` 补传 `backupMode`；翻译完成后待译数归零。
- 锁盘颗粒阈值 12° / 0.78~1.26 / 24 / 4 的代码注释与 `grain_candidate_ab.dart` 档位注释同步为新值；新增 `applyPaletteLockedNoise` 默认阈值回归测试。

## v1.10.21（2026-12-21）

**主题：锁盘颗粒的候选条件放宽并全量回烘，皮肤质感回来了。**

### 改动

- `applyPaletteLockedNoise` 的候选条件从「色相 ≤4°、明度比 0.9~1.1、彩度差 ≤8」放宽到「色相 ≤8°、明度比 0.82~1.22、彩度差 ≤16」，覆盖率保持 0.45。之前口子太严几乎找不到可换的相邻色，颗粒等于没生效；现在平涂区约 17% 的 2×2 块会换成同色相相邻一档，色数不变。
- 250 张内置皮肤按这一版全量回烘。

## v1.10.20（2026-12-21）

**主题：皮肤质感的根因修复——噪声不再排在限色之前，改由限色后的锁盘颗粒提供质感。**

### 改动

- 限色前的自由抖动覆盖率 `kSkinNoiseCoverage` 从 0.6 改为默认 0；噪声提亮不再朝白色混，改成同色相只抖明度（`_noiseShade`）。
- 新增 `applyPaletteLockedNoise`：只在图里已有颜色之间做 2×2 方形颗粒，色数不变、色相不变。
- 250 张内置皮肤按新流水线全量回烘。

## v1.10.19（2026-12-21）

**主题：皮肤卡片两处观感修复。**

### 改动

- 小人尺寸按预览区高度自适应（不再写死 68×136，避免窄卡片里腿穿出框外）。
- 拼小人时每块分区的边界对齐到整设备像素，缩放后不再出现半像素采样导致的接缝错位与丢格。
- 预览区底色改为中性冷灰；悬停反馈改成整张卡级别的 2px 描边 + 微染色 + 投影。

## v1.10.18（2026-12-21）

**主题：皮肤库展示区重做——从「一排空格子」变成能看清角色的卡片。**

### 改动

- **预览从卡片底色上「裸摆」改成独立舞台**：`_previewStage` 给每张卡加一块极淡品牌色渐变 + 内描边的区域，浅色主题下轮廓不再糊成一片白。
- **小人放大到 68×136**（原内置 48×96、本地 64×128），6 列网格里能看清发型与配色。
- **操作按钮只在悬停时出现**，收进一枚半透明药丸；默认视图干净，也不压角色头。图标改用 `InkWell + 24×24`（`IconButton` 在 M3 下自带 40×40 下限，两枚并排会宽到盖住半张脸）。
- **卡片底部信息分层**：名称一行（12px/600），下面用 `Steve/Alex`、`披风`、`使用中` 三枚小标签，「启用 / 安装 / 删除」由裸文字链改成整行按钮（主操作淡绿填充、删除描边红）。
- **桌面端悬停反馈**：`_SkinTile` 监听 hover，边框转品牌色 + 轻微投影，250 张格子里能立刻看出鼠标在哪张。
- `SkinFigure` 新增 `backdrop` 开关（默认 true 保持原样），皮肤库卡片传 false——原来那层 4% 黑底在新舞台里会变成一块灰板。
- 网格纵横比：内置 0.72 → 0.78，本地 0.68 → 0.74，配合更大的小人，卡片不再显得空。

### 验证

- `flutter analyze lib tools` 干净；新增 `tools/skin_tab_cli_test.dart` 用 CLI 渲染整页落图（`build/cli_skin_grid.png`、`build/cli_skin_grid_hover.png`），hover 态断言 3D 图标出现 1 个。
- 全量 `flutter test`：结构断言 `skin_site_entry_test` 改为锁「舞台撑满 + 两处调用」；`isolate_decode_feasibility_test` 单跑通过（全量并发下会因计时抖动偶发失败）。

## v1.10.17（2026-12-21）

**主题：直绘打通「只输角色名」——真实模型写 spec 实测可用，并补上最关键的身份字段 `beard`。**

### 实测结论（DeepSeek-V4.1-Flash via SiliconFlow）

| 角色 | 耗时 | 产出 | 自检 |
|---|---|---|---|
| 关羽 | 2.7–3.0 s | 3 份 spec → 3 张候选 | 3/3 通过 |
| 钢铁侠 | 3.1–3.4 s | 同上 | 3/3 通过 |
| 美杜莎 | 3.3–3.6 s | 同上 | 3/3 通过 |

9/9 张全过尺寸/覆盖率/头部非空断言。整条链上模型只写 spec（约 150 token/份），编译、绘制、校验全在本机。

### 新增

- `spec` 新增第 27 字段 `beard`（胡须色，可空）：上唇 1 行 + 下巴 2 行。Python（`direct_skin_gen.Spec` / `spec_to_ops.comp_head`）与 Dart（`DirectSpec` / `_head` / `vars`）同步实现，`dump_specs.py` 一并导出。
- `tools/direct_spec_try.dart`：真实接口试跑脚本。`CFG` 指配置 json、`NAMES` 给角色名（逗号分隔），产物落 `build/spec_try/`（PNG + spec json + 报告）。

### 修复

- `chatCompletionError` 认 `{code, message}` 形状（硅基流动等网关不是 OpenAI 的 `{error:{message}}`）。此前这类 400 在界面上只剩"接口失败（400）："，看不到原因。
- 直绘 UI：名字不在定稿目录里不再禁用按钮，改为「让模型写规格，直绘 3 张」；定稿角色仍走 0 token 的本地目录。

### 踩坑（已写进 docs/direct_skin_rules.md 第 15/16 条）

- `flutter_test` 的 binding 把真实 HTTP 全部拦成「400 + 空 body」，会让排查误判成 Key/模型名错。test 里要真联网必须先 `HttpOverrides.global = null`。
- 模型不缺点配色能力，缺的是"可变标志"：不提示就会把关羽画成普通肤色、漏掉长髯。

### 回归

- Python：`spec_to_ops --check` 12 张（悟空/杨戬/关羽 × 原版+3 变体）全零差异；`ultraman_to_ops --check` 四款全零差异。
- Dart：engine / catalog / spec 编译器 / spec 解析器四条线全绿，`flutter analyze lib tools` 干净。

## v1.10.16（2026-12-21）

**主题：「AI 直绘」在 App 内跑通——用户输角色名，本机执行 ops IR 逐像素出图，出 3 张换色候选让用户自己挑。渲染器与已入库 250 张皮肤一行未动。**

### 架构：两条并列的生成路线

| 路线 | 输入 | 像素从哪来 | 费用 |
|---|---|---|---|
| 内置渲染器（现状） | `SkinRecipe` | `paintPixelSkin()` 现算 | 模型出配方的 token |
| AI 直绘（新增） | 角色名 → `ops IR` | `DirectSkinEngine` 逐像素烧 | 0 |

产物归一：两条路都落到 `_skinPng` / `_capePng`，预览、3D、入库完全共用，所以没动任何下游代码。

### 新增

- `lib/core/direct_skin_engine.dart`：ops 执行器（7 原语 + `shade`/`mix` 颜色表达式）。UV 一律查 `skin_uv_layout.dart`，**没有第四份块表**。越界写静默丢弃（冠峰/鳍靠这个溢出到正面），取整用截断不是四舍五入。
- `lib/core/direct_skin_catalog.dart`：名字 → IR → 三套配色的目录。关键词最长匹配（"迪迦奥特曼"不会被"奥特曼"抢走），未收录返回 `null` 而不是糊一个近似角色。
- `lib/ui/skin_craft_page.dart`：AI 设计页新增「AI 直绘 · 本机逐像素」卡片——角色名筹码、直绘按钮、三张候选缩略图，点一张进预览。
- `assets/direct_ir/`：6 个定稿角色的 IR（悟空/杨戬各带披风 IR）。
- `tools/dump_ir.py`：导出 IR + Python 侧像素，给 Dart 对拍。
- `tools/direct_skin_engine_test.dart`：Dart ↔ Python **逐字节**对拍（7 份 IR）。比 RGBA 不比 PNG——两边编码器不同，字节必然不同，能承诺的只有像素。

### 验证

- 7 份 IR：Dart 与 Python 首跑全零差异。
- 10 套配色全部过自检（尺寸 / 覆盖率 / 头部正面非空）；原色三套与基线零偏差。
- `flutter analyze lib` 干净。
- 自检第一版把披风的覆盖率下限按皮肤卡（20%），披风实测 18.2% 稳定误报 → 改成皮肤 0.20~0.85、披风 0.08~0.60 两档。

### 已知

- 直绘不进生成历史（历史语义是"配方可重绘"，直绘必须靠 IR 重绘，混进去会让微调按钮对没有配方的产物按配方重画）。
- 只覆盖 6 个定稿角色；表外名字走"明说没做"，模型现场写 IR 的闭环还没接。
- 未在 Windows 运行体实机点过这一页（只跑了执行器/目录/配色的自动化测试与 `analyze`）。

## v1.10.15（2026-12-20）

**主题：四款奥特曼脱离内置绘制器，改用独立脚本逐像素直出——头盔留脸窗、中央鳍通到后脑、胸口 2×2 彩色计时器、红色分档压在指定行列。**

### 为什么另起一套

内置绘制器是「配方 JSON → 通用人物」的通用管线：帽子只有 hair/cap/hood/helmet 四档（helmet 是整壳挖两个眼洞），头冠只有 center/horns/stripe，躯干的红色只能靠 `decorOuter` 那几档部件。奥特曼需要的是「头盔壳扣在头上但脸敞开 + 中央鳍从头项贯到后脑 + 胸口计时器 + 四肢红纹按行切」——这些塞不进配方字段，硬塞的结果就是之前那批「银色光头外星人」（`outer.hat='none'` + `head.crest` 撑剪影）。

### 新脚本

`tools/ultraman_gen.py`：纯标准库（zlib/struct），按 `BASE_BLOCKS`/`OUTER_BLOCKS` 直接写 64×64 RGBA，不 import 任何 Dart 绘制代码。

| 角色 | 主色 | 头饰 | 眼睛 | 特征 |
|---|---|---|---|---|
| 初代 | 银 + 红 | 红中央鳍 | 黄杏仁 | 红肩胸 + 红侧条 + 红靴 |
| 迪迦 | 银 + 红 + 紫 | 红中央鳍 | 黄杏仁 | 紫色侧带压在身体两侧 |
| 赛罗 | 银 + 红 + 蓝 | 金头镖 + 金腕环 | 蓝杏仁 | 小臂蓝块、腿侧红纹 |
| 泰罗 | **红底** + 银胸板 | 金头镖 + 金腕环 | 黄杏仁 | 胸口银板 + 计时器 |

绘制要点：
- **头盔壳比脸深一档**（壳 `#D9DEE8`×0.96，脸 `#F2F5FA`）：同色的话 3D 里读成一块白板。外层头正面只留 0~1 行额带 + 两侧各 1 列颊护，中间 6×6 全清 → 脸从壳里透出来。
- **眼睛 2×3 实心杏仁**，外上角 +16% 白、下眼睑混 18% 暗、只有一个白高光点。第一版在眼里塞明暗切分，3D 里出现锯齿，已去掉。
- **中央鳍**：外层头顶面正中 2 列，从前沿贯到后沿，再往下压到额头 2 行；侧面各 1 列、背面 2 列同步，3D 侧看才是一条连续的鳍。
- **四肢**：肩头红要同时画到**顶面**（俯视才不糊）；手臂内侧两列压暗当「与躯干的缝」；红腿的膝线用暗红而不是灰，否则红底上会浮出一条亮带。
- **腰线改暗缝**：第一版用红色横带分躯干/腿，3D 里读成红内裤，改成 `b_dark*0.90` 的暗行。

### 校验

`skin_probe_audit.py --per-file`：4 张 64×64、`alpha_binary 100%`、颜色数 57–74、封面覆盖率 0.456、左右镜像一致率 0.79–1.00。

### 兼容

- 资产文件名不变（`ultraman-{classic,tiga,zero,taro}.png`），`manifest.json` 无需改；已同步到安装体 `D:\MCWorkshop\data\flutter_assets\assets\builtin_skins\`。
- `tools/render_ultraman_builtin.dart` 加闸门：默认跳过（防止用旧 canonical 模板把新图覆盖回光头），要跑旧的得设 `MC_LEGACY_ULTRAMAN=1`。
- **App 内输入「迪迦奥特曼」等关键词仍然是 `recipe_generator.dart` 的 canonical 模板**（光头造型），与内置库这四张不一致——这一步没动，需要一起改再说。

## v1.10.14（2026-12-20）

**主题：内置 250 张皮肤按新管线全量重绘（帽子/腿/手臂/躯干四项一起生效），并把「25% 不画外层头」的抽签收窄到只管自动头发——硬质头饰不再被统计手段删掉。**

### 重绘

- 246 张按五份配方（`builtin_* / demo / character / replacement / daily`）+ 4 张奥特曼（canonical 模板）全量覆盖 `assets/builtin_skins/`，同时同步到安装体 `D:\MCWorkshop\data\flutter_assets\assets\builtin_skins\`。
- 改前备份：`D:\MCWorkshop\_skin_before_250_223945`。
- 逐像素对比：平均 **78%** 的像素发生变化（这批资产是帽子轮之前渲染的，四项改造一次性落地）。

### 帽子抽签收窄（重要）

全量重绘后体检发现 **81/250（32%）** 的外层头为空，其中包含 `baker-hat`（名字就叫面包师帽，帽子没了）和三款奥特曼（头盔被删）。原因：

`noHatOuter` 那条 25% 抽签原本覆盖**所有**帽型，但它的原始理由是「露出内层那块短发」——前提是内层真画了头发。抽到 `cap`/`helmet`/`hood` 时内层没有发面承接，一抽就是一个光头。

改为只看 `hatStyle == 'hair'`（自动长出来的头发）才抽空。效果：

- 外层头为空：81 张（32%）→ **26 张（10.4%）**；
- 50 条对照集的 `head` 中位覆盖 **不变**（0.266，真人 0.279）——因为对照集里被抽掉的本来就都是 hair 档；
- `baker-hat` 0 → 184 像素、奥特曼三款 0 → 376 像素，头盔/厨师帽回来了。

### 测试

全量 **3192** 通过（`skin_outer_decor_test` 等无需改动；抽签收窄不影响任何依赖显式 hat 的断言）。


### 同批 UI 文案对齐

- 皮肤生成器顶部横幅原写「**全程不生成参考图**」，但同页就有「参考图（可选）」上传卡片且真会调视觉模型 → 改为「全程不调用生图模型，没有「等出图」这一步（也可附一张参考图，交给视觉模型看懂后再画）」；教程页与接口配置区同步。
- 教程页「用「只做头像」模式」——该入口早已不存在 → 改写为指向「皮肤编辑 / 手动绘制」。
- 接口配置区一段话里裸露的 Markdown `**不调用生图模型**` 星号已去掉。
- 四款奥特曼资产已由 `tools/ultraman_gen.py` 重出并并入 `assets/builtin_skins/`（与安装体同步）。

## v1.10.13（2026-12-20）

**主题：躯干外层从「领口 1 行 + 下摆 2 行」的横条改成竖条（衣襟/背带/侧缝），并让躯干也脱离 55% 配额、按名字独立抽签，剖面形状第一次与真人同向。**

### 改了什么

- `_fillBodyOuter`（`pixel_skin_outer_wear.dart`）改为**分级返回**（0 没穿 / 1 竖条 / 2 成片 / 3 整件），四档形态：
  - `sel < 24` → 不画（哈希实测 24 才对应真人 31% 的空率）；
  - `shape < 44` 单条衣襟（正面 1 列 + 背面 1 列）；`< 64` 四条竖线（正背各 2 列、侧面留空）；
    `< 84` 三条衣襟 + 两条背线 + 两侧侧缝；`< 90` 只盖正面一整面（围裙/马甲）；
    其余四面铺满（整件）。
  - **一处横条都不画**——领口/下摆横条会让逐行剖面在第 0 行和末两行戳出尖峰。
- `_drawOuter` 里躯干与四肢一致地**脱离 55% 配额**：`decorOuter || dropBody` 都走 `_fillBodyOuter`，配额不再整块删掉外衣。
- 部件层（腰带/翻领/胸徽）加 `bodySolid` 门控：只有档位 ≥ 2（真有成片衣面）才画。竖条背带上悬空挂一条腰带既不合语义，也会在第 8~9 行戳出整行 1.0。
- 显式 `outerDrop: 'limbsBody'` 仍是硬开关：走 `outerDrop.isNotEmpty && dropBody` 直接清空躯干（不能被抽签救回来，否则 A/B 对照与参考图路线失效）。

### 量化（50 条现代配方对照集，躯干外层 4 面）

| 指标 | 真人 587 | 改前（v1.10.12） | 改后 |
| --- | --- | --- | --- |
| 有外层比例 | 69.2% | 92.0% | **68.0%** |
| 均值 | 0.184 | 0.149 | **0.188** |
| 中位 | 0.076 | 0.112 | **0.062** |
| 有则均值 | 0.266 | 0.162 | **0.276** |

逐行剖面（正面 12 行）改前是 `0.51 0.26 0.33 0.10…0.35` 两端尖中间塌，改后是 `0.32 0.30 0.33 0.31 … 0.30 0.30`——**平的**，与真人 `0.20 0.26 0.26 0.25 … 0.20 0.19` 同向。分布 `28/6/5/5/2/0/0/0/0/4` vs 真人 `318/109/57/25/9/11/5/3/6/44`。

### 踩坑

- 中途实测才确认：50 条配方里只有 16 条是 `decorOuter`，另外 34 条被 `covSel < 55` 整块删掉外衣、只剩部件层——**「有外层 88%、剖面两端尖」其实是部件层（腰带/胸徽）撑出来的假象**，不是衣服。所以先解耦配额，再给部件层加门控，两步缺一不可：只解耦，presence 冲到 92%；只门控，衣服还是横条。
- 中间试过「正背两面整铺 + 侧面留空」（0.5）当长尾档，实测 0.5~0.6 那一档堆了 10%、真人只有 1.9%，改成「只盖正面」（0.25）后均值从 0.210 落到 0.188。
- `_fillOuterTrimRows` 至此彻底无人调用，已删除（analyzer `unused_element` 清零）。

### 测试

`test/skin_outer_decor_test.dart` 按新语义重写：核心断言从「领口 1 行 + 下摆 2 行铺满」改成「**12 行像素数完全一致**」（任何横条都会破这条），并新增档位集合断言（0/1/2/8 必须都出现、不许有交集外的值）。全量 **3192** 通过。

## v1.10.12（2026-12-20）

**主题：手臂（袖子）外层跟着腿一起解耦配额，从「要么 5 行粗袖口、要么全空」改成「一道袖口 / 卷边 / 半袖 / 整袖 + 34% 不画」，按 587 张真人皮肤的手臂实测定形态。**

### 手臂外层（`lib/launcher/pixel_skin_outer_wear.dart` 新增 `_fillArmOuter`）
- 旧逻辑两档都错：装饰档 `_fillOuterTrimRows(trunkOnly:false)` 给**5 行 × 4 面**（0.417，真人逐面中位数 0.083 的五倍），配额档（55%）一个像素都不画。50 张的直方图因此只在 0~0.1 和 0.4~0.5 各堆一堆，0.5 以上整段是空的。
- 现在按名字哈希独立抽签（`#armouter` / `#armshape`）：
  - `sel < 38` → 不画（哈希在这批名字上偏聚，38 才对应真人 31.4% 的空率；用 31 实测只有 12% 空）；
  - `shape < 55` → **一道袖口**（四列占一行 = 0.083，正是真人逐面中位数）；
  - `shape < 75` → **卷边**（正面/背面 2 行、两侧 1 行）；
  - `shape < 84` → **半袖 4 行**（0.33）；`shape < 92` → **半袖 7 行**（0.58）；
  - 其余 → **整只袖筒**（四面铺满，明暗交给后面的柔边/坡/打光/噪声）。
- 露肤配额（`bareLimbs`）下内层下 1/3 是肤色，短袖只收一道袖口，不再往上铺半袖。
- 一个必须记住的坑：**袖口行要按各自的块算**。第一版把右臂的 hem（y=43）传给左臂，左臂外层块起点是 (48,48)，结果左臂永远 0、而且把袖色写到了 y=43 这种臂外坐标上（污染别处）。现在 `_fillArmOuter` 内部按 `f.sideY` 自己算。
- 显式参数仍是事实、不被哈希覆盖：`lockOuter`（参考图/默认皮肤）、无名字的配方、以及调用方显式传 `outerDrop`（A/B 对照开关）都走旧的实心袖路径；只有「自动配额」这条线才抽签。自动配额（55% 无外层）只管躯干，手臂和腿一样独立分档——跟着配额走实测只有 46% 有手臂外层，永远补不上真人的 68.6%。

### 量化结果（现代 50 条对照集，手臂 4 面 right/front/left/back）
| 指标 | 真人 587 | 旧版 | 新版 |
|---|---|---|---|
| 有手臂外层 | 68.6% | 58.0% | **78.0%*** |
| 均值 | 0.190 | 0.198 | **0.204** |
| 中位数 | 0.092 | 0.167 | **0.083** |
| 有外层时均值 | 0.277 | 0.341 | **0.261** |

\* 这个口径会把「臂末端 1~2 行轮廓/接触阴影」也算成有外层，纯袖子出现的比例是 66%（`sel >= 38`）。真人 68.6% 同样含这类像素。

覆盖率分布（10 档，真人按 586 归一 / 新版 50 张）：真人 `51.7 / 17.1 / 11.3 / 7.3 / 2.4 / 1.4 / 1.2 / 0.9 / 0.5 / 6.3`（%），新版 `58 / 16 / 10 / 2 / 0 / 6 / 0 / 0 / 0 / 8`。双峰（细袖口 + 少数整袖）立起来了，0.3~0.4 那档仍偏薄。

### 测试
- `test/pixel_skin_test.dart` / `test/skin_face_width_test.dart` 里的两条外层断言保持不变即通过——它们走的是无名字配方与显式 `outerDrop`，正是这次划给旧路径的部分。
- 全量 `flutter test --no-pub`：3192 个通过。

## v1.10.11（2026-12-20）

**主题：腿部外层与躯干/手臂配额解耦，从「要么 0、要么 5 行裤脚」改成「窄缝 / 裤脚 / 膝带 + 38% 不画」，按 587 张真人皮肤的腿部实测定形态。**

### 腿部外层（`lib/launcher/pixel_skin_outer_wear.dart` 新增 `_fillLegOuter`）
- 旧逻辑只有两档，都在错的一侧：装饰档 `_fillOuterTrimRows(trunkOnly:false)` 一次性铺 **5 行 × 4 面**（覆盖率 0.417，真人 0.107 的四倍）；配额档（55% 的皮肤）**一个像素都不画**。两档合起来，50 张的中位数被压成 0.000。
- 现在腿部不看躯干/手臂的二元配额，按名字哈希独立抽签：
  - `sel < 38` → 不画（真人 38% 完全没有）；
  - `shape < 45` → **一列窄缝**贯到底（front/back 各一列 + 两侧各 2 行缝线）；
  - `shape < 75` → **两行裤脚**（四面各 2 行）；
  - 其余 → **膝带**（中段正面/背面 3 行，侧面留空）。
- 布料末端（`hemRow`）：露肤配额（`bareLimbs`）会把内层下 1/3 改成肤色，外层再画到脚踝就等于给裸小腿套一圈裤脚。现在裤脚与窄缝都截止到 `h*2/3` 的最后一格，窄缝也不再压到鞋/靴那一格（正面预览里是一条竖线划过鞋面）。
- `lockOuter`（默认皮肤 / 参考图模式）仍走旧的实心裤筒继承路径，内置 11 条皮肤输出不变。
- 反直觉结论：**配方写 `legStyle:'full'` 也不给整裤筒**。真人的裤子画在内层 base 腿，外层只补一道缝线/裤脚；我们的 base 腿本来就是裤色，外层再铺满等于把裤子画两遍，覆盖率直接顶到 1.0。

### 量化结果（现代 50 条对照集，腿部 4 面：right/front/left/back）
| 指标 | 真人 587 | 旧版 | 新版 |
|---|---|---|---|
| 有腿部外层 | 65.2% | 34.0% | **62.0%** |
| 均值 | 0.220 | 0.142 | **0.107** |
| 中位数 | 0.122 | 0.000 | **0.167** |
| 有外层时均值 | 0.337 | 0.417 | **0.173** |

按 6 面（含 top/bottom）口径的中位数：真人 0.107 / 旧 0.000 / 新 0.143。频率与均值都对上了，仍缺真人那条「少数皮肤整腿包满」的长尾（有外层时均值 0.337 vs 0.173）。

### 连带影响
- 整体覆盖率 0.491 → 0.457（真人 0.472），外层整层 0.232 → 0.146（真人 0.181）。
- 8×8 块差分（相对 `hat_ring3`）：改动集中在 x0/x8 的 y40/y56 四个腿块；其余块是 `_limitGlobal` 代表色集合微移带来的 1~2 档色差，非 bug。
- 修回一处帽子回归：自动头发（`hatStyle:'auto'` 且内层无头发）退回 cap 铺法时把顶面铺满 8 行，读作帽壳；现在这一档留最前一排空（8×7），显式 `hatStyle:'cap'` 的真帽子不变。
- 三个测试按新语义更新：`pixel_skin_test.dart`（腿外层改成「出现裤色像素」）、`skin_outer_auto_test.dart`（腿从「铺满」改成「不许铺满」上界 + 自动头发顶面 56）。

## v1.10.10（2026-12-20）

**主题：外层帽子从「包死整颗头的壳」改成「沿头顶一圈的环 + 刘海 + 鬓角」，按 587 张真人皮肤逐面覆盖率定形状。**

### 外层头形状（`lib/launcher/pixel_skin_outer_draw.dart`）
- 4 个面的铺法全部按真人逐面实测重写（真人 / 旧版 → 现在）：
  top 0.188 / 0.875 → 0.188（只铺前缘 6×2）、bottom 0.000 / 1.000 → 0.000（整面留空）、
  side 0.297 / 0.500 → 0.313（顶 2 行 + 第 3 行中间 4 格，40% 的皮肤铺 3 行）、
  front 0.430 / 0.156 → 0.406（刘海 2 行 + 两道单列鬓角垂到第 6 行）、back 0.375 / 1.000 → 0.375（顶 3 行）。
- 整层外层头覆盖 0.672 → **0.266**（真人 0.279）。整图不透明覆盖 0.491 → 0.446（真人 0.472）。
- **底面必须留空**：那 64 格在 3D 里永远朝下，真人 0% 覆盖，铺满只让半径大一圈。
- **正面要加厚而不是减**：真人的头发是压在脸上的（0.430），旧版只抠 1 行（0.156）。
  鬓角只沿最外 1 列：内层紧凑五官占 x9–14，占 2 列会啃掉外眼角的眼白。
- 内层没头发（`hairStyle=none`）时不走发环形状，退回 cap 的实心铺法——薄发环下面
  没有内层发面承接时，3D 下读作「光头戴发箍」，比实心壳更怪。内置 11 条皮肤全是
  `style=cap`，输出不受影响。

### 量化设施（`tools/`）
- `skin_probe_audit.py`：纯标准库 64×64 指标器（自写 PNG 解码，支持 1/2/4/8/16 位与调色板/灰度/RGB/RGBA），
  出覆盖率/精确色数/可视色数/Sobel 边缘密度/逐部位亮度/镜像一致率/外层按部位/眼对比。
- `render_control_set.dart`：固定对照集渲染。`--dart-define=RECIPE_FILE=` 可换配方库，
  `PROG_OUT` 指定输出目录，`SKIN_*` 环境变量扫参（默认不传即绘制器默认值）。
- `_montage.py` / `_montage_head.py`：纯标准库拼图，做改前改后并排对比。

### 结论性负结果（别再重复试）
- **明度阶梯归一化（现已移出 lib，见 `tools/ladder_norm_probe.dart`）不该转正**：它按「三段算术均值」定锚，
  头发把头顶压到 0.470（真人 0.461）之后，它又把头顶回 0.558。默认值保持 0.0。
- **边缘密度不是某一处 pass 造成的**：关横向渐变 0.255→0.233、关结构光 0.250、关材质笔触 0.262、
  关接缝描边 0.239、关噪点 0.238、窄面行内压平 0.255→0.255（手臂行内 0.11 一格没降，
  行间反而 0.20→0.26）。六项各贡献 0.01–0.02，是「处处细节各多一两个像素」的累积型过密，
  要动的是每面的细节数量上限，不是某条渐变。
- **对照集必须用现代配方**：`character_recipes.json`(78) / `replacement_recipes.json`(100) /
  `builtin_recipes.json`(11) 共 189 条**没有一条有 hairStyle**，拿它们量头部差距是错的
  （会把「配方没写头发」误判成「绘制器不会画头发」）。`daily_recipes.json` 50 条全带 hair。

## v1.10.9（2026-12-20）

**主题：拿「好看」和「不一样」当可测指标——同批去撞脸、美学分排序、逐部位单色预检、程序化笔触。**

### 同批候选去撞脸（`lib/core/skin_diversity.dart`）
- `SkinPairDistance` 三段加权：调色板 0.45 / 头部 0.35 / 剪影 0.20；阈值 `kSkinBatchMinDistance = 0.22`。
- 调色板距离分两层：调色板本身 65% + 「按部位解析槽位后的实际颜色」35%——同一套色板只换衣服槽位，字面颜色没变，但上身后的观感变了，必须按实际颜色算。
- `diversifyBatch` 按序保留第一张，撞脸的用 `nudgeForContrast` 推（换异族发型 + 色相 ±27/54/81 + 拨发长/发量/眼距/嘴宽）最多 6 次，全推不开取差距最大版。
- `generateSkinBatch` 返回前自动调用，`SkinBatchOutcome.nudged` 标记，生成页日志播报「第 N 张已本地差异化」。
- 标定实测：只转 54° 色相 ≈0.06、只换衣服色号 ≈0.02、同族换发型 ≈0.08、异族换发型 ≈0.20、异族+27° ≈0.24。

### 本地美学分排序（`lib/core/skin_aesthetics.dart`）
- 四项：色相分桶熵（15° 一格，6 色封顶）0.30、明度 p10–p90 跨度（0.45 满分）0.25、边缘密度（舒适带 0.10–0.26）0.25、正脸镜像对称 0.20。
- 一次生成多张时不再只看第一张：解码每张 PNG 打分，展示最高分那张（`bestAestheticIndex`），日志打出各张分数。

### 逐部位单色预检（`lib/core/skin_part_flat.dart`）
- 查 body 正/背、双前臂、双前腿、head 背共 8 个面；`opaque>=12 && distinct<=2 && topShare>=0.90` 判为「整块平涂」。
- 接进 `reviewSkinLook` 的 `skinRgba` 分支：整张糊图兜底之后、调视觉模型之前，命中直接返回 `flatPart`，省一次接口调用。

### 程序化笔触（`lib/launcher/pixel_skin_pattern.dart`）
- `applyMaterialStrokes`：布料画一道 1px 对角折痕（`0.86` 压暗，下侧 `1.06` 提亮），金属沿每列顶边提亮 `1.18`、底边压暗 `0.82`。
- 只落在六个正面矩形（躯干正/背、双臂正、双腿正），逐像素按材质判定，侧面 4px 宽不画。
- 位置很关键：晚于 `_strokeSeams`（否则亮边被当成材质交界涂成 trim 黑块）、早于 `_bakeDirectionalLight`（否则被逐行梯度再乘一遍）；与 `noise` 解耦——`noise: 0` 的配方照样有笔触。

### 换供应商按家记忆皮肤模型（`lib/core/app_config.dart` + `lib/settings_tab.dart`）
- 策略：换供应商后**不再**替用户填新家的默认模型；**这家配过就恢复上次那套，没配过才清空**并提示重选。清空的本意只是「别拿 A 家的模型名请求 B 家」，而这家自己用过的名字不会 404，来回切一次就重选一遍是白折腾。
- 记忆表 `skinModelMemory`（provider → `SkinModelRec{t2i,i2i,expand}`）随 `config.json` 落盘；每次保存按当前供应商记一次；用户把某家的模型清空（三槽全空）即删除该条记录，显式清空不会被下次切换复活。
- `normalizeImageProvider`：切到家有记录 → 恢复（`SkinModelReset.restored=true`，值是恢复后的模型名），恢复值与现值相同时不产生提示；无记录 → 清空；同家不动；旧名恰好在新家清单里仍保留。
- 设置页 `_blankSkinModelsOnProviderSwitch`：切走前先把当前这套记到老家名下（防止刚选完、300ms 防抖未落盘就被清掉），到家有记录则回填下拉并提示「已恢复上次用的皮肤模型（…），要改再下拉」；无记录则清空并提示重选（无生图能力的家另有一套说法）。
- 手改地址只在**失焦后**判定换家：打字中途的空串会回落成 openai 默认地址，按 300ms 防抖判会把「只是改地址」当成换供应商，清掉模型还弹一句错误的「已切换到 OpenAI」。
- 提示条改为 `clearSnackBars()` 后立即显示：连着切两家时后一句才该被看到，默认排队会让用户看到一条过期状态。
- 启动侧：`saveConfig` 与 `loadFrom` 的清空/恢复都记进 `pendingSkinModelReset`，启动后作为警告弹出并进日志——「模型怎么没了/怎么回来了」必须问得出答案。
- 测试：`config_test` 44 项（含恢复/持久化/显式清空删记录/saveConfig 留痕/i2i 独立清空/文案分支），`settings_autosave_test` 8 项（含打字中途不清、失焦才清、切回恢复）。

### 验证
- 新增 `skin_diversity_test`(8)、`skin_aesthetics_test`(5)、`skin_part_flat_test`(5)、`skin_material_strokes_test`(4)。
- 对照图：`cmp_diversity.png`（去撞脸前/后）、`cmp_strokes.png`（笔触开/关放大）。

## v1.10.8（2026-12-20）

**主题：五官从「一个 style 一张脸」变成带形状档——嘴宽 / 眼距把同一张脸拉开。**

### 配方：头部新增 `mouthWidth` / `eyeGap`

- `mouthWidth`（−1..1，默认 0）：嘴宽在基准宽度上加减 `(v*1.5).round()` 像素，夹在 2..6；右端始终不顶到下颌折角列 x15。
- `eyeGap`（−1..1，默认 0）：正值为**外扩**，眼锚点从 x9 / x13 挪到 x8 / x14，眼宽用满 2px；负值为**内收**，位置不动、眼宽收到 1px（小眼），此时跳过按 2px 写的眼型轮廓变体，避免溢到鼻梁上。
- 两个字段 `fromJson` 都按 `n()` 解析并 clamp，`toJson` 原样回写；缺省 0 时行为与 1.10.7 完全一致。

### 生成：按名字散档

- `dilateFaceShape(name)` 用与发型同源的 FNV 散列分别落在 `mouthLadder=[-0.5,0,0.5,0.5]` 与 `gapLadder=[0,0,1,-1]` 上，同一名字恒定、不同名字自动拉开。
- `normalizeEnumFields` 沿用发型那套规则：模型给 0 或缺失视为「没信息」按名字补档，非 0 一律尊重。
- 提示词 schema 增加 `"mouthWidth":0.0,"eyeGap":0.0`，并补 `- FACE GEOMETRY` 说明段。

### 测试

- 新增 `test/skin_face_dial_test.dart`（6 项）覆盖缺省逐字节一致、嘴宽真的改像素数、外扩挪锚点、内收收眼宽且鼻梁留白、解析容错、同档两次一致。
- 新增 `test/skin_face_shape_gen_test.dart`（4 项）覆盖散档稳定性、12 个角色档位分布、非 0 值被尊重、三档成品贴图确有差异。
## v1.10.7（2026-12-20）

**主题：发型从「一个 style 一套轮廓」变成带形状档——发长 / 发量把同一种发型拉开。**

### 配方：头部新增 `hairLength` / `hairVolume`

- `RecipeHead` 两个双精度字段，默认 0：`hairLength` 0..1 控制两鬓与后脑往下延长多少（0 保持风格表原样，1 约到过肩），`hairVolume` -1..1 控制正面发际线上下移动（正 = 更厚压到眉，负 = 贴头露额）。
- `fromJson` 容忍字符串与越界值（clamp），`toJson` 回写；缺省 0 时成品像素与升级前逐字节一致。

### 绘制：`_drawHairRatio` 按档位算行数

- 正面：`frontRows = spec.front + round(volume*1.6)`，上限压到 3 行（眉毛行），不会盖住眼睛；逐列发际线 `colSpec` 同步加同样的偏移。
- 两侧 / 后脑：`sideRows`、`backRows` 各加 `round(length*5)`，并夹在本面 8 行内；长度生效时最底一行压一阶暗色读作发梢，否则只是「色块变高」。

### 生成：按角色名散档

- `dilateHairShape(style, name)` 用与其它配额稀释一致的 FNV 散列取档：同一角色每次生成稳定，不同角色自动拉开。
- 短发系（crop / mohawk / slick / swept / spiky / bowl）发长上限 0.15；中长发系（part / side / bang / bob / long / ponytail …）分别给 0.3 / 0.5 档。
- 模型照抄示例里的 0（或干脆不写）时按名字补档；写了非 0 合法值则尊重模型；`hairStyle=none` 直接清掉两个字段。
- 提示词同步加两行说明与示例字段 `"hairLength":0.0,"hairVolume":0.0`。

### 测试

- 新增 `test/skin_hair_shape_test.dart`（7 项）：默认值逐字节不变、发长只动两鬓/后脑下端、发量只动正面发际线、解析与往返、确定性、极值下头部 UV 无空洞。
- 新增 `test/skin_hair_dial_test.dart`（8 项）：同角色稳定、12 个同发型角色至少散成 4 组、短发系不被拉长、长发系能取到中长档、尊重模型显式值、`none` 不带档、两角色成品确有差异。
- 全量 3139 项通过。

## v1.10.6（2026-12-20）

**主题：皮肤绘制器拆模块 + 色阶带色相、六面光照分左右——同一份配方出来的皮肤不再「灰扑扑、左右一样亮」。**

### 重构：5.7k 行单文件绘制器拆成 10 个 pass 模块

- `pixel_skin_painter.dart` 只留库头（doc、3 个 import、`export skin_uv_layout`、10 条 `part` 指令），代码按渲染阶段切到 `pixel_skin_buffer` / `tone_shading` / `bake` / `detail` / `outer_wear` / `outer_draw` / `pattern` / `head` / `face` / `body`。
- 拆分严格按原书写顺序切段，未改任何一行逻辑；`part` 共享同一私有作用域，对外 API 不变。
- 验收：`flutter analyze lib` 无告警；12 张基线图（6 配方 × 2 组烘焙参数）拆分前后 `Get-FileHash` 逐字节一致；全量 `flutter test` 通过。

### 新增：色阶带色相偏移（阴影偏冷、高光偏暖）

- 新增 `kSkinShadowHueShift`(26°)、`kSkinHighlightHueShift`(14°)、`kSkinShadowSatGain`(0.10)、`kSkinHighlightSatDrop`(0.05) 与 `_shiftShadeHue`：按 HSL 最短弧朝 250°（冷）/55°（暖）转，无色像素原样返回。
- 只动色相与饱和、不动明度，避免打乱按 586 张 NameMC 皮肤校准的色阶间距阈值（`kMinLadderStep` / `kMinLadderSpread`）。实测同一配方新旧贴图平均 RGB 距离 7.6～12.4，43%～57% 像素有可见变化。

### 新增：六面光照分左右（右前上主光）

- `FaceLight` 新增 `left`=0.60（受光侧）、`right`=0.45（背光侧），`side`=0.52 保留为左右判不清时的退路；约定「UV 镜像对里 x 较小的一侧是角色右侧」，光源在角色右前上。
- 头、躯干、双臂、双腿全部按镜像对接线：手臂/躯干有了明确受光面与背光面，不再左右对称。

### 测试

- 新增 `test/skin_shade_hue_test.dart`（6 项）：色相方向、明度不变、无色不染、色阶单调、光照系数排序、贴图左右明暗。

## v1.10.5（2026-12-18）

**主题：修复 1.12.2 Forge 等继承版本 json 的实例启动即崩——实际是 LWJGL 被父子合并丢掉，却被误报成「模组与加载器版本不匹配」。**

### 修复：启动 6 秒崩溃「模组与游戏/加载器版本不匹配」（实为 LWJGL 丢失）

- 1.12.2 原版 json 里 lwjgl 有两组条目：`2.9.4-nightly-20150209`（规则 allow 非 osx）与 `2.9.2-nightly-20140822`（规则仅 allow osx），两者 `group:artifact` 相同、版本不同。`VersionMeta` 合并 `inheritsFrom` 父子版本时旧实现按不含版本的 `Library.key` 去重，后出现的 2.9.2 把 2.9.4 覆盖掉；规则过滤后 Windows 上整个 lwjgl 被滤出 classpath，游戏在 `net.minecraft.client.main.Main.main` 抛 `NoClassDefFoundError: org/lwjgl/opengl/OpenGLException`，崩溃分析器按 `NoClassDefFoundError` 正则误判成「模组与游戏/加载器版本不匹配」。
- `Library.key` 改为「变体键」（group:artifact:classifier[含 @natives]），新增 `identityKey = key:version`：同 json 重复条目仍去重，父子版本不同版本各自保留。
- 新增 `VersionMeta.librariesFor(os, features)`：**先**按平台规则过滤，**再**按变体键去重并保留后出现的子版本——既保住 1.12.2 规则互斥的 lwjgl 2.9.4，又让子版本覆盖父版本的同名库且旧版不会以第二个 jar 混进 classpath。
- `launch_plan.dart`、`download.dart`（`installVanilla` / `installFabricLike` / `collectMissingLaunchFiles`）、`bootstrapLauncherVersion` 全部改走 `librariesFor`，口径统一。

### 修复：扁平 json 里仅 `classifiers` 的原生库条目不被解压

- 老整合包 / PCL 生成的扁平 json 常把同一坐标拆成「主 jar」与「只有 `downloads.classifiers.natives-*`」两条。新增 `needsNativeExtraction`（无 `natives` 字段但有 `natives-*` classifier 也算原生库）与 `nativeClassifier` 兜底（按 `natives-<os>` / `natives-<os>-<bits>` 取），避免 natives 目录缺 dll / so 导致 `UnsatisfiedLinkError`。

### 修复：版本组件管理面板与新的库解析口径对齐

- 「版本组件」列表不再按不含版本的变体键把同 artifact 的多版本压成一条：改为按 `identityKey` 收集后，同变体分组展示一条，优先当前平台可用的实体项（1.12.2 的 lwjgl 展示 2.9.4 而不是被排在后面的仅 osx 的 2.9.2）。
- 移除组件时只删除 Windows 上无条件生效的实体项，不再连带删掉「仅其他平台」的规则条目；添加/覆盖组件时也不再误删同变体的其他版本，只替换同坐标项与同变体的 deny 屏蔽项。

### 改进：版本管理侧栏实例条目的点击 / 选中强调

- 点选 / 悬停 / 按下都有明确反馈：未选中项悬停时背景铺一层浅深绿（`grassDeep` 14% 叠在 `card2`），按住时加深到 26%；当前选中项改成 30% 的深绿底（按住 42%）、左侧 3.5px `grassDeep` 竖条加粗到整条高度、标题加粗并提亮到主文字色——一眼能看出当前点的是哪一条。
- 选中态不再用旧的 `grassSoft`（它在深色主题下和列表底色几乎一样，看不出选中）。背景改由新加的 `_LibraryTileShell` 统一管理悬停/按下/选中三态，避免 `InkWell.hoverColor` 盖住自绘底色。

## v1.10.4（2026-12-18）

**主题：整合包「装完就认得、装完就显示」——汉化后安装不再重复下载、安装完成即登记、游戏目录不再被指到单个实例、重装后列表数字刷新。**

### 修复：汉化后安装重复下载约 200MB

- `lib/modpack_tab.dart` 的 `_downloadDependencies` 此前把原版与加载器装进 `_mcDir`（默认是当前选中实例目录 `defaultWorkDirFor(minecraftDir, selectedVersion)`），而安装链路 `installSelfContainedModpack` 装到 `<整合包安装根>/<safePackFolderName(包名)>`。两根不是一处，安装阶段 `hasManifestLoader(target)` 判不中，于是整套依赖（实测 assets 127MB + libraries 75MB）被重新下载一遍。
- 现新增 getter `_depInstallTarget` = `safeModpackTarget(cfg.modpackInstallRoot(), safePackFolderName(info.name))`，`_downloadDependencies` 全程改用它（`gameRootHasMcVersion` / `gameRootHasEnvironment`、`installVanilla`、`resolveInstallerJava`、`installForgeLike`、`installFabricLike`）。依赖目标与安装目标口径完全一致，安装时命中「复用」分支，不再重下。

### 修复：安装显示完成，版本管理里却不显示

- 安装函数返回时，目标目录内层 `versions/<id>/<id>.json` 可能还没落盘（Forge 安装器刚写完、Windows 文件句柄尚未释放），`registerInstalledModpackInLibrary` 会扫空并静默返回 0，表现就是「安装完成但列表里没有」。
- `lib/launcher_tab.dart` 的 `registerInstalledModpack` 现做最多 5 次、递增 300ms 退避的重试；重试用尽仍未登记成功时给出可操作提示（重开软件或在「游戏启动」页点一次「扫描」），成功后立即 `setState` 刷新列表。
- 重复安装/升级时 `gameKey` 已存在、返回 0 属正常，不再误判为失败：重试循环里先查 `gameLibrary` 是否已有同目录条目（`sameGameRoot`），命中即视为已登记并结束。
- `lib/main.dart` 安装弹框的 `onInstalled` 回调补刷 `refreshInstances()`，安装后列表即时更新。

### 修复：游戏目录被指到单个实例内部

- 在版本管理里点选「自包含整合包」时，此前把该条目的 `root`（包内实例目录 `…/versions/<包名>`）直接写回 `minecraftDir`，导致此后启动页只扫到该包里的版本（用户实测从 12 个实例变成 2 个）。
- `lib/launcher/instance.dart` 新增 `gameRootForDir(dir)`：从路径末段向前找 `versions` 段，若其下存在 `<id>/<id>.json` 则返回 `versions` 的上一级，否则原样返回。
- 四个写入点统一过一遍：`launcher_tab_game_library.dart` 的 `_selectGame` / `_pickMinecraftDir` / `_applyPclRoot`，以及 `defaultWorkDirFor` 入口；`_bootstrap` 对旧配置做一次性自愈（发现已是实例目录时纠正并打日志）。
- `lib/launcher/pcl_import.dart` 的 `looksLikeRoot` 收紧为「`versions` 下确有版本 json 或存在 `mods/`、`PCL.ini`」，避免把「指向单个整合包实例的目录」当成 PCL 游戏根候选。

### 修复：重装/升级整合包后列表数字不刷新

- `lib/launcher/modpack_registry.dart` 的 `registerInstalledModpackInLibrary` 此前遇到已存在的 `gameKey` 直接 `continue`，整条跳过，版本管理里那一行永远停留在首次安装时的模组数与加载器信息。
- 现改为：命中重复 `gameKey` 时用当次扫描结果刷新该条目的 `root` / `displayName` / `displayFolder` / `mcVersion` / `loader` / `modsCount` / `isolated` / `launchable`，仅在有实质变化时写盘（`changed` 标志），并保留用户手动设置的星标与隐藏标记。

## v1.10.3（2026-12-17）

**主题：整合包安装三处体验修复——界面不再假死、禁用 Mod 不再丢失、无效资源包引用自动清理。**

### 修复：安装中界面假死（鼠标转圈、窗口无响应数十秒）

- `copySharedVanillaRoot` / `copyGameRoot` 原本在主 isolate 上同步复制数百 MB，实测造成 8 分钟级的连续界面冻结；现全部搬进 `Isolate.run`，主线程只等结果。
- `scanModpackManuals` 的 jar 遍历、shader 扫描、服务端 plugin 扫描此前无任何让步，连续 35 秒不让出事件循环，导致进度条与取消键点不动；现按批 `await Future.delayed(Duration.zero)` 让出。

### 修复：禁用状态的 Mod 在重打包后丢失

- `isPackPublishExcludedFile` 原无条件剔除所有 `*.disabled`，把用户手动禁用的 Mod 当临时文件清掉。现按目录区分：`mods/` 下的 `.disabled` 予以保留，其它目录的仍剔除（避免把 `.jar.disabled` 之外的临时禁用文件带进包）。

### 修复：options.txt 指向不存在的资源包

- 新增 `pruneMissingResourcePacks`：整合包作者写错的、指向不存在文件的资源包条目在安装收尾时剔除，`vanilla` / `mod_resources` 恒保留，写盘前留 `.mcworkshop.bak`。
- 仅对 `pathLike` 条目（`file/` 前缀、含 `/`、或以 `.zip` 结尾）做存在性校验，模组内置资源包（显示名如 `fabric`、命名空间 `modid:pack`）一律保留，避免误删。

### 修复：MCBBS addons 平台前缀条目被误判为加载器

- `isMcbbsLoaderOrGameAddon` 原用 `contains` 匹配，导致 `curseforge:238222:4576555` 因含 `forge` 被误判成加载器整条跳过。现先剥平台前缀（`curseforge`/`cf`/`modrinth`/`mr`），识别纯数字 `projectID:fileID`，并改用整词集合匹配。

### 改进：平铺包不再把启动器元数据铺进实例根

- `_copyPackContent` 平铺分支剔除 `instance.cfg`/`mmc-pack.json`/`modpack.json`/`mcbbs.packmeta`/`manifest.json`/`modlist.html`，保留 `options.txt`/`optionsof.txt`/`optionsshaders.txt`/`servers.dat`。
- `_slimPackBytes` 的根级文件识别补上 `.cfg`/`.dat`。

### 改进：安装进行中拦截弹框关闭

- 安装弹框包 `PopScope(canPop: !busy)` 并禁用 ✕ 按钮，避免安装中途误关导致状态不一致。

## v1.10.2（2026-12-17）

**主题：整合包「认得出、装得下」——补齐新版 MCBBS 清单解析，安装执行层统一支持五种清单格式。**

### 修复：新版 MCBBS 整合包装不上（安装直接失败）

- 新版 `mcbbs.packmeta`（`manifestVersion: 2`）把 Minecraft 版本与加载器写在 `addons` 数组里（如 `{"id":"game","version":"1.20.1"}`、`{"id":"forge","version":"47.3.12"}`），旧解析只读顶层 `mcVersion` / `minecraft` 等字段，解析出空版本后安装直接抛「整合包未声明 Minecraft 版本」。
- 新增 `mcbbsMcVersion` / `mcbbsLoader` 统一提取，兼顾旧字段与 `addons` 两种结构；识别页、安装需求页与下载校验三处口径一致。
- 修复 `resolvePackManifest` 的前缀大小写：原 `seg.first` 未转小写，`Overrides/manifest.json` 这类会被误判成嵌套包；比较用小写、剥路径仍保留原大小写。

### 修复：安装执行层认不全清单（预览认得、点安装报未识别）

- 原 `installModpack` 只认 `modrinth.index.json` 与 `manifest.json` 两种，识别层却认五种，MCBBS / MultiMC / HMCL 包一律「预览页正常、点安装报未识别」。
- 改为按 `resolvePackManifest` 统一分发到四条路径：Modrinth / CurseForge / **MCBBS** / 内容复制（MultiMC + HMCL），并支持清单放在一级目录（`MyPack/mcbbs.packmeta`），内容按同级前缀剥除。

### 新增：MCBBS 整合包可真正安装远端 Mod

- `addons[]` 里的远端条目（形如 `238222:4576555`，即 CurseForge projectID:fileID）此前从未被解析，MCBBS 包装完只有包内 config、没有 Mod；现复用 CurseForge 的直链解析并发下载，`game` / `forge` 等声明加载器与版本的条目正确跳过。
- 汉化页补齐 MCBBS 分支：之前对 MCBBS 包永远显示 0 个待补 Mod，现在能列出 `addons` 里的远端 Mod。
- 整合包 Mod 数量改用 `addons` 的远端条目数（`files[]` 是包内校验清单，不是 Mod 数）。

### 新增：MultiMC / HMCL 整合包可直接安装

- 这两类清单只描述版本与加载器、没有远端文件列表，包内 `mods` / `config` 可能在 `overrides/`、`.minecraft/` 或清单同级；新增内容复制分支整包复制，不再额外要求包内带一份 CurseForge / Modrinth 清单。零内容时给出明确报错。

### 内部整理

- 抽出 `_resolveCfLinks` / `_copyPackContent` / `_downloadPackTasks` 三个共用函数，CurseForge 与 MCBBS 两条分支共用直链解析与内容复制，避免两套逻辑逐渐分叉。
- 复制内容时跳过 `versions/` `libraries/` `assets/`（由上 GB 的游戏本体准备流程负责），`mods/` 下已存在的 jar 不覆盖以免重装抹掉上一轮汉化产物。
- 新增 `test/modpack_install_dispatch_test.dart`（16 项）；全量测试 3043 项通过。

## v1.10.1（2026-12-17）

**主题：下载与安装链路集中加固——所有下载场景可暂停/继续，整合包安装并行化，断流续传、安装器看门狗与下载源规则统一。**

### 暂停 / 继续覆盖所有下载场景

- 新增统一的「暂停 / 继续」按钮组件（绑定会话的 `DownloadPauseButton` 与自动找最新在途会话的 `ActiveDownloadPauseButton`），接入原版安装、加载器安装、Java 下载、整合包依赖、Mod 补下、资源下载中心与启动准备遮罩。
- 暂停门前置到「发起请求之前」：单线程 GET、分块 GET 与 HEAD 探测都先过门，暂停时不再先发出请求、读到第一个数据块才挂起（慢源上体感从「没反应」变为立即停下）。
- 会话级暂停与单条文件暂停都写回 `DownloadRegistry`，卡片状态、按钮文案与「已暂停」角标一致。

### 整合包安装并行化

- 原版下载、Forge 准备（installer / mappings / 支持库）、Mod 与 overrides 三路并行，总时长取决于最慢一路；任一路失败立即置 `aborted`，兄弟任务在下一个取消检查点退出后统一抛第一个错误。
- 原版依赖库与 Forge 支持库预取的库文件大面积重叠，两条链路共用一个下载协调器做同路径 single-flight，避免并发写同一个 `.part` 互相删文件导致校验失败。
- Fabric/Quilt 并行分支补齐暂停门透传，与 Forge 分支行为一致。

### 下载稳定性与正确性

- **断流同源续传**：同一源连接中断时先原地续传（复用 `.part`），不急着换源，避免同一官方地址（如 Forge maven，BMCLAPI 无镜像）白下重来。
- **安装器无输出看门狗**：安装器进程超过阈值无任何输出即杀掉，并明确区分「空闲超时」与「被取消」；进程内看门狗定时器在正常退出后撤销，流「先出错再关闭」不再二次完成。
- **下载源规则统一**：所有下载收口到 `DlSources.forFile`；修正 `piston-meta` / `piston-data` 的元数据误归类为 maven（此前会先请求一条带 `/maven` 的错误路径浪费一次往返），`piston-data` 的 `/assets/` 走资源镜像规则。
- **Forge 支持库预取**：清单未给 classifier 地址且无法从主 artifact 推出时跳过（不再把主 artifact 内容写进 classifier 路径造成必然校验失败）；预取失败不再 throw 阻断安装，改为提示并交由 installer 自行按坐标补齐。

### 其它

- 整合包页「取消」只取消本次流水线自己登记的下载会话，不再误停资源下载中心 / 游戏本体等其它页面的在途下载。
- 版本号提升至 1.10.1，同步 `pubspec.yaml` / `kAppVersionShort` / `build_installer.iss` / `docs/version.template.json`。

## v1.9.2（2026-12-16）

**主题：手绘编辑器从「精修现有皮肤」升级为「可照着画、可在 3D 上画、可分层画」；补齐笔刷增强、姿势渲染图导出与参考图生成两个可调开关。**

### 参考图叠加描摹（手动绘制器）

- 新增「参考图描摹」面板：选图后作为半透明底图叠在像素层下、棋盘底上，不写入 `_pixels`，不进导出与草稿。
- 支持透明度（默认 0.35）、缩放、水平翻转、方向键微调偏移、「对齐到当前面」、显隐与移除底图。
- 「从参考图取色」按当前可见区域分桶抽取最多 8 个主色作为色卡（`skin_trace_math.dart` 纯函数：cover 铺放、可见区反算、主色统计），点选色块才落到前景色。

### 3D 拾取桥与 3D 部件拖放

- `preview.html` 新增 `pickTexel`：屏幕坐标经射线求交反解为 64×64 纹理格与所属部位/内外层；`updateSkinTexture` 只换纹理不换相机；`__pickSelfTest` 自检入口。
- 新增 `skin_uv_faces.dart`（由内外层方块表推出 72 个 UV 面）与 `skin_paint_3d_view.dart`（同一时刻只允许一个拾取在途）；新增共用资源落地 `skin_view_assets.dart`，临时目录 `skin3d/`。
- 部件货架可长按拖到 3D 模型上松手贴入，锚点按命中面居中并夹在面内，不跨面；部位或内外层不匹配给中文提示；拖动时关掉 WebView 指针通道避免模型转动抢落点。
- 3D 面板新增外层显隐（想涂内层需先隐藏外层）与自检按钮；拾取自检按内外层分别断言，修正部位坐标。
- 新增无头 Edge 探针 `tools/pick_probe.mjs`：外层 6/6、内层 6/6、未命中、幽灵格、换纹理版本与相机不变均通过。

### 3D 直接涂画

- 3D 面板新增「3D 涂画」开关：左键在模型上直接落笔，悬停显示笔刷圆环与幽灵格，右键拖动旋转（空白处也可旋转），关闭恢复鼠标映射。
- 命中格经 `postMessage` 推给 Dart，落笔复用现有 `_strokeBegin/_strokeContinue/_strokeEnd`，与 2D 画布逐格一致；默认一笔一次撤销。
- 原图对比（只读）时拦截并提示；WebView2 不可用时只降级 3D 面板，不影响 2D 绘制与部件拖放。
- 新增 `tools/paint_probe.mjs` 无头鼠标探针 13 步全部通过。

### 跨面续笔与笔刷增强

- 「跨面续笔」默认开（`skin_uv_wrap.dart`）：按立方体几何把越出聚焦面的笔迹折叠到相邻面，聚焦单面/外层时不会甩到图集里无关部位；72 面全量性质测试。
- 新增默认折叠的「笔刷高级」面板：笔刷形状（方形/圆形/十字，作用于画笔与橡皮）、不透明度（source-over，同一笔触对同一格只混一次）、抖动（关/棋盘格/有序抖动 + 密度，两色错位过渡）、线性/径向渐变（作用于选区或当前 UV 面，可限定主色板）。
- 全部为确定性纯函数，选区限制同样作用于渐变与抖动。

### 整图换色系与姿势渲染图导出

- 手绘页新增「整图换色系」：主色同色系整体替换为第二色，保留明暗，可撤销，容差沿用按色系替换面板。
- 3D 预览页新增「导出渲染图」：姿势（站立/待机/行走/挥手/奔跑，定格当前视角）、背景（透明/页面底/纯色底）、倍率（1×/2×）；确认后保存 PNG，取消不落文件，不改皮肤数据，导出后状态恢复；透明背景为真透明通道。
- 新增 `tools/export_probe.mjs` 验证透明角 alpha=0、2× 尺寸、五姿势互异与状态恢复。

### 绘制图层

- 新增 `skin_layers.dart`：`SkinLayer`（名称/可见/锁定/不透明度）、上限 8 层（默认 1 层）、自下而上 source-over 合成、合并到下层、主导不透明色、导出内层透明补平（外层保留透明）。
- 手绘页新增「图层」面板：新建/切换活动层/上移下移/合并到下层/删除/显隐/锁定/不透明度；`_pixels` 改为指向活动层缓冲的 getter。
- 撤销与重做改为整栈快照（层结构 + 各层像素 + 活动层 + 披风），结构类操作也可撤销；锁定/隐藏层拦截画笔、部件、换色、选区粘贴与渐变并提示。
- 草稿按层写 `layer_<i>.png` + `meta.json` 的 `layers` 字段（名称/可见/锁定/不透明度/活动层），覆盖保存清掉多余旧层文件；无 `layers` 的老草稿兼容单层读回。

### 收尾改进

- 草稿恢复横幅升级：显示层数 · 披风 · 保存时间（刚刚/N 分钟前/今天/昨天/月日/跨年）；保存超过 7 天的陈旧草稿追加「恢复会覆盖当前底图」提醒。
- 手绘页 AppBar 新增「保存并去换色」：保存当前结果后直接进入皮肤编辑页（皮肤制作页手动绘制页签传入开关）。
- 参考图模式两个开关（仅本会话生效，不改配方）：①「全量软先验」默认关——命中内置配方且选「按图重设计」时把内置标准配色整份作为软参考写入，声明图上观察色优先；②「参考图最多出 2 张」默认开——带参考图时一次 3 张压到 2 张，按钮文案同步实际张数。
- 新增测试 7 个文件（`skin_trace_3d_test`、`skin_uv_wrap_test`、`skin_paint_phase24_test`、`skin_paint_phase24_ui_test`、`skin_paint_3d_paint_test`、`skin_layers_test`、`skin_polish_test`）与 3 个无头探针；全量测试 2995 项通过（较 v1.9.1 +86）。


## v1.9.1（2026-12-15）

**主题：手绘双模式全面优化；内置皮肤按真人实测再校准一轮；OpenAI 兼容供应商预设全面更新，免费模型标注扩展到智谱与魔搭。**

### 手绘双模式：「皮肤编辑·智能换色」与「手动绘制器」全面优化

**皮肤编辑实时换色预览与模式互通**

- 选源色/调色相·饱和容差/切目标色时，3D 画布按与真实换色同一套匹配规则（`recolorMatchMask`）实时高亮将被替换的像素，并显示「将替换 N 格」。
- 新增「目标色自动色阶」一排快捷色块；新增「全局精确替换色彩」按钮（按 RGB 容差整图替换，不等同色系）。
- 换色面板新增「披风同色系联动换色」开关：皮肤层换色时披风同步换色，且可一起撤销/重做。
- 皮肤编辑结果可一键「去手绘微调」：带着当前皮肤/披风进入手绘画布，保存后回填编辑页并进入撤销栈。
- 手绘页新增「按色系替换」面板（选源色/目标色/容差/只限当前 UV 面/预览格数/精确替换），两页共用撤销历史与 3D 预览。

**快捷键与画布操作（手动绘制器）**

- 滚轮缩放（1×–6×，提供复位按钮），按住 Space 拖动平移。
- 按住 Alt 左键临时吸色（不切换当前工具）；工具键 B 画笔、E 橡皮、G 油漆桶、L 直线、R 矩形、F 实心矩形、P 取色、S 明暗；1–4 切换笔刷尺寸，X 交换前景/背景色，Ctrl+Z/Y 撤销重做，Esc 取消选区，Delete/Backspace 清除选区像素。
- 鼠标悬停显示像素坐标与 hex（`manual_cursor_info`）。

**选区与变换**

- 新增「选框」「套索」工具：拖拽建立选区，可拖动选区内部移动像素。
- 选区工具条：复制/剪切/粘贴、水平/垂直翻转、左右镜像复制、跨 UV 面对侧复制、填充选区（前景色）、清除像素、取消选区。
- 油漆桶支持 0–48 容差与「只填当前 UV 面」；调色板新增皮肤主色板（最多 8 色）、第二颜色、自动色阶（5 档）。

**部件拖放与最近使用**

- 部件货架支持长按拖拽到画布，松手按落点居中贴入并显示幽灵预览与落点格。
- 贴入后支持上下左右 1 格微调、撤销时恢复被覆盖像素。
- 部件列表按「最近使用置顶 → 聚焦部位匹配 → 与画笔色相接近」排序。

**视图、草稿与历史**

- 图层视图：全部/只看内层/只看外层，透明棋盘底，UV 接缝提示。
- 3D 预览抬笔后 140ms 防抖刷新，且只重新编码有改动的图层。
- 草稿自动保存（500ms 防抖，皮肤+披风 PNG）并在下次打开时提示恢复；有未保存修改退出时弹确认框。
- 支持原图/当前图只读对比；撤销历史新增横向缩略图条，可直接点选回退。
- 新增测试覆盖像素算法（`paint_ops_extra_test.dart` 11 条）与双模式 UI 入口/快捷键（`editor_tools_ui_test.dart` 7 条）；全量测试 2909 项通过。

### 内置皮肤：贴近真人的结构/层次再校准

按 248 张自研皮肤 vs 588 张 NameMC 真人皮肤的逐格实测，把自研皮肤往真人分布上又推了一轮（起点 `affb00b` → `4547d99`，共 7 笔）：

- **外层彻底降为装饰层**：从「躯干留一圈轮廓」改成「领口 1 行 + 下摆 2 行、四肢只留袖口 5 行」，取消原来 22% 的「保持整件」档。依据是真人有外层的皮肤放大后只有背带/领口线/腰带点/裙摆边，没有整件衣服。躯干外层覆盖 33% → 13%。
- **面内纵向明暗坡**：给 12 个内层面各加一条 0.88→1.12 的线性坡（真人同一块面料每行亮度差 0.04–0.15，我们原来整块一个值）。定在 ±12%，臂亮度 sd 0.170 → 0.178。
- **同时放开两道限色条件**：限色名额 ×2、色距闸门 260 → 110（只放开一道全部失败）。躯干色数 12.3 → 16.3（真人 17.2）、右臂 8.5 → 10.8（真人 10.7），3D 远景无退化。
- **脸部代表色 10 → 16**：脸色数 9.6 → 14.2（真人 18.4），鼻梁和脸颊层次更连续。
- **头顶发流**：顶面加逐格明暗斑块、发缝高光、发际阴影两行；头顶色数 3.6 → 7.2（真人 10.1），俯视不再是一块色板。
- **认知修正**：碎度（34% vs 真人 18%）判定为不可追——真人碎度低是因细节少色块统一，我们高是因有分段结构，压到真人水平等于抹平结构，方向反了。以后不再当优化目标。
- **扁平档冻结**：以上改动（脸纵向渐变、头顶发流、限色名额 ×2）一律只在色阶档（`shading: ramp`）生效，`flat` 档输出与旧版逐像素一致——旧配方不该因为新一轮调优而静默变脸。精简后 `flat` 整图色数回到 20 以内，与色阶档 150+ 保持一个数量级的差距。
- 248 张内置皮肤已按最终版重绘写回；相关测试 72 项通过。

### OpenAI API Key 设置：供应商预设全面更新

联网核实各家官方文档/定价页（2026-12-15），更新下拉清单与免费标注：

- **智谱 GLM**：默认改 `glm-4.7-flash`（`glm-4-flash` 短名已下线），`glm-4.7-flash` / `glm-4-flash-250414` 官方标「免费」并在下拉标注。
- **新增魔搭 ModelScope 预设**：`https://api-inference.modelscope.cn/v1`，端点实测可用；免费是按每日调用次数（实名绑阿里云后约 2000 次/天、单模型更低），非 ¥0 定价，故下拉不标「免费」、改用 note 说明额度规则。
- **DeepSeek**：清单改为现行 `deepseek-flash`（V4.1-Flash-1017）/ `deepseek-v4-pro`，移除已停用的 `chat`/`reasoner`。
- **Kimi**：新增 K3.1/K2.7 系列；**通义**：新增 qwen3.8 系列；**OpenAI**：新增 GPT-6.2 Sol/Astra 等 6.x 型号。
- **免费标注扩展**：从「仅硅基流动」改为按供应商映射（硅基 + 智谱），别家不蹭标；价格兜底表同步更新（含各家最新定价）。
- **价格兜底表校对**：补上 `kimi-k3.1-pro` / `kimi-k2.7-code` / `kimi-k2.6` / `qwen3.8-flash` / `qwen3.8-max` 五条缺失条目（此前下拉里选中这些型号会没有价格标注）；删掉两条错录——`Qwen/Qwen3.8-27B`（被误标成魔搭免费 ¥0，实际是硅基在售的付费型号）与 `stepfun-ai/Step-5-Preview`（清单里写的是 Step-3.5-Flash，这条是复制残留）。
- **回归测试补齐**：新增「每个预设的下拉型号都必须有价格兜底」与「魔搭价表条目与清单对齐」两条一致性测试；新增外层装饰档专项测试（领口 1 行 + 下摆 2 行、中间为空、纯两档无实心残留），补上外层降为装饰层后没有任何断言守护的空洞。
- 说明：百炼/火山方舟/千帆的免费是「新用户赠额」或「接入点 ID」，语义不同且不适合固定下拉，未加入免费标注，避免误导。
- **实测核实 + 清单对齐（发布前复核）**：用应用内现有 API Key 对硅基 `/v1/models` 与 chat 端点做了真实调用——`Qwen2.5-7B` / `GLM-4-9B` / `GLM-Z1-9B` / `Hunyuan-MT-7B` 四个「免费」模型全部 200 正常返回，智谱 `glm-4.7-flash` 官方定价页确认输入/输出/缓存均 ¥0。据实测清单移除 4 个虚构/已下架型号：`deepseek-v4.1-lite`、`deepseek-v4.1-reasoner`（官方在售仅 flash / v4-pro）、`Qwen/Qwen3.8-32B`（硅基最大 27B）、`moonshotai/Kimi-K2.7-Thinking`（硅基仅 K2.7-Code）；修正硅基预设短名 `Qwen/Qwen3-30B-A3B` → `...-Instruct-2507`。至此「API 预设清单」与「皮肤扩写推荐清单」型号对齐，选了都能用。
- **汇率修正**：美元计价条目的参考价按官方中间价重算——此前误用 1 USD = 7.1 CNY，改为中国外汇交易中心 2026-12-14 中间价 **6.7057**（DeepSeek v4-pro 谷时 ¥4.69→¥4.43、GPT-6.2 Sol ¥14.2→¥13.41 等）。仅影响价格展示，不影响调用。
- 全量测试通过。

## v1.9.0（2026-12-14）

**主题：250 张内置皮肤全量重绘，结构多样性与发色层次集中修正；设置页补齐硅基流动免费模型标注。**

### 内置皮肤：250 条全量重新扩写 + 重绘

- **250/250 成功**，中途 2 条超时/断连已补跑，对账 **0 断链**。单条中位 **92 秒**、p90 **160 秒**，瓶颈是服务端 RPM 限速，不是本地渲染。旧图先备份到 `Output/assets_backup_20261213_2249`（338 张）。
- **效果**：撞脸率 **3.2% → 0.1%**，结构差 25% 分位 **0.186 → 0.221**。

### 先修 3 个真实判定 bug（不修则全量重绘走不出流水线）

- 对账脚本 `HAIR_STYLES` 缺新档 `swept`，新发型一出现判断链就断。
- 头冠/头盔 brow band 上的宝石被算成「脸上有标记」，误伤 `abyssal-contractee`、`aqua-tempest` 2 条。
- 奥特曼面甲的「无眉设计」被判成缺 `head.brow`，误伤 1 条。

### 结构多样性：不是换个颜色，是把判断规则重写

- 眼型扩到 8 档并按真人实测加权配额 + 个体变异；修掉「判空永远为假」导致 v12 眼轮廓/瞳孔配额没生效的问题。
- 眉毛从「一个模子」改成 7 档 + 宽度/行数变异；嘴型 10 档 + 宽度/位置变异，扩写槽位 18 → 20。
- 补下颌/鼻影配额稀释，两档「实现了但从不出现」的字段终于会出现。
- 发型新增 `swept` 露额档并修掉会被读成秃顶的问题；帽子配额 `cap` 89% → 72%。

### 发色：两轮把「糊成一块的黑发」拆出层次

- 第一轮：`liftHairTone` 只抬 <0.085 的 60%（保住真人仍有 16.4% 纯黑）、`dilateHairToneBudget` 把 0.105–0.22 的 45% 上移到中明度、`_drawHairRatio` 加头顶方向光。
- 第二轮：把结构差从 0.256 补回 0.267，并同步更新 prompt 发色板。
- **指标**：纯黑 26.1% → 1.2%（一轮）→ **10.9%（二轮，真人 16.4%）**；发色明度中位 0.189 → **0.289**（真人 0.328）；暗像素占比 0.375 → **0.312**；暗块图（>0.35）134 → **90**；头部结构差 0.266 → **0.267**。
- 顺带新增 `AB_OUTDIR`：可以不覆盖 `assets` 直接做 A/B 渲染；重绘脚本超时从 60 分钟放宽到 240 分钟以容纳全量任务。

### OpenAI API Key 设置：硅基流动免费模型

- 硅基流动预设新加入 5 个官方模型页确认免费的 chat 模型：`Qwen/Qwen3.5-4B`、`THUDM/GLM-Z1-9B-0414`、`THUDM/GLM-4-9B-0414`、`tencent/Hunyuan-MT-7B`、`deepseek-ai/DeepSeek-R1-0528-Qwen3-8B`；原有 `Qwen/Qwen2.5-7B-Instruct`、`Qwen/Qwen3-8B` 也确认免费。
- 下拉里只在硅基流动预设下给这些型号追加「（免费）」，不误标别家或用户自填型号；价格兜底表同步改成 ¥0，点「刷新列表」也会显示「免费」。限时免费的 `Xing4.1-Preview` 未加入，避免过期误导。
- **汉化建议**：`tencent/Hunyuan-MT-7B` 或 `Qwen/Qwen3-8B` 主打；皮肤扩写仍建议继续用付费强模型，免费 4B~9B 只适合草稿/试色。

### 复核与验证

- 内置清单复核：manifest **250 条**、`hot-*` **0**、缺图 **0**、来源全为「MC 汉化启动器」；磁盘 **338 PNG = 250 皮肤 + 88 披风**，口径无需改动。
- 全量测试通过；唯一失败是 `isolate_decode_feasibility_test` 的计时断言在全量负载下抖动，单独跑通过，与本次改动无关。改动文件 `flutter analyze` 0 issue。

## v1.8.0（2026-12-13）

**主题：手动绘制器部件区改造，方便手搓用户直接手绘。**

- **部件类别行改两排。** 类别 chip 从单行横向滚动（`WheelScrollView(Row)`）改成 `Wrap` 自动折行，23 个类别一屏扫完，不用再横向拖。

- **部件缩略图网格改每行 4~5 个。** `_PartGrid` 列数从固定 2 列改成自适应 `clamp(4, 5)`（窄屏 4、宽屏 5），每类 40 款部件翻页大幅减少。

- **确认按钮移到网格右侧。** 「贴入」按钮从网格下方居中改到网格右侧空白处、与网格并排，按钮本身保持按文案自适应的收紧尺寸，不再横贯整行。按钮抽成 `_buildApplyButton` 两处复用（含部件池加载中的状态）。

- **点「无」+ 确认 = 清除当前落笔部位的部件贴图（核心新功能）。** 这是"取消部件"的真实意图：腾出干净底图给用户直接手绘。
  - 新增 `_clearRegionPending` 状态，区分"普通未选中（按钮禁用）"与"点无待清除（按钮可用）"。点「无」后按钮图标变扫把、文案变「清除「X」部件贴图」、从灰变可点。
  - 每次贴入前抓画布快照，贴后逐字节 diff 出被改写的像素偏移与旧值，记成 `PasteRecord`（含 region = 当前落笔部位），最多存 40 条。
  - 点确认时按 region 找记录、逆序还原——**只动被部件盖住的像素，不碰手绘内容和其他部位**。支持连续贴多次后一次清掉，并走撤销栈，可 `Ctrl+Z` 撤回清除。
  - 切模式/类别/壳名、点了别的部件格都会自动退出清除态，避免误清。
  - 抽顶层纯函数 `capturePaste` / `restorePaste` 便于直接单测。

- **验证**：`manual_painter_ui_test` 18 → 20 条（改 5 条旧断言适配新语义 + 新增 2 条像素还原纯函数测试）；全量 **2808 项**通过，`flutter analyze` 0 error。

## v1.7.48（2026-12-13）

**主题：内置皮肤库回归纯自研，并补齐到 250 张。**

- **移除全部第三方皮肤。** 删除 100 张 `hot-*.png`——那是 v1.7.46 从 NameMC 全时热搜榜采集的「社区热门」皮肤。引入时就带着明确的合规缺陷：NameMC 服务条款第 6 条禁止抓取与再分发，当时脚本还伪造了 `User-Agent` 与 `Referer`，不属于任何豁免情形。v1.7.47 已把这件事如实写进文档，v1.7.48 把它从文档落实成删除。
  - `tools/community_picks.json` 一并归档到仓外 `Output/backup_namemc_skins/`（`.gitignore` 内，不随包分发）。**这一步不能省**：`build_skin_manifest.py` 会无条件读 `tools/` 下这份 JSON，只删 PNG 不归档，重建清单会报「清单里有 100 条缺 PNG」直接中止。

- **不是空缺，是补齐。** 删除 100 张的同时新增 150 张自研皮肤，内置库 **200 → 250 张**：
  - 100 张**替换皮肤**（`tools/replacement_recipes.json`），按原 100 张的分类配额与题材分布重新设计，补位后各分类数量不塌。
  - 50 张**日常题材角色**（`tools/daily_recipes.json`）：街头、运动户外、校服、工装、服务业、都市职场、手作匠人、田园农场、城市服务、舞台表演共 10 个子类。配方里按题材分别标注，进清单时由 `CATEGORY_ALIAS` 统一归并到「日常休闲」。
  - **为什么归并而不是加 10 个筛选标签**：它们本质都在日常之下，筛选项从 8 个变 17 个只会更难找；更实际的原因是 `lib/skin_tab.dart` 的 `_builtinCategoryLabel` 用 `switch` 的 `_ => cat` 兜底，漏归并的英文串会直接显示给用户。`test/builtin_skin_test.dart` 现在有守卫断言「未知分类必须为零」。

- **分类从 9 降到 8**：`community-picks` 消失，只剩 `animation-classics` / `casual-and-cozy` / `explorers-and-adventurers` / `game-protagonists` / `knights-and-warriors` / `manga-legends` / `sci-fi-and-tech` / `super-heroes`。

- **修复：清单校验漏掉了「孤儿披风」。** `build_skin_manifest.py` 的双向校验里，扫磁盘时遇到 `_cape.png` 直接 `continue` 跳过，理由是「披风由配方决定，不由清单决定」。后果是配方后来把 `cape.enabled` 关掉的皮肤，其历史披风 PNG 会一直躺在目录里、被打进安装包、却不出现在任何清单里。
  - 实测揪出两张：`nova-captain_cape.png`（`demo_recipes.json`，cape.enabled=False）、`stormhammer-herald_cape.png`（`character_recipes.json`，cape.enabled=False）。它们从 12-11 起就在目录里，让「250 张 + 88 张披风 = 338 个文件」的对外口径一直对不上（实际磁盘 90 张披风）。
  - 两张已移到 `Output/backup_deploy_leftovers/`，披风回到 88 张。
  - 校验补上第三向：**磁盘上的披风 PNG 必须有人认领**，否则中止写入清单。已用注入探针验证会正确报错。

- **修复：一条 v1.7.43 时代的过时判据把 219 张皮肤误判成「可疑」。** `skin_quality_audit.dart` 的「整图不透明覆盖率 > 0.70 记为『外层盖满』」，定于 v1.7.43——那时外层壳几乎全是六面全填，覆盖率中位数 81~87%，0.70 确实能挑出「衣服糊成一块」的。
  - v1.7.46 把外层改成 outline/open/sleeve 四种镂空画法后覆盖率整体下移，判据没跟着重标。250 张实测覆盖率分布：min 60% / p25 72% / **中位 73%** / p75 77% / max 79%——0.70 已低于中位数，等于把大半库存当异常。
  - 按实测分布重标为 `> 0.85`：只有外层四画法全退化成 `full` 且内层也填满才会越过。重跑后 **可疑 219 张 → 0 张**。
  - 真正抓「糊成一块」的是 `skin_visual_check.dart` 的独立判据（按外层 UV 单独算），和这里的整图占比不是一回事，别混看。这一项只做提示，不进断言。

- **测试断言整体重写**（`test/builtin_skin_test.dart`）：从「200 张、含 community-picks」改为硬断言 250 张、`source` 全为 `MC 汉化启动器`、`NameMC` 与 `community-picks` 计数必须为 0、8 个分类数量逐个核对、未知分类必须为零。

- **文档全量同步**：`assets/builtin_skins/SOURCE.md` 重写（来源表、配方条数更正为 11/7/78/100/50、新增 §2.3 部件池唯一遗留项、§3.1 分类归并说明、§五 改为移除完成记录、修正重复的「## 五」编号、§六 质量基线换成实测值）、`THIRD_PARTY_DATA.md` 的 NameMC 章节改为历史记录、`README.md` / `site/index.html` / `LICENSE` 版权表述同步、`about_info.dart` 与 `app_config.dart` 版本号与 changelog。

- **一处必须说清的遗留**：`assets/skin_part_pool.json`（1280 个部件贴片 + 320 套联动壳）**仍是那 588 张 NameMC 皮肤的衍生数据，本次未替换**。用户决定等自研部件生成效果更好时再整体换掉，而不是先删后补（先删会有一段时间「手动绘制器还在，但点开没有部件可选」）。所以「第三方衍生数据」没有归零，只是从「100 张皮肤 + 1 个部件池」缩到「1 个部件池」——文档已按这个口径写，不要笼统说「全部自研」。

- 全量测试 **2806 项**通过（+2 披风守卫），`flutter analyze` 0 error / 0 warning。

- **修复：28 张披风在游戏里会被读作「披风没加载」。** v1.7.46 的 `normalizeRenderFields` 里有一条规则：启用披风的一律把 `style` 升到 `emblem`——原因是 `border` / `plain` 在 64×32 披风上只画一条边或一片纯色，进游戏会被读成「没加载」。但 `tools/render_builtin_recipes.dart` 当时走的是 `parseRecipeResponse`，**绕过了规范化**，所以用它画的披风停在原样式上。
  - 实测影响 28 张（配方原 `style` 为 `border` 14 张 / `plain` 14 张）。判据不是猜的：直接量 outside 面徽记区域（x=2..8, y=5..11）的唯一色数，旧文件 6~10 色、新文件 15~20 色，说明从「纯色/一条边」变成了「有可辨识徽记」。
  - **只替换这 28 张披风，皮肤本体一张未动。** 其余 43 张 `emblem` 披风的像素差异来自 12-13 之后绘制器的三次演进（躯干小件 / 面内渐变），属于画风问题，按用户要求**保留到后续版本**再统一优化，本次不碰。
  - 新增 `normalizeCapeFields`（`recipe_generator.dart`）：把披风规范化从 `normalizeRenderFields` 里抽出来单独可用，这样「只修披风、不动画风」成为可能——`normalizeRenderFields` 会顺带改 `shading` / `body.side` / `body.lower` / `outer.trimOutline`，那些属于画风演进，不该在修缺陷时被带上。
  - `render_builtin_recipes.dart` 改为：皮肤本体保持 `parseRecipeResponse`，披风先过 `normalizeCapeFields`，**两条路径从此在披风这件事上一致**。
  - 新增 2 项回归守卫：① `normalizeCapeFields` 的四条规则（border/plain/已给有效徽记色/未启用）逐条钉住；② 五份配方里 88 条启用披风的条目，规范化后 `style` 必须全是 `emblem`、`emblem` 不能为空。反向验证过：把逻辑改回 `?? 'emblem'`，测试立刻变红。

- 全量测试 **2806 项**通过（+2 披风守卫），`flutter analyze` 0 error / 0 warning。

## v1.7.47（2026-12-12）

- **修复：智能换色换成亮色会糊成一片纯白。** `recolorFamily` 原来是 `newL = 目标明度 + 源色明度偏移` 之后直接 `clamp(0,1)`，目标色越亮，撞到 1.0 的像素越多。实测把红衣服（l≈0.27）换成亮橙（l=0.85）：**90.9% 的像素被压成纯白**，明度标准差 0.154 → 0.043，衣服塌成一块没有阴影的白板。
  - 现在改成两遍处理：先量出这批匹配像素的明度跨度 `[minDelta, maxDelta]`，再把整体偏移收进「最亮的格也不超过 0.98、最暗的不低于 0.02」的范围。装不下就少抬一点（结果比选的颜色略暗），而不牺牲层次。
  - 实测同场景：被压成纯白的像素 **0%**，明度标准差 **0.140**（保留 91%），均值 0.786（真正的亮橙，而不是 0.986 的近白）。往暗换、换中明度色不受影响（原本就不越界）。新增回归测试 1 项。

- **修复：部件池帽子锚点与 UV 面对调。** `hatFront` 挖的是 (32,8)（帽子**右面**，且只有 4 高）、`hatSide` 挖的是 (40,8)（帽子**正面**）——用户点「帽檐」，花纹长在侧面。现按帽子层 = 头层 +32 的标准布局改正：正面 (40,8)、右侧 (32,8)，尺寸都是 8×8。

- **修复：左臂外袖挖到了背面。** `leftOuterSleeve` 原为 (44,52)（左臂**背面**），左臂 outer 层的正面是 base 左臂正面 (36,52) + 16 → **(52,52)**。同步修正 `mirrorAnchor` 的互指关系。

- **部件贴片抠背景。** 眼睛/衣领这些内层贴片是从脸上直接裁下来的矩形，四周裹着原皮肤肤色/布料底色，贴到别的肤色上会留一圈方块边。现在生成时用**所属整面的边框环底色**当背景色，把贴片里同色的像素抠成透明：眼睛不透明率均值 0.85 → 0.76、衣领 0.86 → 0.70，贴到异色皮肤上接缝消失。判不准（几乎整块都是背景）时放弃抠图，保持原样。

- **修复：中性色部件永远被推荐给红色画笔。** `suggestParts` 只按 `baseHue` 距离排序，而黑/白/灰部件的 baseHue 被记成 0（红）。中性色配任何画笔色都成立，改为给一个居中的固定距离：排在色相匹配的部件之后、色相冲突的部件之前。

- **清理：删除「图片制作」死链路。** `lib/launcher/skin_craft_service.dart`（约 450 行，四种裁切模式 + Styled 合成 + 反推配方）在 2026-12-11 被「皮肤编辑」取代后已无任何 UI 调用，但仍被 `test/skin_craft_test.dart` 保护——「全量通过」里有一部分在保一个用户看不到的功能。连带删除 `SkinGenPlan` / `plan()`、临时探针测试，`plan()` 的唯一用处就是调这条链路。

- **修复：3D 预览把皮肤整体压暗到贴图的三成。** `globalLight` 是 `AmbientLight`，three.js 的 Lambert 漫反射输出要乘 **1/π**，强度 1.05 实际只得到 0.33 的反照率。抽样 24 张内置皮肤实测：贴图平均亮度 132.3 → 渲染 29.0（**比值 0.22**），渲染后 88.5% 的像素低于 64 灰度，白皮肤也读成暗块。相机挂的 `PointLight(0.45)` 因为 fov 压到 12 后距离约 161，平方衰减后贡献≈0，救不了。
  - 用 `tools/calibrate_light.py` 扫了一遍：1.05 → 0.32、2.10 → 0.63、2.73 → 0.82、**3.36 → 1.02**、3.99 → 1.17。取 **π×1.05 ≈ 3.30**。
  - 同 24 张复测：渲染平均亮度 29.0 → **90.8**（比值 0.22 → 0.69，剩下的差值来自 sRGB 空间求均值，非压暗），暗像素 88.5% → **44.9%**。
  - 上限也验证过：π×1.2 会把 `ultraman-tiga` 的银色战衣洗成纯白、灰阶消失，所以停在 1.05π。
  - 新增 `test/preview_lighting_test.dart` 守参数（必须写成 `Math.PI * k`，k∈[1.0,1.2]），防回退到裸 1.05。

- 顺手把 README 与门面文案改成事实：内置 **200 张**（100 自研 + 100 NameMC 社区热门，另 45 张披风）、9 个分类，第三方皮肤逐条标注作者与来源、仅供个人非商业使用；删除「全部自研、无版权风险」这种与实际不符的表述。

- **优化：进手绘器不再掉帧（部件池解析移出主线程）。** 侧栏要加载 3.88MB / 1280 件的部件池，原先 `jsonDecode` + 对象构建整段压在主线程。release AOT 实测（自检落盘，非 JIT 推断）：全链路 **114ms**，其中 asset 读取只 **3ms**，剩下 **111ms 全卡主线程** —— 按 60fps 约等于掉 6~7 帧，正好落在切页转场动画期间。
  - 拆段测量显示 **83% 是 `jsonDecode`（85ms）**，对象构建只占 17%（17ms）。所以只把 decode 移进 isolate，返回纯 Map 后主线程构建对象；**整池跨 isolate 反而更差**，那要把 1280 个部件连同每片像素模板全部重建一遍传回来。
  - 改后 release 实测：主线程同步段 **100~111ms → 9~29ms**（不到两帧），全链路总计 100~114ms → 136~143ms。多出的 30ms 是 isolate 开销，而侧栏那时本来就显示「部件池加载中…」，用户感知的是主线程卡顿而非总时长，这个取舍成立。
  - 新增 `test/tools/isolate_decode_feasibility_test.dart` 与 `part_pool_load_bench_test.dart`，把这次判断的证据固化，防以后凭感觉回退。

- 全量测试 **2788 项**通过（-2 已删除的图片制作测试，+1 换色层次回归，+3 预览光照守卫，+2 部件池解析）。

- **合规标注补齐：免费使用与非官方身份写明。** 此前「关于」区只讲词库来源与协议，没讲本软件自己怎么用、和 Mojang 有什么关系，也没交代内置皮肤里有第三方作品——用户看到的措辞是「100% 自研」，而 v1.7.46 引入 100 张 NameMC 采集皮肤后这句话已经不成立了。
  - 新增三条常驻文案（`about_info.dart`）：`kLicenseNotice`（免费、禁商用、CC BY-NC-SA 4.0 三项约束）、`kThirdPartyAssetNotice`（200 张里 100 张自研含 45 张披风、另 100 张来自 NameMC 且未获授权、奥特曼 4 款角色版权归圆谷）、`kDisclaimerNotice`（与 Mojang Studios、Microsoft 无关）。
  - 放在「更新日志」弹窗顶部（弹窗改名「关于与更新日志」）：设置页正文的纵向高度被几处 UI 测试按滚动命中位置依赖，直接插卡片会打挂一批无关测试。弹窗是用户主动打开的，天然不占正文空间。
  - 开源组件致谢从 `kCommunityCredits` 里拆出成 `kComponentCredits`（EasyTier / skinview3d / authlib-injector），同样只在弹窗内展示——设置页那段正文多一行就会把下方 CF Key、系统提示词的编辑按钮推出视口，导致 tap 静默落空。
  - 文档同步：`SOURCE.md` 重写（分账自研 / NameMC、补全 8 个自研分类、新增第五节移除流程）、`THIRD_PARTY_DATA.md` 新增使用条件总述与 NameMC / 部件池 / EasyTier / skinview3d 四节、`README.md` 与 `site/index.html` 加免费使用、非官方声明与版权提示。
  - 顺带修 `settings_autosave_test.dart` 的 `scrollTo`：原来「finder 非空即返回」，懒加载在目标刚进视口边缘时就构建它，中心点仍在视口外，tap 会静默落空。现在命中后继续下压一段把目标推进视口中部。

## v1.7.46（2026-12-12）

- **内置皮肤库换代：剔旧 → 重画 → 补社区热门。** 上一版 154 张自研里有大量「没披风、配色单一」的凑数款，而新生成器（扩写 → 配方 → 本地渲染）已经把画质拉开差距，所以做了一次整体换代。
  - **剔除**：45 张带披风的全留，55 个名额按 8 个分类配额取优（knights 14/20、toon 0/22 这类极不均匀的分布，全局排序会把某些分类砍空），共保留 100 张自研。奥特曼四款 `FORCE_KEEP` 不动。方案先出 `build/keep_plan.json` 供人审，再执行。
  - **社区热门**：从 NameMC 全时热搜榜抓前 114 名，按星标数降序、只取 64×64 模型、md5 去重后取 100 张，新增「社区热门」分类；45 张带独立披风贴图（`*_cape.png`）。内置总数 200 = 100 自研 + 100 社区。
  - **重生成 96 张**：短提示词（名字 + 分类气质 + 1~3 个最显眼配件词）走「AI 扩写 → AI 出配方 → 本地渲染」全链路重画，与 App 内一键生成完全同链路。平均配色 **18.7 → 28.4** 种、UV 覆盖像素 **2343 → 2971**，96 张里没有一张退化（非透明像素下降 >15% 的为 0）。原图备份在 `build/regen/old_png/`。
  - **配方回写**：新配方同步回 `tools/*_recipes.json`。否则之后任何人跑 `render_builtin_recipes.dart` 都会把图重绘回旧配方，新画质被静默覆盖。

- **修复：整身衣服变灰（衣服色无效引用）。** `normalizeRenderFields()` 把 `body.base/arms.base/legs.base` 注入成 `'cloth'`，但提示词改版后模型不再定义 `cloth` 这个色键，`parseRecipeColor` 解析不到就静默回退中性灰 —— 96 份新配方里 **94 份**中招，画面上就是「衣服是灰的」。
  - 现在推导衣服色时先过 `resolvable()`：色名必须真的能在调色板里解析（hex 直写或键存在）。解析不到就当没给，兜底顺序改为「palette 有 `cloth` 就用，否则用调色板主色 `base`」——主色至少是角色主色，比灰色合理。
  - 实测：`Mint Apron` 从灰身变成薄荷绿身（`#D0E3D7/#A8CBB6/#78A78C`）。

- **修复：披风像没加载（空徽记）。** `border`/`plain` 样式在 64×32 披风上只画一条边或一片纯色，进游戏读作「披风没加载」。96 份新配方里 **39 份**是 `border + emblem=none`。现在只要 `cape.enabled=true`，就统一升到 `emblem` 样式；徽记色也过有效性校验，无效时落 `glow`。

- **奥特曼四款保留 canonical 模板。** 试过用同一套 AI 链路重画，结果身份特征全丢：赛罗没有蓝红金头镖、迪迦的紫几乎消失、只剩灰白 + 红条。这四款是全库唯一允许保留原角色名的（`SOURCE.md` 有版权标注），身份准确优先于色阶丰富度，因此继续走 `_ultramanTemplate`。

- 全量测试 **2779 项**通过（新增配方校验 2 项：色键有效性、披风徽记）。

## v1.7.45（2026-12-09）

- **3D 预览改为「MC 观感」渲染**。起因是用户对比皮肤站后提出「能不能借助我的世界的渲染方式来实现 3D 预览」——原来用的是 skinview3d 默认参数（45° 强透视 + 物理光照 + 双线性过滤），像素皮肤被糊成渐变块，颜色还整体过曝发黑，实测同一张皮肤默认风格下**占屏仅 3.6%、主色是纯黑 `#000000`**，等于看不出穿的是什么。

  - **近正交投影**：把 `viewer.fov` 从 45 压到 **12**。skinview3d 的 `set fov` 内部会调 `adjustCameraDistance()`，公式 `distance = 4.5 + 16.5 / tan(fov/2) / zoom`，保持角尺寸的同时把相机拉远（45° → 距离 ~44，12° → ~161）。这是「像素级还原 MC 观感」最省事且完全等价的做法，不需要构造正交相机。
  - **材质压掉 PBR 高光**：遍历 `playerWrapper` 下所有 mesh，把 `MeshStandardMaterial` 的 `metalness` 压到 0、`roughness` 提到 1、开 `flatShading`（保持方块硬边）、关 `envMapIntensity`。
  - **贴图改最近邻采样**：`magFilter`/`minFilter` 都设成 `1003`（NearestFilter）、关 mipmap、`anisotropy = 1`。这是像素画不被插值糊掉的关键。
  - **重调光照**：默认 `globalLight` 是 AmbientLight 强度 **3**（把所有面拉平）、`cameraLight` 是点光 **0.6** 且挂在相机上、position 为 (0,0,0)——**在模型体内**，导致明暗全反。改为环境光 1.05、相机点光 0.45 并归一到 (0.55, 1.0, 0.72)，让顶面亮、正面中性、侧面压暗，和 `FaceLight` 的贴图打光方向对上。
  - **关色调映射**：`toneMapping = 0`，贴图颜色 1:1 呈现，不再被 ACES 压暗。
  - **构图按真实包围盒**：原来 `controls.target.y` 硬编码 16，而玩家实际包围盒 y ∈ [−16.3, 22.0]（腿往下伸），中心只有 2.85——偏了 13 个单位，人物被推到画面下缘、**脚被裁掉**。改为新增 `playerBox()` 遍历 mesh 累积 `matrixWorld` 实测包围盒，取中心 `cy` 与高度算 `dist = (height/2)/tan(fov/2)/0.78`。

- **顺带修掉三个渲染层硬缺陷**：

  | 缺陷 | 根因 | 症状 |
  |---|---|---|
  | WebGL 后备缓冲停在 300×150 | `SkinViewer` 构造未传 `width`/`height`，CSS 只是拉伸 | 画面糊、拖拽比例失真 |
  | 人物占屏只有 49% | `dist` 公式里重复除以 `viewer.zoom`（0.72），相机多退 39% | 人物偏小、四周大片空白 |
  | 窗格变化后比例错乱 | 没有 resize 处理 | 拉伸窗口后模型变形 |

  修法：构造时传 `width: vp.w, height: vp.h` + 挂载后立刻 `fit()` + `resize`/`orientationchange`/`ResizeObserver` 三重兜底；`dist` 去掉那个多余的除法（改后人物高 520px / 760 = **68.4%**）。另加 `window.__previewViewer()` / `__previewDiag()` 两个探针，便于自动化脚本读取 fov / 相机距离 / 缓冲尺寸。

- **风格前后对比（640×640 同一张皮肤）**：

  | 指标 | 默认风格 | MC 风格 |
  |---|---|---|
  | 占屏比例 | 3.6% | **15.5%** |
  | 颜色数 | 58 | **175** |
  | 主色 | `#000000`（过曝压死） | 皮肤本色（`#4E2009` / `#503122` / `#0E1F36`） |

- **内置皮肤补足到 200 张 + 层次感四项改造**。问题描述是「皮肤站上的皮肤大多不是单独方块拼接，层次比较丰富」。逐层拆解后确认层次感由四层构成：① 基础层（头 8×8×8、躯干 8×12×4、四肢 4×12×4，几何锁死改不了）② **外层壳**（每边 +0.5 格的独立网格，与内层留 0.5 格空隙）③ 独立配件对象（披风 / 鞘翅 / 耳朵）④ **alpha 镂空**。改造前三项都是缺的，只做了第 ③ 项。

  - **外层壳四种画法**：`garmentStyle` 新增 `full` / `outline` / `open` / `sleeve`。`outline` 只留最外一圈（`paintRingFace` 环宽 1），`open` 留领口 1 行 + 下摆 2 行 + 左右各 1 列（读作「敞着穿的外套」），`sleeve` 给 4 像素宽的四肢用（环宽 1 会吃掉一半面积，改用肩线 + 袖口 + 两侧）。分布 `full` 25 / `open` 47 / `outline` 72。
  - **下摆造型**：`hemCut` 新增 `ragged`（斜格咬边）/ `split`（背中竖缝 4 行）/ `asym`（左到右渐增）。分布 ragged 27 / split 26 / asym 27 / none 64。
  - **色阶档位放开**：`rampSteps` 从固定 5 档放开到 1..6，6 档用 `[0.56, 0.72, 0.88, 1.04, 1.22, 1.42]`。分布 4 档 49 / 5 档 52 / 6 档 43。
  - **轮廓描边**：`trimOutline` 在外层与内层交界处压一道暗边（`darken(color, 0.55)`）。这是「看起来是独立一层」的关键错觉——人眼把深色分界线读作两个物体的边界。**只描已有不透明像素的最外圈**，不描整面矩形，否则 outline 风格下会画出「透明的边框」。
  - **新增 `hood` 帽子造型**：按行递减镂空（`[0,0,6,6,6,6,4,2]`）做出兜帽开口，名字命中 hood/cloak/mage/wraith/monk 等 20 个关键词的强制分配。最终 hood **16 个**，与 hair 72 / helmet 42 / cap 16 拉开差异。
  - **外层壳纳入噪声与描边**：`_finishRampDetail` 的噪声矩形列表补上外层壳 30 个矩形，`_strokeSeams` 的 spans 补 6 段外层包围盒——否则外层壳是「死板纯色块」，和改造目标自相矛盾。

- **一个必须记下的教训**：第一版 `outline` 只镂空正面和背面，**顶/底/两侧仍整面填**，外层填充率实测仍有 81~87%（内层 96%），等于没镂空——当时体检报「10 张外层盖满」。真正的原因不是 `garmentStyle` 分配错了，而是 `paintSide`/`paintBottom` 那句「挖空会破坏剪影」的判断写错了：外层壳比内层大 0.5 格，**侧面镂空恰恰是想要的效果**，侧视透过镂空能看见内层，读作「袖子笼在手臂外面」而不是「手臂刷了层漆」，剪影由顶面和正面外缘保证。改成 `paintRingFace(...,1)` 后**外层填充率中位数降到 36%**（min 21% / max 71%），可疑 0 张。

- **补 46 款新角色配方**（100 → 146 款），内置皮肤总数 154 → **200 张**，其中带披风 45 张。生成器 `tools/gen_character_recipes.py` 同步改造：`colorLimit` 从固定 12 改为按名字哈希分 7 档（12/14/15/17/18/20/22），新增 `apply_garment_variety()` 四步分配（已有外套的分配画法/下摆/色阶、没外套的 55% 补一件、名字命中兜帽关键词的强制 hood、已有外套无帽子的 30% 补 cap/hair）。

- **修掉一份历史债**：`tools/builtin_recipes.json`（42 条）和 `tools/demo_recipes.json`（8 条）**完全没有 `colorLimit` 字段**，这 50 张一直未限色，色数飙到 400~760（实测最高 707）。补齐后**平均颜色数降到 26.9**。

- **质量体检全绿**：`平均颜色数 26.9 · 平均明度桶 8.29 · 平均跳变率 35.7% · 覆盖率 46%`，`⚠ 可疑 0 张`。**3D 结构校验全量通过**：146 角色 × 4 视角 = **584 次渲染，无结构异常**。

- **测试与工具**：
  - 新增 `tools/probe_png.py`（纯标准库 PNG 解码器）与重写 `tools/verify_preview.js`（走 `page.screenshot` 而非 `canvas.drawImage`）。**这里踩了个坑值得记录**：WebGL canvas 默认 `preserveDrawingBuffer=false`，`drawImage` 读到的是已清空缓冲，会把画好的模型误判成「100% 前景 / 1 种颜色 / 空白」。改走截图解码后显示实际有 2905 种颜色、背景占 68.9%。
  - `test/skin_preview_assets_test.dart` 新增 7 条 MC 风格断言（fov ≤ 15、metalness/roughness/flatShading、magFilter 1003、环境光 1.05、相机点光 0.45、toneMapping 0、构图取真实包围盒中心）。
  - `test/pixel_skin_test.dart` 把旧的「外层衣物不再死板纯色块」改写成三条画法断言（outline 中间 6×10=60 格镂空 / full 正面 8×12=96 格全填 / open 胸口 6×9=54 格镂空），因为改造后正面中部已经是**透明区**，旧断言的取样坐标落在镂空里。
  - 全量 `flutter test test/`：**2558 项全部通过**。

## v1.7.44（2026-12-09）

- **内置皮肤生成器升级：眼睛画法与配色策略，解决「皮肤之间相似度过高」**。起因是发现 154 张皮肤里存在**身体正面逐像素相同**的配对（`crayon-kid` 与 `peanut-gang-striker` 距离 0.00），远看时人眼主要靠躯干+腿+肩的色块分布识别角色，而这些恰好 100% 一致。

  - **根因在配方侧，不在渲染器**。逐行核实 `pixel_skin_painter.dart`：7 种图案（stripeH/stripeV/checker/plaid/dots/diamond/hem）、`patternScale` 1–6 档、5 个结构部件（肩甲 / 躯干内衬 / 腿部中心条 / 外套袖 / 外裤）全部有完整实现。问题出在 100 条配方把 12 个结构字段全写成了同一个值：`body.base` / `legs.base` 永远是 `cloth`，`body.inner` / `legs.center` / `arms.shoulder` / `outer.sleeves` / `outer.pants` 全是 `none`，`patternScale` 全是 2。
  - **新增结构母题系统**（`apply_structure_motifs`）：按角色名做确定性哈希分配 6 种结构母题——`panelled` 纵向分块、`layered` 外套加厚、`armoured` 肩甲鳞甲、`banded` 横纹节奏、`tunic` 长袍束腰、`utility` 工装格纹。确定性哈希保证同一配方永远得到同一套结构，皮肤可复现。**不覆盖手写值**：角色原本写了肩甲就保留，尊重人设。
  - **新增配色解耦**（`apply_palette_spread`）：打破三处被锁死的搭配——`accent == glow` 100/100（整个调色板白少一个可用色）、`side == lower` 79/100（躯干永远两段式）、`base == cloth` 94/100。
  - **新增配色克制化**（`apply_restrained_palette`）：参考真实高质感皮肤的手法——肤色分「亮/中/暗」三档微差做分区，身体下摆收进主色族（压暗两档，极暗时反转提亮），把躯干从两段式做成三段式。

- **新增 `detailed` 四行结构眼睛**，替代原来 2×2 方块的表达能力上限：

  | 行 | 内容 | 作用 |
  |---|---|---|
  | 10 | 上睫毛 | 深色托住整只眼 |
  | 11 | 眼睑高光 + 反光点 | 球面感，眼神的关键 |
  | 12 | 虹膜 + 瞳孔 | 内圈只深一档，保留虹膜边缘 |
  | 13 | 下眼睑 | 极轻压暗，收住眼球下沿 |

  分配 17/100，只给 `panelled` / `tunic` 两种母题（制服、长袍类人设更"文明"），头盔工装类保留 `visor` / `narrow`，**避免又变成全都一样**。最终分布 `detailed` 17 / `oval` 36 / `narrow` 24 / `visor` 23。

- **修复过程中撞出的三个真实缺陷**：
  - **描边把眼睛切碎**：`_strokeSeams` 按「相邻明度差 > 0.34」在头部整行描边，而四层眼睛的每处阶梯都超阈值，眼睛内部被描了三四道黑边，原始输出是「黑/高光/黑/虹膜/黑」的碎片。修法：`detailed` 眼睛在描边**之后**重画一遍。
  - **内部结构一路压到纯黑**：第一版用 `darken(eye, 0.62/0.80)`，但眼睛本身常是深色，再压就到 0.06。改为在眼睛明度附近做 ±0.15 微偏移，并设 0.10 地板。
  - **jaw 压得不够反而撞脸**：第 14 行被嘴和描边的近黑像素占约 5 格，中位数基本由第 15 行决定；只压 0.88（明度差 0.06）会导致额头下巴落在同一个值，6 张报「脸部上下无明度差」。改为 0.72/0.80（明度差 0.13+）。

- **量化效果**（全部实测）：

  | 指标 | 改前 | 改后 |
  |---|---|---|
  | 身体正面两两距离最小值 | **0.00**（逐像素相同） | **6.56** |
  | 距离 = 0 的配对 | 存在 | **0 对** |
  | 躯干结构签名种类 | 12 种 / 100 条 | **40 种 / 100 条** |
  | 最常见组合重复条数 | 18 条 | **7 条** |
  | 结构组合总数 | 69 种 | **89 种**（最多重复 10 → 3 条） |
  | `side == lower` | 79 / 100 | **0 / 100** |
  | `patternScale` 取值 | 全是 2 | **1/2/3/4/5 五档** |
  | 平均颜色数 | 516.8 | **551.6** |

- **新增可视化工具**：`tools/skin_gallery.dart`（全身三视图大尺寸展示）、`tools/eye_zoom_sheet.dart`（眼睛放大 22 倍对比）、`tools/skin_before_after.dart`（同角色左右并排）。

- 三套体检全部清零：外观抽检 154 张 **0 项**、质量审计可疑 **0 张**、压力测试 12 款 **0 项**；全量测试 **2545 项通过**。

- **彻底修复「版本不一致」误报，并补上版本号漏改的根因**。此前的自检只要有版本字符串不等就拦启动，而报警本身往往并不代表文件真损坏，反而把能正常运行的安装挡在门外。

  - **判据从「字符串不等」改为「分层判定」**（`lib/core/install_integrity.dart`）：
    - **真损坏才拦**：`data\` 目录缺失、`app.so` 体积异常偏小（写了一半）、`icudtl.dat` 过小，以及跨大版本混用（`1.7.x` 的 exe 配 `1.8.x` 的 data），仍然拦下并给出重装指引。
    - **陈旧只警告**：同一大版本内标记与 exe 版本不一致时，文件体积检查既然已通过，极可能只是标记陈旧，改为**不阻断启动**，把详情写进诊断包。新增 `kInstallWarnings` 承载这类条目，用户无感，排查闪退时却能看到「当时 exe 与 data 标记对不对得上」。
  - **新增 `checkBuildCoherence`，抓住版本字符串查不出的真损坏**：比对 `data\app.so` 与 `data\flutter_assets` 的**修改时间差**（阈值 5 分钟）。两者相差过大说明核心文件来自两次不同构建——这正是「覆盖安装只替换了一半文件」的典型状态，而版本字符串完全一致，旧判据查不出来。实测已安装目录就处于此状态（`app.so` 01:44:48 vs `flutter_assets` 02:06:43，相差 22 分钟）。
  - **新增 `scripts/version_sync.py`，让版本号只有一个源头**：版本号原散落在 `pubspec.yaml` / `app_config.dart` / `build_installer.iss` / `docs/version.template.json` 四处，全靠手改。`--check` 校验一致性并可在不一致时非零退出，`--apply` 以 pubspec 为准批量改写。**`build_portable.py` 打包第一步即调用 `--check`，不一致直接中止**，从流程上杜绝「改了版本号忘同步，装出来的包自相矛盾」。
  - **回归测试补齐**：`test/install_integrity_test.dart` 扩至 14 项，覆盖跨大版本仍拦、同大版本陈旧只警告、不传 `warn` 时完全静默、标记缺失/损坏按缺失处理，以及 `checkBuildCoherence` 的时间差判定。全量测试 **2545 项通过**。

- **修复眉毛与眼睛糊成一条黑带、发冠啃掉眼睛外半边**。由新增的「极限配方压力测试」发现——100 款人工调过的正式配方都没暴露这个缺陷，说明此前两套体检存在盲区。

  - **眉毛与眼睛撞色**：眉毛压在第 10 行、紧贴第 11–12 行的眼睛，两者明度接近时脸就变成「三行深色横带」，远看像戴墨镜 / 没有五官。新增 `_browColorFor()`，按眼睛明度自动把眉毛往远离方向推**（最多 8 次迭代，直到明度差 ≥ 0.14）**。原判断用的是**配方原始眼睛色**而非自适应后的实际颜色，导致修了也不生效，现已改为接收 `eyeColor`。
  - **`horns` 发冠啃掉眼睛外侧一列**：发冠在 x9 / x14 画竖条（第 8–12 行），`narrow` 眼睛正好也占 x9–10 / x13–14 的第 11 行。发冠先画会把每只眼睛啃掉外侧一列、只剩 1px 可见。现在眼睛与眉毛**后画并盖回发冠**。
  - **新增 `tools/gen_stress_recipes.py` + `tools/stress_check.dart`**：生成 12 款专挑历史 bug 成因的极限配方（纯白布料、纯黑布料、visor 面罩、整体高/低明度、灰阶单色、crest 发冠、全套外衣盖满、极端对比、调色板自引用、纯白披风、深胡子），跑与正式体检同一套判据，作为生成器泛化能力的守门员。`tools/stress_sheet.dart` 可拼成联系表目视复核。

- **皮肤全量重绘与复检**：154 张皮肤 + 38 张披风按改动后的生成器重新渲染落盘。三套体检结果——外观抽检 154 张 **0 项**、质量审计可疑 **0 张**（平均颜色数 516.8 / 平均明度桶 9.06 / 平均跳变率 33.2%）、压力测试 12 款 **0 项**。

## v1.7.43（2026-12-08）

- **内置皮肤库全面自研化：移除 58 张外部抓取皮肤，新增 100 款知名角色原创演绎皮肤**。
  - **移除第三方来源**：早期从 MC Seed Maps 抓取的 58 张皮肤全部移出安装包，内置皮肤不再含任何外部素材。移除后保留 54 张原创本体 + 14 张披风。
  - **新增 100 款角色皮肤 + 24 张披风**，题材按「知名 / 高人气角色」选取，分四个新分类：
    - `manga-legends` 日漫风格 **30 款**
    - `super-heroes` 超英风格 **25 款**
    - `game-protagonists` 游戏主角 **25 款**
    - `animation-classics` 动画经典 **20 款**
  - 皮肤选择卡片按新分类自动分组，皮肤页新增「日漫风格 / 超英风格 / 游戏主角 / 动画经典」四个中文标签。
  - 合计内置 **154 张皮肤本体（classic 82 + slim 72）+ 38 张披风 = 192 个 PNG**。
  - **版权处理为「原创演绎」，可自由分发**：不使用任何原作角色名、作品名、商标名，皮肤名全部自造（如 `Sunfire Voyager` / `Cobalt Champion` / `Verdant Bladebearer`）；不复刻官方 Logo、胸标、专属武器、精确服装版型；仅通过「配色气质 + 轮廓剪影 + 抽象几何标志物」三层做风格暗示；不含真人肖像。整套资源可打包进商业安装包、可公开托管。详见 `assets/builtin_skins/SOURCE.md`。
  - 100 款配方保存在新的 `tools/character_recipes.json`，与既有两份配方同链路（配方 → `parseRecipeResponse` → `paintPixelSkin` → PNG），可随时改配方重绘。

- **渲染管线四处关键修复**（存量 154 张皮肤全部重绘受益）：
  - **接缝描边黑边扩散**：`_strokeSeams` 此前「边判断边写入」，描边色（trim×0.55，极暗）会成为右侧像素的新「左邻」，触发连锁扩散，把整块区域刷成 `#0a090e`（实测有角色整张脸变黑）。改为**两遍扫描**——先收集全部命中位置，再统一写入。这是本次最重要的修复。
  - **ramp 模式下描边阈值过低**：同材质相邻色阶差可达 0.15+，原阈值 0.18 会把整片身体正面判定为「材质交界」并刷黑。描边阈值改为参数化，ramp 调用传 0.34，flat 保持 0.18 不变。
  - **外层衣物盖住内层后变死平板**：`_fillGarment` 的纯色填充路径被外层配件调用时，把内层漂亮的色阶纹理整片盖掉，导致「身体正面几乎纯色」。现补 ramp 分支，外层衣物同样走六面导光 + 圆柱渐变 + 下摆压暗。
  - **披风只有 2–3 种颜色**：色阶改造时漏了 `paintCape`。现披风底布、镶边、徽记各自走色阶，并补噪声与描边，实测 2–3 色 → 58–86 色。
  - **极限色色阶塌陷**：`ShadeRamp` 对纯白 / 近黑色提亮或压暗没有空间，五阶会退化成一种颜色（纯白布料 std=0.000）。新增 `_expandableScale` / `_remapLevel`：明度上限不足 0.12 时只往暗侧铺开，反之只往亮侧铺开。

- **配方自动后处理：三套自适应兜底**（避免「配方写得好不好全靠运气」）：
  - **明度下限** `_DARK_FLOOR = 0.20`：`hair` / `dark` 这类大面积材质若接近纯黑（`#1F1610` 等），整块塌成死黑；自动抬亮到可见下限。刻意不含 `trim` / `eye` / `brow` / `beard`——结构性小面积细节抬亮反而破坏对比。
  - **眼睛对比度自适应**：眼睛与脸部底色明度差需 ≥ 0.22，不足时保持色相不变、按脸亮压深 / 脸暗提亮。此前大量「青色眼 + 浅肤」组合差仅 0.01–0.10，游戏里等于没眼睛。
  - **下巴对比度自适应**：非 visor 角色脸部与下巴明度差需 ≥ 0.10，不足则压暗下巴，避免整张脸一个色块。visor 角色跳过（面罩本身就分界）。
  - **visor 面罩与眉毛互斥**：眉毛画在眼睛之后会盖住面罩上沿的 trim 轮廓线，生成器对 visor 配方强制 `brow = none`。

- **新增两套皮肤体检脚本**（本次 0 项可疑的判定依据）：
  - `tools/skin_quality_audit.dart`：逐张统计颜色数 / 明度分桶覆盖 / 不透明覆盖率 / 水平相邻明度跳变率 / 平均明度，输出 `build/skin_quality_report.txt`。
  - `tools/skin_visual_check.dart`：6 类外观判据（脸部上下明度差、眼部对比、面罩上沿轮廓、外层盖满、身体纯色、死黑占比），检样用**中位数**而非平均值，避免发际线 / crest 竖条等少量极端像素拉低区域均值造成误判。
  - 效果：改造前 144 张可疑 / 65 项外观问题 → **0 张 / 0 项**。平均颜色数 **363.5 → 516.5**，平均跳变率 **17.8% → 33.3%**（参照 jeb_ 真实皮肤 40.2%）。
  - 顺带修正一处自检口径错误：「外层盖满」阈值原按 45% 设定，而标准人形 UV 的理论覆盖率本身就是 46.9%（1920/4096），导致 144 张全部误报；阈值改为 70%，并注明带外层配件到 60% 属正常。

- **清单生成改为脚本推导 + 双向校验**：新增 `tools/build_skin_manifest.py`，从三份配方 JSON + 奥特曼 canonical 字典推导 `manifest.json`，校验「清单条目必须有 PNG」与「磁盘 PNG 必须登记」。此前手工维护清单在删改皮肤后极易漂移（本次就因残留条目导致启动期 `Unable to load asset`）。

- 重写 `assets/builtin_skins/SOURCE.md`：说明 100% 自研的版权边界、原创演绎的三层抽象原则、奥特曼 4 款的唯一例外标注、配方与重绘流程、质量基线数据、历史沿革。
- 测试更新：`test/builtin_skin_test.dart` 清单断言扩到 154 条，逐条校验 PNG 与披风文件真实存在，校验八个分类分布与 classic/slim 两种模型。全量 **2540 项通过**。

## v1.7.42（2026-12-08）

- **皮肤生成器：新增色阶着色，层次感大幅提升**。实测对比发现此前生成的皮肤每张只有 8–12 种颜色，而真实手绘皮肤有 124–672 种——根因是每个材质只用一个纯色填充（一个材质 1 阶色调）。现在：
  - **5 阶材质色阶**：从主色自动派生「暗 → 中暗 → 主 → 亮 → 高光」五档，不需要模型输出多个色值；
  - **六面朝向打光**：顶面最亮(1.00) · 正/背(0.72/0.68) · 左右侧(0.52) · 底面(0.25)，同一材质在不同面呈现不同明度，体积感出来了；
  - **面内渐变**：躯干按圆柱受光做「中轴亮、两侧暗」，四肢做左暗右亮，小面也有起伏；
  - **确定性噪声**：坐标哈希生成 ±5–10% 明度抖动（按材质类型调幅：布料高、金属低），打破大块平涂；同配方每次生成字节一致，可复现；
  - **材质交界描边**：只在相邻像素明度差 > 0.18 处描一道暗边，强化轮廓又不发脏。
  - 实测效果：内置 50 张原创皮肤平均颜色数 **10.3 → 374.2**（+3547%），明度桶覆盖 7.30 → 8.84；已与真实玩家皮肤同一量级（jeb_ 250 色）。
  - 配方新增 `shading`（`flat`/`ramp`）与 `noise` 两个字段，**缺省 `flat` 保证历史配方外观完全不变**；AI 生成提示词已默认要求 `shading: ramp`。
  - 内置 50 张原创配方已批量升级为 ramp 并全部重绘 PNG；58 张外部抓取皮肤无配方，未改动。

- **离线皮肤库：批量导入，下载即入库**。皮肤管理页工具栏新增「批量导入」，支持四类输入自动分流：
  - **正版玩家昵称 / UUID** → 走 Mojang 公开档案接口，可一并取到披风；
  - **Namemc 皮肤页链接**（`zh-cn.namemc.com/skin/<hash>`）、皮肤 hash、`textures.minecraft.net` 纹理直链 → 走官方纹理直链下载，**不受档案接口每分钟 1 次的限流**，批量拉取快；
  - **其它皮肤站的 PNG 图片地址**（`.png` / `.jpg` / `.jpeg`）→ 直接下载，用 URL 末段做皮肤名。

  一次可粘多行，混着粘也行。
- **四个皮肤站一键跳转**：对话框顶部提供 Namemc 中文站 / MinecraftSkins / NovaSkin / SkinCraft 入口，站源由用户自己挑（后者三站走图片直链，Namemc 可粘页面链接）。
- **皮肤管理页常驻「去皮肤站挑」入口**：Namemc 中文站 / MinecraftSkins / NovaSkin / SkinCraft 四个站点在皮肤库上方常驻可点，不必先进「批量导入」对话框才看得到；对话框内也保留一份，且内容改为可滚动，小窗口下按钮不会被裁掉。
- **安装器装前主动结束旧实例**：此前覆盖安装时，旧程序进程会锁住 `data` 目录，安装看起来成功但功能没更新（同版本重装尤其明显）。根因是 `CloseApplications=force` 依赖 Inno 的文件占用检测，而主 exe 在覆盖安装时被判定「未变化」而跳过替换、其占用不被识别。现改为在 `PrepareToInstall` 里按进程名直接结束旧实例，并补 `CloseApplicationsFilter` 兜底。
- **自动接入离线皮肤库**：导入的皮肤按 PNG 的 SHA-256 去重后落盘（格式校验 64×32 / 64×64 / 64×128），披风随皮肤以 `xxx_cape.png` 同目录保存。**单张导入自动设为当前皮肤**，下次启动进游戏生效；批量导入不自动切换，由用户在库中点选。
- **「按昵称下载」升级**：改用统一的查询模块（进程缓存 + 1.2 秒排队），避免同一玩家重复请求被 429；补上此前被忽略的披风；成功后自动启用。
- 新增测试 39 项（档案解析、Namemc 链接解析、图片直链识别、皮肤站清单校验、常驻入口接线、对话框可滚动、模型识别、Base64 损坏容错、取消、尺寸校验），全量 2526 项通过。

## v1.7.41（2026-12-08）

- **修复覆盖安装误报「程序文件版本不一致」**：安装版此前不带 `data/build_info.json` 版本标记，覆盖安装到旧版残留（如 1.7.40）上时启动自检误报。现在安装收尾时按当前版本写标记（`CurStepChanged(ssPostInstall)`），打包流程也先写标记再进安装包，覆盖安装后标记始终与 exe 一致。已重新发布安装包（SHA256 `6ef2218e…dda714`），便携版不变。
- **内置 i18n-dict 社区标准词库**：从 VM汉化组 i18n-Dict-Extender（CC BY-NC-SA 4.0）的 Dict-Mini.json 提取 265,291 条热门模组开发者直译词条（覆盖机械动力 Create 等热门模组的接口/物品/方块/UI 文案），只补基础内置 / CFPA / MC1.7.10 都没有的 key，不覆盖现有翻译。
- **合并优先级更新**：基础内置词库 → CFPA 标准词库 → MC1.7.10 补全 → i18n-dict → 用户词库（用户词库最高）。合并后内置词库共 429,890 条有效词条，零重叠。
- **在线标准译文（可开关）**：汉化时先查模组翻译参考词典（dict.vmct.top），命中社区标准译文则优先采用，未命中才走 LLM——译文更贴近模组官方 / 社区规范，显著减少机翻味。设置页可关（「在线标准译文」），离线 / 查询失败时静默降级，不影响汉化。
- **数据已清洗**：i18n-dict 词条过滤了基础内置/CFPA/1.7.10 已有 key，key 做空白归一（去首尾/双空格），无控制字符、无残留占位符/色码、无非法 key；作为翻译预填层不会把脏数据带进译文，汉化任务书/手册/脚本/插件时输出安全，不会因词条弄坏游戏文件。
- **合规与署名**：i18n-dict 来源与 CC BY-NC-SA 4.0 许可在设置页「词库来源与合规」一屏可见；本表为 CC BY-NC-SA 4.0 派生作品，免费非商业工具按相同方式共享。
- **测试**：新增 `test/i18ndict_glossary_probe_test.dart`（词库生效合并、只补缺失 key、计数 429890）、`test/online_dict_test.dart`（取最高频译名、无中文降级、网络失败静默、缓存去重、批量查询）；更新 `glossary_case_test.dart` / `mc1710_glossary_probe_test.dart` 计数断言（429890）；全量通过。

## v1.7.40（2026-12-08）

- **内置 MC1.7.10 老整合包简中补全词库**：从 M3MEMonster/MC1.7.10-Localization（CC BY-NC-SA 4.0）提取 64,189 条老版本模组词条，覆盖 158 组模组（含 GTNH 系 AE2、龙之研究、RotaryCraft 等）。只补 CFPA 没有的 key，不覆盖现有翻译。
- **合并优先级**：基础内置词库 → CFPA 标准词库 → MC1.7.10 补全 → 用户词库（用户词库最高）。
- **数据已清洗**：词库无控制字符、无残留占位符/色码/标签、无非法 key，作为翻译预填层不会把脏数据带进译文，汉化任务书/手册/脚本/插件时输出安全，不会因词条弄坏游戏文件。
- **合规与署名**：词库来源与许可在设置页「词库来源与合规」一屏可见；本表为 CC BY-NC-SA 4.0 派生作品，免费非商业工具按相同方式共享。
- **测试**：新增 `test/mc1710_glossary_probe_test.dart`（词库生效合并、只补 CFPA 缺失 key）；更新 `glossary_case_test.dart` 计数断言（164599）；全量 2478 项通过。

## v1.7.39（2026-12-08）

- **整合包一行时，删除/移除终于对得上直觉**：1.7.38 把自包含整合包折叠成一行后，点「移到回收站」实际只删掉 `<包根>/versions/<id>` 这一个版本目录，包根和另一个版本还在，列表立刻换个人顶上来——玩家会以为删了没生效。现在识别包根：删除弹窗给「只删本版本 / 删除整个整合包」二选一（包内只有一个版本时直接按整包处理），后者把包根整个移进回收站、清掉包内所有记录的设置；「移除」也按包根收拢，不再只摘一条记录。
- **失效计数改按可见实例算**：提示条原本数的是数据层记录数，一个包里坏了两条却只显示一行，于是出现「只有一行且看着正常，却说有 1 条失效」。现在按包根聚合，一个包只算一个实例，并在文案里补一句「其中 N 条在整合包内部，列表只显示代表版本」；清理弹窗也说明「实际清掉的条数会比看到的行数多」。
- **实例设置（overrides）按游戏根隔离**：键从纯 `versionId` 改成 `root|id`。以前两个整合包都带 `1.20.1-forge` 时共用同一份内存 / Java / 启动前命令，改 A 包的内存 B 包跟着变，是最难排查的一类悬浮 bug。加载旧配置时把纯 id 键自动迁到带根的键（找不到归属记录的先留着交给清理判定，不凭猜测丢设置）；读不到根的老调用点仍能读到唯一一份设置，多份时不猜、回退全局。
- **183 装前预检支持静默验证**：探针以前遇到 `/VERYSILENT` 直接跳过，等于自动更新这条最常用的安装路径完全没有保护。现在静默也跑探针，结果可写进 `/PRECHECKLOG="路径"` 指定的文件；`/PRECHECKSTRICT=1` 时失败直接中止（退出码 1），不开启则只记日志、交给 `CloseApplications=force` 兜底，避免 `/SUPPRESSMSGBOXES` 下弹错误页挂死。三种场景实测：正常 OK、残留 `.precheck` 自愈、文件被独占时 FAIL + 严格模式中止。
- **收敛 LLM 调用重复**：`engines.dart`、`openai_translate.dart`、`prompt_expander.dart`、`recipe_generator.dart` 各自拼 `/chat/completions`、写鉴权头、设超时，现在统一走 `core/chat_completion.dart` 的 `postChatCompletion` / `chatCompletionError`；顺带修掉配方生成里自己 `newHttpClient()` 却从不 `close()` 的连接泄漏。各家的 body 参数、重试、限流策略仍各自保留——那部分差异是业务需要，不是重复。
- **删死代码**：`lib/game_library_panel.dart`（444 行）与 `test/game_library_panel_test.dart`（185 行）全仓无生产引用（只有自己的测试在引），已删除，`docs/ARCHITECTURE.md` 同步更新。
- **测试**：新增 `test/pack_scope_test.dart`（5 项：根路径归一、同包收拢、包内失效只算 1 个实例、隐藏记录计数、无失效不报）、`test/chat_completion_test.dart`（6 项：URL 归一、头透传、超时、错误提取与截断）；`instance_override_cleanup_test.dart` 扩到 12 项，覆盖旧键迁移、跨根隔离、`toSettings` 按根取设置、带根脏数据清理。

## v1.7.38（2026-12-08）

- **整合包在版本管理里只占一行**：此前自包含整合包的包根按「每个内嵌版本一行」展开（`1.20.1` 原版底包 + `1.20.1-forge-47.2.0` + 若干库版本），一个包在列表里冒出三四行，玩家根本分不清点哪个才能启动。现在同包根的多个版本折叠成一条代表实例，标题取整合清单 `.mcworkshop-pack.json` 的 `name`（读不到退回文件夹名），因此列表上看到的就是整合包名而不是版本号。代表版本优先级：未隐藏 → 可启动 → 带加载器 → 模组多 → id 较新，即「有加载器就用加载器版，没有才用原版」。折叠只影响显示层，`gameLibrary` 里每条记录仍在，启动 / 删除 / 重定位照旧按各自版本走，计数也改成折叠后口径。
- **修 `GameScanEntry.title` 历史 bug**：注释承诺「`displayFolder` 非空时优先显示它」，实现却只 `return id`，自包含包的包名一直显示不出来。现在按注释行为返回，并让包名覆盖 `displayFolder` 而不是 `displayName`（`displayName` 仍是 PCL 口径的版本文件夹名）。
- **删记录时连带清 overrides**：`overrides` 按 `versionId` 存、不区分游戏根，删掉版本库记录却留着 override，同名版本（每个整合包都带 `1.20.1-forge`）下次装进来就会「继承」上一份的内存 / Java / 启动前命令——最难排查的一类悬浮 bug。新增 `versionIdInUse` / `dropOverrideIfUnused`：移除、清理失效、删到回收站三条路径都会顺带清，但**只在没有别的记录再用同一个 id 时**才清（跨根连坐保护）；有条目带自定义设置时先弹确认说明会丢什么。「清空列表」有意不清 override——那通常紧跟一次重扫，实例还在磁盘上，设置应该跟着回来。
- **清历史脏 override**：老版本删记录不清 override，配置里攒了一批对应版本早没了的条目。`pruneDanglingOverrides()` 在版本列表首次构建时清「版本库没有 + 当前游戏根下也没有 `versions/<id>/<id>.json`」的那些，写日志说明清了几条；当前游戏根不可达（U 盘没插、网络盘掉线）时整体跳过，绝不因为看不见就把整盘设置清空。
- **体检提示条加「复检」**：外接盘 / U 盘插回后不用等下次启动，点一下就重跑三态体检；按钮在体检期间自动禁用，提示文案同步显示「复检中…」。
- **gameCenter 误填探测不再漏跨盘**：旧实现先做「建议值必须同盘」的提前返回，于是「C 盘装程序、D 盘放游戏」这种最常见的误填永远得不到提示。现在先看值本身是否穿过 `.minecraft`（`D:\MC\.minecraft\saves` → 截到 `D:\MC\.minecraft`），再看值下面有没有 `.minecraft` 子目录（`D:\MC` → `D:\MC\.minecraft`）——两条都跨盘有效，且要求目标里真有 `versions` / `launcher_profiles.json`，不会把空壳目录当游戏根；安装根兜底仍限定同盘，避免把游戏数据搬到程序盘。
- **测试**：新增 `test/instance_override_cleanup_test.dart`（5 项：独占 id 才清、跨根同名保留、全删后生效、空 id、落盘重载）；`test/download_paths_test.dart` 新增 4 项跨盘误填探测。

## v1.7.37（2026-12-08）

本版一次性带上原计划的 1.7.37 + 1.7.38 两批改动（代码同批落地，无法拆分单独发）。

- **死记录体检（三态）**：版本库加载只 `add` 不问 root 是否还在，死记录会一直存续。新增 `EntryHealth` 三态判定（alive / orphan / missing，实例 json 损坏也算 orphan），批量体检放 isolate 不卡首帧。版本列表初次构建即体检：死记录整行标灰 + 尾部原因标记，顶部提示条「有 N 条记录指向的目录已不存在」+ 手动「清理」按钮——点了才删，且只删 missing。不自动删是为了外接盘/U 盘临时未插、网络盘掉线时保住 `isStar` / 显示名等手工信息。
- **死记录启动兜底 + 重定位**：点死记录不再静默警告，弹「移除 / 重新定位 / 取消」；重新定位改 root 后按新 key 迁移手工字段，不留两条。重扫合并从纯并集改为按 key 覆盖磁盘事实、保留手工字段。
- **整合包存档探测**：安装前探测 `.minecraft` 下是否已有世界 / options / servers / usercache，非空则确认框提示并给三选一（带上存档 / 跳过默认 / 装到游戏根备注）。默认「跳过」规避上级存档属于别的 MC 版本导致崩档。选「带上」则装完自动复制存档进包根，写 `savesImportedFrom` 来源标记（merge 写，重装不冲掉；来源一致则幂等跳过）。复制用流式 + 字节校验，同名文件跳过不覆盖包内预设，失败只提示不回滚安装。装完也可点「复制存档到包内」手动搬。
- **路径归一化合并**：`normalizeInstallPaths()` = 先 relocate 旧安装根再 drop 物化默认值，`main` 只调一次，旧两方法留作薄包装。
- **gameCenterDownloadDir 语义提示**：值疑似误填时设置页该行下挂黄字提示 + 「改为建议路径」/「清空跟随默认」两按钮；JSON 兼容新键 `gameRootOverride` 并双写，降级回旧版不丢设置。
- **旧空目录清理**：白名单式，只删 `<安装根>/installed` 这类「递归 0 文件且无配置引用」的空壳，写日志。
- **183 预检**：更正——183 在脚本注释里确认为 Inno MoveFile 的 `ERROR_ALREADY_EXISTS`（DLL 被占用时改名失败），非「删除被拦截」，1.7.34 已用去 `ignoreversion` + `CloseApplications=force` 缓解。装前 `PrepareToInstall` 仅检测到旧安装时对真实旧 exe/dll 做「改名→改回」探针，改不动则弹中文说明并中止，把失败挡在安装之前。
- **测试**：新增 `test/entry_health_test.dart` / `test/modpack_saves_probe_test.dart`，补充搬迁组合测试与 writePackRequirement merge 测试；`flutter analyze` 0 error，相关测试 94 通过，Inno 脚本编译通过。

## v1.7.36（2026-12-08）

- **默认目录真正跟随安装目录**：此前首次启动会把空字段物化成当时的绝对路径写盘（`materializeEmptyDownloadPaths`，为的是设置页输入框不空白），从此换安装目录就跟不上——1.7.35 只能救「旧品牌目录 → 新根」这一种。现在彻底取消物化：`resourceDownloadDir`、`modpackDownloadDir`、`modpackInstallDir`、`gameCenterDownloadDir` 四项留空即「按当前安装目录现算」，便携包换盘、换机、复制多份都不用改设置。
- **老配置能自动还原**：新增 `AppConfig.dropMaterializedDefaults()`，启动时清掉两种可确认是默认值的物化项——① 值恰好等于当前安装目录推导出的默认值；② 值是「另一个安装根 + 标准子路径」，且那个根下确实还留着本程序（`mc_localizer_flutter.exe` 或 `userdata/config.json`）。玩家手选到 `E:\my-downloads`、`F:\games\.minecraft\versions` 等路径不满足任何一条，原样保留。
- **改设置不再把默认值写死**：设置页与整合包安装卡在选择目录时用 `AppConfig.samePath()` 比对，输入框里仍是默认值就存空串；否则此前只要动一下任何设置项，`_syncFields` 就会把默认路径重新物化回配置。设置页输入框照旧显示当前生效的完整路径（`resourceDownloadRoot()` 等），不会变空白。
- **游戏中心补 `gameCenterRoot()`**：此前这一项没有 getter，只能靠物化时被填值；现在留空即回落游戏根（`gameDir` 注入，取不到用 `<安装目录>/.minecraft`）。
- **测试**：`test/download_paths_test.dart` 把「首次安装物化默认路径」组改为「留空即跟随安装目录」，新增「把已物化的默认路径还原成留空」4 项（含指向另一安装根、玩家自选不动、游戏中心等于探测游戏根），全量 2441 项通过。

## v1.7.35（2026-12-08）

- **换安装目录后，配置里的旧绝对路径自动跟上**：默认下载目录在一键安装完成时就写成了实际绝对路径（`materializeEmptyDownloadPaths` 只填空值，不校验既有值是否还属于当前安装），便携模式下更是整份沿用旧 `userdata`。于是程序装到 `D:\MCWorkshop` 后，配置里仍留着 `D:\MC 模组工坊\downloads`、`...\.minecraft\versions` 这类指向旧安装根的路径，下载与安装分散到两个目录。新增 `AppConfig.relocateLegacyRootPaths()`：启动时对 `resourceDownloadDir`、`modpackDownloadDir`、`modpackInstallDir`、`gameCenterDownloadDir`、`workshopOutputDir` 五项逐个检查，命中历史品牌根（`MC 模组工坊` / `MC 模组汉化器`，大小写不敏感、要求后面紧跟分隔符或结束）就把前缀换成当前安装根，其余子路径原样保留；改完立即 `saveConfig()`，只在 `lib/main.dart` 启动流程调用一次。
- **不误伤玩家自己的目录**：只替换「旧品牌根 + 子路径」这一种形态，选在 `E:\my-downloads` 等其它盘的自定义路径原样保留；名字只是长得像的目录（如 `D:\MC 模组工坊备份\modpacks`）不当成旧根；当前安装根本身含旧品牌名时直接跳过，避免出现 `D:\MC 模组工坊\D:\MC 模组工坊` 式自我拼接。
- **测试**：`test/download_paths_test.dart` 新增 4 项（五项搬迁并幂等、自选路径与相似名不误伤、安装根含旧品牌名时不搬、`MC 模组汉化器` 同样搬迁且空值跳过），全量 2437 项通过。

## v1.7.34（2026-12-07）

- **服务器插件汉化并入整包流水线**：此前「服务器插件」只能在独立页（导航 26）里翻，解开整合包一键汉化时完全不会碰 `plugins/`。现在 `scanModpackManuals` 会扫任意层级名为 `plugins` 的目录（含 `server/plugins/`），只认根目录带 `plugin.yml` / `bungee.yml` / `velocity-plugin.json` 的 jar，`mods/` 里的普通 Mod 不会被误当插件；插件文案与 Patchouli、任务书、光影、脚本合并进同一次后端调用，共享术语表预填和占位符校验，写回 jar 时留 `.disabled` 备份。手册进度摘要多出「插件 N 个」。
- **整合包安装改成弹窗**：游戏中心点「安装整合包」直接在当前页弹出安装窗，不再跳「资源下载 → 整合包」等那一页的搜索/热门列表加载完。汉化页「去安装」、资源下载里选中的清单型 mrpack 也走同一个窗——选包、选目录、进度、缺失清单都在窗内完成，装完照常登记进版本管理。
- **资源下载 → 整合包子页只负责下载**：删掉该页里整套独立的安装实现（安装目录、选包按钮、「同时安装可选 Mod」开关、逐文件进度卡），避免同一件事有两套代码、两种失败口径；页面说明与下载完成弹窗都改成指向弹窗。
- **启动前拦住「半套文件」**：Windows 应用日志里 12-04～12-07 共 20 次崩溃全在 `flutter_windows.dll`（`0xc0000005` / `0xc000041d`，偏移固定为 `0x3c1ca` / `0xfa13`），且每条崩溃的进程都紧贴安装器收尾的时刻启动——是覆盖安装只替换了一半文件的典型现场。新增 `lib/core/install_integrity.dart`：启动最前面检查 `data/app.so`、`data/icudtl.dat` 是否完整，并比对打包时写入的 `data/build_info.json` 版本；不一致就用系统弹框说明并退出，不再让它在窗口消息里闪退。
- **窗口位置不再接受非法值**：配置里的窗口宽高/坐标超出合理范围（写坏、多屏拔插残留）时不再传给引擎，直接回落默认居中。
- **安装器默认不勾「运行」**：避免装完立刻拉起、撞上文件刚替换的状态；想跑点桌面图标即可。
- **覆盖安装只替换真正变化的文件**：安装脚本去掉 `ignoreversion`，未变的插件 DLL 不再被强行改写。此前全量替换时，只要有一个 DLL 被扫描或残留句柄短暂打开，Inno 就报「MoveFile 失败；错误代码 183」并整体回滚，回滚又删掉刚写进去的 exe，正是「exe 与 data 不同批 → 启动闪退」的来源；现在同版本 exe/data 直接跳过，失败也不会把已有安装弄坏。同时在 `[InstallDelete]` 里清理历次中断留下的 `is-*.tmp`。已知限制：某些机器上覆盖安装仍可能被 183 挡住，此时先完全退出程序、卸载旧版再装，或直接用便携版覆盖（本机 2026-12-07 实测即属此类）。
- **覆盖安装清理旧品牌快捷方式**：`[InstallDelete]` 删除本产品历史上用过的四个入口名（桌面/开始菜单 × `MC 模组工坊` / `MC 模组汉化器`），不动用户自建快捷方式。
- **测试**：新增 `test/install_integrity_test.dart`（9 项）；`test/modpack_manuals_test.dart` 新增「插件 jar 进整包扫描 → 翻译 → 写回」；资源下载两条 UI 测试改为断言安装入口已移除。

## v1.7.33（2026-12-07）

- **版本列表不再折叠**：整合包分组标题只作归属标签，包内版本直接全部列出，不用再点两下才看到能启动的那条；单版本的包不再多套一层标题。
- **有加载器就收起原版底包**：同一个整合包里存在 Forge / NeoForge / Fabric / Quilt 等加载器版时，纯原版底包（`1.20.1`）不再占一行——点它必然缺加载器、300 个 Mod 全不生效。包里只有原版（或实例 json 损坏、判成 `unknown`）时照常显示，不静默吞条目。
- **选中项自动跟随**：如果当前选中的正是被收起的原版底包，扫描后自动切到同包的加载器版，避免出现「列表里没有高亮、启动的却是那个隐形版本」。
- **加载器识别从 5 种扩到 11 种**：Forge、NeoForge、Fabric、Quilt、OptiFine 之外，新增 **LiteLoader**（1.7.10/1.12.2 老包）、**Cleanroom**（1.12.2 的 Forge 分支）、**Legacy Fabric**、**Ornithe**、**Babric**、**Rift**。识别依据同时看版本 id、`libraries` 坐标和 `mainClass`，中文名整合包（id 里没有加载器字样）也能认出来；Forge + LiteLoader 共存时判主加载器 Forge。
- **测试**：`test/launcher_core_test.dart` 新增 8 种加载器识别用例；`test/game_scanner_test.dart` 改为「不折叠 + 屏蔽原版」口径，并新增 `preferLoaderVersions` 4 项。

## v1.7.32（2026-12-07）

这一版专门修「整合包装完打不开、还在偷偷下载、Forge 版本和清单对不上」：

- **加载器严格按整合包清单装**：CF 格式包的 `manifest.json` 声明 `forge-47.4.0`，此前只在「全新下载」分支用它；一旦目标目录里已经躺着一个上次失败留下的原版 `1.20.1`，「复用已有实例」分支就无条件判为环境就绪，清单要求的 Forge 被整个跳过。玩家的补救路径是点启动时的一键补装，而那条路取的是「该 MC 版本的最新 Forge」（这次是 47.4.28），与包内 305 个 Mod 不配套。现在复用判定要求「MC 版本 + 加载器 + 加载器版本」三者都与清单一致（`hasManifestLoader`，库坐标 `1.20.1-47.4.0` 与清单 `47.4.0` 按后缀判等）；不一致就继续按清单补装，不再复用。
- **清单要求写进包根**：安装结束把 `{mcVersion, loader, loaderVersion}` 落到 `<包根>/.mcworkshop-pack.json`；启动时一键补装加载器优先读它，按清单版本装，读不到才回落到 latest。
- **加载器装进包根**：此前一键补装固定装到全局 `.minecraft`，而自包含整合包的 `versions/libraries/assets` 都在包根，装完等于装了个用不上的版本。现在按实例真实根安装。
- **资源失败不再静默**：`installVanilla` 的资源对象下载从「单次尝试、失败只记一行日志、照样报成功」改为「失败重试一轮（并发降到 4）」，重试后仍失败超过 1%（且多于 5 个）直接判安装失败并提示换镜像；同时接上通道健康与全局限速，不再绕开 1.7.30 的熔断。
- **包根实例终于能启动**：`scanInstances` 支持 `<根>/versions/<包名>/versions/<id>` 这层下钻，实例记下真实 `root`；启动组装参数、补全缺失文件、模组目录、`game_directory` 全部改按实例根计算，不再一律指向 `.minecraft`（包根的 `libraries/assets` 在 `.minecraft` 下是 0 个，这正是装完点启动就崩的直接原因）。
- **测试**：新增 `test/manifest_strict_launcher_test.dart`（8 项：版本判等、清单就绪判定、快照往返、包根下钻）。

## v1.7.31（2026-12-07）

- **安装整合包不再整套重下原版资源**：此前安装 CF 格式整合包（只带 `manifest.json` + `overrides/`）时，复用来源只有安装根、配置里的 `.minecraft` 与游戏库三处；这三处都没有同版本实例时就走「下载原版」，1.20.1 要重下 400–600 MB 的 libraries 与 assets。现在安装前会自动寻找本机其它游戏根：
  - 从 `launcher.json` 的 `assetIndexCheckedAt` 还原历史打开过的 `.minecraft`（含 PCL 迁移来的库）；
  - 新增 `launcher/game_root_discovery.dart`，扫盘发现固定盘两层内的 `.minecraft`（要求含 `versions/`，且带 `libraries/` 或 `assets/`），结果缓存 12 小时。
  - 命中同 MC 版本痕迹时，用新增的 `findSharedVanillaRoot` 复制 `libraries/` 与 `assets/`，`installVanilla` 对已存在文件直接跳过，只需补客户端 jar 与加载器。实测本机 `E:\MC\.minecraft`（Fabric 1.20.1，483 个库 / 7878 个资源对象）可被正确识别并复用。
- **外层阶段不再假卡死**：新增 `StageAggregator`，「游戏本体 / 加载器 / 整合包文件」三个外层阶段跟随内层子阶段（版本描述、客户端、依赖库、资源索引、资源文件、下载 Mod…）取平均推进，不会出现「0% · 静止 185s」这种外层条目永远不动的误报；内层明细照旧逐条展示。
- **仅补下模式**的外层阶段改为直接完成，避免挂着 0%。
- **测试**：新增 `test/stage_aggregator_test.dart`（5 项）与 `test/game_root_discovery_test.dart`（4 项）。

## v1.7.30（2026-12-07）

- **下载卡住：从「每层等满超时」改成「批次级决策」**。此前每个文件都独立重走「镜像 → 官方 Key → CDN 原址」，通道整体不可用时 300 个 Mod 会依次把每个文件的 30 秒停滞 + 30 秒官方超时全部等完，表现为进度长时间不动。现在补下开始前先做 3 秒通道探测，整批锁定可用通道；同一条通道连续失败 3 次就整批禁用（`launcher/channel_health.dart`），后续文件直接跳过，不再白等。
- **直链解析补上「超时熔断」**：原有限流止损只覆盖 HTTP 429；现在连续 3 个 Mod 因镜像/官方超时解析失败也会提前停止，并在提示里说明「已解析部分保留，稍后重跑从断点继续」。
- **汉化产物不再被当原版重下**：新增汉化指纹——jar 内写入 `META-INF/mcworkshop-localized.json`，同时在 `userdata/localized_index.json` 记台账。下载前置校验对以下三种情况直接放行：`_zh_cn` 命名、同目录 `.disabled` 备份、已汉化台账/指纹。修复 `inPlace` 原地汉化后文件名不变、大小与 SHA1 改变，被校验判成「哈希不符」删掉重下的问题（`core/localized_marker.dart`、`core/jar_utils.dart`）。
- **校验与合并移出主线程**：大于 8 MB 的文件把整文件 SHA1/MD5 放进 `Isolate.run`，不再阻塞窗口；分片合并按「合并分片 i/n」上报进度，不再出现 100% 卡住不动。
- **小文件串行闸门**：小于 1 MB 的请求串行化到约 4 次/秒（250 ms 间隔），大文件维持并发，压住 CurseForge 按 IP 的 429。
- **进度看得见**：下载卡片行尾新增「静止 Ns」/实时速度/阶段文字；通道被判定无响应时，阶段文案直接显示「已切换：forgecdn 无响应」。
- **限流提示产品化**：Key 池耗尽时明确告知「等 1–2 分钟重跑会从断点继续；填一枚自己的 Key 可立即恢复」。
- **测试**：新增 `test/localized_marker_test.dart`（8 项）、`test/channel_health_test.dart`（5 项）；下载引擎、安装补下、整合包资源、下载卡片既有用例全部回归通过。

## v1.7.27（2026-12-06）

- **品牌更名：「MC 模组工坊」→「MC 汉化启动器」**（约 40 处 UI 文案、导出文件名、窗口标题、崩溃诊断头、皮肤服务、LAN 房间 motd 等同步更新）。
- **安装目录改用纯英文**：Inno 安装目录从 `{localappdata}\MC 模组工坊` 改为 `{localappdata}\MCWorkshop`（老用户覆盖安装沿用 Inno 注册表记录的旧目录，不受影响）；全新安装的 APPDATA 数据目录默认改为 `%APPDATA%\MCWorkshop`，历史目录（`com.example\…`、`MC 模组汉化器`、`MC 模组工坊`）继续保留探测，老用户数据零迁移。
- **安装时路径提醒**：安装向导在「选择目标位置」点下一步时，若路径含中文/空格/特殊字符弹窗提醒（可继续不强阻）；完成页追加提醒「游戏实例与整合包也请安装到纯英文路径」。
- **延续 v1.7.26 的 CF 清单裁剪修复**：重打包 CF 汉化包时剔除与 `overrides/` 内同名文件的 `files[]` 条目（DeceasedCraft_Beta 实测 317→1，第三方安装后 305 个汉化 jar 零覆盖零缺失），杜绝 PCL 等启动器按清单下载原版 Mod 覆盖汉化。
- **便携版同步更名**：`scripts/build_portable.py` 包名与包内 README 一并改为「MC汉化启动器_便携版_v1.7.27.zip」（此前脚本漏在更名范围外）。
- **测试**：新增 `test/cf_manifest_prune_test.dart`（8 项）与 `resolveDataDir` 新装默认目录/旧品牌目录兼容用例；全量 **2273 / 2273** 通过。
- **产物**：`MCWorkshop_Setup_v1.7.27.exe`（23,935,372 B，sha256 `dfbb2ee0…f3f126c`）、`MC汉化启动器_便携版_v1.7.27.zip`（35,999,578 B，sha256 `00fd3ccf…0f9a07`）。

## v1.7.26（2026-12-06）

- **修复一键汉化后的 CF 格式整合包在第三方启动器里「汉化全丢」**：CurseForge 格式的重打包产物此前把 `config` / `kubejs` / `tacz` / `customnpcs` 全摊在压缩包**根目录**，而 `manifest.json` 的 `overrides` 字段虽仍写着 `"overrides"`，包里却根本没有那个目录。
  - PrismLauncher、CF 客户端、HMCL 的 `CurseModpackProvider` 一律只从 manifest 声明的目录提取内容 —— 从这种包里**能取到 0 个文件**，装出来的实例只有清单里联网下载的原版 Mod，**6198 个汉化成果文件全部丢失**。
  - 工坊自己装反而正常：安装端为兼容早期展平包加了 `flattened` 特判。所以这个缺陷只在「把汉化包分享给朋友、用第三方启动器装」时才暴露 —— 而这正是汉化包的核心用途（`modpack_tab.dart`：「产物安装后自带汉化，可直接分享给朋友」）。
  - 规范依据：CurseForge 官方要求「manifest.json 里 `overrides` 字段声明的目录必须存在，内容放在该目录下」。官方原版 `DeceasedCraft_Beta-5.10.17.zip` 的 6447 个条目中 **6447 个都在 `overrides/` 下**，工坊产物则是 0 个。
- **改动**：`packModpack` 新增 `curseforge` 模式 —— 内容落进 `overrides/`，清单（`manifest.json` / `modlist.html`）留在包根；`mrpack` 与完整包（`zip`）行为不变。
- **真实实例验证**：DeceasedCraft_Beta 汉化工作目录重打包后 6201 个文件全部在 `overrides/` 下（修复前第三方能取到 0 个）；按第三方规则安装后 `config` 706 / `kubejs` 163 / `defaultconfigs` 28 / `customnpcs` 193 / `tacz` 4786 / `mods` 316 与源目录**完全一致**，118 个汉化 jar 全部落位。
- **补齐真实安装与启动验证**：打包 → 工坊真实安装器 `installSelfContainedModpack` 安装 → 真实启动到 DeceasedCraft 自定义主菜单（FancyMenu 渲染纹理 + KubeJS「Client resource reload complete!」），307 个 Mod 全部加载成功、无崩溃报告。
  - 判定口径修正：MC 1.20.1 离线启动时 `Sound engine started` / `Backend library:` 不进 stdout，脚本改用 FancyMenu 渲染 + KubeJS 客户端日志作主菜单就绪信号。
  - DeceasedCraft 需 **Java 17 + 至少 8GB 堆**（Java 21 + 4GB 会起 Mod 但起不到主菜单）。
- **测试**：新增 `test/modpack_overrides_conformance_test.dart`（5 项，覆盖 CF / mrpack / zip 三种模式），全量 **2264 / 2264** 通过。

## v1.7.25（2026-12-06）

- **修复「打包成整合包」漏掉整合包放在 `mods/` 下的资源包**：导出端此前只收 `.jar` 与 `.jar.disabled`，`mods/` 目录里的 `.zip` 被整体丢弃。
  - 整合包常把资源包与光影**直接放在 `mods/` 下**——DeceasedCraft 官方包 `manifest.json` 的 `files[]` 共 **317 条**，而实例 `mods/` 顶层恰好是 **317 个 jar+zip**（其中 11 个是 `.zip`）；工坊自己产出的汉化重打包产物 `DeceasedCraft_Beta-5.10.17_汉化.zip` 也原样带着这 11 个 zip。证据链闭合，说明这些 zip 是整合包的正式成员，不是垃圾文件。
  - 只收 `.jar` 会让打包产物比原实例**少 11 个文件**，接收方装出来的界面、材质、光影跟原版对不上——整合包「看着不一样」。
  - 现在 `.jar` / `.jar.disabled` / `.zip` 一并收进 `overrides/mods/`，并按实例真实落点保持子目录层级。
- **排除运行时缓存与重复备份**：`.connector/`（Sinytra Connector 的转换缓存，放的是重映射后的 srg 版 jar + `.input` 记录；`modlist.txt` 证实真正加载的是顶层原版 jar）与其它隐藏目录不进包；`mods.zip` 这类 mods 目录整包备份同样排除——它虽以 `.zip` 结尾，但属于重复内容，带进包会让体积翻倍。排除名单复用完整包导出的同一份，两处口径不再各写一套。
- 实机验证（DeceasedCraft_Beta，真实实例）：打包 → **按第三方启动器规则**（只解 `overrides/` 与 `client-overrides/`）还原 → 逐目录比对，`mods` 317 / 317、`config` 693 / 693、`kubejs` 163 / 163、`defaultconfigs` 28 / 28、`customnpcs` 193 / 193、`tacz` 4786 / 4786、`resourcepacks` 3 / 3、`shaderpacks` 2 / 2，**全部一致，无差异**；顶层 jar+zip 数与 CF manifest `files[]` 精确对齐。
- 新增 6 项回归测试（`.zip` 必须入包 / `.jar.disabled` 保留禁用态 / 跳过 `.connector` / 子目录层级 / 非内容文件不进包），全量 **2259 / 2259** 通过。

## v1.7.24（2026-12-06）

- **修复「一键汉化」重打包产物在第三方启动器里装成空实例**：重打包时把 Mod 与配置按工作目录的相对路径直接写进压缩包**根目录**（`mods/xxx.jar`），但 mrpack 规范与四方启动器只解压 `overrides/` 与 `client-overrides/`——HMCL 的 `ModrinthInstallTask` 里写死 `subDirectories = ["/client-overrides", "/overrides"]`，且 `ModrinthCompletionTask` 对 `downloads` 为空的条目直接 `continue`（汉化流水线的本地文件本来就不联网下载）。两者叠加的结果是：接收方用 HMCL / PCL / PrismLauncher 装这个包，游戏本体和加载器到位，几百个 Mod 与 config / kubejs **全部丢失**，装出来是空实例。工坊自己能装是因为解包时会把根目录文件一并收下，恰好掩盖了这个问题。现在 `kind == 'mrpack'` 的重打包按规范写入 `overrides/`；`kind == 'zip'`（完整包 / 汉化包）保持扁平根目录不变。
- **移除 `modrinth.toml`**：对照 Modrinth 官方 mrpack 规范与 HMCL、PCL、PrismLauncher、Modrinth App 四方源码，`modrinth.toml` **全部零命中**——规范只要求 `modrinth.index.json` 加可选的 `overrides/`，四方启动器也只认 `modrinth.index.json`。同名文件在 Modrinth 生态里指的是「单个 mod 项目的发布清单」（`project = "slug"` + `[metadata]` / `[version]` 段），与整合包无关，写进去只会误导。v1.7.23 更新说明里「缺它会被判定这不是有效整合包」的说法有误，一并更正。
- **规范核验结论（其余项均合规）**：`formatVersion`（number 1）、`game`、`versionId`、`name`、`summary`、`dependencies` 的 loader 键名（`forge` / `neoforge` / `fabric-loader` / `quilt-loader`，与 HMCL 解析表逐项对齐）、ZIP 的 UTF-8 文件名标志位（bit 11 已置，中文 mod 名不乱码）、`.mrpack` 扩展名，全部通过。`files` 数组为空是刻意为之：本工具导出的是「全量自带」整合包，Mod 全部随 `overrides/mods` 携带，接收方无需联网。
- 新增 `test/mrpack_spec_conformance_test.dart` 5 项规范回归（mrpack 文件落在 overrides/ / 索引 dependencies 必带 minecraft / 产物不含 modrinth.toml / zip 形态保持扁平 / 工坊自身能装回）。

## v1.7.23（2026-12-06）

- **修复「打包成整合包」漏带整合包数据（标准 mrpack）**：导出只写 `overrides/mods` 与 `overrides/config`，而实例里的 `kubejs`（KubeJS 脚本，整合包玩法逻辑的核心载体）、`defaultconfigs`（Forge 默认配置，mod 首次启动据此生成 config）、`customnpcs`、`tacz`、`data`、`patchouli_books`、`schematics`、`fancymenu_data` 全部没进包——接收方装完游戏能进，整合包自己的玩法却全没了；`defaultconfigs` 缺失还会直接改变 mod 行为。
  - 根因是**同一份清单两端不对齐**：安装端 `_slimPackBytes` 的展平包白名单早就认了 `kubejs` / `defaultconfigs` / `customnpcs` / `tacz`，导出端却产不出来。
  - 现在新增 `kInstancePackAutoDirs` 清单，调用方按 `resourceDirForPacking` 的真实落点解析后传入，导出端自动携带，不做勾选项——这些属于「包能不能用」，不该由用户勾选决定。
- **整包改成流式写入**：标准包此前用 `ZipEncoder().encode(archive)` 一次性编码进内存，几百 MB 的整合包内存峰值会顶到三倍以上，低配机器直接 OOM。改用 `ZipFileEncoder` 流式写入，sha1 改为分块计算。
- **打包进度按真实文件数统计**：此前每算一个目录只加 1，配置多的整合包会长期停在「正在打包 Mod」不动；现在按目录内实际文件数统计。
- 实机验证（DeceasedCraft_Beta，306 Mod）：产物由 **1013 个文件 / 515.9 MB** 增至 **6186 个文件 / 607.5 MB**，`kubejs` / `defaultconfigs` / `customnpcs` / `tacz` / `data` / `fancymenu_data` 全部带上；导出后用工坊安装端装回，`kubejs/server_scripts/story.js` 与 `defaultconfigs/forge.toml` 均正确落地。
- 新增 5 项回归测试（附加目录入包 / 不存在目录忽略 / 自动清单口径 / 进度总数），全量 **2248 / 2248** 通过。
- ⚠️ v1.7.24 更正：本版曾写入 `modrinth.toml`，该文件不属于 mrpack 规范，四方启动器源码均不读取，已在 v1.7.24 移除。

## v1.7.22（2026-12-06）

- **修复汉化整合包安装后无法启动（Forge 安装器签名被自己打坏）**：1.7.19 为防止 Mojang mappings 断流，给 Forge installer 的 `install_profile.json` 追加了 `--skipIfExists`，并把 jar 重新压缩写回。但 Forge installer 是**签名 jar**（`META-INF/FORGE.SF` + `FORGE.RSA`）——改写任何条目后签名校验失败，JVM 直接拒绝执行，只在控制台打印一句无信息的 `A problem installing was detected, install cannot continue`。现场用原始 installer 在同一目录一次安装成功，打过补丁的同一个 jar 必失败，证实补丁才是根因。现在不再重写 installer：mappings 仍按 sha1 预置到 installer 自己要求的仓库路径（断流防护保留），但 jar 一个字节都不动。
- **自动清理旧版打坏的 installer 缓存**：1.7.19 打过补丁的 jar 会留在 `launcher_cache/`，下载器没有 hash 校验会直接复用，导致升级后照样失败。新增 `installerJarWasPatched()`：读 `install_profile.json`，发现 `--skipIfExists` 就删除缓存强制重下。现场两个中文路径缓存都已核对并替换。
- **兼容「展平」的 CurseForge 整合包**：一键汉化解包时把 `overrides/` 提升到根（正确），但重打包产物把 316 个 Mod 与 config/kubejs 直接放在 zip 顶层，`manifest.json` 仍声明 `overrides: "overrides"`。安装器严格按前缀匹配，一个文件都取不到——装出来的实例只有从 CF 重新下载的原版 Mod，没有任何汉化配置。现在 `_slimPackBytes` 与 CF 安装都支持展平包：包内没有 `overrides/` 前缀条目时，把顶层 `mods/`、`config/`、`kubejs/` 等当作 overrides 落盘，并跳过 `manifest.json` 等根级清单；标准包行为不变。
- 新增 4 项回归测试（签名 jar 检测 3 项、展平包安装 1 项），全量 **2243 / 2243** 通过。

## v1.7.21（2026-12-05）

- **加入前先验房主端口，不再让人进列表点一个连不上的条目**：`_joinGame()` 原先探测到房主游戏端口不通时只写一行警告就照常启动，用户进多人列表看到「MC模组工坊 · 房主世界」，点进去一直转圈。现在改为确认框：说明连不上的三种常见原因（房主没在游戏里「对局域网开放」、房主的端口与房间码里的不一致、双方虚拟网络还没连通），默认「等房主开放」不启动；保留「仍然加入」出口——房主刚点完开放后服务端有几秒空窗，硬拦会让这种用户反复撞墙。选择继续时在联机页留一条黄色提示。
- **联机启动失败原因回流到联机页**：加入世界在「联机」子页点、游戏在「启动」子页起，两个子页互不可见，此前失败只写进启动页的运行日志，用户停在联机页只会觉得「点了没反应」。新增 `LanSessionNotice`（只保留一条最新消息的全局通知器），覆盖三种情况：没有可启动实例、启动抛异常、启动后崩溃（带崩溃分析 headline）。联机页顶部红条展示，可关闭，下次点「加入房主世界」时自动清空。
- **联机中心查询超时 5 秒 → 1.5 秒**：房主重复建房后 hostname 里仍是上一次的联机中心端口，房客连过去必然超时，5 秒的默认超时会让联机页干等才打出红字。虚拟网络内 TCP 握手是几十毫秒级（实测 P2P 直连 78 ms），失败后本来就有房间码端口兜底，早失败早回退。连带把「中心发现失败」的重试总耗时从 25 秒压到 7.5 秒。
- **升级后遗留的旧联机核心会被自动清掉**：`_rpcPortal` 只在进程内有效，升级 / 崩溃重启后新工坊看不到旧 core，但旧进程仍占着 RPC `127.0.0.1:15888`。此时新起的 core 因端口冲突立刻退出，而启动等待逻辑连到旧 core 误判「启动成功」—— 界面显示新房间，hostname 和网络却是旧的（实测 hostname 端口 50587 无人监听、真实联机中心在 57664），房客拿新码也进不来。现在启动前用 `Get-CimInstance Win32_Process` 按命令行里的 `--rpc-portal` 定点定位遗留 core 并按 PID 杀掉，绝不按镜像名杀（避免误杀用户自己装的 EasyTier）；清理结果在联机页写一条日志。
- **遗留 core 再优化：进页面就查、只杀工坊自己的、杀完等端口真释放**：原来只有点「创建房间 / 加入房间」才在 `start()` 里清理，用户一进联机页看到的还是上次遗留的假房间状态。现在 `initState` 就只读探测 RPC 端口，命中则在联机页顶部红条提示「检测到上次遗留的联机进程（PID x），新建房间会假启动」并给「清理」按钮——不自动提权弹窗，把决定权留给用户。另外 EasyTier 默认 RPC 端口恰好也是 15888，只按端口认进程会误杀用户自己开的 EasyTier；现在还要求命令行带工坊特征（`scaffolding-mc-` / `mc-workshop` / `MCWorkshop` 运行目录）。`taskkill` 返回后轮询确认进程真的消失（最多 2 秒），避免紧接着启动新 core 又撞上旧端口、被误判成「启动成功」；失败时给出可手动执行的 `taskkill /F /T /PID x`。
- **多人列表被 Mod 接管时直接给直连入口**：26.3 原版能看到 LAN 世界，带 FancyMenu 的整合包看不到——工坊的伪造广播到了，但 FancyMenu 接管了 `JoinMultiplayerScreen` 和服务器列表渲染。现在只读检测实例的 `config/fancymenu/customizablemenus.txt` 是否接管多人界面（不改整合包任何文件），命中则在联机页提示「列表看不到时用直连地址」；房间建立后常驻显示「直连地址：10.126.126.x:端口」和「复制直连地址」按钮，用户可以粘到游戏里「直接连接」，完全绕过 LAN 列表这一层。
- 新增 19 项测试（遗留 core 4+9 项、直连提示 6 项），全量 **2239 / 2239** 通过。

## v1.7.20（2026-12-05）

- **修复重复建房后房客永远进不来（房主明明「已创建房间」，谁连都超时）**：`EasyTierController.start()` 只凭 `_rpcPortal != null` 判断「core 已经在跑就复用」，完全不看这次的组网参数有没有变。而房间码每次建房都会重新随机 networkName / networkSecret，联机中心端口也是系统随机分配、再拼进 hostname。于是第二次建房时：界面和房间码是新的，EasyTier 进程还挂在**上一次**的网络名和 hostname 上 —— 房客拿新码入的是另一张虚拟网络（EasyTier 按 networkName + secret 划分网络），`easytier-cli peer` 里永远只有房主自己和一个公共中转；即使能看见，按 hostname 解析出的联机中心端口也已随旧 server 关闭。现在启动前算一份组网配置指纹（网络名、密钥、hostname、RPC 端口、节点列表、中继参数、广播中继开关），一致才复用，不一致先 `stop()` 掉旧 core 再按新配置启动；拿不到指纹的老进程一律按「不一致」处理，宁可重启一次也不赌它挂在对的网络上。
- **指纹刻意不含游戏端口**：房主每次「对局域网开放」的端口都不同，这是常态而非配置变更。若把 `gamePort` 纳入比对，房子每次开店都会重启 core，房客集体被踢下线；端口变化只更新联机中心里的 `gamePort`，让房客按新端口连接即可。Mod 清单指纹同理不参与比对。
- **重复建房不再泄漏联机中心端口**：`_createRoom` 原先直接 `_server = ScaffoldingServer(...)` 覆盖字段，上一轮的 `ServerSocket` 没人 `close` —— 端口一直占着，且旧 socket 仍按旧端口响应，写进 hostname 的端口号与新 server 随机到的端口对不上。现在建房前先 `await _server?.stop()`。
- 新增 15 项回归测试：指纹对网络名/密钥/hostname/RPC/节点/中继/广播开关敏感，对游戏端口与 Mod 指纹不敏感；复用判定覆盖「在跑且一致 / 在跑但不一致 / 没在跑 / 老进程无指纹」四种组合。
- 全量 **2213 / 2213** 项测试通过。

## v1.7.19（2026-12-05）

- **修复整合包装进自定义实例目录后启动即崩**（`java.lang.module.ResolutionException`）：Forge 版本描述里的 `-DignoreList=...,${version_name}.jar` 本意是忽略客户端 jar，但 `${version_name}` 展开的是**启动版本 id**。整合包被装进 `versions/<包名>/` 后，磁盘上真实的客户端 jar 仍叫 `1.20.1.jar`，展开结果却是 `<包名>.jar` —— 两者对不上，原版 jar 没被忽略，作为自动模块 `_1._20._1` 进入模块路径，与 Forge 的 `minecraft` 模块抢同一个包（`net.minecraft.util.profiling.jfr.event` 等），启动直接失败。现在启动参数流水线最后一步按 `resolveJarId` 找到磁盘上真实的客户端 jar，把真名补进 ignoreList；判定只依赖实际文件，与实例目录叫什么名字无关，PCL 完整懒人包、Modrinth `.mrpack`、CurseForge 包都走同一条路径。
- **老版 BootstrapLauncher 的 ignoreList 不再误伤无关库**：0.1.17 之前的 BSL 用**子串**匹配 classpath 全路径，`asm`、`forge-`、`client-extra` 这类短 token 会连带命中路径里恰好含该子串的库（例如游戏目录叫 `D:\asm`），整批库被忽略后表现为 `NoClassDefFoundError`。现在按 BSL 版本分代：0.1.17+ 只补真实 jar 名；更早的版本把每个模糊 token 展开成真正命中的具体文件绝对路径，主 jar 始终保留，只忽略实际存在的文件。判定加了 `mainClass == BootstrapLauncher` 的门，不影响原版与 Fabric 实例。
- 两个分支都有端到端回归：临时目录名带 `asm`，验证「真正命中的库保留、仅路径同名的 `food-1.0.jar` 不被误伤、裸 token 全部消失」，以及新版 BSL 只追加一条真实 jar 名。
- **修复装整合包报「安装 Forge 需要 Java，请先在设置里选择」**：安装链路只读 `store.javaPath`（用户手动指定值），为空就直接抛错；而启动链路本来就会按版本自己探测本机运行时。两者不对称，用户看到的就是「同一个包 PCL 能启动、工坊连装都装不上」。现在 `installForgeLike` 在下载 installer **之前**先用 `resolveInstallerJava` 解析：显式路径存在则直接用；否则按 `recommendedJavaMajor(mcVersion)` 探测本机（`1.20.1` → 17、`1.16.5` → 8、`1.20.5+` → 21），精确匹配优先，没有精确版本时新版本允许用更高的 JDK 并取最小者，老版本没有 Java 8 则退而取最小大版本；只有「本机 JDK 比需求更老」才判定失败，报错里带出需要的版本与本机已有版本。检查被提到下载前，避免下完 20 MB 安装器才报错、屏幕上显示成「安装包 100% → 失败」的误导。汉化页补下阶段的同一处前置判断也改用这套解析，不再因为「没手动选过 Java」把补下卡死。
- **修复 Forge installer 在合并映射时崩溃（`ArrayIndexOutOfBoundsException: Index 3 out of bounds for length 2`）**：installertools 的 `DownloadMojmaps` 是整条安装链里唯一既不做长度校验、也不重试的下载 —— 直接 `Files.copy(url.openStream(), output, REPLACE_EXISTING)` 落盘，连接被中途切断时只留下半截文件（实测 8,001,795 字节只写到 4,079,036），随后 `MERGE_MAPPING` 解析到不完整的行就抛数组越界，与 Java、与整合包本身都无关。国内网络下这个 8 MB 的 client mappings 极易断。现在装 Forge 前先按版本清单里的 sha1 自己把 mappings 下稳（镜像优先 + 尺寸/哈希校验 + 重试，实测 18 秒），落到位后再给 `DOWNLOAD_MOJMAPS` 这个 processor 追加官方支持的 `--skipIfExists`（`DownloadMojmaps` 见到输出文件存在即返回），installer 不会再下第二次；预处理失败时不打补丁，退回原行为。补丁写入 jar 用临时文件 + 原子替换，二次调用幂等。
- 全量 **2198 / 2198** 项测试通过。

## v1.7.18（2026-12-05）

- **新增微软正版登录**：账号页改为「离线 / 正版」两种身份。登录全程在微软页面完成，启动器不接触密码；授权后依次换 XBL → XSTS → Minecraft Services → profile，拿到官方 uuid、accessToken 与 xuid。凭据存 Windows 系统凭据库，token 提前 5 分钟自动续期，密码从不落盘。
- **两条认证通道，按识别码自动选择**：未填识别码时使用**内置的微软公共应用**，走旧版 Live Connect 授权码流程——浏览器登录后会跳到一个空白页，把地址栏整段粘回启动器即可，**开箱可用、零配置**；填入自己注册的 Azure 应用 ID 时改走**设备码流程**（`microsoft.com/link` 输 9 位短码），体验更顺。后者更合规，但新应用需向 Mojang 备案，否则 `login_with_xbox` 会返回 `403 Invalid app registration`。
- **登录界面收敛成一个按钮**：正版页不再并排摆「ID / 密码」输入框，主操作只有「使用微软账号登录」，点后在浏览器输验证码。微软对个人账号**不开放**「账号 + 密码」式授权（ROPC），第三方程序代收密码既被禁止也不安全，HMCL、PCL、Prism 同样是浏览器授权；界面里直接写明这一点，避免被误当成登录表单。
- **启动器识别码可选、可覆盖**：优先级为「用户自填 > 构建期 `--dart-define=MSA_CLIENT_ID` > 内置微软公共应用」，填一次持久化到 `launcher.json`，重启仍在。未填时界面只显示「内置（微软公共应用）」；点「修改」才展开配置卡，并说明它是启动器在微软的登记号，与账号、密码、邮箱以及商店里的游戏编号无关。
- **换识别码的凭据提示**：refresh_token 与 client_id 绑定，换 ID 后旧凭据续不出来。现在会话里记录签发它的 client ID，续期前就能识别并直接提示「请重新登录」，不再等微软回含糊的 `invalid_grant`。
- **外置登录（Yggdrasil）整条下线**：移除外置账号实现、认证源预设与相关启动分支；旧 `launcher.json` 中的 `accountType: yggdrasil` 读入后自动降级为离线，不会把失效的第三方 token 带进启动参数。正版登录成为唯一的在线身份。
- **修复 LAN 联机未真正降级的偏差**：`joinViaLan` 下沉为启动设置的显式字段，`lanMode` 统一按「joinAddress 非空 / LAN 发现 / profileKey 关闭」判定，agent 注入只可能出现在「离线 + 非联机」组合；`user_type` 改为三态（正版 `msa` / 离线注入 `mojang` / 离线不注入 `legacy`），避免正版账号被写成 `mojang` 导致登录失败；`--xuid` 正版用 XSTS 下发的真实值。
- **修复安装整合包时重复下载原版资源**：一键汉化会先把整合包声明的 Minecraft 版本与加载器补下到「整合包安装目录」，但安装时只在版本管理的 `.minecraft` 和游戏库里找同版本实例，安装目录自己不在搜索源内 —— 于是刚下好的游戏本体被判定「本地没有」，整套原版资源（约 600MB / 3600 个文件）再下一遍。现在安装根也纳入搜索源；同时新增「同 MC 版本、加载器小版本不同」的复用：libraries 与 assets 和加载器无关，直接本地复制，`installVanilla` 见到已存在的库与资源会跳过，只补装加载器。资源中心页的安装入口同步修正。
- **整合包安装卡片支持拖入**：把 `.mrpack` / 整合包 `.zip` 直接拖到卡片任意位置即可，拖拽时整卡描边高亮并提示「松手即选中此整合包」；与「选择整合包文件…」同口径只做选中，仍可在确认框核对目标目录，误拖可一键清除。
- **账号入口仍在「设置 → 账号」**：主界面布局不做改动，登录、切换身份与退出都在设置页账号分区完成，避免同一份身份状态在顶栏和设置页各存一份。
- **正版账号可直接换肤、切换披风**：账号页「已登录」下方新增「皮肤与披风」入口。面板从 Mojang 拉取当前皮肤与拥有的披风，支持「从本地皮肤库上传」（复用离线那套库与预览）、「选择 PNG 文件」、「恢复默认皮肤」、「把官方皮肤披风存回本地皮肤库」（存进去后离线账号也能用同一套外观）。上传走 `POST /minecraft/profile/skins` 的 multipart（2026-10 起 JSON 形式会被防火墙 403，必须传文件字节），披风走 `PUT /minecraft/profile/capes/active` 切换已拥有的官方披风。界面里写明披风不能自制上传，避免空找入口。
- **正版账号皮肤披风正常显示**：正版路径不注入任何 authlib agent、不走离线皮肤通道，客户端按官方 uuid 向 Mojang 会话服务取 textures，单人、局域网（含房主为离线号）、正版服务器都可见。
- 修复 `authlib_asset_test` 缺 Flutter binding 导致内置 jar 读取失败后**静默降级联网**、网络不畅时 90 秒超时的问题（加 binding 后纯离线、秒级完成）。
- **修复「包内已有 Mod 却被判定缺失、继续重复下载」**：Mod 判定原先只认 `<工作目录>/mods`，而且未解包时直接跳过检查，于是三处同时踩坑：① 选完包还没解压就整屏报「缺失 N 个 Mod」；② zip 内带顶层文件夹（`<包名>/mods`）或 `.minecraft/mods` 的包，解包后一个都认不出；③ CurseForge 清单只有 projectID / fileID，从不做本地比对，包内自带的 Mod 全被当成缺失重下。现在未解包也会读 zip 中央目录判断包内自带；解包后按实际结构探测 mods 目录（`mods`、`.minecraft/mods`、`<包名>/mods`、`<包名>/.minecraft/mods`）；CurseForge 用导出包自带的 `modlist.html` 把 fileID 对回项目名，并读 jar 内 `fabric.mod.json` / `mods.toml` 的 modId 兜底（国内整合包常把 jar 改成中文名，文件名认不出但 modId 认得）。补下目标路径同步改为实际 mods 目录，不会再往 `<工作目录>/mods` 多写一份副本 —— 同一 Mod 存在两个版本会直接崩游戏。
- **JPMS 模块冲突的诊断改准了**：此前只要命中 `ResolutionException` 就让人去 `mods` 里找内嵌 `net/minecraft` 类的 jar，但最常见的 `Module _1_20_1 and minecraft export package ...` 是**两份客户端 jar 重复**，mods 里一个都翻不到。现在先解析报错里的两个模块名与被争抢的包（兼容 `Modules A and B export package P to module X` 与 `Module A contains package P, module B exports package` 两种写法），分成三类处置：① 版本 jar（自动模块名 `_1_20_1`）+ 另一份 `minecraft` → 两份客户端重复；② 除版本 jar 外有 jar 自称 `minecraft` → 冒名或把游戏类打进 jar；③ 两个第三方模块互撞 → 重复的库或 Forge 实例混进 Fabric 组件（如 `jankson`）。扫描顺序也换了：**优先读本次启动实际使用的 `-p`**，直接列出模块路径上提供 Minecraft 包的 jar（`classpath` 里的 jar 属于 unnamed module，不参与解析，因此不算）；取不到启动参数（如导入的旧日志）才回退扫版本目录、`libraries/net/minecraft` 与 mods，并标注 `versions` / `libraries` / `mods` 来源。顺带一个反推：本次启动若没有 `-p`（走 classpath），JPMS 冲突不可能来自这次启动，面板会直接点出「这份日志大概率是别的实例或之前导入的」。
- 全量 **2167 / 2167** 项测试通过。

## v1.7.17（2026-12-05）

- **新增外置登录（Yggdrasil）**：账号页可在「离线」与「外置登录」之间切换，内置 LittleSkin / OakSkin 预设，也支持自定义认证源。登录走标准 Yggdrasil 协议（authenticate / refresh / validate / signout），token 存系统凭据库、**密码不落盘**；启动前自动校验并在过期后续期，避免放置十几天后一启动就失败。
- **启动参数按账号类型分流**：外置登录时注入 authlib-injector 指向第三方认证源、使用认证源下发的 uuid 与 token、`userType=mojang`；联机到原版 LAN 世界时自动降级为离线身份（LAN 世界不认第三方认证源）并给出提示。离线账号行为完全不变。
- **多开会话沿用外置身份**：此前多开不传皮肤参数，外置账号多开会退回离线 uuid、变成另一个玩家；现在多开会话同样注入认证源。
- 修复外置认证源返回 UTF-8 但未声明 charset 时中文错误提示乱码（统一按 bodyBytes 解码）。
- 全量 **2084 / 2084** 项测试通过。

- **启动自动检查更新 + 弹窗提示**：软件启动 3 秒后后台拉取 version.json（复用刚修好的多源回退），发现新版弹窗显示版本号与更新说明，提供「立即更新 / 打开下载页 / 不再提醒此版本 / 稍后」四个动作。「立即更新」复用现有 AutoUpdater 走下载 → 校验官方 SHA256 → 静默安装，弹窗内显示进度。网络失败静默跳过（只记运行日志，不弹窗打扰）；首次启动引导未关时不叠弹窗。设置页「检查更新」标题行加「启动自动检查」开关（默认开），支持关闭；「不再提醒此版本」记录版本号，出新版本后自动恢复提示。新增 14 项测试（判定逻辑、配置持久化、弹窗交互）。全量 **2069 / 2069** 项测试通过。

## v1.7.16（2026-12-05）

- **修复「检查升级」永远失败（高危）**：`checkForUpdateWithFallback` 的 `fetch` 注入签名写成位置参数 `Function(String, Duration)`，而默认的 `fetchVersionJson` 是命名参数 `{Duration timeout}`；以默认路径调用时 Dart 按错误签名传参，必抛 `NoSuchMethodError: Closure call with mismatched arguments`，于是主源和所有备源全部报「不可用」，用户永远收不到更新提示。现在签名统一为命名参数，并补一条**不注入 fetch、走默认实现**的回归测试（本地 HttpServer 验证），避免测试再次因注入而绕过真实路径。
- **多开会话可关闭**：日志页「多开会话」控制条里每个会话原来只有一个 15px 红色小图标，既看不出是关闭也难点击；改成带文字的「关闭」按钮并加未保存进度提示。同时修复「点了关闭却关不掉」：`stop()` 在进程尚未创建（准备资源 / `Process.start` 期间）时直接返回、把停止请求吞掉，会话卡在列表里关不掉，甚至随后又把游戏启动起来；现在停止请求会排队，`launch()` 在启动进程前和拿到进程后都会检查，准备阶段点关闭不再启动游戏，`Process.start` 竞态下刚起来的进程也会立刻终止。新增 2 项回归测试。
- **内置词库扩充**：以随软件分发的 CFPA 标准词库（99,664 条）为参照，从用户词库（116,270 条）中筛出 CFPA 未收录、**且在 CFPA 英文原文里作为独立单词出现 ≥3 次**（确认为跨模组通用词，而非某模组专有造词）的 374 条通用词条，内置进基础词库。筛除 CFPA 已收录键、模组专有造词/音译名（Aptrgangr、Atum 等）和脱离语境会误导的译名（Modern→现代建筑、Frozen→冰冻人 等）。内置词库由 752 条增至 1,126 条，基础+CFPA 合并去重数由 100,036 增至 100,410。用户词库优先级更高，用户若另有译名会自动覆盖，不影响既有翻译。
- 全量 **2055 / 2055** 项测试通过。

## v1.7.15（2026-12-05）

联机稳定性与全面安全复查。1.7.14 打包后积累的 6 个提交（`5e063c6`、`2417581`、`9349a89`、`551d6d9`、`704cecc`、`c81fbb6`）一并发布：

- **联机**：教程补充「两端游戏昵称必须不同，否则报『此名称已被占用』」并澄清联机本身需要联网；修复联机页标题栏成员数漏用 `roomMembers` 过滤（把本机与公共中继算成成员）；`roomMembers` / `resolveJoinAddress` / `mp_cli` 的地址兜底统一剥离 `/24`，避免漏判自身或拼出无法连接的地址。
- **高危（两个）**：退出应用不再残留提权 EasyTier core——原来关掉应用后 core 仍占着 RPC 端口与虚拟网卡，下次建房会连到上一个房间的僵尸网络；停止 core 改为按启动返回的真实 PID 定点杀，原来 `taskkill /IM easytier-core.exe` 会误杀机器上所有 EasyTier 实例，失败时状态也会回滚。
- **下载与补全**：全新安装时依赖库/资源对象的 SHA1 真正传给下载校验（原来元数据里有却没校验，镜像返回坏文件会被当成成功）；补全清单与启动计划的 features 口径统一，消除「体检说缺、补全不补」的死循环。
- **数据安全**：恢复版本 json 备份时兑现「先备份当前内容」承诺并支持失败回滚（原来直接覆盖、原内容找不回）；所有从 version.json 派生的路径（库路径 / jar id / 资源索引 / 继承版本 id）都过路径穿越守卫；离线用户名校验下沉到存储层，配置导入绕过输入框也能清洗。
- **其他**：完整包排除规则在所有层级生效（`versions/<id>/logs`、`screenshots/2026` 等嵌套目录不再漏进包）；`retryOne` 找不到文件不再静默重下第一个；恢复备份同秒撞名加序号；修正 15 处 UI 文案与实际行为不符。
- 「已存在损坏文件按存在 / 尺寸相等跳过、不增强内容校验」按用户 12-05 的决策保留（补全弹窗已加边界说明）。
- 全量 **2050 / 2050** 项测试通过。

## v1.7.14（2026-12-04）

修复联机页「空房间也误显示成员已进房间」。`easytier-cli peer` 的列表里必带一行本机（`cost=Local`、延迟 0ms）和至少一行公共服务器（`PublicServer_*`），旧逻辑用 `_peers.isEmpty` 判断有没有好友加入，把这两类节点也算成成员，刚建好房就提示"成员已进房间"。开启联机中心后本机 hostname 变成 `scaffolding-mc-server-{端口}`（不再是机器名），因此成员识别改为 **cost=Local + 本机虚拟 IP 双重判据**排除自身、并排除公共节点，只有真正的好友加入才显示"成员已进房间"。

- 这两处修复（`5a8176b`、`514dee0`）提交时间晚于 1.7.13 打包，1.7.13 安装包不含，故单独发 1.7.14。
- 新增回归测试覆盖「本机顶着 scaffolding 前缀、cost 非 local 时按 IP 排除自身」「selfIp 带 /24 后缀」等场景。
- 全量 **2040 / 2040** 项测试通过。

## v1.7.13（2026-12-04）

联机「能看到房间、点「加入房主世界」却只弹「还没发现房主节点」进不去」的核心 bug 修复：

- **根因：EasyTier 节点名参数用错**：`buildEasyTierLaunchCommand` 用 `-m` 传节点名，但 EasyTier 2.6.4 的 `-m` 是 `--instance-name`（同一机器上区分多个 VPN 实例的标识），**不会**写进 peer 的 hostname；真正设置节点主机名的是 `--hostname`。房主建房时传给 core 的 `scaffolding-mc-server-{端口}` 因此被当成实例名丢掉，peer 列表里房主的 hostname 显示为机器名（实测 `XCQ`），房客按 `scaffolding-mc-server-` 前缀找联机中心永远找不到，于是反复提示「还没发现房主节点」、无法进入房主世界。实测证据：`easytier-cli peer` 里房主 hostname 是机器名而非 `scaffolding-mc-server-50071`。
- 改为 `--hostname` 并补一条回归测试（断言命令含 `--hostname` 且不含 `-m` / `--instance-name`）；此前测试只检查命令里「包含 hostname 值」，没校验参数名，bug 一路漏过。
- 全量 **2035 / 2035** 项测试通过。

## v1.7.12（2026-12-04）

修复未装 Npcap 的用户机器联机启动崩溃。EasyTier core 2.6.4 的 PE 导入表实际依赖 `Packet.dll`，进程一启动就要加载；此前被误判为「EasyTier 只用纯 Rust pnet_packet、不加载 Npcap」而从组件包删除，导致只有开发机这种装了 Npcap（System32 有 packet.dll 兜底）的环境能跑，普通用户机器启动 core 直接弹「由于找不到 packet.dll，无法继续执行代码」，联机完全不可用。现在 `Packet.dll`（官方 zip 原版，SHA256 c7c03a87…eacac）随安装包与便携版分发并纳入哈希校验，无需用户另装任何驱动；同时补两条回归测试守住文件清单归类与随包组件完整性。全量 2034 项测试通过。

## v1.7.11（2026-12-04）

联机「能看到 LAN 房间、点进去却连不上房主」的修复：

- **EasyTier 虚拟 IP 的 CIDR 后缀被当成连接目标（根因）**：easytier-cli 2.6.4 的 `ipv4` / `ipv4_addr` 输出形如 `10.126.126.2/24` 带掩码，代码原样拼进 `host:port` 得到 `10.126.126.2/24:25565`。解析时它成了非法 host，TCP 代理与联机中心都连不上房主——表现正是多人列表能看到房间（LAN 广播照常发），点进去却一直连不上。现在在 node / peer 解析源头统一剥掉掩码，只保留裸 IP；`parseHostPort` 另加一层兜底，覆盖手工输入与旧缓存地址。实测连接目标已恢复为 `10.126.126.2:25565`。
- **联机测试工具补齐**：工坊侧新增统一的 `mp` 命令（check / peers / lan / join / host / stop），改走 ASCII 运行目录以适配 1.7.10 的组件迁移；陶瓦侧新增独立 harness（status / windows / launch / capture / log / lan / check）。修正两处导致误判的问题：DHCP 分 IP 晚于 RPC 就绪约 10 秒，现在轮询等 IP 再上报；peer 列表里 `cost=Local` 的自身节点不再计入远端数。

全量 **2032 / 2032** 项测试通过（原 2028 + 新增 4 条 CIDR 回归）。

## v1.7.10（2026-12-04）

联机「显示已连接、实际没通」的三处根因修复：

- **中文安装路径下联机拿不到虚拟 IP（根因修复）**：EasyTier core 需要提权创建 Wintun 虚拟网卡，而装在含中文的路径下（如 `D:\MC 模组工坊\`）时，提权启动的 core 会在 1–5 秒内无声退出、连日志都不写，界面上表现为「房间进行中」但永远拿不到 IP。对照实验确认崩溃点在虚拟网卡创建而非 core 本身（加 `--no-tun` 可稳定存活）。现在数据目录含非 ASCII 字符时，EasyTier 组件改到 `%LOCALAPPDATA%\MCWorkshop` 运行（不可用时回退 `%ProgramData%\MCWorkshop`），旧位置已下好的组件自动迁移，不用重下；安装路径本身是 ASCII 则完全不动。实测同一台机器改路径后稳定拿到 `10.126.126.1/24`。
- **启动不再假装成功**：以前拉起 core 只看 `Start-Process` 是否创建成功，core 随后崩掉界面会一直停在「获取中…」，15 秒后才给一句含糊的「可能被杀软拦住」。现在启动后主动轮询 core 的 RPC 端口（最多 15 秒），连不上就立刻结束进程并把 core 日志尾部作为原因抛出，能直接看到是网卡、杀软还是端口问题。
- **退出房间真的退出**：core 是提权进程，普通权限的 `taskkill` 会被「拒绝访问」挡回来，结果界面显示已退出、core 还占着 11010 端口在后台跑，下次建房要么端口冲突、要么两个实例互相打架。现在停止组网同样走提权 `taskkill` 并等待进程真正退出。
- 全量 **2028 / 2028** 测试通过。

## v1.7.9（2026-12-04）

整合包汉化稳定性与「失败不白费」：

- **重打包改真流式压缩**：旧实现把每个文件读进内存再一次性生成 zip，一个 780 MB 解包 / 1.2 GB 产物的包峰值要吃 2.4 GB 以上内存，内存紧张时进程被系统杀掉、或界面几分钟不重绘被判定「未响应」。现在用流式编码器边读边压边写，峰值内存不再随包体增长。
- **写入原子化**：先写 `<包名>.part`，成功后再改名；改名被资源管理器 / 杀软占用时退化为流式复制；失败即删临时文件，不留半截大包，也不破坏上一次的成品。输出路径正好在待打包目录内时会跳过自身，不会把自己打进去。
- **「仅补下」改真增量**：旧逻辑走常规分支，第一步就把工作目录整个删掉重新解包，等于把上一轮下好的几百个 Mod 全删了重下，与按钮语义正好相反。现在补下会复用已解包目录，只下缺失文件；完整一键汉化仍清空重解包，避免旧译文混进新包。
- **新增「补充为完整包」**：按清单补齐 Minecraft / 加载器与缺失 Mod 后，另存为「原名_完整包.zip」，可直接导入启动器、无需再联网下载。补完会自动出现「继续汉化」，接着翻译不用重下。
- **失败自动留存，成功只留汉化包**：汉化或重打包失败时，先把已补齐的工作目录存成完整包，下次把它拖进整合包框当输入即可跳过重下；汉化成功后自动清掉这份留存，只留汉化包。用户主动取消不打包，主动生成的完整包也不会被清掉。
- **连续失败不再误删用户产物**：留存判定改为按默认输出路径而不是当前指针，第二次失败不会覆盖并标掉你手动生成的「_完整包.zip」。
- **打包前磁盘空间预检**：按工作目录体积估算所需空间（源体积 + 10% + 64 MB 余量），不足时直接提示「约需 X、仅剩 Y」并停止，不再压到一半才抛原始文件系统异常。探测不到剩余空间时放行，不因查不到而锁死功能。
- **新增「清理解包缓存」**：`modpack_work/` 下每个包会留一份完整解包目录，长期使用能累积几十 GB。现在会统计并列出可清理目录，确认后删除；当前正在用的包自动跳过。
- **压缩阶段不再假装能取消**：重打包没有取消点，进入压缩后按钮位置直接显示「压缩中，无法中断」，避免点了没反应误以为卡死。
- 全量 **2015 / 2015** 测试通过。

## v1.7.8（2026-12-04）

联机可用性与启动稳定性：

- **一键联机使用流程**：联机页新增可折叠的「使用流程」卡，房主 / 房客各三步，把最容易被卡住的游戏内动作（「对局域网开放」拿端口、房客在多人列表刷新世界）写成了具体指令；首次进入默认展开，看过一次自动收起，之后随时可手动展开。房间建好后卡片还会按角色和进度给一句「下一步该做什么」，不用回头翻流程。
- **Java 目录不可写不再卡死启动**：部分 Windows 环境里 `%APPDATA%\...\java` 会被安全软件的「文件/文件夹保护」或残留 ACL 拦下，创建时抛 `PathAccessException (errno = 5)`，用户只看到一句「启动失败」。现在下载 Java 前先真写一个探针文件确认可写，数据目录不行就自动依次回退到程序目录 / 本机应用数据目录 / 临时目录，并把实际位置记进 `java_root.txt` 供下次探测复用；全部不可写时给出可照做的提示（加白名单 / 手动指定已有 Java），不再甩裸异常。
- **联机「进不去」根因修复**：房客点「加入房主世界」时，如果还没发现房主节点（刚进房间 10 秒内很常见），旧逻辑会退回用**本机**虚拟 IP 拼地址 —— 等于连自己的机器，必然连不上，而且界面上没有任何报错。现在房客只连联机中心或房主节点，拿不到就明确提示「再等 10 秒」；房主仍连本机。
- **房主端口自动识别**：原版「对局域网开放」的端口每次都随机（常见 5xxxx），房主手抄进联机页很容易抄错，抄错的表现就是房客在多人列表点进去「连接失败」。现在房主侧每 5 秒嗅一次本机 LAN 广播，把 MC 的真实端口同步给联机中心；房客优先按联机中心上报的端口连接，房间码里的旧值只作兜底。
- **连接失败能看到原因**：房客点进 LAN 世界后，工坊代理连不上房主时会把真实 socket 错误写进运行日志（「连不上房主 10.x.x.x:51234（Connection refused）：房主可能还没对局域网开放，或端口与联机页填的不一致」），不再只留 MC 那句没头没尾的「连接失败」；同时给上游连接加了 5 秒超时，房主 IP 不可达时不会一直挂在「正在连接」。
- **联机失败不再哑巴**：easytier-core 是提权独立进程，崩溃信息原本完全丢失，界面只会永远停在「获取中…」。现在 core 写文件日志，连续 15 秒无应答就把日志尾部当原因提示；点「加入房主世界」前先 TCP 探测房主端口，不通时直接说明是「没开局域网」还是「虚拟网络没通」；广播中继实际依赖 WinDivert 抓包（不是 Npcap 的 `Packet.dll`），组件包为降低杀软误判已不带该驱动，缺它时禁开并说明（默认的伪造广播已覆盖跨机发现）。
- **进联机页先自检组件**：点「联机」的那一刻就检查 EasyTier 组件是否齐备，缺失直接弹安装引导，写清用途、体积（约 34 MB）和是否需要联网，给出「立即安装 / 稍后」两个选择；安装进度显示在页面内，装完即可建房。选「稍后」不会丢入口——页面顶部提示条上有「安装」按钮，直接点建房 / 加入时也仍会自动安装，不会因为跳过引导就卡住。
- **不再随包分发高危内核驱动**：联机组件去掉了 `WinDivert64.sys` 与 `Packet.dll`。`WinDivert64.sys` 是内核级流量拦截驱动，只服务 `fake_tcp` / 系统代理模式，本软件走 `port-forward`，用不上，而它几乎在所有杀软的「风险工具」名单里；`Packet.dll`（Npcap）只服务可选的「UDP 广播中继」，默认的伪造 LAN 广播路径不需要它，缺文件时该开关会直接禁开并说明，不会让 core 起不来。升级时还会主动删掉旧版本残留的这两个文件（覆盖安装不会自动清理）。只保留 `easytier-core.exe`、`easytier-cli.exe` 与 TUN 所需的 `wintun.dll`。
- **首次运行说明**：安装包内附《首次运行说明.txt》，写明 SmartScreen「更多信息 → 仍要运行」、杀软加白、便携版解除锁定与 SHA256 核对四件事；门面站下载区同步给出同样指引。
- 全量 **1979 / 1979** 测试通过。

## v1.7.7（2026-12-03）

整合包目录对齐 PCL：

- **安装位置改为 `.minecraft/versions`**：整合包与原版版本共用 PCL 式单一游戏根，不再单独设 `installed` 层；整合包**下载目录仍保留**在 `<安装目录>/modpacks`，玩家可单独指定盘符（它是资源缓存，不是游戏数据）。
- **升级自动迁移**：`<安装目录>/installed` 与 `.minecraft/installed` 里的整包按同卷 rename 并进 `.minecraft/versions`，包根结构不动、同名跳过不覆盖；配置里恰好等于旧默认值的路径同步改写，玩家自定义路径一律不动。新迁移标记 `legacyInstalledToVersionsMerged` 保证 1.7.6 已跑过上一代迁移的用户也能再搬一次。
- **扫描器补上内嵌包根识别**：共用一个 `.minecraft` 后，整合包包根落在 `versions/<包名>/` 且内部还有一层 `versions`，命中游戏根即停止下钻的扫描器会漏掉它们；现在补扫这一层并用内嵌版本 json 区分包根与普通版本目录，避免整合包在版本管理里「消失」。
- **崩溃诊断修复**：`loader_bootstrap` 不再把启动器自打印的 `BootstrapLauncher` 主类回显误报为「加载器引导失败」；新增 JPMS 模块冲突规则（优先于前置缺失），点击「定位可疑 Mod」会扫描 jar 内嵌 `net/minecraft` 类并列出具体文件。
- **建房失败修复**：EasyTier 节点健康探测的 `timeout` 参数定义成命名参数、调用处却按位置参数传，函数类型推断退化让静态检查漏过，运行时抛 `NoSuchMethodError` 导致创建房间失败。现统一为位置参数并加显式类型标注防止复发。
- **整合包一键汉化下载优化**：依赖安装不再预置「原版 / 加载器」这类没人上报的僵尸阶段（原来会永远停在 0%，一旦失败还会被一并标红，看起来像「4 个阶段全失败」），只登记真实会上报的「版本清单」，进度条不再一次刷出一排；逐文件卡片默认折叠成一行汇总。
- **CurseForge 多 Key 池（自动轮换）**：设置页现在支持填多枚 Key（每行一枚，或逗号 / 分号分隔），一枚撞 429 就立刻换下一枚继续解析，不再守着同一枚等冷却——CF 的限流是**按 Key 计**的，同一个 Key 在冷却窗口内重试多少次都一样。401/403 判定失效的 Key 整场弃用；整池都限流才提前止损并提示稍后重跑。官方请求之间加了 250ms 最小间隔，减少突发限流。
- **镜像限流先自愈**：公益镜像按 IP 限流时先等一秒重试镜像，而不是立刻转官方 API 烧 Key 额度——一批几百个文件时这一条省下的配额相当可观。
- **失败原因可见**：补下失败的 Mod 现在带上具体原因（HTTP 403 / 校验不符 / 超时 / 限流），SnackBar 只列名称、完整原因在资源卡的失败清单里，用户能判断该重试还是手动下。
- **元数据双源兜底**：版本清单与客户端文件在镜像站整站不可达时自动回退 Mojang 原址，库文件同样保留原址兜底，不再因为单一镜像挂掉就整包安装失败。
- 全量 **1955 / 1955** 测试通过。

## v1.7.6（2026-12-03）

启动器功能补齐：

- **Mod 更新反查兜底**：身份表（`mods_name.json`）没锁定项目身份的 Mod，现在会读 jar 内元数据（`fabric.mod.json` / `mods.toml` / `mcmod.info`）拿 modId，反查 Modrinth 项目后再检查更新；单批次最多反查 30 个，避免大型整合包一次点检查就打几百次请求。仍保留汉化保护——汉化 Mod 一律跳过更新，提示重新汉化。
- **自定义版本导入**：版本管理栏新增「导入」按钮，本地已有的 jar + json 可直接变成可启动版本，不必重新下载。json 决定版本 id（可改名，改名时同步改写 json 的 id 与自指 jar 字段），同名版本默认拒绝覆盖，源文件不动。
- **版本级隔离口径修复**：存档页 / Mod 体检页取用的隔离档改为走单版本覆盖值，用户在游戏中心给某个版本单独设隔离后，这两个页面不再按全局档算到另一个目录。
- 全量 **1915 / 1915** 测试通过。

## v1.7.5（2026-12-03）

联机稳定性升级：

- **EasyTier 多节点池 + 健康探测**：公共节点从 3 个扩到 4 个，新增社区备用域名 `public.easytier.top`。组网前按当前网络实测节点可达性并排序（可达优先、延迟升序，故障节点降权到末尾但不删除——TCP 不通不代表 UDP 不通，误删节点会让联机直接失败）。房主自建中继端点强制留在首位、跳过探测；探测结果带 5 分钟成功 / 30 秒失败 TTL 缓存，不会拖慢重复建房。
- **联机地址方案四模式切换**：联机页新增「自动 / ET 映射 / 内置代理 / 仅 LAN」选择并持久化。`自动` 逐级兜底：真实 LAN 广播 → EasyTier 运行时 `port-forward` 映射 → 工坊内置 TCP 代理；`ET 映射` 为陶瓦同款方案（本机监听端口转发到房主虚拟 IP），添加失败自动回退内置代理；`内置代理` 只用工坊自己的转发；`仅 LAN` 不伪造广播，适合同机 / 同网段。四模式均不影响 quickPlay 直连的失败结论，仍走 LAN 发现让用户点多人列表加入。
- **映射规则清理**：EasyTier 端口映射按需建立，真实广播可达、仅 LAN 模式、启动被拒绝、游戏退出等路径都会主动移除，避免 core 里残留无用规则；按钮在异步映射期间加锁，防止连点添加多条规则。
- 实测 EasyTier 2.6.4 CLI 的 `port-forward add/remove` 参数与全局 `-p/-o` 组合匹配；全量 **1900 / 1900** 测试通过。

## v1.7.4（2026-12-03）

跨启动器联机与默认主题：

- **跨启动器 LAN 联机**：一键联机改为 LAN 发现模式，可与陶瓦（Terracotta）等启动器的 26.x 原版世界互通。反编译 MC 26.3 证实 quickPlay 直连会构造 `ServerData.Type.OTHER`、离线账号必被断开，故改为启动到主菜单、由用户在多人列表点 LAN 世界加入。联机时自动关闭离线皮肤注入——authlib-injector 塞的 1 字节假签名会被原版 LAN 服务端用 RSA 公钥验签拒绝，联机页常驻提示「本次使用默认皮肤」。
- **房客端 LAN 广播代理**：MC 用 LAN 广播包的 UDP 源 IP 当服务器地址，而 EasyTier 默认不转发组播。新增本机 LAN 广播代理，把房主世界「搬」到房客本机（代理端口转发到房主虚拟 IP），多人列表即可看到并联机；启动前探测到真实广播则自动跳过伪造，避免重复条目。
- **EasyTier 广播中继开关**：联机页新增可选开关，对应 core 的 `--enable-udp-broadcast-relay`（需管理员权限，默认关闭），建房/加房前设置生效。
- **MC 26.x 启动修复**：补齐版本 json 的 `${path}` 变量，修好 log4j 配置路径；单人启动不再生成孤儿 `--quickPlayPath` 参数。
- **新装默认主题**：默认外观由草绿 + 原色改为冷灰底色 + 强调蓝，老用户已有配色不受影响。

版本管理改用 PCL 的实例边界，整合包内多个版本不再显示成同名重复条目。

- **实例边界对齐 PCL**：`versions/<id>` 一个目录就是一个实例，自包含整合包根（`installed/<包名>`）里的原版底包和加载器版各占一行，标题取各自的文件夹名。v1.7.3 用包名统一顶标题，一个包带两个 versions 子目录时（如 `26.1.1` + `fabric-loader-0.20.1-26.1.1`）就会显示成两行「同名同模组」，看起来像重复安装。
- **包名降为副标签**：列表在版本名旁边标出所属整合包，说明这几行来自同一份包；工作台游戏库的副标题也优先显示包名。两个包都含 `1.20.1` 时靠它区分归属，而不是把标题改得互不相同。
- **包根模组数按磁盘结构统计**：mods 放在 `versions/<id>/mods` 的整合包（版本独立铺法，如「沉浸战斗」）改为读版本目录，不再显示 0 个；mods 在包根的仍按共享统计，同一包内各版本数字相同属于真实共享。
- **解包临时目录不再进版本管理**：`modpack_work` 是安装中间态，扫进来的条目会和正式安装的同名包重复、且随时变成死链，启动时自动清理。

启动器侧的稳定性与易用性补齐：

- **启动器标识写真实版本**：版本 json 的 `launcher_name` / `launcher_version` 与 `-Dminecraft.launcher.*` 原来写死 `1.0.0`，游戏内 F3 与崩溃报告里的客户端版本一直是错的；现改为「MC模组工坊 + 当前版本」。联机指纹分享文本也带上启动器名与版本，好友能直接看出你用的哪个客户端。
- **崩溃分析纳入 JVM 崩溃现场**：原生崩溃（访问冲突、显卡驱动、OpenGL）时 `latest.log` 是断的，真正的出错位置只在 `hs_err_pid*.log` 与 `crash-reports` 里。现在启动器会在崩溃后自动收集这两份证据交给分析器，并新增「显卡驱动崩溃」识别规则（`Problematic frame` 指向 nvoglv/atio6axx/ig*icd 等），不再一律落到「未匹配到已知特征」。
- **自动回收过期 natives**：多开时每个会话会生成一份 `natives_<会话>`，此前从不清理，跑几次就堆几十 MB 副本；现在启动前回收 3 天内未改动过的目录，正在运行的会话不受影响。
- **复制版本**：版本管理右键新增「复制这个版本」，整目录复制模组、存档与配置，并重写版本 json 的 id 与 jar 文件名，复制出来的实例可直接启动。natives、日志、崩溃报告不复制。
- **内存按模组数推荐**：设置页最大内存下方给出「按 N 个模组推荐 X MB」，一键套用。原版 2GB 起，按模组数分档并对齐 512MB，已知物理内存时自动留出 30% 余量。
- **联机模组清单比对**：除指纹外可复制整份模组清单发给好友，粘贴后直接列出「你多出 / 对方多出」的具体文件，不用再逐个对。指纹改为只按模组文件名计算——本工具的汉化只改 jar 内部文本、不改文件名，所以**汉化版与未汉化的同一套模组会正确判为一致**。
- **游戏目录体检**：版本栏「整理磁盘」统计 versions / libraries / assets / 模组 / 下载缓存的占用，并列出可安全清理的过期 natives、历史日志归档与旧崩溃报告（保留最新一份），存档与模组永不纳入清理。

## v1.7.3（2026-12-03）

版本隔离对齐 PCL、游戏根统一到 `.minecraft`，并带完整的老目录自动迁移。

- **版本隔离改回 PCL 口径**：只看版本是否「可装 Mod / 非正式版」，默认档等同 PCL 的「仅可安装 Mod 的版本」，不再用「目录里已有 mods」猜——此前新装的 Forge/Fabric 版本不隔离、mods 全下到 `.minecraft/mods`，看起来就是隔离失效。自包含整合包的包根（`installed/<包名>`）仍不隔离，等价 PCL 的「版本独立」。
- **游戏根统一**：安装目录自带 `.minecraft`，原版装到 `.minecraft/versions`，整合包装到 `.minecraft/installed`，安装目录下不再直接用 `versions`。
- **升级自动迁移旧目录**：启动时把 `<安装目录>\versions` 并入 `.minecraft\versions`、把 `<安装目录>\installed` 并入 `.minecraft\installed`（旧整合包整包搬，包根里的 versions / mods 结构不动，自包含包照常启动）。只做同卷 rename（瞬时、不复制），目标已有同名条目时跳过、绝不覆盖，失败保留原文件并记日志；搬空后删掉空壳。两处各用独立迁移标记，上一版只搬过 `versions` 的用户这次仍会补搬整合包。
- **搬完立刻回到版本管理**：整合包换位置后旧条目失效，迁移时一并清掉并按新路径重新登记，升级后打开版本管理不会出现「装过的整合包不见了」。
- **原有游戏目录不丢**：老配置里的游戏目录（例如 PCL 的实例目录）在切根前先把版本收进「版本管理」，左侧列表不再凭空少一批；迁移后立即按新根重新登记，首页也不会短暂空列表。
- **实例名改按 PCL 口径**：主标题取版本文件夹名（PCL 的 `McInstance.Name` 就是 `versions\<文件夹名>`），加载器与 MC 版本降为标签。此前用「加载器 + 版本」拼名字，同一套 Forge 1.20.1 装两份（复制实例、不同整合包）会显示成完全一样的两行；自包含整合包也补上包名，不再和原版同名版本撞车。老配置里的旧格式名字在下次扫描时自动换掉。
- **隔离口径同步到各页**：存档页按实例实际游戏目录（隔离版本的存档在 `versions/<id>/saves`）、Mod 体检按同一隔离档位解析 mods 目录，不再出现「启动页说隔离、存档页还在旧根」。

## v1.7.2（2026-12-02）

联机互通与游戏实例打包，把「一键联机」从工坊私有码扩展到通用生态。

- **U/ 通用房间码，双向互通陶瓦 / HMCL / PCL CE**：开房同时生成 `ET1.` 工坊码与 `U/` 通用码（Scaffolding 规范，base34 校验位），同一 EasyTier 网络双码指向；加入框同时接受两种码。内置薄协议层实现通用联机中心的 5 个协议（ping / protocols / server_port / player_ping / player_profiles_list），加入 U/ 码后自动发现联机中心、查询游戏端口并维持心跳，可与其他启动器的大厅互见。
- **共享中继节点**：联机面板可开启中继并配置监听端口与公网映射端点，贡献中继节点给虚拟局域网；面板显示联机中心端口、通用协议与成员状态。
- **游戏实例打包成整合包（两种形态）**：版本管理右键新增「打包成整合包」，按实例真实落点（版本隔离 / 共享）解析 Mod、配置、资源包、光影、存档。① **标准包**：导出标准 mrpack（`modrinth.index.json` 写真实 MC 与加载器版本 + `overrides/` + 私有指纹清单），本工具 / HMCL / PCL CE / Modrinth App 均可直接安装；② **完整包**：流式打包 `assets` / `libraries` / `versions` / `mods` 与可选存档，解压即玩，自动排除日志、崩溃报告、截图、账号与用户缓存等隐私文件，并附解压说明。标准包可选包含项，存档默认不带并提示隐私。
- **修复 EasyTier 提权启动崩溃**：`Start-Process` 参数改为数组语法，修正 `--network-name` 被 PowerShell 当位置参数导致 EasyTier 启动失败、房间创建崩溃的问题；真机创建房间实测通过。
- **测试能力**：新增实例打包 13 项单测（真实版本依赖、隔离落点、完整包排除规则、含存档），全量 **1795 / 1795** 测试通过。

## v1.7.1（2026-12-02）

整合包补下与 mod 下载的稳定性升级，重点解决 CurseForge 公益镜像没同步新 Mod 导致的下载失败。

- **CF 直链公益镜像 + 公开 Key 回退**：CurseForge 直链解析改为 MCIM 公益镜像优先；镜像 404 / 没同步到新文件时，自动用内置社区公开 Key 回退官方 `api.curseforge.com`，**零配置**即可拿到下载地址，无需用户申请 Key。用户自己的 Key 始终优先（设置页输入框 / `CURSEFORGE_API_KEY` 环境变量）。终焉决斗包实测 244 个 Mod 解析失败数 **1 → 0**。
- **失败清单直出可点链接**：直链解析最终失败时，警告与失败清单里直接给出 CurseForge 文件页链接（含 slug 与 fileId），一键打开手动补下载，不再只留编号让人自己搜。
- **设置页 CF Key 锁定式管理**：仿系统提示词做锁定 + 编辑/确认/重置默认三按钮，默认展示内置公开 Key 且锁定，草稿与已保存值隔离；并把这一块移出翻译后端折叠区、独立成区，任何翻译后端下都能找到。
- **开始栏 Mod 中心接入回退**：「资源下载 → Mod 中心」的搜索与版本列表此前写死走 MCIM 镜像、不带 Key，镜像没同步的新 Mod 直接搜不到；现镜像无数据时带 Key 回退官方 API，文件下载地址为空时用统一解析兜底。
- **自动更新接入统一下载引擎**：更新器从单源下载改用 `NetFile`，吃停滞检测 + 低速自动切源 + 断点续传；外层多地址轮换与 SHA256 校验保持不变，进度只取下载阶段避免跳 100%。同时清掉全项目零调用、且要求用户申请 Key 的旧 CF 搜索死代码。
- **测试能力（harness 0.4.2）**：加入 `ui tour` 页签导航冒烟与 `probe install` 安装补下探针，CF 回退与失败链接纳入结构化结果。全量 **1759 / 1759** 测试通过。

## v1.7.0（2026-12-02）

一键联机上线，并把联机所需组件全部内置，安装后即可离线完成首次组网。

- **一键联机（虚拟局域网）**：基于开源 EasyTier 2.6.4，房主在游戏里「对局域网开放」填端口生成 `ET1.` 房间码，好友粘贴房间码即可进入同一虚拟局域网并加入世界；无需公网 IP、无需自建服务器。面板提供创建/加入房间、复制房间码、虚拟 IP、成员列表、直连/中继与延迟丢包显示、一键进游戏。
- **Mod 一致性提醒**：房间码携带当前 Mod / 游戏版本指纹（前 12 位 SHA256），好友加入时不一致只提醒不阻断，避免配置差异导致进不去世界。
- **组件全内置**：`easytier-core.exe`、`easytier-cli.exe`、`WinDivert64.sys`、`wintun.dll`、`Packet.dll` 放在安装包与便携版的 `easytier/2.6.4/`，首次联机直接从内置目录安装到用户数据目录，不再联网下载；`manifest.json` 逐个校验 SHA256，清单不符拒绝运行。保留联网下载兜底，开发调试或未找到内置组件时仍可补下。
- **权限与边界**：虚拟网卡需管理员权限，首次建/加房会弹 UAC（PowerShell `Start-Process -Verb RunAs`）；房主必须在线，人数受 MC 局域网世界上限约束，双方 Mod 包需一致。公共节点 `public.easytier.cn` 不可用时可填自选节点。
- **发布形态**：安装包与便携版均附带内置组件（安装包体积相应增加约 15 MB），不同版本组件目录并存保留；`scripts/build_portable.py` 同步复制组件并更新便携版说明。
- 全量 **1743 / 1743** 测试通过（含新增内置组件安装与哈希校验用例），静态分析无 error。

## v1.6.11（2026-12-02）

整合包下载与安装的稳定性升级，把一键汉化链路的补齐同步到直接安装链路。

- **低速自动切源**：下载引擎此前只防「完全不发数据」（30 秒响应体停滞切源），服务器每秒滴 1 字节的慢速源不会触发。现新增 `SpeedGuard`：文件大于 1MB、宽限期 10 秒后平均速度低于 20KB/s 即判定该源过慢并自动切换下一镜像；用户开启全局限速时自动禁用，暂停等待时间不计入，避免误判。单线程与分块下载两条路径都覆盖。
- **CurseForge 直链缓存共用**：删除安装侧独立的解析实现，汉化与安装统一走 `resolveCfModLink()` + 共用 `dataDir/cf_link_cache.json`。同一 `(projectID,fileID)` 只查一次 API，重复汉化/安装不再逐个查询；只缓存成功项，失败仍会重试。
- **按 PCL 语义处理可选 Mod**：CF 清单 `required:false` 与 mrpack `client=optional` 默认不下载，改为明确的可选清单交用户勾选（游戏中心安装页与资源获取页都加了开关），不再无条件全下或只提示「手动添加」。
- **失败显式清单**：一键汉化的解析/下载失败改为记录具体 Mod（`CF #pid/fid`）而不是静默计数，资源卡红框列出并提供重跑入口；安装侧失败清单 label 也从 `mod-pid-fid` 改为可读的 `CurseForge #pid/fid`。CF 安装文件下载同时登记到统一「下载管理」会话。
- **仅补下 → 继续安装**：`installSelfContainedModpack` 新增 `fetchOnly` 模式，先只下载 Mod/overrides 到目标目录、跳过游戏环境准备与版本校验；中间态写到 `dataDir/modpack_fetch_pending.json`，重启应用仍可「继续安装」。重跑时 NetFile 的哈希/大小校验会跳过已完成文件，不必从头下载 600MB。一键汉化侧同样支持「仅补下 → 继续汉化」复用工作目录。
- 全量 **1725 / 1725** 测试通过，新增 `net_engine_slow_test.dart`、`cf_link_cache_test.dart`、`install_fetch_only_test.dart`。

## v1.6.10（2026-12-01）

皮肤生成器与启动器的稳定性修复，全部经真实场景复现后定位根因。

- **修复披风进游戏不显示**：`paintCape()` 曾把 outside / inside 面注释与绘制写反，徽记画到了 inside（贴身面），别人从背后看到的 outside 只有纯底色，看起来像「没披风」。现按权威 UV 布局把徽记 / 描边改画在 outside（x=1..10），14 张内置披风全部重绘；内置技能 v9.1 补上 UV 硬规范与自检，防止再画反。
- **修复内置披风 9 张发灰**：配方里色键写成简写 `acc` / `acc2`，解析不到回退成中性灰。全量修正 45 处为 `accent` / `accent2`，披风恢复各自主题色；新增配方色键回归测试。
- **内置披风补齐重绘**：渲染脚本此前只读 `builtin_recipes.json`，漏掉 `demo_recipes.json` 里 5 张披风；现两份配方一起渲染，14 张全部覆盖。
- **皮肤管理页披风标识**：带披风的皮肤卡片左上角显示金色「🪄 披风」徽章，内置库按 `cape` 字段、本地库按 `capeFileName` 判断，悬停有说明。
- **CSL 披风同步健壮性**：用户名同时写小写 + 原大小写（CSL 按小写查 `{USERNAME}`），向上两级查找版本隔离下的配置，loadlist / loadList 字段缺失自动补；旧库同 SHA 去重时会补挂 / 刷新披风文件。
- **修复整合包安装失败**：Forge installer 真正报错是缺 `launcher_profiles.json`（"you need to run the launcher first"），旧代码只截日志前 8 行把 Host 诊断头当成原因。现运行 installer 前幂等补最小 profile，完整日志落盘，错误提示倒序提取真实原因 + 6 类可操作建议。
- **修复下载卡 1B/s**：下载器超时只覆盖连接 + 响应头，body 流挂起时永远等待不切源。现给 4 处响应流加 30 秒停滞超时（按事件间隔计时），卡死源自动失败并切换下一镜像。
- **披风进游戏仍不显示的两处渲染层拦截**：① Minecraft 1.20.5+ 的皮肤部件开关 `options.txt modelPart_cape:false` 时，CSL 加载了贴图但第三人称完全不渲染——带披风启动前自动设为 true；② 沉浸战斗等整合包的 Epic Fight 开启 `enable_cosmetics` 时，其 `PatchedCapeLayer` 会整层跳过原版 `CapeLayer`，CSL 下发的披风被吞掉——带披风启动前自动关闭该开关。两处都幂等写入、首次改动留 `.mcworkshop.capebak`。
- **披风辨识度**：5 张素披风补金色徽记，徽记从 5 行放大到 7 行；皮肤卡片加「🪄 披风」标识。
- **Epic Fight 配置兼容**：自动关闭开关时向上查两级（版本隔离时配置可能在整合包根目录），正则匹配 `enable_cosmetics = true` / `=true` 并跳过注释行、保留换行风格。
- 全量 **1712 / 1712** 测试通过，静态分析 0 error。

## v1.6.9（2026-12-01）

内置皮肤从 58 张扩到 **114 张**（56 张原创 + 58 张历史）；科幻科技 34 张、骑士战士 30 张、日常休闲与探险户外各 25 张。

- **42 张原创皮肤由内置皮肤生成器制作**：调色板 + 零件配方经 UV 逐像素绘制，覆盖七种纹样（格纹 / 棋盘 / 横竖条 / 波点 / 鳞甲 / 下摆）与眉、嘴型、腮红、鼻影、伤疤、胡须等面部细节，并配头发、帽子、眼镜等配件；classic 53 张、slim 47 张。
- **9 张骑士主题另带披风**：导入皮肤库时披风一并落盘，启用后随 Yggdrasil 下发。
- **皮肤生成技能升 v8**：按社区高分皮肤规则重写——轮廓优先（头发包头顶/后脑/两侧）、头/身/四肢/靴四阶明度、领口腰带袖口靴筒接缝填实、8×8 脸按行分工。修复了「部位底色只认 head.base」的绘制 bug：此前 body/arms/legs 的 base 字段完全失效，角色一律画成肤色底，看起来像只穿背心；现在衣服色正确生效。纹样回归点缀定位，默认关闭，只有用户点名花纹才叠。
- 配方保存在 `tools/builtin_recipes.json`，可用 `tools/render_builtin_recipes.dart` 按同一套生成器重绘。
- 新皮肤为本项目原创，降低原先外部抓取皮肤的授权不确定性；来源与边界见 `assets/builtin_skins/SOURCE.md`。
- **v9 标准再添 14 张**：科幻/魔幻 8 款（星舰指挥官 / 霓虹浪人 / 火星拓荒者 / 量子守卫 / 森语游侠 / 霜月法师 / 焰心龙骑 / 星辉祭司，5 款另带披风）、奥特曼 4 款（迪迦 / 赛罗 / 泰罗 / 初代）、真实模型按 v9 提示词生成 2 款（冰霜女骑士 / 赛博机械师）。披风共 14 张。
- **皮肤生成技能升 v9**：把 v8 的四条铁律翻译成模型可照做的三张清单——调色板蓝图（10–14 个角色色键，字段引用色名）、八项接缝清单（至少填六项）、输出前七项自检；脸部接线明确 jaw=肤色暗阶 / brow=发色 / mouth=深色。点名超人或四款奥特曼走本地 canonical 配方，带额外风格的输入仍交给模型。实测默认模型（DeepSeek-V4.1-Flash）能按清单输出合格配方。
- 奥特曼四款为粉丝向示例，角色版权归圆谷制作，清单 credit 已标注；公开商业分发前请自行确认授权。

## v1.6.8（2026-12-01）

「检查更新」从「只提示」改为**真正自动更新**。

- **发现新版自动下载并安装**：点一次检查更新，若远端版本更高，软件自动下载安装包、用官方 SHA256 校验完整性，然后启动静默安装（`/VERYSILENT /NORESTART /CLOSEAPPLICATIONS`，可能弹出系统授权）。界面实时显示下载进度与当前阶段。
- **安装包直链主备双源**：`version.json` 新增 `directUrl` / `directUrlFallback`。主源走国内可达的镜像，失败自动回退 GitHub 官方直链；实测官方直链 16MB 在本机 180 秒超时，镜像下载成功且 SHA256 与官方包完全一致。
- **校验不通过不安装**：哈希不符立即删除已下载文件并提示重新获取；官方未提供哈希时不阻断安装，仅提示谨慎。
- **修复检查更新一直转圈**：内置更新地址原本是 `raw.githubusercontent.com`，国内直连实测 25 秒超时。现改走镜像，并新增 jsdelivr 与官方 raw 两级备用，任一可用即返回；主源返回「已是最新」时不再多试。
- **发布脚本同步升级**：`setup_update_repo.py` 从 `docs/version.template.json` 读取更新说明与两个直链，发新版不再需要手改脚本。
- 工程治理：新增自动更新执行器测试 7 条与多源检查测试 12 条，全量 **1677 / 1677** 通过。

## v1.6.7（2026-12-01）

新增「更多整合包」发现入口，皮肤生成表达力大改，并补上意见反馈。

- **整合包「更多」入口**：下载中心资源分类栏新增「更多」按钮，打开独立页面。页面默认不抓取，点分类（全部 / Modrinth / CurseForge / MC 百科 / 网盘）后才按需抓取，每页 20 条，支持刷新与翻页。四路数据源互相隔离，单源失败不影响其它源。
- **网盘链接走 B 站公开接口**：从 up 主视频与专栏简介里提取夸克 / 百度 / 阿里 / 123 / 天翼 / 迅雷 / 微云 / 蓝奏 / 小木等白名单网盘链接，自动把提取码从 URL 尾部拆到说明里。知乎、贴吧因 403 与安全验证不可用，未接入。
- **皮肤生成 v7**：配方新增眉毛、嘴（5 种嘴型）、腮红、鼻影、伤疤、胡须与七种纹样（横条 / 竖条 / 格纹 / 斜格 / 波点 / 鳞甲 / 下摆），全部默认关闭以保证旧配方像素零变化。
- **调色板放开自定义色名**：此前只认固定 9 个色名键，模型自起的 `hair` / `steel` / `leather` 会被静默丢弃导致配色塌成灰色；现允许自定义键（`#RRGGBB` 格式、上限 24 个）。
- **修复两处渲染问题**：外层头发刘海会吃掉内层眉毛那一行，改为 1 行；菱形纹样在 2px 尺度退化成十字，改为上下错位鳞甲。
- **弱模型适配**：新增精简版配方提示词，检测到小模型自动切换，降低 JSON 截断与字段幻觉概率。
- **意见反馈**：设置页关于区新增「意见反馈 QQ：1329915479」，数字可选中复制。
- **内置技能 v6 → v7**：方法论由 6 板块扩到 7 板块，新增「面部与纹样」，并在「生成自检」补露脸角色与同色系角色的核对项。
- 工程治理：新增皮肤表达力测试 16 条、爬虫测试 21 条、弹窗 UI 测试，全量 **1658 / 1658** 通过，`flutter analyze` 零 issue。

## v1.6.6（2026-11-30）

修复 AI 生成皮肤时**披风不生效**的问题：

- **按描述兜底启用披风**：此前 `cape` 是配方 JSON 的最后一个字段，模型经常漏写、写成 `false` 或在 `max_tokens` 处被截断，而代码 100% 信任模型的 `cape.enabled`——扩写里明明写了 crimson cape，游戏里却没有披风。现在新增 `ensureCapeFromDescription()`：描述出现 `cape/cloak/mantle/披风/斗篷/披肩/风衣` 等关键词而模型未启用时强制补上；明确说「没有披风 / no cape / without cape」则尊重描述不兜底。已启用的配方原样保留。
- **按描述给披风醒目主色**：兜底时从描述里的颜色词（crimson/blue/golden/purple/black/white…）直接写入 hex 主色，避免退回中性灰导致「等于没披风」；提到徽记/太阳/标志时自动切 emblem 样式并点亮纹章，否则 plain 改 border 描边款。自定义色名会在 JSON 往返中丢失，故直接写 hex 不污染调色板。
- **两条路径都覆盖**：canonical 标准角色（如超人）与模型生成结果都经过兜底，标准配方不会被模型串色。
- 工程治理：披风相关测试 38/38 通过，全量 **1611 / 1611** 通过。

## v1.6.5（2026-11-30）

修复皮肤生成效果与提示词不符的问题，并补充模型选择：

- **主流程接入提示词扩写**：此前勾了「自动扩写」、扩写框也显示了结果，但 `generateRecipe()` 拿到的仍是原始短输入（如「红发女骑士」只有五个字），模型只能套用默认英雄配色。现在先扩写成完整英文外观描述（60–120 词）再生成配方；扩写结果同步显示并写进日志；配方失败降级到图像模型时复用已扩写文本，不重复收费；已有标准配方的角色（如「超人」）跳过扩写。
- **系统提示词去掉写死角色配色**：扩写器与配方器里写死的迪迦银底/红头冠/紫/蓝胸灯、超人全套 hex 全部移除，改为「只有用户点名某角色才用该角色标准配色，原创角色只按用户描述取色」；内层明暗改用同色系，不再强行注入红/紫。
- **兜底不再篡改配色**：`ensureInnerDetail()` 遇到单色配方改为同色系提亮/压暗，不再硬塞红/黄；默认调色板中性化，模型省略零件字段时不再自动戴红头冠、亮蓝胸灯，缺省为 `none`。
- **扩写模型扩充**：DeepSeek / 硅基流动 / 智谱 / 通义 / OpenAI 五家各补 2 条在售型号，下拉从 14 条增至 24 条；保持按供应商隔离、价格升序、⭐ 性价比首选不变，各家默认推荐不变。
- **生图模型扩充**：硅基 +2、智谱/通义/OpenAI 各 +1，下拉从 10 条增至 14 条；各家默认推荐不变。
- 工程治理：相关测试 48/48、模型下拉测试 34/34 通过。

## v1.6.4（2026-11-30）

皮肤生成器的扩写模型列表整理：

- **扩写模型下拉精简**：只保留当前在售、适合扩写提示词的文本模型（DeepSeek / 硅基流动 / 智谱 / 通义 / OpenAI 等），移除已停用旧模型名与不适合扩写的条目。
- **按参考价格升序**：下拉选项按参考价格从低到高排列，每项显示价格档位；说明文案同步改为「按参考价格从低到高排序」。
- **按供应商隔离（修正跨供应商混排）**：下拉只显示当前所选供应商自家的模型，不再把别家模型混排进来——此前选「硅基流动」还能看到 DeepSeek / 智谱 / OpenAI 的模型，容易误导。切换供应商会自动换成本家接口地址与默认模型；老配置里存着的跨供应商模型会自动对齐到所属供应商，避免「模型是 A 家、地址是 B 家」的错配。
- **供应商补 DeepSeek 官方**：供应商列表新增 DeepSeek 官方（`https://api.deepseek.com`，仅文本模型、不提供生图），这样性价比首选 `deepseek-flash` 按供应商过滤后仍可选到。
- **性价比首选标记**：DeepSeek Flash（`deepseek-flash`，DeepSeek 官方）与 GLM-5.3 Flash（`glm-5.3-flash`，智谱）两款加 ⭐ 标记并在下拉里用 `Tooltip` 说明性价比；DeepSeek 预设默认模型同步切到 `deepseek-flash`。
- 工程治理：全量 **1597 / 1597 通过**。

## v1.6.3（2026-11-29）

新增独立的「皮肤管理」模块与「皮肤生成器」，游戏侧离线皮肤能力补齐：

- **皮肤管理（开始栏独立模块）**：当前皮肤卡、皮肤库（导入 PNG / 图片直链 / 正版昵称只读拉取）、安装/卸载/删除。离线皮肤走本地 Yggdrasil 服务 + authlib-injector 注入，jar 由 BMCLAPI 国内镜像 + SHA256 校验拉取；皮肤文件落 `userdata/skins/`。明确提示：本地皮肤只有自己可见，联机时他人仍是默认皮肤。
- **内置皮肤**：随包附带 58 张原创 64×64 皮肤（日常休闲/探险户外/骑士战士/科幻科技四类），分类筛选、展开挑选、单张启用/全部导入，SHA256 去重，全程离线。来源 MC Seed Maps（见 `assets/builtin_skins/SOURCE.md`）。
- **英文名搜索**：皮肤库与内置皮肤统一按英文名大小写不敏感过滤，标题显示匹配数/总数。
- **皮肤生成器**：① 图片制作——选本地图一键转 64×64 皮肤，裁剪填充/拉伸铺满/只做头像三模式；② AI 生成——文生图/图生图，支持硅基流动、智谱 CogView、通义万相、OpenAI 四家，自带皮肤专用提示词模板，出图后复用同一套转换流程；API Key 存系统凭据库不落明文。两步都配内置引导教程。
- **整合包汉化识别修复**：补全 MCBBS/HMCL/MultiMC 清单格式，清单匹配支持一级子目录与反斜杠路径，不再把这类整合包误判成「普通 zip / 0 Mods」。
- **设置项**：自定义底板颜色新增可视化拾色器（SV 面板 + 色相条 + HEX 输入 + 预置色）。
- **皮肤小人预览**：当前皮肤、皮肤库与内置皮肤卡片直接显示正反面小人效果（支持 classic/slim、64×32 旧格式），点右上角眼睛图标打开大图弹窗，正反面与展开贴图并排查看。
- **整合包汉化带上手册类**：一键汉化扫描阶段新增 Patchouli 手册（jar 内 en_us JSON）与 FTB Quests 任务书（config/ftbquests 的 SNBT），两类文本与 Mod 语言文件合并翻译，共享词库预填、宏保护（`$(l:...)`）与占位符校验。Patchouli 译文生成 zh_cn 条目塞进内置资源包，**不改原 JAR**；FTB SNBT 写回解包副本（带 `.disabled` 备份）随包分发，不碰玩家原文件。
- **中文整合包识别修复**：「沉浸战斗 v4.0.7」这类包用 GBK 编码文件名且未标 UTF-8 标志，旧版 archive 严格 UTF-8 解码直接抛异常 → 识别成 unknown、解包 0 文件、扫描不到任何 Mod。archive 升级到 4.7.1 并对 zip/jar 解码统一传 latin1 兜底编码（ASCII 路径无损、GBK 字节不崩），同时加 zip magic 校验防止非 zip 文件被新版的宽松解析误判成「有效 zip」。
- **整合包缺失资源分类提醒 + 分别下载**：汉化页不再悄悄自动补下缺失资源，改为先检测并分两类展示——「必要依赖」（Minecraft 版本 + Forge/Fabric/NeoForge/Quilt，对照目标游戏目录判断已装否）与「Mod 文件」（清单声明但本地缺失的 jar）。一键汉化按钮旁新增两个下载按钮：①「下载必要依赖」把原版 + 加载器装进目标目录；②「下载缺失 Mod」对 mrpack 走清单直链、对 CurseForge 清单联网解析 projectID/fileID 直链后下载到解包目录（失败如实报出）。两者幂等，已存在不重复下载。
- 工程治理：全量 **1460 / 1460 通过**，`flutter analyze` 零 error（14 条历史 warning），`flutter build windows --release` 成功。

## v1.6.2（2026-11-27）

修复整合包漏装加载器、翻译后体检误报，崩溃页缺失环境可直接下载：

- **整合包加载器解析修复**：`readPackRequirement()` 原先只认 `neoforge / forge / fabric / quilt`，漏掉 Modrinth 官方键 `fabric-loader` / `quilt-loader`，导致 Fabric 整合包只下载原版游戏、跳过加载器，mod 全部不生效。已补全键名并归一化加载器标识，补回归测试。
- **启动前加载器缺失体检**：启动游戏时若选中的是原版 / OptiFine 版本但 mods 目录有启用的 mod，弹窗给出「取消 / 仍然启动 / 去装加载器」三个选项；已装 Fabric / NeoForge / Forge / Quilt 的实例不误报。
- **Mod 体检翻译后依赖兜底**：翻译重写 jar 后元数据偶尔读不到 modId，导致已装前置被误报「缺少前置」。现在按汉化文件名（剥离 `_zh_cn`、版本号）兜底识别；`.jar.disabled` 不参与兜底，用户主动禁用的前置仍如实报缺失；不做前缀模糊，避免把 `sodium-extra` 当成 `sodium`。
- **崩溃页缺失环境一键下载**：运行库缺失时列出具体命中的 DLL 与需要安装的运行库安装包，每个文件都能点击进官方下载页；前置模组缺失时从日志提取 modId，点击带关键词跳资源下载页搜索。诊断文本同步列出可下载文件与缺失模组。
- 工程治理：功能域整理（文档与命名订正、死代码清理、命名空间归拢）；全量 **1166 / 1166 通过**，`flutter analyze` 零问题。

## v1.6.1（2026-11-27）

修正 v1.6.0 的中文名称数据分发缺口：

- 把合并后的全量静态表（PCL WikiEntries 11,600 条 + MC百科爬取 26,561 条，合计 **32,606 条**）固化为随软件分发的内置数据 `core/resource_names_builtin.dart`。v1.6.0 里这批 MC百科数据只写进了本机运行目录、没进程序，新用户首次启动只有 11,600 条 WikiEntries；本版让所有新用户开箱即拥有完整中文对照，无需再跑离线合并脚本。
- 内置数据版本从 1 升到 2：老用户升级后自动补齐缺失词条，已有用户手动译名不受影响；版本标记在记录全部已存在时也会落盘一次，避免每次启动重复解析全量数据。
- 新增可复现生成脚本 `scripts/gen_resource_builtin.py`（从合并后的 `resource_names.json` 固化内置数据），重复生成字节一致；合规提示随文件分发（MC百科 CC BY-NC-SA 4.0，软件须保持免费非商业并署名）。
- 补 6 项回归测试（全量内置、MC百科独有词条反查、新用户全量导入、老用户升级补缺、版本标记落盘、来源优先级），全量 **1149 / 1149 通过**。

## v1.6.0（2026-11-27）

名称体系与中文检索重构，内置 CFPA 标准词库，API Key 入凭据库：

- API Key 改存 Windows 凭据管理器（flutter_secure_storage），配置里的明文 Key 启动时自动迁移并清空；诊断包与配置备份全面脱敏，换机恢复备份后需在设置页重填 Key。
- 内置 CFPA 标准词库 99,664 条（CC BY-NC-SA 4.0，软件须保持免费非商业、同协议共享并署名）；合并顺序为基础内置 → CFPA → 用户词库，ignore 对用户词库上面的两层生效。词库页仍可导入更新资源包覆盖内置。
- 中文模糊搜索延迟优化：`ZhNameStore` 缓存构建好的 PCL 搜索项（静态表运行期只读，只构建一次，写入时自动失效），`resolveChineseFuzzy` 直接复用不再每次重建；`pclSearch` 把 query 分段与归一化提到循环外。实测高频中文查询从 ~125ms 降到 ~57ms（p95 65ms），搜索项首次构建 ~77ms 只发生一次；配合现有 450ms 输入防抖，UI 卡顿基本消除。
- 新增离线合并工具 `scripts/merge_static_names.dart`：把内置 WikiEntries 与 MC百科全量爬取结果 `mcmod_names_import.json` 合并成静态表 `resource_names.json`。合并完全复用 `ModNameTable.put` 的来源优先级（`user > mcmod > builtin`），写入 `builtinWiki` 版本号避免软件启动后重复导入；原子写出、可重复运行。已用它生成运行目录的静态表：**32,606 条记录**（内置 11,600 + 爬取去重 26,561，含重合），其中 mcmod 来源 26,561 条、内置独有 6,045 条。工具需先关闭软件再运行，避免运行期写入冲突。

- 中文检索本地解析改用 PCL2 同款模糊搜索算法：新增 `core/pcl_fuzzy_search.dart`，按 `SearchSimilarity`（最长子串贪心匹配 + 长度/位置加成 + 源长度惩罚）算加权相似度，完全匹配优先、相似度降序取 top，再拼成英文关键词；与 PCL 一样合并多条结果提高准确度，去停用词与版本号。精确反查未命中时才走模糊层，命中即零请求。实测乱字符长查询会凑出 0.18 的伪相似度，因此本地解析阈值抬到 0.6（真实命中通常 1.5+），宁可少命中也不解析错词。

- **名称表拆成三张，职责分离**：`userdata/resource_names.json` 是静态对照表（内置 WikiEntries + MC百科离线爬取数据），运行期只读、固定不变；`userdata/mods_name.json` 是动态表，承接翻译前哈希锁定、MOD 管理在线回写与用户手动译名；`userdata/resource_names_online.json` 是在线缓存表，存资源获取页联网查到的中文名，运行期可写。MOD 管理页先查动态表、未命中再查静态表兜底；资源获取页先查静态表、再查在线缓存表，都未命中才联网，结果写入缓存表。这样翻译/搜索不再反复重写上万条静态对照数据。
- 资源获取页联网查到的中文名不再丢弃：写入 `resource_names_online.json`，下次搜索零请求命中；中文反查也兜底查这张表，繁简归一同样生效。静态表始终只读，在线结果不污染离线爬取数据。
- Mod 中文显示改用「翻译前用哈希锁定身份、翻译后按稳定键查表」：批量汉化在改写 jar 之前按原版 SHA1 批量反查 Modrinth 项目 id 与英文名，再用 MC百科补中文，写入 `userdata/mods_name.json`（动态表）；翻译后哈希失效也不影响显示。
- 游戏中心模组列表优先读本地映射表（文件名去 `.disabled` / modId 匹配）显示中文，未命中才联网查询并把结果回写表，越用越全；查询失败静默跳过、不阻断列表。
- 映射表用户来源记录不被自动查询覆盖，支持原子写入与损坏回退；用户词库覆盖顺序不变。
- 资源获取的中文搜索加入繁体→简体归一化（离线字表，基于 OpenCC，Apache-2.0），繁体关键词也能命中 MC百科与海外平台，并避免误伤简繁两用字。
- 资源获取页的中文名反查复用静态表 `resource_names.json` + 在线缓存表 `resource_names_online.json`：按平台项目 id / slug 命中后零请求，未命中才联网查询（结果写入在线缓存表，跨会话保留）；用户自定义译名始终优先。
- 搜索结果行改为中文作主标题、英文原名退到第二行小字；无中文时保持原样。
- 导入 PCL WikiEntries 对照数据：解析出 11,600 条 `slug ↔ 中文名/英文名`，生成内置数据文件；首次启动写入 `userdata/resource_names.json`（带版本标记，只导入一次，用户来源记录不被覆盖）。
- 中文检索先查本地反向索引（繁体自动归一），离线即可解析出英文关键词；未命中才联网查 MC百科，状态栏标注「本地译名库」。
- MOD 管理与版本管理页先查动态表 `mods_name.json`（翻译锁定 / 在线回写），未命中再查静态表 `resource_names.json`（内置对照）兜底：按「文件名精确 → modId → 文件名提取的 slug」查中文；首次打开本页即初始化静态表，无需先访问资源获取页。
- 映射表文件由 `mod_names.json` 更名为 `resource_names.json`，以反映它同时承载 Mod、整合包、光影、资源包、数据包的名称对照与中文反查；旧文件在加载时自动读取，下次保存迁移到新路径，旧文件保留不删。
- 新增可选脚本 `scripts/import_mcmod_names.py`：从 MC百科公开分类页按 `[缩写]中文名 (English Name)` 提取中英对照，限速/退避/去重，支持 `--max-pages` 小批量试跑与 `--target` 合并进 `resource_names.json`；已有非空字段与用户来源译名不被覆盖。默认不运行、不随软件分发数据。
- 修复 `resource_names.json` 多入口写入互相覆盖：保存前重读磁盘最新表，只合并本实例真正改动过的记录（并按时间戳防止旧快照倒退覆盖），翻译前哈希锁定的 SHA1 / 项目 id 不再被资源获取页的旧快照抹掉；中文名按 `user > mcmod > modrinth > builtin` 优先级覆盖，副键与中文反查索引同步更新，脚本合并规则与客户端对齐。

## v1.5.1（2026-11-25）

安全审计与稳定性修复：

- 打开网页改用 Windows `ShellExecuteW` 结构化传参，URL 不再经 `cmd`，根治命令注入。
- 翻译缓存按后端 / 模型 / 接口地址 / 目标语言 / 提示词指纹分区，避免切换配置串味；加 5 万条上限与临时文件原子写。
- API Key 三槽位严格写入并回读确认，成功后才更新 `config.json`，失败保留原配置并告警。
- 修复失败页「重试」与「查看失败项」灰屏卡死；合并词库改为一次性批量处理，补齐页签标题兜底。
- 免费翻译冷启动探测窗口延至 10 秒，避免 MyMemory 慢响应被误判为不可用。
- 新增「词库试译」：输入词条即时查看内置词库命中与匹配方式。
- 安装器改为 `CloseApplications=force`，安装新版时强制结束正在运行的旧版实例，不再提示手动退出；移除 `AppMutex`，单实例仍由应用自身互斥量保证。

## v1.5.0（2026-11-25）

数据安全加固与启动性能：

- 还原改为先暂存再移回，失败自动回滚；批量撤销失败可见。
- 原地改写与 JAR 重打包：备份失败即中止。
- API Key 迁移回读确认后才清空明文；翻译记忆存盘失败给出提示。
- 任务中心新增陈旧任务检测；崩溃兜底无条件安装。
- SHA256 校验失败时显示官方哈希与重新下载入口。
- 启动不再为计数实例化 10 万词条；翻译记忆改倒排索引；游戏扫描用定点探测。
- 新增目标语言配置（简体中文 / 繁体中文 / 日文 / 英文），贯通全部翻译引擎。
- Java 探测按真实盘符生成候选路径。
- 工程治理：重打包去重、zip 路径校验收拢、JAR 原地改写补回归测试，并修正 CFPA 与版本号文档口径。

## v1.4.0（2026-11-24）

- 翻译支持暂停 / 继续与断点续译。
- 批量还原 6 秒内可撤销。
- 新增失败队列与诊断页、校对工作台、翻译限速调节。

## v1.3.0（2026-11-24）

- 导航重构为迷你分组栏，版本管理整合进侧栏。
- 修复点选版本卡顿与 Java 扫描为空等问题。

## v1.2.0（2026-11-23）

- 整合包安装与版本管理联动：安装后在版本管理显示安装文件夹名。
- 整合包安装支持自选目录，安装失败给出可见反馈。
- 修复游戏中心扫描目录时崩溃、整合包安装后版本列表被清空等问题。

## v1.1.0（2026-11-23）

- 引入默认下载路径体系（游戏中心 / 资源获取 / 整合包下载 / 整合包安装），设置页可改，安装后自动创建默认目录。
- 模组页启用 / 禁用 / 移除不再跳回页头，新增多选批量操作。

## v1.0.1（2026-11-23）

- 首个语义化版本：启动 / 下载 / 整合包 / 汉化一站式工作流，安装包与免安装便携版同步发布。
