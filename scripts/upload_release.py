"""把指定版本的安装包上传到 GitHub Releases（token 只从环境变量读取）。

用法：
    GITHUB_TOKEN=<PAT> python scripts/upload_release.py <version> <tag_name> <release_name> [--keep-latest] [asset ...]

- 若 tag 对应的 Release 已存在则复用，否则新建；
- 附件同名则先删除旧附件再上传（仅覆盖同一版本号）；
- --keep-latest：上传成功后删除仓库里其它 tag 的旧 Release（只留最新版安装包，
  满足用户规则；源码提交历史与本地/夸克旧包不受影响）；
- 附件名强制 ASCII：中文文件名自动映射为 MCWorkhouse_* 约定名，
  因为 GitHub 上传 API 的 ?name= 会把中文替换成点号。
"""

import json
import mimetypes
import os
import re
import sys
import time
import urllib.error
import urllib.parse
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

# 国内直连 api.github.com 常被系统代理拦截 502，可用 GITHUB_API_BASE 走 gh-proxy 镜像。
# 默认仍用官方 API；需要镜像时设置 GITHUB_API_BASE=https://gh-proxy.com/https://api.github.com
API = os.environ.get("GITHUB_API_BASE", "https://api.github.com").strip().rstrip("/")
REPO = "pcypan/mc-workshop"
TOKEN = os.environ.get("GITHUB_TOKEN", "").strip()

# 中文源文件名 -> ASCII 附件名（GitHub 会破坏中文名，必须映射）
ASCII_NAMES = {
    re.compile(r"Setup.*v?\d+\.\d+\.\d+.*\.exe$", re.I): "setup",
    re.compile(r"便携版.*\.zip$"): "portable",
}


def ascii_asset_name(local_path: str, version: str) -> str:
    """把本地文件名映射为稳定的 ASCII 附件名。"""
    base = os.path.basename(local_path)
    # 已是规范 ASCII 附件名（MCWorkshop_*）时原样保留，避免二次映射改错版本
    if re.fullmatch(r"MCWorkshop_(Setup|Portable)_v\d+\.\d+\.\d+\.(exe|zip)", base):
        return base
    for pattern, kind in ASCII_NAMES.items():
        if pattern.search(base):
            if kind == "setup":
                return f"MCWorkshop_Setup_v{version}.exe"
            if kind == "portable":
                return f"MCWorkshop_Portable_v{version}.zip"
    # 已是 ASCII 的文件名原样保留
    if base.isascii():
        return base
    die(f"无法为文件生成 ASCII 附件名，请手动改名: {base}")


def die(msg: str) -> None:
    print(f"ERROR: {msg}")
    sys.exit(1)


def req(method: str, url: str, body=None, headers=None, raw=False):
    data = None
    h = {
        "Authorization": f"Bearer {TOKEN}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "mc-workshop-release-uploader",
    }
    if headers:
        h.update(headers)
    if body is not None:
        if raw:
            data = body
            h["Content-Type"] = headers.get("Content-Type", "application/octet-stream")
        else:
            data = json.dumps(body).encode("utf-8")
            h["Content-Type"] = "application/json"
    r = urllib.request.Request(url, data=data, method=method, headers=h)
    # 国内到 GitHub 偶发 502/SSL EOF，网络类错误重试 3 次；HTTP 业务错误码不重试。
    last = None
    for attempt in range(3):
        try:
            with urllib.request.urlopen(r, timeout=120) as resp:
                text = resp.read().decode("utf-8")
                return resp.status, (json.loads(text) if text else None)
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", "replace")
        except (urllib.error.URLError, OSError) as e:
            last = e
            if attempt < 2:
                time.sleep(2 * (attempt + 1))
    die(f"网络错误（已重试 3 次）: {last}")


