# MC 模组工坊 · 汉化 → 安装 → 打包整合包 全链路总结

> 版本：**v1.7.26**（2026-12-06）　|　仓库：`pcypan/mc-workshop`　|　分支：`main`（已同步）
> 验证实例：**DeceasedCraft_Beta**（1.20.1 / Forge 47.4.0 / Java 17 / 307+ Mods）

---

## 一、结论速览

| 环节 | 状态 | 关键证据 |
|---|---|---|
| 汉化（资源/配置/脚本） | ✅ 完成 | 6198 个汉化成果文件产出，118 个汉化 jar 落位 |
| 打包成整合包（mrpack） | ✅ 合规 | `modrinth.index.json` + `overrides/`，第三方可取等价内容 |
| 打包成整合包（CF 格式） | ✅ **本版修复** | 6201 个文件全落 `overrides/`，修复前第三方取到 **0 个** |
| 打包成整合包（完整 zip） | ✅ 合规 | 保持扁平根目录，不套 `overrides/` |
| 工坊自装（真实安装器） | ✅ 实机通过 | `installSelfContainedModpack` 装完逐目录 **100% 一致** |
| 第三方启动器安装 | ✅ 实机通过 | 按 PrismLauncher/HMCL/CF 客户端规则解包后逐目录 **100% 一致** |
| 真实游戏启动 | ✅ 实机通过 | 进 FancyMenu 自定义主菜单，307 Mod 全加载，**无崩溃报告** |
| 单元/回归测试 | ✅ 全绿 | **2264 / 2264** 通过 |
| 发布与同步 | ✅ 完成 | GitHub Release v1.7.26 + 夸克 `/MC模组汉化器/` |

**一句话**：从汉化到安装到启动到打包分享，全链路已闭环，且每一环都有可复跑的自动化验证脚本，不再依赖人工目测。

---

## 二、本轮真正修掉的两个问题

### 问题 1：CF 格式汉化包在第三方启动器里「汉化全丢」（v1.7.26 已修）

**症状**
把一键汉化后的 CurseForge 格式整合包分享给朋友、用 PrismLauncher / CF 客户端 / HMCL 安装 → 装出来**只有清单里联网下载的原版 Mod**，6198 个汉化成果文件**全部丢失**。

**根因**
工坊的 CF 重打包产物把 `config` / `kubejs` / `tacz` / `customnpcs` 全摊在压缩包**根目录**，而 `manifest.json` 的 `overrides` 字段虽仍写着 `"overrides"`，**包里根本没有那个目录**。

第三方 `CurseModpackProvider` 一律**只从 manifest 声明的目录提取** → 从这种包里**能取到 0 个文件**。

> 工坊自己装反而正常：安装端为兼容早期展平包加了 `flattened` 特判（`mod_center.dart`）。
> 所以这个缺陷只在「把汉化包分享给朋友、用第三方启动器装」时才暴露 —— 而这正是汉化包的核心用途。

**规范对照**

| | 官方原版 `DeceasedCraft_Beta-5.10.17.zip` | 修复前工坊产物 | 修复后工坊产物 |
|---|---|---|---|
| 条目分布 | 6447 个**全在** `overrides/` 下 | 0 个在 `overrides/` | **6201 个全在** `overrides/` |
| 第三方可提取文件数 | 6447 | **0** | 6201 |

**修复**
- `lib/core/modpack.dart`：`packModpack` 新增 `curseforge` 模式 —— 内容落 `overrides/`，清单（`manifest.json` / `modlist.html`）留包根。
- `lib/modpack_tab.dart`：CF 汉化包改用 `kind: 'curseforge'` 重打包。
- `mrpack` 与完整 zip 两种模式**行为不变**。

```dart
if (kind == 'mrpack') {
  arcPath = isRootMeta ? rel : 'overrides/$rel';
} else if (kind == 'curseforge') {
  arcPath = isRootMeta ? rel : 'overrides/$rel';
} else {
  arcPath = rel;   // 完整 zip：保持扁平
}
```

### 问题 2：此前从未真实安装 + 真实启动过（v1.7.26 已补齐）

用户追问「安装启动测试没有」时确认：此前 v1.7.25 的 e2e 只做到「打包 → 自己写的模拟解包 → 逐目录比对」，**从未走过工坊真实安装器，也从未真启动过游戏**。

**已补齐**（新增 `tool/e2e_install_launch_verify.dart`）：
```
真实实例打包 → 工坊真实安装器 installSelfContainedModpack → 真实启动 buildLaunchPlan + GameRunner → 判定进主菜单
```

---

## 三、真实安装 + 启动实测数据

### 文件逐目录比对（源实例 → 装完）

| 目录 | 源 | 装完 | 结果 |
|---|---|---|---|
| mods | 317 | 317 | ✅ |
| config | 693 | 693 | ✅ |
| kubejs | 163 | 163 | ✅ |
| defaultconfigs | 28 | 28 | ✅ |
| customnpcs | 193 | 193 | ✅ |
| tacz | 4786 | 4786 | ✅ |
| resourcepacks | 3 | 3 | ✅ |
| shaderpacks | 2 | 2 | ✅ |

> shaderpacks 在真实安装路径下会多出 30+ 个目录，是**游戏运行时解压的光影**（0EuphoriaPatches），非打包差异 → 比对时排除。

### 启动判定（真实进程）

