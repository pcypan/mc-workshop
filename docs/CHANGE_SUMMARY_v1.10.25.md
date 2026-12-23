# MC 汉化启动器 · 汉化包落地与生效链路变更说明

> 版本：**v1.10.25**（2026-12-23）　|　范围：`1c49875` → `09cd560` → `e135061` → `d2f8771` → `27471d9`
> 一句话：**这一轮没动「安装整合包」的主流程，改的是「汉化包怎么落进实例、怎么保证它真的生效」。**

---

## 一、先说结论

| 你可能会问 | 回答 |
|---|---|
| 安装整合包的主流程变了吗？ | **没变**。下载、解压、校验、补 mod、版本解析、启动参数构造一行没动 |
| 汉化翻译逻辑变了吗？ | **小改**。签名 jar 从「改完删 META-INF」改成「一律跳过、不动字节」 |
| 那这轮到底改了什么？ | **汉化产物的「落地 + 生效」链路**：从「包在目录里」到「游戏真的读到」 |
| 改动规模 | 5 个提交，约 300+ 行生产代码 + 800+ 行测试 |
| 对已有整合包的影响 | 兼容。旧 zip 形态照样识别，启动兜底会继续自动启用；不重做、不删除 |

---

## 二、根因：一条实测踩出来的故障链

在 6 个本机实例上实测发现同一个现象：

> **汉化包躺在 `resourcepacks/` 里，但 `options.txt` 的 `resourcePacks` 列表里没有它。**

结果就是：文件在、中文不生效，玩家看到的全是英文。原因有三条，缺一不可：

1. **只导出没点「应用」** —— 包导出到磁盘了，但从未写进启用列表；
2. **游戏运行中写 `options.txt`** —— 退出时会被内存里的设置整体覆写，刚启用的一行静默丢失；
3. **玩家在游戏「资源包」界面手动点掉** —— 之后不会再自动回来。

再加上一个「分享给朋友」的场景：

4. **用第三方启动器装我们的汉化整合包** —— 包在 `resourcepacks/` 里，但 `options.txt` 的启用列表里没有它，朋友装完还是英文。

这四件事指向同一个根因：**「包放进去了」不等于「包生效了」**。本轮就是把这条链路补完整。

---

## 三、四个改动，一条链（按提交时间）

### ① 启动前兜底启用 `1c49875`（12-22 22:45）

**新增** `ensureLocalizePackEnabled` / `findOwnLocalizePack`，在 `game_process.launch()` 里、`Process.start` **之前**调用。

```dart
final ensure = ensureLocalizePackEnabled(plan.workingDir);
if (ensure.changed) _emit('[启动器] 已自动启用汉化资源包：${ensure.packName}');
```

- 只认本工具前缀 `MC模组工坊_` / `MC汉化启动器_`；跳过 `.before_` 旧包与第三方汉化包
- 多份并存取最新；已有则幂等不动
- 失败只记日志，**不阻断启动**
- 这是唯一可靠时机：游戏还没读 `options.txt`，写完立刻被本次读到

### ② 汉化包形态：zip → 文件夹 `mcworkshop_zh` `09cd560`（12-23 00:13）

**新增** `applyWorkshopPackAsFolder`：把 zip 解压成 `resourcepacks/mcworkshop_zh/` 目录，启用 ID `file/mcworkshop_zh`。

换来的三件事：

| 收益 | 说明 |
|---|---|
| **幂等** | 再次应用整目录重建，旧包已删掉的键不会残留（否则「改了没反应」） |
| **增量** | 后续可只覆盖变化的条目 |
| **状态唯一** | 资源包 ID 固定，不用靠 mtime 猜「哪个 zip 最新」 |

配套：
- 整合包安装收口（`modpack_install_card.dart`）把包里自带的汉化 zip 自动摊成文件夹
- 工坊页 `findOwnLocalizePackId` **两种形态都认**；并存时先看 `options.txt` 里实际启用了哪一个（避免「部分模组忽中忽英」）
- 旧 zip 不再直接删，移进 `resourcepacks/.mcworkshop_disabled/` 留底

### ③ 重打包前把启用行写进解包根 `options.txt` `e135061`（12-23 00:27）