def main() -> None:
    if not TOKEN:
        die("环境变量 GITHUB_TOKEN 未设置。")
    if len(sys.argv) < 4:
        die("用法: upload_release.py <version> <tag_name> <release_name> [--keep-latest] [asset ...]")
    version = sys.argv[1].strip()
    tag = sys.argv[2].strip()
    name = sys.argv[3].strip()
    args = sys.argv[4:]
    keep_latest = "--keep-latest" in args
    assets = [p.strip() for p in args if p.strip() and p.strip() != "--keep-latest"]
    if not assets:
        die("至少需要上传一个附件。")

    # 更新说明复用 docs/version.template.json（与线上 version.json 一致）
    notes = f"v{version} 安装包与便携版。"
    template = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        "docs", "version.template.json",
    )
    try:
        with open(template, encoding="utf-8") as fh:
            tmpl = json.load(fh)
        if str(tmpl.get("version")) == version and tmpl.get("notes"):
            notes = tmpl["notes"]
    except (OSError, ValueError):
        pass

    # 1) 查找或创建 Release（镜像通道可能短暂返回非 404，用 releases 列表兜底查）
    status, rel = req("GET", f"{API}/repos/{REPO}/releases/tags/{tag}")
    if status != 200:
        st2, all_rel = req("GET", f"{API}/repos/{REPO}/releases?per_page=100")
        match = None
        if st2 == 200 and isinstance(all_rel, list):
            match = next((r for r in all_rel if r.get("tag_name") == tag), None)
        if match is not None:
            status, rel = 200, match
    if status == 200:
        print(f"[ok] Release 已存在: {rel['html_url']}")
    elif status == 404:
        status, rel = req(
            "POST",
            f"{API}/repos/{REPO}/releases",
            {"tag_name": tag, "name": name, "body": notes, "draft": False, "prerelease": False},
        )
        if status == 422:
            # 并发/重试导致 tag 已存在：再查一次并复用
            st3, all_rel = req("GET", f"{API}/repos/{REPO}/releases?per_page=100")
            match = next((r for r in all_rel if r.get("tag_name") == tag), None) if st3 == 200 else None
            if match is not None:
                status, rel = 200, match
            else:
                die(f"tag 已存在但无法复用: {rel}")
        if status != 200 and status != 201:
            die(f"创建 Release 失败 HTTP {status}: {rel}")
        print(f"[ok] Release 已创建: {rel['html_url']}")
    else:
        die(f"查询 Release 失败 HTTP {status}: {rel}")

    upload_url = rel["upload_url"].split("{", 1)[0]
    # API 走镜像时，附件上传地址（uploads.github.com）也改走同一镜像。
    if API != "https://api.github.com":
        upload_url = API.replace("api.github.com", "uploads.github.com") + upload_url.split("uploads.github.com", 1)[-1]
    existing = req("GET", f"{API}/repos/{REPO}/releases/{rel['id']}/assets")[1]
    if not isinstance(existing, list):
        die(f"读取已有附件失败: {existing}")

    # 2) 上传附件（同名先删，仅覆盖同一版本）；强制 ASCII 文件名
    for path in assets:
        if not os.path.isfile(path):
            die(f"附件不存在: {path}")
        filename = ascii_asset_name(path, version)
        for old in existing:
            if old.get("name") == filename:
                st, _ = req("DELETE", f"{API}/repos/{REPO}/releases/assets/{old['id']}")
                if st != 204:
                    die(f"删除旧附件失败 HTTP {st}: {filename}")
                print(f"[info] 已删除同名旧附件: {filename}")

        ctype = mimetypes.guess_type(filename)[0] or "application/octet-stream"
        with open(path, "rb") as fh:
            payload = fh.read()
        st, result = req(
            "POST",
            f"{upload_url}?name={urllib.parse.quote(filename)}",
            payload,
            headers={"Content-Type": ctype},
            raw=True,
        )
        if st != 201:
            die(f"上传失败 HTTP {st}: {filename} -> {result}")
        print(f"[ok] 已上传: {filename} ({st} {result.get('size')} bytes)")

    # 3) 只留最新版：删除其它 tag 的旧 Release
    if keep_latest:
        st, all_releases = req("GET", f"{API}/repos/{REPO}/releases?per_page=100")
        if st != 200 or not isinstance(all_releases, list):
            die(f"读取 Release 列表失败 HTTP {st}: {all_releases}")
        for old in all_releases:
            if old.get("id") == rel["id"]:
                continue
            otag = old.get("tag_name", "?")
            st2, _ = req("DELETE", f"{API}/repos/{REPO}/releases/{old['id']}")
            if st2 == 204:
                print(f"[ok] 已删除旧 Release: {otag}")
            else:
                print(f"[warn] 删除旧 Release 失败 HTTP {st2}: {otag}")

    print("\n=== DONE ===")
    print(f"Release: {rel['html_url']}")


if __name__ == "__main__":
    main()
