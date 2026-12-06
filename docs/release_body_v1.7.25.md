## MC 模组工坊 v1.7.25

修复「打包成整合包」漏掉整合包放在 `mods/` 下的资源包。

### 修复内容

打包端此前只收 `.jar` 与 `.jar.disabled`，`mods/` 目录里的 `.zip` 被整体丢弃。整合包常把资源包与光影直接放在 `mods/` 下：

- DeceasedCraft 官方包 `manifest.json` 的 `files[]` 共 **317 条**，而实例 `mods/` 顶层恰好是 **317 个 jar+zip**（其中 11 个是 `.zip`）
- 工坊自己产出的汉化重打包产物 `DeceasedCraft_Beta-5.10.17_汉化.zip` 也原样带着这 11 个 zip

证据链闭合，说明这些 zip 是整合包的正式成员。只收 `.jar` 会让打包产物比原实例**少 11 个文件**，接收方装出来的界面、材质、光影跟原版对不上。

### 改动

- `.jar` / `.jar.disabled` / `.zip` 一并收进 `overrides/mods/`，按实例真实落点保持子目录层级
- 排除 `.connector` 等运行时缓存目录（Sinytra Connector 的转换缓存；`modlist.txt` 证实真正加载的是顶层原版 jar）
- 排除 `mods.zip` 这类重复备份，排除名单复用完整包导出的同一份，两处口径不再各写一套

### 实机验证（DeceasedCraft_Beta）

打包 → 按第三方启动器规则（只解 `overrides/` 与 `client-overrides/`）还原 → 逐目录比对：

| 目录 | 原实例 | 装完 |
|---|---|---|
| mods | 317 | 317 |
| config | 693 | 693 |
| kubejs | 163 | 163 |
| defaultconfigs | 28 | 28 |
| customnpcs | 193 | 193 |
| tacz | 4786 | 4786 |
| resourcepacks | 3 | 3 |
| shaderpacks | 2 | 2 |

全部一致，无差异。顶层 jar+zip 数与 CF manifest `files[]` 精确对齐。

mrpack 结构核验：产物 6187 个条目中 6185 个在 `overrides/` 下，根目录只剩 `modrinth.index.json` 与私有指纹清单，不含 `modrinth.toml`，索引 `dependencies` 为 `{minecraft: 1.20.1, forge: 47.4.0}`。

### 测试

新增 6 项回归测试，全量 **2259 / 2259** 通过。

### 安装包 SHA-256

`80ffa7969769bdac80c84d982d29f0bce915c89704155439e33e2a9886a69207`
