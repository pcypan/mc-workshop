"""CI 侧：把 GitHub Release 的两个产物上传到夸克网盘。

只在 release workflow 里用；本地发版走 tools/release.ps1 的同一套逻辑
（都用 scripts/quark_upload.py 做实际上传）。这里多两件事：
1. 从 Release 资产下载两个文件并校验 sha256；
2. 调 quark_upload 上传。

cookie 从环境变量 QUARK_COOKIE 读（对应仓库 Secret 同名），不落盘、不进日志。
"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "quark_upload.py"


def _force_utf8_stdout() -> None:
    """CI 的 Windows Python 默认 stdout 是 cp1252，打印中文（“校验通过”）
    会 UnicodeEncodeError 直接崩掉，导致后续步骤（写回 version.json）被跳过。"""
    for stream in (sys.stdout, sys.stderr):
        try:
            stream.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass


_force_utf8_stdout()


def die(msg: str) -> None:
    print(f"ERROR: {msg}")
    sys.exit(1)


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(4 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url: str, out: Path) -> None:
    print(f"  GET {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "mcw-release-quark"})
    with urllib.request.urlopen(req, timeout=600) as r, open(out, "wb") as f:
        while True:
            chunk = r.read(1 << 20)
            if not chunk:
                break
            f.write(chunk)


def main() -> int:
    if len(sys.argv) < 2:
        die("用法: quark_upload_ci.py <version>")
    version = sys.argv[1].strip()
    token = os.environ.get("GITHUB_TOKEN", "").strip()
    cookie = os.environ.get("QUARK_COOKIE", "").strip()
    if not cookie:
        die("缺少 QUARK_COOKIE 环境变量（请先在仓库 Secrets 里配 Quark Cookie）")
    if not token:
        die("缺少 GITHUB_TOKEN")

    api = f"https://api.github.com/repos/pcypan/mc-workshop/releases/tags/v{version}"
    req = urllib.request.Request(api, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "mcw-release-quark",
    })
    release = json.loads(urllib.request.urlopen(req, timeout=60).read().decode())

    assets = release.get("assets") or []
    exe = next((a for a in assets if a["name"].lower().endswith(".exe")), None)
    portable = next((a for a in assets if a["name"].lower().endswith(".zip")), None)
    if not exe:
        die("Release 里找不到 .exe 资产")

    stage = Path(os.environ.get("RUNNER_TEMP", ".")) / f"quark_{version}"
    stage.mkdir(parents=True, exist_ok=True)
    cfg = stage / "config.json"
    cfg.write_text(json.dumps({"cookie": cookie}), encoding="utf-8")

    jobs = [(exe, exe["name"])]
    if portable:
        # 旧版本客户端与夸克目录里用的都是中文名；按约定名上传。
        jobs.append((portable, f"MC汉化启动器_便携版_v{version}.zip"))

    for asset, name in jobs:
        out = stage / name
        download(asset["browser_download_url"], out)
        digest = (asset.get("digest") or "").replace("sha256:", "").lower()
        got = sha256(out)
        if digest and got != digest:
            die(f"{name} 下载后哈希不符：期望 {digest}，实际 {got}")
        print(f"  {name} 校验通过 ({out.stat().st_size} B)")

        p = subprocess.run(
            [sys.executable, str(SCRIPT), "--config", str(cfg),
             "--dest", "/MC模组汉化器", str(out)],
            capture_output=True, text=True, encoding="utf-8", errors="replace",
        )
        print("  " + (p.stdout.strip() or p.stderr.strip())[:400])
        if p.returncode != 0:
            die(f"{name} 上传夸克失败（exit {p.returncode}）")

    print("夸克已更新")
    return 0


if __name__ == "__main__":
    sys.exit(main())
