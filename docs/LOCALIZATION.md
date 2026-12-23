# MC模组工坊 · 汉化能力清单

面向两类读者：想知道「这工具到底能汉化到什么程度」的使用者，和要动汉化链路的维护者。

- 代码地图见 `docs/ARCHITECTURE.md`；待做拓展见 `docs/汉化拓展清单.md`；模块评分见 `docs/MODULE_REVIEW.md`。本文只讲**现状能力与边界**。
- v1.10.25 的「汉化包落地与生效链路」变更见 `docs/CHANGE_SUMMARY_v1.10.25.md`（面向对外说明，含 4 个提交与 1 处签名语义修正）。
- 数据截至 v1.10.25（2026-12）。词条数、体积来自各模块头注释与 `assets/` 实际文件，改词库或新增载体后请同步本文。

## 一句话

覆盖整合包里 8 类文本载体的全链路汉化：默认**不改玩家原包**，只生成可开关的中文资源包；需要时也能原地改写 jar，并自动留备份。

## 一、覆盖的 8 类文本载体

| # | 载体 | 存放位置 | 处理方式 | 原文件去向 | 代码入口 |
|---|---|---|---|---|---|
| 1 | Mod 语言文件 | jar 内 `assets/*/lang/en_us.json` / `.lang` | 抽键 → 词库预填 → 在线词典 → LLM → 生成 `zh_cn` | 资源包路线不动原包 | `core/localizer.dart`、`core/lang_parser.dart` |
| 2 | Patchouli 手册 | jar 内 `assets/*/patchouli_books/**/en_us/*.json` | 按 JSON 字段写 `zh_cn`；`$(l:)` `$(item:)` 宏先保护后还原 | 资源包覆盖 | `core/patchouli_books.dart` |
| 3 | FTB Quests 任务 | `config/ftbquests/**/*.snbt` | title / subtitle / description 按字符区间倒序写回 | 解包副本 + `.bak` | `core/ftb_quests.dart` |
| 4 | BetterQuesting / HQM | `config/betterquesting/DefaultQuests.json`、`config/hqm/*.json` | 按 JSON 路径改值，结构不动 | 解包副本 + `.bak` | `core/bq_quests.dart` |
| 5 | KubeJS / CraftTweaker | `kubejs/**/*.js`、`scripts/**/*.zs` | 只认「显示文本类方法」的字面量，按区间替换 | 原脚本 + `.bak` | `core/script_localizer.dart` |
| 6 | 光影包 | `shaderpacks/*.zip` 内 `shaders/lang/en_us.lang` | 只处理 lang，**绝不触碰 GLSL** | zip 内写 `zh_CN` + `.disabled` | `core/shader_localizer.dart` |
| 7 | 服务端插件 | `plugins/**.jar` 的 `plugin.yml` / `bungee.yml` / `velocity-plugin.json` / 消息 YAML | 行级改值，保留注释与手写缩进 | 重写 jar + `.disabled` | `core/server_plugin_l10n.dart` |
| 8 | 语言文件之外的硬编码英文 | data/assets 下 JSON、`mods.toml`、`.snbt`、脚本、Java `.class` 常量池 | 记录精确 span，勾选后翻译回写；`.class` **只报告不改** | 可选原地改写（带备份） | `core/hardcoded_scan.dart` |

组合入口：`core/modpack_manuals.dart`（整合包链路把 2–7 汇总成一次后端调用）、
`core/long_tail_jar.dart`（单文件/批量补上 2 与 7 两类）。

## 二、三条落地路径与三种产物

| 路径 | 入口 | 产物 | 特点 |
|---|---|---|---|
| 整合包一键汉化 | `core/one_click_flow.dart` + `core/modpack.dart` | 重打包整合包 + 内置中文资源包 | 四步流水线：解包 → 补依赖 → 扫描汉化 → 重打包 |
| 汉化工坊 | `core/workshop_localizer.dart` + `core/workshop_apply.dart` | 资源包 zip，自动放进 `resourcepacks/` 并在 `options.txt` 启用 | 不动原 JAR，删除资源包即恢复 |
| 批量 / 单文件 | `core/batch_localizer.dart`、`core/localizer.dart` | 可导出资源包，也可原地改写 jar | 原地改写走 `JarBackupMode` 三档 |

`JarBackupMode`（`core/jar_utils.dart`）：

- `copyDisabled`：复制 `xxx.jar.disabled` 作备份，原 jar 保留。
- `disableOriginal`：打包完把 `xxx.jar` 直接改名 `.disabled`，PCL 里立刻「原版禁用 + 汉化启用」。
- `none`：不备份、不改原版。