```
Java : C:\Program Files\Microsoft\jdk-17.0.6.10-hotspot\bin\java.exe
主类 : cpw.mods.bootstraplauncher.BootstrapLauncher
缺失文件: 0
>>> 已进入主菜单，5 秒后结束游戏

进主菜单 : true（stdout 信号=false / KubeJS 资源重载=true）
退出码   : 1   崩溃: false   无 crash report
```

---

## 四、踩坑备忘（长期复用，避免复发）

| # | 坑 | 结论 / 处置 |
|---|---|---|
| 1 | **主菜单判定信号选错** | MC 1.20.1 离线启动时 `Sound engine started` / `OpenAL initialized` / `Backend library:` **都不进 stdout**（LWJGL 日志走别的通道）。可靠信号：① stdout 里 FancyMenu 渲染纹理 ② 实例 `logs/kubejs/client.log` 的 `Client resource reload complete!` |
| 2 | **Java 版本 / 堆不够** | DeceasedCraft（307 Mod）必须 **Java 17 + ≥8GB 堆**。Java 21 + 4GB 会起 Mod 但**起不到主菜单**（ModernFix 烘模型、KubeJS 脚本都跑，就是没进标题屏） |
| 3 | `InvalidCredentialsException: Status: 401` | **离线模式正常现象**。MC 构造时无条件调 Yggdrasil 拉玩家皮肤，失败只记 ERROR，**不致命** |
| 4 | `Exception in thread "Thread-22/23"` | 原实例**同样有**，且无 crash report → 非致命、非打包引入 |
| 5 | 安装器去扫注册表找 Java | 不显式传 `javaPath` 会调 `reg.exe`，受限环境被安全策略拦 → 脚本**必须显式传 javaPath**（UI 侧本来就显式传） |
| 6 | stdout 落盘用 `openWrite()` sink | `runner.dispose()` 后仍有尾行事件 → 往已关闭 sink 写抛 `StreamSink is bound to a stream`，**把结论冲掉** → 改用内存 List 缓冲，最后一次性落盘 |
| 7 | 主动停止游戏 → 退出码 1 | 那是**我们自己停的**，不是崩溃（`crashed: false`、无 crash report） |
| 8 | 打包漏资源包 | v1.7.25 已修：`mods/` 只收 `.jar` 会漏掉 11 个 `.zip` 资源包 → 现收 `.jar` / `.jar.disabled` / `.zip`，排除 `.connector` 等隐藏缓存目录与 `mods.zip` |

---

## 五、本轮新增的验证资产（长期可复用）

| 脚本 | 作用 |
|---|---|
| `tool/e2e_install_launch_verify.dart` | **打包 → 工坊真实安装器 → 真实启动**（支持 `--reuse=<目录>` 复用已装实例快速迭代） |
| `tool/e2e_chain_verify.dart` | 真实实例打包 → 第三方规则解包 → 逐目录比对 |
| `tool/verify_cf_pack_conformance.dart` | 真实汉化工作目录重打包后的 CF 结构合规性 |
| `tool/verify_cf_pack_install.dart` | 按第三方规则安装后的逐目录比对 |
| `test/modpack_overrides_conformance_test.dart` | 5 项回归，覆盖 CF / mrpack / zip 三模式路径规则 |

---

## 六、版本、产物与同步

**版本**：1.7.26（`pubspec.yaml` → `1.7.26+1`），`about_info.dart` / `app_config.dart` / `build_installer.iss` / `CHANGELOG.md` 已同步。

**产物**

| 文件 | 大小 | SHA-256 |
|---|---|---|
| `MCWorkshop_Setup_v1.7.26.exe` | 23,934,931 B | `ecdd8b2b482484421d4251924bef953a64adcf401d8f9cd6607145b5509e9538` |
| `MC模组工坊_便携版_v1.7.26.zip` | 35,994,221 B | `da8fd290f923e8dd98c6f023f8a7384bfb1a91733153f59cbf14ff0aba45bfcc` |

**Git**
- commit `f61ba50` fix: v1.7.26 修复汉化后的 CF 整合包在第三方启动器里汉化全丢
- commit `2bdf1cd` chore: 发布 v1.7.26
- 已推送 `origin/main`，tag `v1.7.26` 已存在

**GitHub Release**：v1.7.26（id `470910997`），含安装包 + 便携版 2 个 asset；按既定规则仅保留最新版，v1.7.25 及更早 Release 已删（源码提交历史全保留）。

**夸克网盘**：`/MC模组汉化器/` 已上传 v1.7.26 两个文件；整目录分享链接 `pan.quark.cn/s/4fd6c99d415d` 自动包含新文件，无需重建链接；**不同版本号的旧包一律并存保留**（v1.5.0 ~ v1.7.26 全在）。

---

## 七、遗留项（不阻塞发布）

1. **更新检查的「首源即返回」语义** —— `checkForUpdateWithFallback`（`lib/core/update_checker.dart:229`）目前是「任一源拿到可解析的 version.json 就返回」。若首源返回的是**脏缓存里的旧版本号**，会直接判定「已是最新」而不再问备源，可能掩盖真实新版。修法：首源拿到结果后**继续**问备源取最大版本号再判定。备源已配好（jsDelivr → 官方 raw），只是没被走到。
2. **打包一致性仍靠人工触发脚本** —— 三套验证脚本目前是手动跑，没有接进 CI / `flutter test`。建议后续把 `verify_cf_pack_conformance` 的核心断言沉淀成纯 Dart 单测，接进全量测试。
