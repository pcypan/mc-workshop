# 发版清单（每次发版照着走）

发版不只是打安装包，四个对外入口必须同时对齐，少一个用户就会看到旧版本：

| 入口 | 谁改 | 命令 / 文件 |
|---|---|---|
| 安装包 + 便携包 | 构建 | `flutter build windows --release` → `ISCC build_installer.iss` → `python scripts/build_portable.py` |
| 夸克分享页 | **CI 自动** | release.yml 的 `Upload to Quark netdisk`（读仓库 Secret `QUARK_COOKIE`，调 `scripts/quark_upload.py`，目录 `/MC模组汉化器/`）；本地 `tools/release.ps1` 仍会上传，两边幂等（已存在秒传） |
| GitHub 源码 + Release | git / API | commit → tag → `python scripts/upload_release.py <ver> v<ver> "<标题>" --keep-latest` |
| 更新源 version.json | API | `python scripts/setup_update_repo.py <user> <ver> <url> <sha256> <portableUrl> <notes> <directUrl> <fallbackUrl>` |
| **门面站 index.html + Pages** | **脚本** | **`python scripts/sync_site.py --publish <user>`** |

## 顺序

1. 改 `pubspec.yaml` 版本号，更新 `CHANGELOG.md`。
2. 构建：Release exe → Inno 安装包 → 便携版 zip，记下安装包的 sha256。安装包已带 `[InstallDelete]`，覆盖安装会自动清掉旧品牌残留的桌面/开始菜单快捷方式，不需要手动删。
3. 更新 `docs/version.template.json`（version / sha256 / directUrl / portableUrl / notes）。
4. 传夸克（两个文件进 `/MC模组汉化器/`）：release.yml 的 CI 步骤会自动做（需仓库 Secret `QUARK_COOKIE`，已配）；本地 `release.ps1` 也会传，重复执行是幂等的（内容相同会秒传）。
5. 提交 + 打 tag + 推送，跑 `upload_release.py` 建 Release 并传两个附件。
6. 跑 `setup_update_repo.py` 写线上 version.json。
7. **跑 `sync_site.py --publish`：把站点版本号、文件名、SHA256、Release 链接、更新日志一次性对齐并发布。**
8. 用浏览器打开 `https://pcypan.github.io/mc-workshop-site/` 确认版本号与 SHA256 是新的（Pages 有 1–2 分钟缓存）。

## sync_site.py 说明

- 默认读 `docs/version.template.json`，所以第 3 步做完就不用重复输参数。
- 强制校验：每个替换点必须命中一次，页面结构被改动过会直接报错，不会静默漏改。
- 更新日志只保留最近三条；本版本已存在则不重复插入。
- 只想改本地不发布：去掉 `--publish`。
- 手工补更新说明：`--notes-file 路径`。

## 为什么不用手改 HTML

v1.7.27 那次是正则硬替换的：顶栏徽标、首屏按钮、下载区标题、两个文件名、SHA256、Release 链接、页脚、meta description、更新日志，共九个位置。漏掉任何一处，用户就会看到"下载 v1.7.27"却点进 v1.7.26 的 Release。脚本把这九处变成一次带校验的替换。
