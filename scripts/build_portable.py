#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 MC 汉化启动器「免安装便携版」zip（解压即用，配置随文件夹走）。

和 Inno Setup 安装包的区别：
  - 安装包：程序装到 %LOCALAPPDATA%，数据写 %APPDATA%，卸载留 userdata。
  - 便携版：程序 + userdata 全在同一个文件夹，拷到 U 盘 / 任意机器解压即跑，
    数据靠 exe 同级 userdata/config.json 这个「火种」触发 AppConfig 的便携判定。

产物约定（遵守项目长期规则）：
  - 输出 Output/portable/MC汉化启动器_便携版_vX.Y.zip；不同版本并存保留，
    只有同一版本重新构建才覆盖同名 zip。
  - 绝不删除、改写用户现有的 userdata：脚本只在自己生成的 staging 目录里
    创建最小 config.json 火种；已有文件一律保留。
  - API Key 存在 Windows 凭据管理器，不随包迁移，换机后需在设置页重填。

用法：
  python scripts/build_portable.py                 # 完整构建 + 打包
  python scripts/build_portable.py --skip-build    # 复用现有 Release 产物，仅打包
  python scripts/build_portable.py --version 1.4.0 # 显式指定版本号
  python scripts/build_portable.py --no-patch      # 跳过 ATL shim 补丁（已打过时）

脚本只生成便携 zip，不上传网盘、不改动 GitHub version.json。
"""

import argparse
import hashlib
import datetime
import json
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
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
RELEASE = ROOT / "build" / "windows" / "x64" / "runner" / "Release"
PORTABLE_ROOT = ROOT / "Output" / "portable"
EXE_NAME = "mc_localizer_flutter.exe"
ATL_PATCH = ROOT / "scripts" / "patch_secure_storage_atl.py"

SEED_CONFIG = "{}"
README = """MC 汉化启动器 · 便携版
====================

直接双击 mc_localizer_flutter.exe 即可运行，无需安装。

【数据放哪】
所有配置、词库、翻译缓存、失败队列、崩溃日志都写在本文件夹的 userdata\\ 下。
整个文件夹拷到 U 盘或另一台电脑，数据和设置一起带走。
userdata\\config.json 是便携模式的触发标记，请勿删除；删掉后程序会改用
系统 %APPDATA% 存数据，看起来就像「配置丢了」。

【换机注意】
1. API Key 存在 Windows 凭据管理器，出于安全不随文件迁移，请到设置页重新填写。
2. 若原来用的是安装版，可把旧数据目录里的 config.json / glossary.json /
   launcher.json / translation_memory.json / stats.json 拷进本文件夹 userdata\\，
   即可接着用原来的词库和设置（拷入前先关闭程序）。
3. 一键联机所需的 EasyTier 组件已内置在 easytier\\ 目录，首次联机无需下载。
4. Java / 游戏目录路径若与原机不同，到设置页重新扫描或指定即可。