其他备份约定：目录级文本 `.bak`；同名资源包内容不同时先存 `.before_时间戳.zip`；改 `options.txt` 前留 `.mcworkshop.bak`。

## 三、词库家底

| 来源 | 规模 | 载体 | 协议 |
|---|---|---|---|
| 基础内置词库 | 1,126 键 | `core/builtin_glossary.dart`（内嵌） | 项目自有 |
| CFPA 社区标准译名 | 99,664 条 | `assets/cfpa_builtin_glossary.json`（3.74 MB） | CC BY-NC-SA 4.0 |
| i18n-dict 增强词库 | 265,291 条 | `assets/i18ndict_builtin_glossary.json`（11.69 MB） | CC BY-NC-SA 4.0 |
| MC 1.7.10 老整合包补全 | 64,189 条 | `assets/mc1710_builtin_glossary.json`（4.31 MB） | CC BY-NC-SA 4.0 |
| 增量补丁（新生态 1.21+） | 30,145 条 | `assets/delta_builtin_glossary.json`（1.90 MB） | CC BY-NC-SA 4.0 + jar 自举（灰色，见 THIRD_PARTY_DATA） |
| 资源名称对照 | 32,609 行 | `core/resource_names_builtin.dart`（内嵌，2.8 MB） | 见文件头合规说明 |
| Mod 中文译名 | 11,601 条 | `core/wiki_entries_builtin.dart`（内嵌，560 KB） | 见文件头合规说明 |
| 在线词典 | 实时查询 | `dict.vmct.top`（`core/online_dict.dart`） | CC BY-NC-SA 4.0 |

合并优先级（后者覆盖前者）：**基础内置 → CFPA → MC1.7.10 → i18n-dict → 增量补丁 → 用户词库**。
用户可在词库页「忽略」某条内置词；所有内置表只读，不写入用户 `glossary.json`。

内置各层合并去重后 **460,035 条**（`kBuiltinEffectiveGlossaryCount`，有测试断言兜底）。
增量补丁只收前四层没有的 key，刷新用 `python scripts/refresh_glossary_delta.py`（一条命令：
查 i18n-dict / CFPA 1.21 有无新版 → 复缓存或下载 → 扫本地实例 jar 自举 → 生成 → 与现有资产对比；
加 `--apply` 才写回并同步常量与断言，`--skip-tool-managed` 排除本工具写过 zh_cn 的实例），
底层生成器仍是 `scripts/gen_glossary_delta.py`，带 `%d/%s/%%` 的整对丢弃。

合规硬约束：CFPA / i18n-dict / 1.7.10 / 增量补丁 / MC百科 数据均为 **CC BY-NC-SA 4.0**，软件必须保持免费非商业、同协议共享并署名；转商业用途前必须移除对应 `assets/*.json` 并另行取得授权（增量补丁的 jar 自举部分无明确授权，商业前必须剔除）。

## 四、翻译引擎与省钱机制

- 引擎（`core/engines.dart`，8 个后端）：OpenAI 兼容、Ollama、百度、DeepL、Edge、Google、MyMemory、免费聚合；经 `core/backend_factory.dart` 统一装配。
- 目标语言（`core/target_language.dart`）：简体中文、繁體中文、日本語、English；新增语言只改该文件。
- 省 token 链条：预检统计（`translation_preflight`）→ 同文案去重（`translate_dedupe`）→ 词库精确预填（`glossary`）→ 在线词典 → 翻译记忆模糊匹配（`translation_memory`，占位符签名不同永不匹配）→ 合批请求（`token_batching` / `batch_workers`）→ 结果缓存（`TranslateCache`）。
- 可选双模型交叉验证（`core/dual_verify.dart`）：成本翻倍，默认关闭。

## 五、质量闸门（按执行顺序）

1. 翻译前预检：自带 `zh_cn` 可跳过多少、词库/缓存能命中多少、要联网多少条、预估 token。
2. 宏与占位符保护：`%s` `%1$d` `§a` `{name}` `$(l:entry)` 送译前替换、译后还原。
3. 译后校验：占位符数量必须与原文一致，不一致宁可留英文。
4. 半翻检测（`core/mixed_lang.dart`）：抓 `Only single %s can be used 位于 %s` 这类「中文里残留整句英文」，三处闸门共用同一判据。
5. 词库治理（`core/glossary_audit.dart`）：分类、归一化、质量评分、同名词合并、自检。
6. 质检报告（`core/quality.dart`）：QC 清单 + HTML 对比报告。
7. 失败队列（`core/diagnostics/translate_diagnostics.dart`）：逐条重试，不重跑整批。

## 六、改动前必读的红线

