"""Runtime helpers for the mcworkshop CLI-Anything harness.

The harness does not reimplement testing logic. It wraps the project's existing
real-machine scripts and returns CLI-Anything style structured results:

  * tool/launch_smoke.dart  -- really launches Minecraft, detects the main menu
  * tool/capture_app_ui.py  -- launches the packaged app and captures its window
"""
from __future__ import annotations

import importlib.util
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Callable

PROJECT_ROOT = Path(os.environ.get("MCWORKSHOP_PROJECT_ROOT", r"E:\mc_localizer_flutter"))
DEFAULT_EXE = Path(os.environ.get("MCWORKSHOP_EXE", r"D:\MC 模组工坊\mc_localizer_flutter.exe"))
DEFAULT_MC_DIR = Path(os.environ.get("MCWORKSHOP_MC_DIR", r"D:\PCL2\.minecraft"))
DEFAULT_OUT_DIR = PROJECT_ROOT / "Output"

LAUNCH_SCRIPT = PROJECT_ROOT / "tool" / "launch_smoke.dart"
CAPTURE_SCRIPT = PROJECT_ROOT / "tool" / "capture_app_ui.py"


def _line_after(lines: list[str], prefix: str) -> str | None:
    """Return the text after the last line starting with *prefix*."""
    for line in reversed(lines):
        if line.startswith(prefix):
            return line[len(prefix):].strip()
    return None


def _executable(command: str) -> list[str]:
    """Resolve a command to an argv prefix that Windows can actually spawn."""
    resolved = shutil.which(command) or command
    if resolved.lower().endswith((".bat", ".cmd")):
        return ["cmd.exe", "/c", resolved]
    return [resolved]


def _tail(lines: list[str], count: int = 40) -> list[str]:
    return lines[-count:]


def _first_token_after(lines: list[str], prefix: str) -> str | None:
    """Return the first whitespace-delimited token after *prefix*."""
    text = _line_after(lines, prefix)
    if not text:
        return None
    return text.split()[0]


def _run(cmd: list[str], cwd: Path | None = None, timeout: int | None = None):
    started = time.monotonic()
    completed = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )
    return completed, round(time.monotonic() - started, 2)


def status() -> dict[str, Any]:
    """Report whether the local real-machine test environment is ready."""
    dart = shutil.which("dart")
    checks: dict[str, Any] = {
        "python": {"ok": True, "path": sys.executable, "version": sys.version.split()[0]},
        "dart": {"ok": bool(dart), "path": dart},
        "click": {"ok": importlib.util.find_spec("click") is not None},
        "pillow": {"ok": importlib.util.find_spec("PIL") is not None},
        "project_root": {"ok": PROJECT_ROOT.is_dir(), "path": str(PROJECT_ROOT)},
        "launch_script": {"ok": LAUNCH_SCRIPT.is_file(), "path": str(LAUNCH_SCRIPT)},
        "capture_script": {"ok": CAPTURE_SCRIPT.is_file(), "path": str(CAPTURE_SCRIPT)},
        "installed_exe": {"ok": DEFAULT_EXE.is_file(), "path": str(DEFAULT_EXE)},
        "minecraft_dir": {"ok": DEFAULT_MC_DIR.is_dir(), "path": str(DEFAULT_MC_DIR)},
    }
    critical_launch = ["python", "dart", "project_root", "launch_script", "minecraft_dir"]
    critical_capture = ["python", "pillow", "project_root", "capture_script", "installed_exe"]
    return {
        "ready_for_launch_smoke": all(checks[k]["ok"] for k in critical_launch),
        "ready_for_capture_ui": all(checks[k]["ok"] for k in critical_capture),
        "checks": checks,
    }


