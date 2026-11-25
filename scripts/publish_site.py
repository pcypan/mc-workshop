"""把 site/ 静态站发布到 GitHub Pages（只传静态文件，不含源码）。

用法（token 只从环境变量读取，绝不写入命令行参数或项目文件）：
    GITHUB_TOKEN=<your_pat> python scripts/publish_site.py <username>

功能：
1. 若仓库 <username>/mc-workshop-site 不存在则创建（公开、含初始 README）；
2. 上传 site/ 下 index.html、style.css、assets/*（二进制用 base64）；
3. 启用 GitHub Pages（main 分支根目录）；
4. 打印 Pages 地址。所需权限：classic PAT 勾选 public_repo。

重复运行会更新同名文件（GitHub Contents API 需要带原文件 sha）。
"""

import base64
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

API = "https://api.github.com"
REPO = "mc-workshop-site"
SITE = Path(__file__).resolve().parent.parent / "site"
TOKEN = os.environ.get("GITHUB_TOKEN", "").strip()


def die(msg: str) -> None:
    print(f"ERROR: {msg}")
    sys.exit(1)


def req(method: str, path: str, body: dict | None = None):
    data = json.dumps(body).encode("utf-8") if body is not None else None
    r = urllib.request.Request(API + path, data=data, method=method)
    r.add_header("Authorization", f"Bearer {TOKEN}")
    r.add_header("Accept", "application/vnd.github+json")
    r.add_header("X-GitHub-Api-Version", "2022-11-28")
    r.add_header("User-Agent", "mc-workshop-site-publisher")
    if data is not None:
        r.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(r, timeout=30) as resp:
            raw = resp.read().decode("utf-8", "replace")
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        detail = e.read().decode("utf-8", "replace")
        return e.code, detail


def main() -> None:
    if not TOKEN:
        die("环境变量 GITHUB_TOKEN 未设置。请通过环境变量提供 PAT，不要写进参数或文件。")
    if len(sys.argv) >= 2 and sys.argv[1].strip():
        user = sys.argv[1].strip()
    else:
        status, me = req("GET", "/user")
        if status != 200 or not isinstance(me, dict):
            die(f"无法从 token 解析用户名 HTTP {status}: {me}")
        user = me["login"]
        print(f"[ok] token 对应用户: {user}")

    status, repo = req("GET", f"/repos/{user}/{REPO}")
    if status == 200:
        branch = repo.get("default_branch", "main")
        print(f"[ok] 仓库已存在: {repo['html_url']} (默认分支 {branch})")
    elif status == 404:
        status, repo = req("POST", "/user/repos", {
            "name": REPO,
            "private": False,
            "description": "MC模组工坊 项目主页（GitHub Pages 静态站）",
            "auto_init": True,
        })
        if status not in (200, 201):
            die(f"创建仓库失败 HTTP {status}: {repo}")
        branch = repo.get("default_branch", "main")
        print(f"[ok] 仓库已创建: {repo['html_url']} (默认分支 {branch})")
    else:
        die(f"查询仓库失败 HTTP {status}: {repo}")

    files = [SITE / "index.html", SITE / "style.css"]
    files += sorted((SITE / "assets").glob("*"))
    if not (SITE / "index.html").exists():
        die(f"找不到 {SITE / 'index.html'}")

    for path in files:
        rel = path.relative_to(SITE).as_posix()
        payload = {
            "message": f"Publish site: {rel}",
            "content": base64.b64encode(path.read_bytes()).decode("ascii"),
            "branch": branch,
        }
        status, existing = req("GET", f"/repos/{user}/{REPO}/contents/{rel}?ref={branch}")
        if status == 200 and isinstance(existing, dict):
            payload["sha"] = existing.get("sha")
        status, result = req("PUT", f"/repos/{user}/{REPO}/contents/{rel}", payload)
        if status not in (200, 201):
            die(f"上传 {rel} 失败 HTTP {status}: {result}")
        print(f"[ok] 已上传 {rel} ({path.stat().st_size} bytes)")

    status, pages = req("GET", f"/repos/{user}/{REPO}/pages")
    if status == 200:
        print(f"[ok] Pages 已启用: {pages.get('html_url', '')}")
    elif status == 404:
        status, pages = req("POST", f"/repos/{user}/{REPO}/pages", {
            "source": {"branch": branch, "path": "/"},
        })
        if status not in (200, 201):
            die(f"启用 Pages 失败 HTTP {status}: {pages}")
        print(f"[ok] Pages 已启用: {pages.get('html_url', '')}")
    else:
        die(f"查询 Pages 状态失败 HTTP {status}: {pages}")

    print("\n=== DONE ===")
    print(f"项目主页: https://{user}.github.io/{REPO}/")
    print("首次部署可能需要 1-2 分钟生效。")


if __name__ == "__main__":
    main()
