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
APP_CONFIG = ROOT / "lib" / "core" / "app_config.dart"
INSTALLER = ROOT / "build_installer.iss"
VERSION_TEMPLATE = ROOT / "docs" / "version.template.json"
ABOUT_INFO = ROOT / "lib" / "core" / "about_info.dart"

# kChangelog 首条的 `version:` 行（4 空格缩进）。只匹配首条，后面条目不碰。
_CHANGELOG_FIRST_VERSION_RE = re.compile(
    r"(const\s+List<ChangeEntry>\s+kChangelog\s*=\s*\[\s*"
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
    text = APP_CONFIG.read_text(encoding="utf-8")
    m = re.search(
        r"const\s+String\s+kAppVersionShort\s*=\s*['\"]([^'\"]+)['\"]", text
    )
    return m.group(1) if m else None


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


def read_changelog_first_version() -> str | None:
    """kChangelog 首条的 version（`app_version_consistency_test` 要求它 ==
    kAppVersionShort）。找不到返回 None。"""
    if not ABOUT_INFO.is_file():
        return None
    text = ABOUT_INFO.read_text(encoding="utf-8")
    m = _CHANGELOG_FIRST_VERSION_RE.search(text)
    return m.group(2) if m else None


def collect() -> dict[str, str | None]:
    return {
        "pubspec.yaml (源头)": read_pubspec_version(),
        "lib/core/app_config.dart": read_app_config_version(),
        "build_installer.iss": read_installer_version(),
        "docs/version.template.json": read_template_version(),
        "lib/core/about_info.dart (kChangelog 首条)": read_changelog_first_version(),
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

    if bad:
        print("\n版本号不一致。运行 `python scripts/version_sync.py --apply` 统一到 pubspec.yaml。")
        return 1

    print("\n全部一致。")
    return 0


def do_apply() -> int:
    source = read_pubspec_version()
    print(f"以 pubspec.yaml 为准同步到：{source}\n")
    changed = 0

    # app_config.dart
    text = APP_CONFIG.read_text(encoding="utf-8")
    new_text, n = re.subn(
        r"(const\s+String\s+kAppVersionShort\s*=\s*['\"])[^'\"]+(['\"])",
        lambda m: m.group(1) + source + m.group(2),
        text,
    )
    if n == 0:
        print("  × lib/core/app_config.dart: 找不到 kAppVersionShort 定义")
    elif new_text != text:
        APP_CONFIG.write_text(new_text, encoding="utf-8")
        print(f"  ✓ lib/core/app_config.dart → {source}")
        changed += 1
    else:
        print("  = lib/core/app_config.dart 已是目标版本")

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
            if data.get("version") == source:
                print("  = docs/version.template.json 已是目标版本")
            else:
                data["version"] = source
                VERSION_TEMPLATE.write_text(
                    json.dumps(data, ensure_ascii=False, indent=2) + "\n",
                    encoding="utf-8",
                )
                print(f"  ✓ docs/version.template.json version → {source}")
                changed += 1
    else:
        print("  ？ docs/version.template.json 不存在，跳过")

    # lib/core/about_info.dart —— kChangelog 首条的 version 必须等于
    # kAppVersionShort（app_version_consistency_test 会断言）；只改版本号，
    # notes/date 仍由人写。首条还是旧版时只改版本不补说明会变成「新版本号 +
    # 旧说明」，所以这里在改动后明确提醒去补一条。
    if ABOUT_INFO.is_file():
        text = ABOUT_INFO.read_text(encoding="utf-8")
        m = _CHANGELOG_FIRST_VERSION_RE.search(text)
        if not m:
            print("  × lib/core/about_info.dart: 找不到 kChangelog 首条 version")
        elif m.group(2) == source:
            print("  = lib/core/about_info.dart 已是目标版本")
        else:
            new_text = (
                text[: m.start(2)] + source + text[m.end(2) :]
            )
            ABOUT_INFO.write_text(new_text, encoding="utf-8")
            print(
                f"  ✓ lib/core/about_info.dart kChangelog 首条 version"
                f" {m.group(2)} → {source}"
            )
            print(
                f"    ！首条的 notes/date 仍是旧版本说明，记得手补一条 v{source} 的更新日志"
            )
            changed += 1
    else:
        print("  ？ lib/core/about_info.dart 不存在，跳过")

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