def launch_smoke(
    *,
    mc_dir: Path = DEFAULT_MC_DIR,
    instance: str | None = None,
    timeout: int = 180,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
) -> dict[str, Any]:
    """Wrap tool/launch_smoke.dart and parse its real-machine signals."""
    script = project_root / "tool" / "launch_smoke.dart"
    cmd = _executable(dart) + ["run", str(script), str(mc_dir)]
    if instance:
        cmd.append(instance)
    cmd.append(str(timeout))

    if not script.is_file():
        return {
            "success": False,
            "exit_code": None,
            "error": f"未找到启动脚本: {script}",
            "command": cmd,
        }

    try:
        completed, duration = _run(cmd, cwd=project_root, timeout=timeout + 90)
    except subprocess.TimeoutExpired as exc:
        return {
            "success": False,
            "exit_code": None,
            "error": f"harness 等待超时（外层 {timeout + 90}s）",
            "command": cmd,
            "stdout_tail": _tail((exc.stdout or "").splitlines()),
            "stderr": (exc.stderr or "")[-2000:],
        }

    lines = completed.stdout.splitlines()
    reached_menu = any("已进入主菜单" in line for line in lines)
    saw_backend = any("LWJGL：True" in line or "LWJGL:True" in line for line in lines)
    diagnosis = _line_after(lines, "诊断：") or _line_after(lines, "诊断:")
    timeout_line = next((line for line in lines if line.startswith(">>> 超时")), None)
    if timeout_line:
        diagnosis = timeout_line.lstrip("> ").strip()
    crash_report = _line_after(lines, "崩溃报告：") or _line_after(lines, "崩溃报告:")
    if crash_report and crash_report.lower() == "none":
        crash_report = None
    auth_401 = any("InvalidCredentialsException" in line or "Status: 401" in line for line in lines)

    return {
        "success": completed.returncode == 0 and reached_menu,
        "exit_code": completed.returncode,
        "reached_menu": reached_menu,
        "saw_backend": saw_backend,
        "diagnosis": diagnosis,
        "auth_401": auth_401,
        "crash_report": crash_report,
        "duration_sec": duration,
        "command": cmd,
        "cwd": str(project_root),
        "stdout_tail": _tail(lines),
        "stderr": completed.stderr[-2000:],
    }


def _image_size(path: str) -> tuple[int, int] | None:
    try:
        from PIL import Image

        with Image.open(path) as image:
            return image.size
    except Exception:
        return None


def _file_info(path: str | None) -> dict[str, Any] | None:
    if not path:
        return None
    p = Path(path)
    info: dict[str, Any] = {"path": str(p), "exists": p.is_file()}
    if p.is_file():
        info["size_bytes"] = p.stat().st_size
        size = _image_size(str(p))
        if size:
            info["width"], info["height"] = size
    return info


def capture_ui(
    *,
    exe: Path = DEFAULT_EXE,
    out_dir: Path = DEFAULT_OUT_DIR,
    timeout: int = 30,
    python: str | None = None,
    project_root: Path = PROJECT_ROOT,
    keep_open: bool = False,
    close_stale: bool = True,
) -> dict[str, Any]:
    """Wrap tool/capture_app_ui.py and return captured screenshot metadata."""
    script = project_root / "tool" / "capture_app_ui.py"
    cmd = _executable(python or sys.executable) + [
        str(script),
        "--exe", str(exe),
        "--out-dir", str(out_dir),
        "--timeout", str(timeout),
    ]
    if keep_open:
        cmd.append("--keep-open")
    if not close_stale:
        cmd.append("--no-close-stale")
    if not script.is_file():
        return {"success": False, "exit_code": None, "error": f"未找到截图脚本: {script}", "command": cmd}

    try:
        completed, duration = _run(cmd, cwd=project_root, timeout=timeout + 60)
    except subprocess.TimeoutExpired as exc:
        return {
            "success": False,
            "exit_code": None,
            "error": f"harness 等待超时（外层 {timeout + 60}s）",
            "command": cmd,
            "stdout_tail": _tail((exc.stdout or "").splitlines()),
            "stderr": (exc.stderr or "")[-2000:],
        }

    lines = completed.stdout.splitlines()
    window_title = _line_after(lines, "找到窗口:")
    window_rect = _line_after(lines, "窗口矩形:")
    print_window_ok = _line_after(lines, "PrintWindow 返回:")
    grab = _first_token_after(lines, "屏幕抓取已保存:")
    window = _first_token_after(lines, "窗口直取已保存:")
    stale_check = _line_after(lines, "旧实例检查:")
    screen_visibility = _line_after(lines, "屏幕可见性:")

    screenshots = [info for info in (_file_info(grab), _file_info(window)) if info]
    success = (
        completed.returncode == 0
        and bool(screenshots)
        and all(item.get("exists") and item.get("size_bytes", 0) > 0 for item in screenshots)
    )

    screen_visible = None
    if screen_visibility:
        screen_visible = screen_visibility.startswith("可见")
    return {
        "success": success,
        "exit_code": completed.returncode,
        "window_title": window_title,
        "window_rect": window_rect,
        "print_window_ok": print_window_ok,
        "stale_check": stale_check,
        "screen_visible": screen_visible,
        "screen_visibility": screen_visibility,
        "screenshots": screenshots,
        "duration_sec": duration,
        "command": cmd,
        "cwd": str(project_root),
        "stdout_tail": _tail(lines),
        "stderr": completed.stderr[-2000:],
    }