【升级】
下载新版便携包解压到新文件夹，再把旧 userdata\\ 里的上述 json 拷过去即可。
旧版本包请保留，不要删除。
"""


def read_version() -> str:
    """从 pubspec.yaml 读取版本号，去掉 '+build' 后缀。"""
    text = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
    m = re.search(r"^version:\s*([0-9][0-9A-Za-z.+-]*)", text, re.MULTILINE)
    if not m:
        raise RuntimeError("无法从 pubspec.yaml 读取 version")
    return m.group(1).split("+")[0]


def run(cmd, cwd=None):
    print("+ " + " ".join(str(c) for c in cmd), flush=True)
    subprocess.run([str(c) for c in cmd], cwd=cwd, check=True)


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def find_flutter() -> str:
    """定位 flutter 可执行文件。

    Windows 上 Git Bash 的 PATH 对 Python 子进程未必可见，且 `flutter` 在
    cmd 下实际是 flutter.bat；优先探测本机常见位置，再回退 PATH 查找。
    """
    import shutil as _shutil
    found = _shutil.which("flutter")
    if found:
        return found
    for base in (Path("E:/flutter/bin"), Path("C:/flutter/bin"),
                 Path("C:/src/flutter/bin"), Path("D:/flutter/bin")):
        for name in ("flutter.bat", "flutter.exe", "flutter"):
            p = base / name
            if p.is_file():
                return str(p)
    raise RuntimeError("找不到 flutter，请把 flutter/bin 加入 PATH")


def write_build_info():
    """在 Release/data 写构建标记。

    启动时的安装完整性自检会比对 exe 版本与这份标记：覆盖安装若只替换了
    一半文件（旧进程没退、文件被占用），两边对不上就直接提示重装，
    而不是让引擎在窗口消息里 0xc0000005 闪退（见 lib/core/install_integrity.dart）。
    """
    data = RELEASE / "data"
    data.mkdir(parents=True, exist_ok=True)
    payload = {
        "app": read_version(),
        "builtAt": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "channel": "release",
    }
    (data / "build_info.json").write_text(
        json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8"
    )


def build_release(args):
    if not args.no_patch:
        if not ATL_PATCH.is_file():
            raise RuntimeError(f"ATL 补丁脚本不存在: {ATL_PATCH}")
        run([sys.executable, str(ATL_PATCH)], cwd=ROOT)
    run([find_flutter(), "build", "windows", "--release"], cwd=ROOT)
    write_build_info()


def stage(staging: Path):
    """把 Release 产物复制到 staging；userdata 只写火种，不覆盖已有文件。"""
    if not (RELEASE / EXE_NAME).is_file():
        raise RuntimeError(f"Release 产物缺失: {RELEASE / EXE_NAME}")

    # --skip-build 复用旧产物时也要刷新标记，避免标记与 exe 版本脱节。
    write_build_info()

    staging.mkdir(parents=True, exist_ok=True)

    exe = RELEASE / EXE_NAME
    shutil.copy2(exe, staging / exe.name)

    for dll in sorted(RELEASE.glob("*.dll")):
        shutil.copy2(dll, staging / dll.name)

    for json_file in sorted(RELEASE.glob("*.json")):
        if json_file.name == "native_assets.json":
            shutil.copy2(json_file, staging / json_file.name)

    data_src = RELEASE / "data"
    if not data_src.is_dir():
        raise RuntimeError(f"Release data 目录缺失: {data_src}")
    data_dst = staging / "data"
    if data_dst.exists():
        shutil.rmtree(data_dst)
    shutil.copytree(data_src, data_dst)

    # 一键联机内置组件：与 exe 同级，安装版/便携版共用同一份目录结构。
    components_src = ROOT / "components" / "easytier"
    if not components_src.is_dir():
        raise RuntimeError(f"内置联机组件缺失: {components_src}")
    components_dst = staging / "easytier"
    if components_dst.exists():
        shutil.rmtree(components_dst)
    shutil.copytree(components_src, components_dst)
    print(f"+ 内置联机组件: {components_dst}")

    # 授权与第三方声明：与安装版一致放在根目录。
    # 设置页「关于与更新日志」和 README 都指向这里，缺了用户就找不到。
    for doc in ("THIRD_PARTY_DATA.md", "LICENSE"):
        src_doc = ROOT / doc
        if not src_doc.is_file():
            raise RuntimeError(f"授权文档缺失: {src_doc}")
        shutil.copy2(src_doc, staging / doc)
        print(f"+ 授权文档: {doc}")

    userdata = staging / "userdata"
    userdata.mkdir(exist_ok=True)
    seed = userdata / "config.json"
    if not seed.exists():
        seed.write_text(SEED_CONFIG, encoding="utf-8")
        print(f"+ 写入便携火种: {seed}")
    else:
        print(f"= 保留已有 config.json: {seed}")

    readme = userdata / "README.txt"
    if not readme.exists():
        readme.write_text(README, encoding="utf-8")


def make_zip(staging: Path, zip_path: Path, top_dir: str):
    """打成 zip；同版本覆盖同名文件，不同版本并存。"""
    PORTABLE_ROOT.mkdir(parents=True, exist_ok=True)
    if zip_path.exists():
        print(f"= 同版本覆盖: {zip_path}")
        zip_path.unlink()
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as zf:
        for path in sorted(staging.rglob("*")):
            if path.is_file():
                arc = f"{top_dir}/{path.relative_to(staging).as_posix()}"
                zf.write(path, arc)


# Flutter 资产目录里「合法」的文件名都是人写的（皮肤 png、词库 json、SOURCES.md 等）。
# 构建目录积灰产生的是另一类：0 字节的残留、以及 6~10 位十六进制哈希名副本
# （如 147f20e5 / c349c4b4）。后者是真文件的重复——43 版就多带了 3 份 3.9 MB 的
# CFPA 词库副本 + 3 份 brand.png 副本，压缩后多出 3.59 MB，只查 0 字节会漏掉它们。
_HEX_NAME_RE = re.compile(r"^[0-9a-f]{6,10}$")


def find_asset_junk(assets_dir: Path):
    """扫描 flutter_assets，返回 [(path, 原因)] 垃圾清单。

    只认两种判断依据，都足够明确、不会误伤正常文件：
      1. 0 字节文件 —— Flutter 打包不会产出空资产；
      2. 无扩展名的 6~10 位十六进制文件名 —— 构建残留的哈希名副本。
    正常资产一定带扩展名（.png/.json/.md/.jar），或是有意义的名字（NOTICES.Z
    其实是 106477 字节的压缩文本，带扩展名，不受影响）。
    """
    junk = []
    if not assets_dir.is_dir():
        return junk
    for path in assets_dir.rglob("*"):
        if not path.is_file():
            continue
        try:
            size = path.stat().st_size
        except OSError:
            continue
        if size == 0:
            junk.append((path, "0 字节"))
            continue
        if _HEX_NAME_RE.match(path.name):
            junk.append((path, "哈希名副本"))
    return junk


def check_assets_clean(skip: bool) -> None:
    r"""打包前校验构建产物里没有资产垃圾，有则中止。

    为什么查 Release/data/flutter_assets 而不是查 staging 或 zip：安装包
    （build_installer.iss 的 `Source: ...\Release\data\*`）和便携版（stage()
    的 copytree）取的是同一份文件，查这一处等于两条打包路径一起拦住。
    """
    if skip:
        print("！已跳过资产清洁度校验（--skip-asset-check）")
        return
    assets = RELEASE / "data" / "flutter_assets"
    if not assets.is_dir():
        raise RuntimeError(f"资产目录缺失，无法校验: {assets}")
    junk = find_asset_junk(assets)
    if not junk:
        total = sum(1 for _ in assets.rglob("*") if _.is_file())
        print(f"+ 资产清洁度校验通过（{total} 个文件，无 0 字节 / 无哈希名副本）")
        return

    zero = [j for j in junk if j[1] == "0 字节"]
    dup = [j for j in junk if j[1] == "哈希名副本"]
    wasted = sum(p.stat().st_size for p, _ in dup)
    lines = [f"构建产物含 {len(junk)} 个资产垃圾文件："]
    if zero:
        lines.append(f"  0 字节文件 {len(zero)} 个")
        for p, _ in zero[:5]:
            lines.append(f"    {p.relative_to(ROOT).as_posix()}")
        if len(zero) > 5:
            lines.append(f"    …… 另有 {len(zero) - 5} 个")
    if dup:
        lines.append(
            f"  哈希名副本 {len(dup)} 个（合计 {wasted} 字节，"
            f"约 {wasted / 1024 / 1024:.2f} MiB）"
        )
        for p, _ in dup[:5]:
            lines.append(
                f"    {p.relative_to(ROOT).as_posix()}  ({p.stat().st_size} 字节)"
            )
        if len(dup) > 5:
            lines.append(f"    …… 另有 {len(dup) - 5} 个")
    lines.append("")
    lines.append(
        "这些是历史构建在 build/ 里留下的残留，会被原样打进安装包与便携版。"
    )
    lines.append(
        "处理：删掉 build/windows/x64/runner/Release/data/flutter_assets 下的上述"
        "文件后重跑；确认无害时可用 --skip-asset-check 绕过。"
    )
    raise RuntimeError("\n".join(lines))


def check_version_consistency() -> None:
    """打包前校验版本号各处一致，不一致直接中止。

    版本号散落在 pubspec / app_config / build_installer.iss / version.template.json
    四处，人工同步必然有漏。漏一处的后果是装出来的包「exe 一个版本、data 标记
    另一个版本」，启动自检弹不一致提示；或者新版装上了却仍提示有更新。
    这里在打包第一步就拦住，比装完再排查便宜得多（见 scripts/version_sync.py）。
    """
    script = ROOT / "scripts" / "version_sync.py"
    if not script.is_file():
        print("！缺少 scripts/version_sync.py，跳过版本一致性校验")
        return
    result = subprocess.run([sys.executable, str(script), "--check"], check=False)
    if result.returncode != 0:
        raise RuntimeError(
            "版本号不一致，已中止打包。先运行 "
            "`python scripts/version_sync.py --apply` 统一到 pubspec.yaml。"
        )


def main() -> int:
    ap = argparse.ArgumentParser(description="生成 MC 汉化启动器免安装便携版 zip")
    ap.add_argument("--version", help="版本号，缺省读 pubspec.yaml")
    ap.add_argument("--skip-build", action="store_true", help="复用现有 Release 产物")
    ap.add_argument("--no-patch", action="store_true", help="跳过 ATL shim 补丁")
    ap.add_argument(
        "--skip-version-check",
        action="store_true",
        help="跳过版本一致性校验（仅在明确知道要打旧版时用）",
    )
    ap.add_argument(
        "--skip-asset-check",
        action="store_true",
        help="跳过资产清洁度校验（仅在确认哈希名文件是正常资产时用）",
    )
    args = ap.parse_args()

    if not args.skip_version_check:
        check_version_consistency()

    version = args.version or read_version()
    top_dir = f"MC汉化启动器_便携版_v{version}"
    # staging 用系统临时目录下的唯一子目录：每次打包都是全新路径，
    # 不必再去删旧的 staging（既避免触发批量删除保护，也保证不带入上一次的残留文件）。
    staging = Path(tempfile.gettempdir()) / f"mc_portable_{version}_{int(time.time())}"
    zip_path = PORTABLE_ROOT / f"{top_dir}.zip"

    print(f"== 便携版 v{version} ==")
    if not args.skip_build:
        build_release(args)
    # 校验放在构建之后、打包之前：--skip-build 复用旧产物时同样生效。
    check_assets_clean(args.skip_asset_check)
    stage(staging)
    make_zip(staging, zip_path, top_dir)

    size = zip_path.stat().st_size
    print(f"OK  {zip_path}")
    print(f"    {size} bytes ({size / 1024 / 1024:.2f} MiB)")
    print(f"    sha256 {sha256(zip_path)}")
    print("提示：脚本未上传网盘、未同步 version.json。")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.CalledProcessError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
