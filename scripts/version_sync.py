#!/usr/bin/env python3
"""版本号单一来源同步 + 一致性校验。

## 为什么需要这个脚本

v1.7.44 排查「版本不一致」报警时发现，版本号在仓库里散落成好几份：

| 位置 | 谁读它 | 是否会自动跟随 pubspec |
|---|---|---|
| `pubspec.yaml` `version:` | Flutter 构建、`build_portable.py` | —— 源头 |
| `lib/core/app_config.dart` `kAppVersionShort` | 启动自检、关于页、诊断包 | 否（手改） |
| `build_installer.iss` `#define MyAppVersion` | Inno 安装包版本、安装后写入的 `build_info.json` | 否（手改） |
| `docs/version.template.json` `version` | 更新检查接口、站点 | 否（手改） |

任何一处漏改都会造成「exe 说 A、data 标记说 B」→ 启动自检弹出不一致提示，
或者装了新版却仍提示有更新。手动同步靠人记性，迟早漏。

## 用法

    # 校验（CI / 打包前必跑）：任一不一致就非零退出
    python scripts/version_sync.py --check

    # 以 pubspec.yaml 为准，把所有派生位置改写过去
    python scripts/version_sync.py --apply

`--apply` 只改版本字符串本身，不动 CHANGELOG 之类需要人写的内容。
唯一例外是 `lib/core/about_info.dart` 里 `kChangelog.first.version`：它必须等于
`kAppVersionShort`（`test/app_version_consistency_test.dart` 会断言），以前升版后
要靠人记得补一条「关于页更新日志」，漏了测试直接红。现在 `--apply` 会只改写
首条 `version:` 字段，**不**替你编 notes/date（那是人写的），并在首条还是旧版时
明确提示「kChangelog 首条仍是 X，请补一条本版本更新说明」。
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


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

PUBSPEC = ROOT / "pubspec.yaml"
INSTALLER = ROOT / "build_installer.iss"
VERSION_TEMPLATE = ROOT / "docs" / "version.template.json"
UPDATE_CHECKER = ROOT / "lib" / "core" / "update_checker.dart"
REPO_SLUG = "pcypan/mc-workshop"
LATEST_RELEASES_URL = f"https://github.com/{REPO_SLUG}/releases/latest"

# kAppVersionShort 定义文件候选：主文件（旧）或 app_config_* part 文件
# （文件拆分重构后移入 app_config_models.dart）。按顺序取第一个命中的。
_APP_CONFIG_FILES = [
    ROOT / "lib" / "core" / "app_config_models.dart",
    ROOT / "lib" / "core" / "app_config.dart",
]

# 设置更新页的手动下载入口（kDefaultDownloadUrl / kPortableDownloadUrl）：
# v1.10.40 起固定指向不绑定版本的 GitHub Latest 发布页，不再随发版改版本号。
# 版本校验只确认它们没有被误改回带版本号的直链。
# kChangelog 首条的 `version:` 行（4 空格缩进）。只匹配首条，后面条目不碰。
# 兼容两种结构：kChangelog 首条内联在 about_info.dart（旧），或拆到
# about_changelog_1.dart 的 _kChangelog1 part 文件（文件拆分重构后）。
_CHANGELOG_FILES = [
    ROOT / "lib" / "core" / "about_changelog_1.dart",
    ROOT / "lib" / "core" / "about_info.dart",
]
_CHANGELOG_FIRST_VERSION_RE = re.compile(
    r"(const\s+List<ChangeEntry>\s+_?kChangelog\d*\s*=\s*\[\s*"
    r"ChangeEntry\(\s*version:\s*')([^']+)(')",
    re.S,
)


def read_pubspec_version() -> str:
    """pubspec.yaml 的版本号，去掉 `+build` 后缀。

    返回 `1.7.44` 这种形式；build number 由 Flutter 自己管，不参与一致性比对。
    """
    text = PUBSPEC.read_text(encoding="utf-8")
    m = re.search(r"^version:\s*([0-9][0-9A-Za-z.+-]*)", text, re.MULTILINE)
    if not m:
        raise SystemExit("无法从 pubspec.yaml 读取 version")
    return m.group(1).split("+")[0]


def read_app_config_version() -> str | None:
    for path in _APP_CONFIG_FILES:
        if not path.is_file():
            continue
        m = re.search(
            r"const\s+String\s+kAppVersionShort\s*=\s*['\"]([^'\"]+)['\"]",
            path.read_text(encoding="utf-8"),
        )
        if m:
            return m.group(1)
    return None


def read_installer_version() -> str | None:
    text = INSTALLER.read_text(encoding="utf-8")
    m = re.search(r'^#define\s+MyAppVersion\s+"([^"]+)"', text, re.MULTILINE)
    return m.group(1) if m else None


def read_template_version() -> str | None:
    if not VERSION_TEMPLATE.is_file():
        return None
    try:
        data = json.loads(VERSION_TEMPLATE.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        print(f"！docs/version.template.json 不是合法 JSON：{e}")
        return None
    v = data.get("version")
    return v if isinstance(v, str) else None


def github_installer_url(version: str) -> str:
    return (
        f"https://github.com/{REPO_SLUG}/releases/download/"
        f"v{version}/MCWorkshop_Setup_v{version}.exe"
    )


def github_portable_url(version: str) -> str:
    return (
        f"https://github.com/{REPO_SLUG}/releases/download/"
        f"v{version}/MCWorkshop_Portable_v{version}.zip"
    )


def read_dart_const_url(name: str) -> str | None:
    """读取 Dart 字符串常量，支持 `const A = kLatestReleasesUrl;` 这种别名。"""
    if not UPDATE_CHECKER.is_file():
        return None
    text = UPDATE_CHECKER.read_text(encoding="utf-8")
    m = re.search(rf"const\s+String\s+{name}\s*=\s*(.+?);", text)
    if not m:
        return None
    value = m.group(1).strip()
    literal = re.match(r"^['\"]([^'\"]*)['\"]$", value)
    if literal:
        return literal.group(1)
    if re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", value):
        return read_dart_const_url(value)
    return None


def find_changelog_first() -> tuple["Path", re.Match] | None:
    """在候选文件里找 kChangelog 首条的 version，返回 (文件, 匹配)。

    按 _CHANGELOG_FILES 顺序查找：拆分后首条在 about_changelog_1.dart 的
    `_kChangelog1`，旧结构直接在 about_info.dart 的 `kChangelog`。
    """
    for path in _CHANGELOG_FILES:
        if not path.is_file():
            continue
        m = _CHANGELOG_FIRST_VERSION_RE.search(path.read_text(encoding="utf-8"))
        if m:
            return path, m
    return None


def read_changelog_first_version() -> str | None:
    """kChangelog 首条的 version（`app_version_consistency_test` 要求它 ==
    kAppVersionShort）。找不到返回 None。"""
    found = find_changelog_first()
    return found[1].group(2) if found else None


def collect() -> dict[str, str | None]:
    cfg_src = next(
        (p for p in _APP_CONFIG_FILES if p.is_file() and re.search(
            r"const\s+String\s+kAppVersionShort\s*=", p.read_text(encoding="utf-8")
        )),
        None,
    )
    return {
        "pubspec.yaml (源头)": read_pubspec_version(),
        f"lib/core/{cfg_src.name}" if cfg_src else "lib/core/app_config.dart":
            read_app_config_version(),
        "build_installer.iss": read_installer_version(),
        "docs/version.template.json": read_template_version(),
        "kChangelog 首条": read_changelog_first_version(),
    }


def do_check() -> int:
    found = collect()
    source = found["pubspec.yaml (源头)"]
    print(f"pubspec.yaml 版本：{source}\n")

    bad = False
    for label, value in found.items():
        if label.startswith("pubspec.yaml"):
            continue
        if value is None:
            print(f"  ？ {label}: 找不到版本字段")
            bad = True
        elif value != source:
            print(f"  × {label}: {value}  ≠  {source}")
            bad = True
        else:
            print(f"  ✓ {label}: {value}")

    # 手动下载入口必须保持永久 Latest 发布页，不能退回绑定具体版本的直链；
    # docs/version.template.json 的 url/portableUrl 是 CI 覆盖前的构建期占位，
    # 仍随版本号校验（CI 会按真实构建资产重写）。
    url_checks = [
        ("lib/core/update_checker.dart kDefaultDownloadUrl",
         read_dart_const_url("kDefaultDownloadUrl"),
         LATEST_RELEASES_URL),
        ("lib/core/update_checker.dart kPortableDownloadUrl",
         read_dart_const_url("kPortableDownloadUrl"),
         LATEST_RELEASES_URL),
    ]
    if VERSION_TEMPLATE.is_file():
        try:
            tpl_data = json.loads(VERSION_TEMPLATE.read_text(encoding="utf-8"))
        except json.JSONDecodeError as e:
            print(f"  × docs/version.template.json: 解析失败 {e}")
            bad = True
        else:
            url_checks.extend([
                ("docs/version.template.json url",
                 tpl_data.get("url"), github_installer_url(source)),
                ("docs/version.template.json portableUrl",
                 tpl_data.get("portableUrl"), github_portable_url(source)),
            ])
    print()
    for label, actual, expected in url_checks:
        if actual != expected:
            print(f"  × {label}: {actual}  ≠  {expected}")
            bad = True
        elif label.startswith("docs/version.template.json"):
            print(f"  ✓ {label}: GitHub Release 直链")
        else:
            print(f"  ✓ {label}: 永久 Latest 发布页")

    if bad:
        print("\n版本号不一致。运行 `python scripts/version_sync.py --apply` 统一到 pubspec.yaml。")
        return 1

    print("\n全部一致。")
    return 0


def do_apply() -> int:
    source = read_pubspec_version()
    print(f"以 pubspec.yaml 为准同步到：{source}\n")
    changed = 0

    # kAppVersionShort（候选文件同读取侧）
    cfg_target = next(
        (p for p in _APP_CONFIG_FILES if p.is_file() and re.search(
            r"const\s+String\s+kAppVersionShort\s*=", p.read_text(encoding="utf-8")
        )),
        None,
    )
    if cfg_target is None:
        print("  × kAppVersionShort: 找不到定义（app_config_models.dart / app_config.dart）")
    else:
        text = cfg_target.read_text(encoding="utf-8")
        new_text, n = re.subn(
            r"(const\s+String\s+kAppVersionShort\s*=\s*['\"])[^'\"]+(['\"])",
            lambda m: m.group(1) + source + m.group(2),
            text,
        )
        if n == 0:
            print(f"  × {cfg_target.name}: 找不到 kAppVersionShort 定义")
        elif new_text != text:
            cfg_target.write_text(new_text, encoding="utf-8")
            print(f"  ✓ {cfg_target.name} kAppVersionShort → {source}")
            changed += 1
        else:
            print(f"  = {cfg_target.name} 已是目标版本")

    # build_installer.iss
    text = INSTALLER.read_text(encoding="utf-8")
    new_text, n = re.subn(
        r'(^#define\s+MyAppVersion\s+")[^"]+(")',
        lambda m: m.group(1) + source + m.group(2),
        text,
        flags=re.MULTILINE,
    )
    if n == 0:
        print("  × build_installer.iss: 找不到 MyAppVersion 定义")
    elif new_text != text:
        INSTALLER.write_text(new_text, encoding="utf-8")
        print(f"  ✓ build_installer.iss → {source}")
        changed += 1
    else:
        print("  = build_installer.iss 已是目标版本")

    # docs/version.template.json —— 只改 version 字段，保留其余内容
    if VERSION_TEMPLATE.is_file():
        raw = VERSION_TEMPLATE.read_text(encoding="utf-8")
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as e:
            print(f"  × docs/version.template.json 解析失败：{e}")
        else:
            tpl_changed = False
            if data.get("version") != source:
                data["version"] = source
                tpl_changed = True
            if data.get("url") != github_installer_url(source):
                data["url"] = github_installer_url(source)
                tpl_changed = True
            if data.get("portableUrl") != github_portable_url(source):
                data["portableUrl"] = github_portable_url(source)
                tpl_changed = True
            if tpl_changed:
                VERSION_TEMPLATE.write_text(
                    json.dumps(data, ensure_ascii=False, indent=2) + "\n",
                    encoding="utf-8",
                )
                print(
                    f"  ✓ docs/version.template.json version/url/portableUrl → {source}"
                )
                changed += 1
            else:
                print("  = docs/version.template.json 已是目标版本与 GitHub 直链")
    else:
        print("  ？ docs/version.template.json 不存在，跳过")

    # update_checker.dart 手动下载入口：固定为永久 Latest 发布页
    if UPDATE_CHECKER.is_file():
        text = UPDATE_CHECKER.read_text(encoding="utf-8")
        new_text, n = re.subn(
            r"(const\s+String\s+kLatestReleasesUrl\s*=\s*')[^']*(';)",
            lambda m: m.group(1) + LATEST_RELEASES_URL + m.group(2),
            text,
        )
        if n == 0:
            print("  × update_checker.dart: 找不到 kLatestReleasesUrl 定义")
        else:
            for name in ("kDefaultDownloadUrl", "kPortableDownloadUrl"):
                new_text, _ = re.subn(
                    rf"(const\s+String\s+{name}\s*=\s*)[^;]+(;)",
                    lambda m: m.group(1) + "kLatestReleasesUrl" + m.group(2),
                    new_text,
                )
            if new_text != text:
                UPDATE_CHECKER.write_text(new_text, encoding="utf-8")
                print(f"  ✓ update_checker.dart 下载入口 → 永久 Latest 发布页")
                changed += 1
            else:
                print("  = update_checker.dart 已是永久 Latest 发布页")
    else:
        print("  ？ lib/core/update_checker.dart 不存在，跳过")

    # kChangelog 首条的 version 必须等于 kAppVersionShort
    # （app_version_consistency_test 会断言）；只改版本号，notes/date 仍由
    # 人写。首条还是旧版时只改版本不补说明会变成「新版本号 + 旧说明」，
    # 所以这里在改动后明确提醒去补一条本版本的更新日志。
    found = find_changelog_first()
    if found is None:
        print("  × kChangelog 首条: 找不到 version 字段（about_changelog_1.dart / about_info.dart）")
    else:
        path, m = found
        if m.group(2) == source:
            print(f"  = {path.name} kChangelog 首条已是目标版本")
        else:
            text = path.read_text(encoding="utf-8")
            new_text = text[: m.start(2)] + source + text[m.end(2) :]
            path.write_text(new_text, encoding="utf-8")
            print(
                f"  ✓ {path.name} kChangelog 首条 version {m.group(2)} → {source}"
            )
            print(
                f"    ！首条的 notes/date 仍是旧版本说明，记得手补一条 v{source} 的更新日志"
            )
            changed += 1

    print(f"\n共修改 {changed} 处。")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="版本号同步与一致性校验")
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--check", action="store_true", help="只校验，不一致时非零退出")
    g.add_argument("--apply", action="store_true", help="把派生位置改写到 pubspec 版本")
    args = ap.parse_args()
    return do_check() if args.check else do_apply()


if __name__ == "__main__":
    sys.exit(main())