1. **光影包绝不碰 GLSL**：`.frag/.vert/.glsl` 里的 `#define`、`//[0 1 2]` 选项值、注释都不是文本，翻译会直接弄坏光影。只动 `shaders/lang/*.lang|json`。
2. **`.class` 常量池只报告，不自动回写**：按 UTF-8 常量扫描出英文供人看，改写风险不可控。
3. **YAML 行级改写，不重新序列化**：服务端配置里的注释和手写缩进是运维现场笔记，序列化会连键序一起抹掉。
4. **注释、lang key、路径、URL 一律不翻**：脚本汉化只认高置信方法（`Component.literal` / `Text.literal` / `addTooltip` 等），歧义方法（`name` / `text` / `translate`）额外要求多词或句末标点。
5. **不覆盖已汉化产物**：`core/localized_marker.dart` 标记已汉化 jar；同名资源包内容不同时先备 `.before_时间戳.zip`，不静默覆盖。
6. **内置词库表是脚本生成物，禁止手改**：`resource_names_builtin.dart`、`wiki_entries_builtin.dart`、`cfpa/i18ndict/mc1710/delta` 的 json 都由 `scripts/gen_*.py` 生成；要改数据去改脚本重跑。

## 七、模块索引（按载体找文件）

| 要做的事 | 核心文件 | 主要测试 |
|---|---|---|
| 语言文件解析/序列化 | `core/lang_parser.dart` | `lang_lenient_parse_test.dart` |
| 单 jar 全流程 | `core/localizer.dart` | `localizer_e2e_test.dart` |
| 批量合批 | `core/batch_localizer.dart`、`core/batch_workers.dart` | `batch_localizer_test.dart` |
| 工坊/资源包 | `core/workshop_localizer.dart`、`core/resource_pack_export.dart`、`core/workshop_apply.dart` | `workshop_localizer_test.dart`、`workshop_apply_test.dart` |
| 硬编码扫描/回写 | `core/hardcoded_scan.dart`、`core/translatable_text.dart`、`core/json_spans.dart` | `hardcoded_scan_test.dart`、`hardcoded_v2_test.dart` |
| 任务书 | `core/ftb_quests.dart`、`core/bq_quests.dart` | `ftb_quests_test.dart`、`bq_quests_test.dart` |
| 手册 | `core/patchouli_books.dart` | `patchouli_books_test.dart` |
| 脚本 | `core/script_localizer.dart` | `script_localizer_test.dart` |
| 光影 | `core/shader_localizer.dart` | `shader_localizer_test.dart` |
| 服务端插件 | `core/server_plugin_l10n.dart` | `server_plugin_l10n_test.dart` |
| 词库 | `core/glossary.dart`、`core/glossary_audit.dart` | `glossary_*_test.dart`、`cfpa_glossary_test.dart` 等（12 个） |
| 质量 | `core/placeholders.dart`、`core/mixed_lang.dart`、`core/quality.dart` | `quality_enhance_test.dart`、`mixed_lang_test.dart` |

## 八、新增一类文本载体要动哪里

1. **判定**：在 `core/translatable_text.dart` 加该载体的「可翻译字段/方法」白名单，写清为什么这些是展示文本。
2. **定位**：需要精确回写就用 `core/json_spans.dart` 的 span 扫描（JSON）或按行号（YAML）；结构化且可整体重写的（如 Patchouli）走 JSON 树。
3. **保护**：若有宏/占位符，参照 `patchouli_books.dart` 的 protect/restore 用私用区字符替换。
4. **回写**：jar 内条目统一走 `core/jar_rewrite.dart` 的 `rewriteJarEntries`（备份必须先读原包再备份）；目录文件自己写临时文件再覆盖。
5. **备份**：jar 用 `JarBackupMode`，目录用 `.bak`，压缩包内用 `.disabled`。
6. **测试**：至少覆盖「能抽到」「不该翻的不抽」「回写后原格式不变」「占位符不符不写回」「备份存在」五条，再加进 `modpack_manuals.dart` 的汇总编排与 `modpack_manuals_test.dart`。
7. **文档**：回来更新本文第一节与第七节的表。

## 九、测试与验收口径

- 汉化域测试：88 个文件、701 条用例（2026-12-22 统计，含 widget 测试；`test/` 下文件名匹配 localiz/translat/glossar/lang/quest/patchouli/script/shader/hardcode/zh_/mixed/placehold/quality/modpack/workshop/jar/dedupe/memory/bq）。
- 全量：`flutter analyze` + `flutter test`，当前 3,231 项全绿；动 `placeholders.dart`、`glossary.dart`、`jar_utils.dart`、`app_config.dart` 这类热点文件必须跑全量。
- 发布前的真实链路验收：拿一个真实整合包跑「一键汉化」，检查资源包能启用、任务书/手册/脚本译文落位、原包可回滚。
