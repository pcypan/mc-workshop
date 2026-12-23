# MC 汉化启动器 · v1.10.26 变更说明

> 版本：**v1.10.26**（2026-12-23）
> 一句话：**修掉「汉化包装了但游戏不读」和「越汉化越英文」两处结构性缺陷，并让启动日志恢复正常。**

## 一、改了什么

| 问题 | 现象 | 修复 |
|---|---|---|
| 1.19.3 之前的版本不认 `file/` 前缀 | 汉化包在 `resourcepacks/` 里，但游戏重载列表没有它；任务书整片英文（1.12.2 神秘复兴实测） | 按实例 MC 版本选择资源包 ID：`<1.19.3` 用裸名，`>=1.19.3` 用 `file/<名>`；`options.txt` 里的旧写法在重新应用 / 启动兜底时自动改写 |
| 导出整文件覆盖冲掉 jar 自带中文 | DeceasedCraft `hordes` 25 条尸潮提示、基因英雄 `benstitans` 20 个泰坦名回退英文 | 序列化 `zh_cn` 时并入 jar 自带 `zh_cn` 中 `en_us` 没有的键（JSON / `.lang` 均支持，不覆盖已有译文，随会话持久化） |
| 缺失的 log4j 配置被无条件注入 | 1.12.2 实例 `assets/log_configs` 为空 → INFO 日志全丢、`logs/latest.log` 不生成、`launch-smoke` 误判未进主菜单 | 仅当该配置文件存在时才注入 `-Dlog4j.configurationFile` |

## 二、涉及文件

- `lib/core/workshop_apply.dart`：`mcVersionUsesFilePackId` / `detectInstanceMcVersion` / `packIdForInstance`；9 个资源包操作函数支持 `mcVersion` 并自动推断；`_updateOptionsFile` 启用时清掉同一包的另一种写法。
- `lib/core/one_click_flow.dart`、`lib/launcher/game_process.dart`：传入 `gameVersion` / 实例版本。
- `lib/core/lang_parser.dart`、`localizer.dart`、`workshop_localizer.dart`、`shader_localizer.dart`、`workshop_session.dart`：`extraZh` 合并链路。
- `lib/launcher/launch_plan.dart`：log4j 参数存在性判断。

## 三、实测与测试

- 1.12.2 神秘复兴实机：改裸名后重载列表出现 `mcworkshop_zh`，BQ 任务书界面与任务详情全中文；1.18.1 / 1.20.1 / 1.21.1 样例写法与规则一致。
- Thaumcraft 6 Pack 1.0 实例的 `options.txt` 已由修复后的兜底逻辑自动纠正，实机重载列表出现 `MC汉化启动器_整合包汉化包.zip`。
- 新增 14 条测试（老版本 ID、额外中文合并、log4j 注入），全量测试与 `flutter analyze` 通过。

## 四、已知残留（非本次改动范围）

- 整合包自身任务文件引用了任何 jar 都不存在的 lang key（DeceasedCraft 86 条）会在游戏内显示 key 原文，无原文可译。
- 旧实例里已装好的汉化包 zip 是旧导出产物，需重新汉化一次才会带上额外中文与新的 ID 写法。
