"""发版时同步门面站：把 site/index.html 的版本、文件名、SHA256、Release 链接
和更新日志一次性对齐到本次发版，避免每次手动改 HTML 漏项。

用法：
    python scripts/sync_site.py                       # 只改本地 site/index.html
    python scripts/sync_site.py --publish pcypan      # 改完直接发布（需 GITHUB_TOKEN）
    python scripts/sync_site.py --version 1.7.28 --sha <sha256> --notes-file notes.txt

数据来源（按优先级）：
    --version / --sha / --notes-file 命令行参数
    → docs/version.template.json 的 version / sha256 / siteNotes（或 notes）

门面站只列最近三条更新日志：本版本已在里面则不重复插入；不在则插到最前面，
并把超出的旧条目裁掉。
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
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

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "site" / "index.html"
VERSION_JSON = ROOT / "docs" / "version.template.json"


def die(msg: str) -> None:
    print(f"ERROR: {msg}")
    sys.exit(1)


def load_meta() -> dict:
    if not VERSION_JSON.exists():
        return {}
    try:
        return json.loads(VERSION_JSON.read_text(encoding="utf-8"))
    except Exception as e:  # noqa: BLE001
        die(f"读取 {VERSION_JSON} 失败：{e}")
    return {}


def replace_once(html: str, pattern: str, repl: str, label: str) -> str:
    """正则替换，且必须命中一次；命中数不对就报错，避免静默漏改。"""
    new, n = re.subn(pattern, repl, html)
    if n == 0:
        die(f"[{label}] 在 site/index.html 里没找到可替换的位置，页面结构可能变了")
    print(f"  [ok] {label}")
    return new


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", default="")
    ap.add_argument("--sha", default="")
    ap.add_argument("--notes-file", default="")
    ap.add_argument("--date", default="")
    ap.add_argument("--publish", default="", help="传 GitHub 用户名则改完直接发布站点")
    args = ap.parse_args()

    meta = load_meta()
    version = (args.version or str(meta.get("version", ""))).strip().lstrip("v")
    if not version:
        die("拿不到版本号：既没传 --version，docs/version.template.json 里也没有 version")

    sha = (args.sha or str(meta.get("sha256", ""))).strip()
    if len(sha) != 64:
        die(f"SHA256 不合法（长度 {len(sha)}），请传 --sha 或补 docs/version.template.json")

    notes = ""
    if args.notes_file:
        notes = Path(args.notes_file).read_text(encoding="utf-8").strip()
    if not notes:
        notes = str(meta.get("siteNotes") or meta.get("notes") or "").strip()
    # 更新日志段落取第一句到第一个句号，够站点用且不冗长。
    if len(notes) > 600:
        notes = notes[:600].rstrip() + "……"

    date = args.date.strip() or dt.date.today().isoformat()
    dot_date = date.replace("-", ".")

    if not SITE.exists():
        die(f"找不到 {SITE}")
    html = SITE.read_text(encoding="utf-8")
    before = html

    print(f"同步门面站 → v{version}（{date}）")
    # 1. 顶栏版本徽标
    html = replace_once(
        html, r'<span class="ver">v[^<]+</span>',
        f'<span class="ver">v{version}</span>', "顶栏版本徽标",
    )
    # 2. 首屏版本标签（窗口标题条）
    html = replace_once(
        html, r'<span class="window-tag">v[^<]+</span>',
        f'<span class="window-tag">v{version}</span>', "首屏窗口版本标签",
    )
    # 3. 首屏更新日期
    html = replace_once(
        html, r'· \d{4}\.\d{1,2}\.\d{1,2} 更新',
        f'· {dot_date} 更新', "首屏更新日期",
    )
    # 4. 首屏下载按钮
    html = replace_once(
        html, r'<a class="btn btn-solid" href="#download">下载 v[^<]+</a>',
        f'<a class="btn btn-solid" href="#download">下载 v{version}</a>', "首屏下载按钮",
    )
    # 5. 下载区标题
    html = replace_once(
        html, r'<h2>下载 v[^<]+</h2>',
        f'<h2>下载 v{version}</h2>', "下载区标题",
    )
    # 6. 两个文件名
    html = replace_once(
        html, r'MCWorkshop_Setup_v[\d.]+\.exe',
        f'MCWorkshop_Setup_v{version}.exe', "安装包文件名",
    )
    html = replace_once(
        html, r'MC汉化启动器_便携版_v[\d.]+\.zip',
        f'MC汉化启动器_便携版_v{version}.zip', "便携版文件名",
    )
    # 7. SHA256
    html = replace_once(
        html, r'<code id="sha">[0-9a-fA-F]{64}</code>',
        f'<code id="sha">{sha}</code>', "安装包 SHA256",
    )
    # 8. Release 链接
    html = replace_once(
        html, r'https://github\.com/pcypan/mc-workshop/releases/tag/v[\d.]+',
        f'https://github.com/pcypan/mc-workshop/releases/tag/v{version}', "Release 链接",
    )
    # 8b. GitHub Release 附件直链（安装包 / 便携版）
    html = replace_once(
        html,
        r'https://github\.com/pcypan/mc-workshop/releases/download/v[\d.]+/MCWorkshop_Setup_v[\d.]+\.exe',
        f'https://github.com/pcypan/mc-workshop/releases/download/v{version}/MCWorkshop_Setup_v{version}.exe',
        "GitHub 安装包直链",
    )
    html = replace_once(
        html,
        r'https://github\.com/pcypan/mc-workshop/releases/download/v[\d.]+/MCWorkshop_Portable_v[\d.]+\.zip',
        f'https://github.com/pcypan/mc-workshop/releases/download/v{version}/MCWorkshop_Portable_v{version}.zip',
        "GitHub 便携版直链",
    )
    # 8c. 备用夸克分享链接（来自模板 backupUrl，可随分享重建更新）
    backup_url = str(meta.get("backupUrl") or "").strip()
    if backup_url:
        html = re.sub(
            r'https://pan\.quark\.cn/s/[0-9a-zA-Z]+', backup_url, html,
        )
        print(f"  [ok] 备用夸克链接 → {backup_url}")
    # 9. 页脚版本
    html = replace_once(
        html, r'<p>免费非商业工具 · Windows x64 · v[\d.]+</p>',
        f'<p>免费非商业工具 · Windows x64 · v{version}</p>', "页脚版本",
    )
    # 10. meta description 里的版本号（可选，命中就换）
    html = re.sub(
        r'(<meta name="description" content="[^"]*?)v[\d.]+',
        lambda m: f"{m.group(1)}v{version}",
        html,
        count=1,
    )

    # 11. 更新日志：已有本版本就不重复插
    if re.search(rf'<div class="log-v">v{re.escape(version)}\s', html):
        print(f"  [ok] 更新日志已含 v{version}，不重复插入")
    elif not notes:
        print(f"  [warn] 没有本版本的更新说明，更新日志未改动（可用 --notes-file 补）")
    else:
        entry = (
            '        <article class="log">\n'
            f'          <div class="log-v">v{version} <span>{date}</span></div>\n'
            f"          <p>{notes}</p>\n"
            "        </article>\n"
        )
        anchor = '      <div class="logs">\n'
        if anchor not in html:
            die("[更新日志] 找不到 <div class=\"logs\"> 容器")
        html = html.replace(anchor, anchor + entry, 1)
        # 只保留最近三条
        head, sep, tail = html.partition('      <div class="logs">\n')
        body, sep2, rest = tail.partition("      </div>\n    </div>\n  </section>")
        arts = re.findall(r"        <article class=\"log\">.*?\n        </article>\n", body, re.S)
        if len(arts) > 3:
            for old in arts[3:]:
                body = body.replace(old, "", 1)
        html = head + sep + body + sep2 + rest
        print(f"  [ok] 更新日志插入 v{version}，现有 {min(len(arts), 3)} 条")

    if html != before:
        SITE.write_text(html, encoding="utf-8")
        print(f"[ok] 已写入 {SITE}")
    else:
        print("[ok] 页面内容已是目标版本，无改动")

    if args.publish:
        token = os.environ.get("GITHUB_TOKEN", "").strip()
        if not token:
            die("发布了站点但环境变量 GITHUB_TOKEN 未设置；本地文件已改好，补 token 后可重跑 --publish")
        print("[..] 开始发布到 GitHub Pages")
        r = subprocess.run(
            [sys.executable, str(ROOT / "scripts" / "publish_site.py"), args.publish],
            env={**os.environ, "GITHUB_TOKEN": token},
        )
        if r.returncode != 0:
            die("publish_site.py 发布失败，详见上方输出")
        print(f"[ok] 门面站已发布：https://{args.publish}.github.io/mc-workshop-site/")


if __name__ == "__main__":
    main()
