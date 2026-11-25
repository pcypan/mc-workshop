#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 flutter_secure_storage_windows 打 ATL 兼容补丁（本机精简 VS BuildTools 缺 ATL 时用）。

背景：
  v2.7 起把 API Key 存进 Windows 凭据库，引入了 flutter_secure_storage_windows。
  该插件 C++ 源码 include <atlstr.h>，只用 CA2W / CW2A 两个字符转换类。
  本机 VS 2022 BuildTools 是精简安装，没有 ATL 组件，导致 `flutter build windows`
  报 error C1083: cannot open include file 'atlstr.h'。

做法（不改任何业务代码、不动 pubspec）：
  1. 把 scripts/windows_atl_shim/atlstr.h 拷进 pub cache 的插件 windows/ 目录；
  2. 把插件 cpp 的 `#include <atlstr.h>` 改为 `#include "atlstr.h"`（优先找同目录 shim）。
  这样插件用与 ATL 等价的 Win32 实现完成 UTF-8 <-> UTF-16 转换，凭据库功能不受影响。

幂等：重复执行安全；检测不到目标或已打过补丁时给出提示。
`flutter pub cache repair` / 升级插件版本后需重新执行本脚本。

用法：
  python scripts/patch_secure_storage_atl.py
"""

import os
import shutil
import sys

PLUGIN_DIR = os.path.join(
    os.environ.get("LOCALAPPDATA", os.path.expanduser("~")),
    "Pub",
    "Cache",
    "hosted",
    "pub.dev",
    "flutter_secure_storage_windows-4.1.0",
    "windows",
)
SRC_SHIM = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), "windows_atl_shim", "atlstr.h"
)
CPP = os.path.join(PLUGIN_DIR, "flutter_secure_storage_windows_plugin.cpp")
DST_SHIM = os.path.join(PLUGIN_DIR, "atlstr.h")

OLD_INCLUDE = "#include <atlstr.h>"
NEW_INCLUDE = '#include "atlstr.h"  // local ATL shim (see scripts/patch_secure_storage_atl.py)'


def main():
    if not os.path.isfile(SRC_SHIM):
        print(f"ERROR: shim not found: {SRC_SHIM}")
        return 2
    if not os.path.isfile(CPP):
        print(f"ERROR: plugin source not found: {CPP}")
        print("       plugin version/paths may differ; run flutter pub get first.")
        return 3

    shutil.copyfile(SRC_SHIM, DST_SHIM)
    print(f"copied shim -> {DST_SHIM}")

    with open(CPP, "r", encoding="utf-8") as f:
        text = f.read()

    if NEW_INCLUDE in text:
        print("include already patched; nothing to do.")
        return 0
    if OLD_INCLUDE not in text:
        print("WARNING: expected include line not found; plugin source may have changed.")
        return 4

    text = text.replace(OLD_INCLUDE, NEW_INCLUDE, 1)
    with open(CPP, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    print("patched include in plugin cpp.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
