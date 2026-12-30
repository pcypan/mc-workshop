"""创建/更新 GitHub 公开仓库里的 version.json，并验证 raw 直链可用。

用法（token 只从环境变量读取，绝不写入命令行参数或项目文件）：
    GITHUB_TOKEN=<your_pat> python scripts/setup_update_repo.py <username> [version] [download_url]

功能：
1. 若仓库 <username>/mc-workshop-update 不存在则创建（公开、含初始 README）；
2. 写入/更新根目录 version.json（内容基于 docs/version.template.json）；
3. 打印 raw 直链并 GET 验证返回纯 JSON。

所需权限：classic PAT 勾选 public_repo（创建公开仓库 + 写文件）。
"""

import base64
import json
import os
import sys
import urllib.error
import urllib.request


def _force_utf8_stdout() -> None:
    """CI 的 Python 在 Windows 上默认 stdout 是 cp1252（或 gbk），打印中文会直接
    UnicodeEncodeError 崩掉。把 stdout/stderr 重配成 UTF-8（errors=replace），
    本地与 CI 行为一致。"""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass


_force_utf8_stdout()

# 国内直连 api.github.com 偶发 502，可用 GITHUB_API_BASE 走 gh-proxy 镜像。
API = os.environ.get("GITHUB_API_BASE", "https://api.github.com").strip().rstrip("/")
REPO = "mc-workshop-update"
TOKEN = os.environ.get("GITHUB_TOKEN", "").strip()


def die(msg: str) -> "NoReturn":
    print(f"ERROR: {msg}")
    sys.exit(1)


def req(method: str, path: str, body: dict | None = None):
    data = json.dumps(body).encode("utf-8") if body is not None else None
    r = urllib.request.Request(API + path, data=data, method=method)
    r.add_header("Authorization", f"Bearer {TOKEN}")
    r.add_header("Accept", "application/vnd.github+json")
    r.add_header("X-GitHub-Api-Version", "2022-11-28")
    r.add_header("User-Agent", "mc-workshop-updater")
    if data is not None:
        r.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(r, timeout=30) as resp:
            raw = resp.read().decode("utf-8")
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        return e.code, detail


