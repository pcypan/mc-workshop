"""把 site/ 静态站发布到 GitHub Pages（只传静态文件，不含源码）。

用法（token 只从环境变量读取，绝不写入命令行参数或项目文件）：
    GITHUB_TOKEN=<your_pat> python scripts/publish_site.py <username>

功能：
1. 若仓库 <username>/mc-workshop-site 不存在则创建（公开、含初始 README）；
2. 用 Git Data API 一次性提交 site/ 下全部文件（单 commit、单次 Pages 构建）：
   建 blob → 建 tree（base_tree 上覆盖，本地已删除的文件置 sha=null 一并删除）→ 建 commit → 移动分支；
3. 启用 GitHub Pages（main 分支根目录）；
4. 打印 Pages 地址。所需权限：classic PAT 勾选 public_repo。

历史教训：早先逐文件走 Contents API，9 个文件 = 9 个 commit，Pages 每次 push 都触发构建，
并发排队时中间那几次会以「Page build failed」告终，日志里看着像站点坏了。现在只有一个 commit。
"""

import base64
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path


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
            "description": "MC 汉化启动器 项目主页（GitHub Pages 静态站）",
            "auto_init": True,
        })
        if status not in (200, 201):
            die(f"创建仓库失败 HTTP {status}: {repo}")
        branch = repo.get("default_branch", "main")
        print(f"[ok] 仓库已创建: {repo['html_url']} (默认分支 {branch})")
    else:
        die(f"查询仓库失败 HTTP {status}: {repo}")

    if not (SITE / "index.html").exists():
        die(f"找不到 {SITE / 'index.html'}")

    files = [SITE / "index.html", SITE / "style.css"]
    files += sorted((SITE / "assets").glob("*"))
    files = [p for p in files if p.is_file()]
    local = {p.relative_to(SITE).as_posix(): p for p in files}

    # 1) 取当前分支头，拿到 base tree
    status, ref = req("GET", f"/repos/{user}/{REPO}/git/ref/heads/{branch}")
    base_tree = None
    parent = None
    if status == 200:
        parent = ref["object"]["sha"]
        status, commit = req("GET", f"/repos/{user}/{REPO}/git/commits/{parent}")
        if status != 200:
            die(f"读取父提交失败 HTTP {status}: {commit}")
        base_tree = commit["tree"]["sha"]
        print(f"[ok] 当前分支 {branch} @ {parent[:7]}")
    elif status == 404:
        print("[..] 分支还是空的，本次将创建首个提交")
    else:
        die(f"读取分支失败 HTTP {status}: {ref}")

    # 2) 每个文件建 blob
    entries = []
    for rel, path in local.items():
        status, blob = req("POST", f"/repos/{user}/{REPO}/git/blobs", {
            "content": base64.b64encode(path.read_bytes()).decode("ascii"),
            "encoding": "base64",
        })
        if status not in (200, 201):
            die(f"建 blob 失败 {rel} HTTP {status}: {blob}")
        entries.append({"path": rel, "mode": "100644", "type": "blob", "sha": blob["sha"]})
        print(f"[ok] {rel} ({path.stat().st_size} bytes)")

    # 3) 远端有、本地没有的文件一并删掉，保证仓库就是 site/ 的镜像
    if base_tree:
        status, tree = req("GET", f"/repos/{user}/{REPO}/git/trees/{base_tree}?recursive=1")
        if status == 200 and isinstance(tree, dict):
            for item in tree.get("tree", []):
                p = item.get("path", "")
                if item.get("type") != "blob" or p.startswith(".") or p == "README.md":
                    continue
                if p not in local:
                    entries.append({"path": p, "mode": "100644", "type": "blob", "sha": None})
                    print(f"[del] {p}")

    payload = {"tree": entries}
    if base_tree:
        payload["base_tree"] = base_tree
    status, new_tree = req("POST", f"/repos/{user}/{REPO}/git/trees", payload)
    if status not in (200, 201):
        die(f"建 tree 失败 HTTP {status}: {new_tree}")

    commit_body = {
        "message": f"Publish site ({len(local)} files)",
        "tree": new_tree["sha"],
    }
    if parent:
        commit_body["parents"] = [parent]
    status, new_commit = req("POST", f"/repos/{user}/{REPO}/git/commits", commit_body)
    if status not in (200, 201):
        die(f"建 commit 失败 HTTP {status}: {new_commit}")

    if parent:
        status, moved = req("PATCH", f"/repos/{user}/{REPO}/git/refs/heads/{branch}",
                            {"sha": new_commit["sha"], "force": False})
        if status not in (200, 201):
            die(f"移动分支失败 HTTP {status}: {moved}")
    else:
        status, created = req("POST", f"/repos/{user}/{REPO}/git/refs",
                              {"ref": f"refs/heads/{branch}", "sha": new_commit["sha"]})
        if status not in (200, 201):
            die(f"创建分支失败 HTTP {status}: {created}")

    print(f"[ok] 已提交 {new_commit['sha'][:7]}（{len(local)} 个文件，1 次构建）")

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
