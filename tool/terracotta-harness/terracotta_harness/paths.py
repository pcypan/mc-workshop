"""路径解析：陶瓦安装位置、.minecraft、实例目录。"""

from __future__ import annotations

import os
from pathlib import Path

# 本机默认位置（与 tool/mp_harness_terracotta.dart 保持一致）
DEFAULT_ROOT = Path(
    r"E:\mc_localizer_flutter\Output\terracotta_test\pclproto"
    r"\PCL.Proto_0.11.3_windows_x64"
)
EXE_NAME = "PCL.Proto.exe"
DEFAULT_INSTANCE = "26.3"


def resolve_root(root: str | None = None) -> Path:
    """定位陶瓦根目录；显式传入优先，其次环境变量，最后默认路径。"""
    if root:
        return Path(root).expanduser().resolve()
    env = os.environ.get("TERRACOTTA_ROOT", "").strip()
    if env:
        return Path(env).expanduser().resolve()
    return DEFAULT_ROOT


def exe_path(root: Path) -> Path:
    return root / EXE_NAME


def mc_dir(root: Path) -> Path:
    return root / ".minecraft"


def instance_dir(root: Path, instance: str = DEFAULT_INSTANCE) -> Path:
    return mc_dir(root) / "versions" / instance


def latest_log(root: Path, instance: str = DEFAULT_INSTANCE) -> Path:
    return instance_dir(root, instance) / "logs" / "latest.log"


def game_log(root: Path, instance: str = DEFAULT_INSTANCE) -> Path:
    """整合包/实例有时把日志写在 .minecraft/logs 下，两处都查。"""
    return mc_dir(root) / "logs" / "latest.log"


def list_instances(root: Path) -> list[str]:
    versions = mc_dir(root) / "versions"
    if not versions.is_dir():
        return []
    return sorted(
        p.name for p in versions.iterdir() if p.is_dir() and (p / f"{p.name}.json").exists()
    )


def list_saves(root: Path, instance: str = DEFAULT_INSTANCE) -> list[str]:
    saves = instance_dir(root, instance) / "saves"
    if not saves.is_dir():
        return []
    return sorted(p.name for p in saves.iterdir() if p.is_dir())
