"""把指定版本的安装包上传到 GitHub Releases（token 只从环境变量读取）。

用法：
    GITHUB_TOKEN=<PAT> python scripts/upload_release.py <version> <tag_name> <release_name> [asset ...]

- 若 tag 对应的 Release 已存在则复用，否则新建；
- 附件同名则先删除旧附件再上传（仅覆盖同一版本号，不影响其他版本）；
- 不删除任何已有的其他版本 Release / 附件。
"""

import json
import mimetypes
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.github.com"
REPO = "pcypan/mc-workshop"
TOKEN = os.environ.get("GITHUB_TOKEN", "").strip()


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
    try:
        with urllib.request.urlopen(r, timeout=120) as resp:
            text = resp.read().decode("utf-8")
            return resp.status, (json.loads(text) if text else None)
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")


def main() -> None:
    if not TOKEN:
        die("环境变量 GITHUB_TOKEN 未设置。")
    if len(sys.argv) < 4:
        die("用法: upload_release.py <version> <tag_name> <release_name> [asset ...]")
    version = sys.argv[1].strip()
    tag = sys.argv[2].strip()
    name = sys.argv[3].strip()
    assets = [p.strip() for p in sys.argv[4:] if p.strip()]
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

    # 1) 查找或创建 Release
    status, rel = req("GET", f"{API}/repos/{REPO}/releases/tags/{tag}")
    if status == 200:
        print(f"[ok] Release 已存在: {rel['html_url']}")
    elif status == 404:
        status, rel = req(
            "POST",
            f"{API}/repos/{REPO}/releases",
            {"tag_name": tag, "name": name, "body": notes, "draft": False, "prerelease": False},
        )
        if status != 201:
            die(f"创建 Release 失败 HTTP {status}: {rel}")
        print(f"[ok] Release 已创建: {rel['html_url']}")
    else:
        die(f"查询 Release 失败 HTTP {status}: {rel}")

    upload_url = rel["upload_url"].split("{", 1)[0]
    existing = req("GET", f"{API}/repos/{REPO}/releases/{rel['id']}/assets")[1]
    if not isinstance(existing, list):
        die(f"读取已有附件失败: {existing}")

    # 2) 上传附件（同名先删，仅覆盖同一版本）
    for path in assets:
        if not os.path.isfile(path):
            die(f"附件不存在: {path}")
        filename = os.path.basename(path)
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

    print("\n=== DONE ===")
    print(f"Release: {rel['html_url']}")


if __name__ == "__main__":
    main()