**新增** `enablePackInOptions(dir, packNameOrId)`。专门解决「把汉化包分享给朋友、用第三方启动器装」：

- 重打包会把解包根整个打回去，所以**打包前**就把 `file/xxx.zip` 写进 `options.txt` 的启用行
- 第三方启动器装完即是「已启用」，不用玩家手动点
- 作者原有的设置（语言、GUI 缩放等）只改 `resourcePacks` 一行，其它原样保留
- `options.txt` 不存在时创建一个最小文件

### ④ 模组元数据文案并入一键汉化 `d2f8771`（12-23 01:07）

**新增** `modpack_hardcoded.dart`：模组列表描述、内置资源包简介这类**资源包覆盖不到**的文案（`mods.toml` / `pack.mcmeta` / jar 内 `snbt`）也纳入一键汉化。

- 每个 jar 写回前**强制备份** `.jar.disabled`
- 只动 `json` / `toml` / `snbt` / 脚本，**不碰 class 常量池**
- 带签名 jar **跳过**（见下节）

---

## 四、顺带修掉的签名 jar 语义 `27471d9`（12-23 10:35）

**旧行为**：jar 带签名（`META-INF/*.SF/*.RSA`）时，重打包会**剥掉签名**。结果 1.12 Forge 加载时抛 `FMLFingerprintViolationEvent`，iChun 的 Ding 收到必 NPE —— **整包崩在 mod 加载阶段**（ThaumicRenaissance 实测）。

**新行为**：签名 jar **一律不改写、不动一个字节**。

| 模块 | 新增字段 / 行为 |
|---|---|
| `jar_utils.dart` | `repackJar` 入口 `hasSignature` 拦下 → `skippedSigned` |
| `jar_rewrite.dart` | `rewriteJarEntries` 返回 `skipped: true`，不再剥 META-INF |
| `localizer.dart` | `LocalizeResult.signedSkipped` |
| `hardcoded_scan.dart` | 签名判定提前到 preview 之前，预览阶段就告知「真写回会被跳过」 |
| `patchouli_books.dart` | 手册 jar 带签名 → 译文**退回资源包条目** |
| `server_plugin_l10n.dart` / `modpack_hardcoded.dart` | 跳过语义，不再虚报 `translatedKeys` |

**为什么不删签名反而更安全**：资源包优先级高于 mod 自带资源，`resourcepacks/mcworkshop_zh/assets/<modid>/lang/zh_cn.*` 运行期同样覆盖，且完全不碰签名。

---

## 五、顺带修掉的自动更新问题

- `_probeOne` 二次订阅单订阅流 → 探测恒 `null`、镜像竞速排序永不生效（修复）
- `_discard` 清理 `.part` / `.partN` 续传临时文件（修复，旧实现只删目标文件）

---

## 六、给你的整合包意味着什么

| 场景 | 结果 |
|---|---|
| 旧 zip 形态汉化包 | ✅ 照样识别（`findOwnLocalizePackId` 两形态都认） |
| 启动时没启用 | ✅ 启动前兜底自动补写进 `options.txt` |
| 再次点「应用」/ 重跑一键汉化 | 摊成 `mcworkshop_zh` 文件夹，旧 zip 移 `.mcworkshop_disabled` 留底 |
| 分享给朋友用第三方启动器 | ✅ 重打包前已写入启用行，装完即中文 |
| 带签名的 1.12 mod | ✅ 跳过写回，不崩；改走资源包 |
| 已在玩的整合包 | ✅ 不需要重做；没删任何汉化包 |

---

## 七、验证

- `flutter analyze` → `No issues found!`
- `flutter test` → **+3266 ~3 全绿**
- `python scripts/version_sync.py --check` → 5 处版本一致
- 新增回归：`signed_jar_guard_test`（216 行）/ `signed_real_jar_regression_test`（116 行）/ `workshop_apply_folder_pack_test` / `workshop_apply_ensure_test` / `game_process_pack_enable_test`

---

**一句话对外说明**：

> v1.10.25 没改安装整合包的主流程，而是把「汉化包放进去了但游戏读不到」这条链路补完：启动前自动启用、包形态改成幂等的文件夹、分享给朋友的包把启用行一起带走、带签名的 jar 不再改一个字节改走资源包。旧的汉化整合包照常能用，不需要重做。
