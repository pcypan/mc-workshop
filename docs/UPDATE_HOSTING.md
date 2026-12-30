# 更新检查地址（version.json）部署说明

软件的「检查更新」会向一个 URL 发起 GET，期望拿到**纯 JSON**（不是网页）。拿到后与当前版本比较，有新版则提示。因此这个地址必须满足三点：

1. 返回 `application/json` 或纯文本 JSON，**不能是 HTML 页面**；
2. 无需登录即可匿名访问、无 Referer 校验、无短期签名过期；
3. 你能长期更新其内容（每次发新版改一下版本号）。

> **本项目当前做法（v1.10.23 起，方案 B）**
>
> - 更新清单放在**主仓库** `docs/version.json`，由 CI（`.github/workflows/release.yml` 的 `Publish update manifest` 步骤）在出包后取安装包**真实 SHA256** 重写并提交回 `main`，**不再人工填 sha256**。
> - 客户端默认源：`https://gh-proxy.com/https://raw.githubusercontent.com/pcypan/mc-workshop/main/docs/version.json`。
> - 旧的独立仓库 `pcypan/mc-workshop-update` 降为**第一备源**，只为兼容 ≤1.10.23 中只认旧源的客户端；过渡期结束后可停用。
> - 发版只需在本地跑：`pwsh tools/release.ps1 -Version x.y.z`（会依次升版本、跑测试、打 tag、等 CI、取资产 digest、校验线上清单、下载校验后传夸克、同步旧仓库）。
> - 下文保留最初的通用托管方案，作为换仓库或自建托管时的参考。

## 推荐方案：GitHub 公开仓库 + raw 直链

免费、稳定、国内多数网络可直连，`raw.githubusercontent.com` 返回纯文本、无 Referer 校验，正好符合要求。

### 步骤

1. 新建一个 **公开（public）** 仓库，例如 `mc-workshop-update`（仓库名随意）。
2. 在仓库里新建文件 `version.json`，内容从本目录的 `version.template.json` 复制，按当前最新版本改：
   ```json
   {
     "version": "2.7.0",
     "url": "https://github.com/<你的用户名>/<仓库>/releases/download/v2.7.0/MCWorkshop_Setup_v2.7.0.exe",
     "portableUrl": "https://github.com/<你的用户名>/<仓库>/releases/download/v2.7.0/MCWorkshop_Portable_v2.7.0.zip",
     "backupUrl": "https://pan.quark.cn/s/你的备用分享链接",
     "notes": "本次更新说明"
   }
   ```
   - `version`：语义化版本号，如 `2.7.0`（带不带 `v` 前缀都能比较）。
   - `url`：安装包下载地址，优先填 GitHub Release 附件直链（`.exe`）；夸克等网盘分享页只建议放 `backupUrl` 作备用。
   - `portableUrl`（可选）：便携版 `.zip` 的 GitHub Release 附件直链。
   - `backupUrl`（可选）：备用网盘分享页，供官网/文档等展示备用入口。
   - `notes`：更新说明，会显示在提示里。
   - `sha256`（可选，v2.9 起）：当前版本**安装包文件**的 SHA256（小写十六进制）。软件检查到新版后显示该值，用户下载完可在设置页点「校验安装包」选文件核对，防止下载损坏或下错版本。用 `sha256sum 安装包.exe` 或 PowerShell `Get-FileHash -Algorithm SHA256` 得到。老版本软件会忽略这个字段，不影响兼容性。
3. 提交后，点仓库里的 `version.json` → 右上角 **Raw**，浏览器地址栏得到直链，形如：
   ```
   https://raw.githubusercontent.com/<你的用户名>/mc-workshop-update/main/version.json
   ```
4. 二选一启用：
   - **不改代码**：把上面这条直链填进软件「设置 → 更新检查 → version.json 地址」，点「检查更新」验证；填一次会持久化。
   - **开箱即用（所有用户默认生效）**：把直链填进 `lib/core/update_checker.dart` 的 `kDefaultUpdateUrl` 常量，重新打包发布。
5. 以后每次发新版：只需在仓库里编辑 `version.json` 的 `version` / `url` / `notes` 并提交，所有用户下次检查更新即可看到提示，无需重新打包软件。

### 自检

在浏览器打开第 3 步的直链，应看到一大段纯 JSON 文本（看到网页登录框/404 页面就说明地址不对）。也可用命令行验证：

```bash
curl -sS "https://raw.githubusercontent.com/<用户>/<仓库>/main/version.json"
```

## 不推荐的托管方式

- **夸克 / 百度网盘分享页**：返回的是网页 HTML，程序解析不出 JSON。
- **Gitee raw**：公开仓库 raw 数据会 302 到带短期签名的链接，且对站外 Referer 返回 403，程序内 GET 不稳定。
- **GitHub Releases 的 `latest` API**：可用但要按 API 返回的 JSON 结构适配（本项目 `UpdateInfo.fromJson` 已兼容 `tag` / `body` / `download` 等别名，可作为备选）。
- **第三方匿名 JSON 托管**（jsonbin 等）：免费额度与长期稳定性无保障，不适合作为软件默认地址。

## 客户端下载策略（源竞速 + 单连接）

`version.json` 里 `directUrl` 只需写**一条** GitHub 加速镜像链接，客户端会自己展开成多源：

1. 剥掉镜像前缀还原出 `https://github.com/...` 原始资产地址；
2. 用 `kInstallerMirrorPrefixes` 里每个前缀各套一次（顺序即实测速度优先序）；
3. 官方直链永远排在最后兜底。

> 当前 `kInstallerMirrorPrefixes` 只列了两个前缀：`gh-proxy.com`、`ghfast.top`。
> 下方实测里的 `ghproxy.net` 仅 0.21 MB/s，**没有**进常驻列表（竞速排序会在
> 两个可用源里挑快的，多列一个慢源只会多一次探测请求）。

下载前会并发探测各源首字节耗时（`Range: bytes=0-1` 取到第一包即断开），按实测速度排序；
探测本身失败时退回清单顺序，不影响下载。三个坑已固化在代码里：

- **更新包禁用分块并发**（`NetFile(allowPieces: false)`）：实测 gh-proxy 上 4 路 Range 并发会全部超时，单连接反而稳定。
- **跨源续传仅在清单有 `sha256` 时开启**（`allowCrossSourceResume`）：不同镜像内容未必一致，有哈希兜底才敢接着下。
- **探测每源只订阅一次响应流**：`HttpClientResponse` 是单订阅流，`resp.first` 之后再
  `resp.drain` 会抛 `Bad state: Stream has already been listened to`；探测失败/取消
  后的清理要连 `.part` / `.part$i` 一起删，不能只删目标文件。

2026-12 本机实测（1.10.24 安装包 29,307,439 B）：gh-proxy 单连接 7.2–8.1 s（3.4–3.9 MB/s），
ghfast.top ≈1.1 MB/s，`github.com` 直连 ≈0.01 MB/s。（`ghproxy.net` 同期 ≈0.21 MB/s，未入常驻列表。）

## 相关代码

- `lib/core/update_checker.dart`：`kDefaultUpdateUrl` 常量、`UpdateInfo` 解析（含 `sha256`）、版本比较、联网 GET、流式 `sha256File` / `verifyInstallerSha256`。
- `lib/settings_tab.dart`：设置页「更新检查」区块，用户可覆盖默认地址，发现新版时自动把 `url` 填入下载页输入框；「校验安装包」按钮选本地 exe 与官方 SHA256 比对。
- `scripts/setup_update_repo.py`：把 version.json 写入仓库；第三个可选参数是该版本安装包 SHA256。