def main() -> None:
    if not TOKEN:
        die("环境变量 GITHUB_TOKEN 未设置。请通过环境变量提供 PAT，不要写进参数或文件。")
    # 用户名可从 token 自动解析（无需在参数里暴露），也允许显式传入。
    if len(sys.argv) >= 2 and sys.argv[1].strip():
        user = sys.argv[1].strip()
        arg_shift = 1
    else:
        status, me = req("GET", "/user")
        if status != 200 or not isinstance(me, dict):
            die(f"无法从 token 解析用户名 HTTP {status}: {me}")
        user = me["login"]
        print(f"[ok] token 对应用户: {user}")
        arg_shift = 0
    argv = sys.argv[1 + arg_shift:]
    version = argv[0].strip() if len(argv) > 0 else "1.5.1"
    default_download = (
        f"https://github.com/pcypan/mc-workshop/releases/download/"
        f"v{version}/MCWorkshop_Setup_v{version}.exe"
    )
    download = argv[1].strip() if len(argv) > 1 else default_download

    # notes / directUrl 优先取命令行参数；否则读 docs/version.template.json。
    # 模板是唯一真源，避免脚本里硬编码旧版本说明或旧直链。
    template = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        "docs",
        "version.template.json",
    )
    tpl = {}
    try:
        with open(template, encoding="utf-8") as fh:
            loaded = json.load(fh)
            if isinstance(loaded, dict):
                tpl = loaded
    except (OSError, ValueError):
        pass
    notes = argv[4].strip() if len(argv) > 4 and argv[4].strip() else str(tpl.get("notes") or "")
    if not notes:
        notes = f"v{version}：功能与稳定性更新，详见 CHANGELOG。"
    # 第三个可选参数：当前 version 对应安装包的 SHA256（用于设置页「校验安装包」）。
    # 发新版时务必传入该版本安装包算出的真实哈希，否则校验会失败。
    # 默认值留空：避免忘记传参时写入旧版本的哈希导致用户校验失败。
    sha256 = argv[2].strip() if len(argv) > 2 else ""
    # 第四个可选参数：便携版下载地址；不传则不写该字段，UI 自动回退内置常量。
    portable_url = argv[3].strip() if len(argv) > 3 else ""
    # 第六/七个可选参数：安装包主直链与备用直链（自动更新用）；不传则从模板读。
    # 分享页（夸克等）返回 HTML，无法直接下载，自动更新必须靠直链。
    # 主源用国内可达的镜像，备用源用 GitHub 官方，任一可用即可完成更新。
    direct_url = argv[5].strip() if len(argv) > 5 else str(tpl.get("directUrl") or "").strip()
    fallback_url = argv[6].strip() if len(argv) > 6 else str(tpl.get("directUrlFallback") or "").strip()
    content_obj = {"version": version, "url": download, "notes": notes}
    if sha256:
        content_obj["sha256"] = sha256
    if portable_url:
        content_obj["portableUrl"] = portable_url
    if direct_url:
        content_obj["directUrl"] = direct_url
    if fallback_url:
        content_obj["directUrlFallback"] = fallback_url
    content = json.dumps(content_obj, ensure_ascii=False, indent=2) + "\n"

    # 1) 仓库存在则复用，否则创建公开仓库。
    status, repo = req("GET", f"/repos/{user}/{REPO}")
    if status == 200:
        branch = repo.get("default_branch", "main")
        print(f"[ok] 仓库已存在: {repo['html_url']} (默认分支 {branch})")
    elif status == 404:
        status, repo = req(
            "POST",
            "/user/repos",
            {
                "name": REPO,
                "private": False,
                "description": "MC模组工坊 更新检查 version.json 托管",
                "auto_init": True,
            },
        )
        if status not in (200, 201):
            die(f"创建仓库失败 HTTP {status}: {repo}")
        branch = repo.get("default_branch", "main")
        print(f"[ok] 仓库已创建: {repo['html_url']} (默认分支 {branch})")
    else:
        die(f"查询仓库失败 HTTP {status}: {repo}")

    # 2) 写入 version.json；文件已存在则带 sha 更新。
    sha = None
    status, existing = req("GET", f"/repos/{user}/{REPO}/contents/version.json?ref={branch}")
    if status == 200 and isinstance(existing, dict):
        sha = existing.get("sha")
        print("[info] version.json 已存在，执行更新")
    payload = {
        "message": f"Update version.json for v{version}",
        "content": base64.b64encode(content.encode("utf-8")).decode("ascii"),
        "branch": branch,
    }
    if sha:
        payload["sha"] = sha
    status, result = req("PUT", f"/repos/{user}/{REPO}/contents/version.json", payload)
    if status not in (200, 201):
        die(f"写入 version.json 失败 HTTP {status}: {result}")
    print("[ok] version.json 已写入")

    # 3) 验证 raw 直链返回纯 JSON。
    raw_url = f"https://raw.githubusercontent.com/{user}/{REPO}/{branch}/version.json"
    verify_url = raw_url if API == "https://api.github.com" else f"https://gh-proxy.com/{raw_url}"
    try:
        with urllib.request.urlopen(verify_url, timeout=30) as resp:
            text = resp.read().decode("utf-8")
            ctype = resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as e:
        die(f"raw 直链访问失败 HTTP {e.code}: {raw_url}")
    try:
        parsed = json.loads(text)
    except Exception:
        die(f"raw 直链返回的不是纯 JSON（Content-Type={ctype}）:\n{text[:200]}")
    if parsed.get("version") != version:
        die(f"raw 内容版本不符: {parsed.get('version')} != {version}")

    print("\n=== DONE ===")
    print(f"raw 直链: {raw_url}")
    print(f"内容: {json.dumps(parsed, ensure_ascii=False)}")
    print("\n把上面的 raw 直链填进 lib/core/update_checker.dart 的 kDefaultUpdateUrl 即可开箱即用。")


if __name__ == "__main__":
    main()
