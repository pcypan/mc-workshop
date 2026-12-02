"""Wrap tool/ui_tour.py as a structured real-machine UI navigation test.

The Python script launches the installed exe, keeps the window open, folds the
sidebar groups, clicks all 23 tab entries by fixed coordinates, captures each
page with PrintWindow, and flags blank or stuck pages. This module only spawns
it and parses its structured stdout into the usual harness result dict.
"""
from __future__ import annotations

import subprocess
import time
from pathlib import Path
from typing import Any

from .localize import _parse_value
from .runtime import DEFAULT_EXE, DEFAULT_OUT_DIR, PROJECT_ROOT, _executable, _run, _tail

TOUR_SCRIPT = PROJECT_ROOT / "tool" / "ui_tour.py"


def parse_tour_stdout(stdout: str) -> dict[str, Any]:
    """Parse WINDOW/DPI_SCALE/SCREEN_VISIBLE/TAB/RESULT/ERROR lines."""
    tabs: list[dict[str, Any]] = []
    summary: dict[str, Any] = {}
    errors: list[str] = []
    screen_visible: bool | None = None
    dpi_scale = 1.0
    window_rect: str | None = None

    for line in stdout.splitlines():
        if line.startswith("TAB "):
            parts = line[4:].split(maxsplit=5)
            if len(parts) >= 5:
                tabs.append({
                    "index": int(parts[0]),
                    "tab": int(parts[1]),
                    "label": parts[2],
                    "status": parts[3],
                    "screenshot": parts[4],
                    "detail": parts[5] if len(parts) > 5 else "",
                })
        elif line.startswith("RESULT "):
            for token in line[7:].split():
                if "=" in token:
                    key, value = token.split("=", 1)
                    summary[key] = _parse_value(value)
        elif line.startswith("ERROR "):
            errors.append(line[6:].strip())
        elif line.startswith("SCREEN_VISIBLE "):
            screen_visible = line[15:].strip().lower() == "true"
        elif line.startswith("DPI_SCALE "):
            try:
                dpi_scale = float(line[10:].strip())
            except ValueError:
                pass
        elif line.startswith("WINDOW "):
            window_rect = line[7:].strip()

    return {
        "tabs": tabs,
        "summary": summary,
        "errors": errors,
        "screen_visible": screen_visible,
        "dpi_scale": dpi_scale,
        "window_rect": window_rect,
    }


def ui_tour(
    *,
    exe: Path = DEFAULT_EXE,
    out_dir: Path | None = None,
    timeout: int = 30,
    settle_ms: int = 500,
    python: str | None = None,
    no_close_stale: bool = False,
    project_root: Path = PROJECT_ROOT,
) -> dict[str, Any]:
    """Run the real GUI tab tour and return a structured result."""
    out_dir = out_dir or (Path(DEFAULT_OUT_DIR) / "ui_tour")
    if not TOUR_SCRIPT.is_file():
        return {"success": False, "exit_code": None, "error": f"未找到脚本: {TOUR_SCRIPT}"}
    if not Path(exe).is_file():
        return {"success": False, "exit_code": None, "error": f"未找到应用: {exe}"}

    cmd = _executable(python or "python") + [
        str(TOUR_SCRIPT),
        "--exe", str(exe),
        "--out-dir", str(out_dir),
        "--timeout", str(timeout),
        "--settle-ms", str(settle_ms),
    ]
    if no_close_stale:
        cmd.append("--no-close-stale")

    started = time.monotonic()
    try:
        completed, duration = _run(cmd, cwd=project_root, timeout=timeout + 23 * settle_ms / 1000 + 90)
        stdout, stderr, exit_code = completed.stdout, completed.stderr, completed.returncode
    except subprocess.TimeoutExpired as exc:
        return {
            "success": False,
            "exit_code": None,
            "error": "harness 等待超时",
            "command": cmd,
            "stdout_tail": _tail((exc.stdout or "").splitlines()),
            "stderr": (exc.stderr or "")[-2000:],
            "duration_sec": round(time.monotonic() - started, 2),
        }

    parsed = parse_tour_stdout(stdout)
    summary = parsed["summary"]
    success = exit_code == 0 and summary.get("failed", 1) == 0 and not parsed["errors"]
    diagnosis = parsed["errors"][0] if parsed["errors"] else ""
    if not diagnosis and summary.get("failed"):
        diagnosis = f"{summary['failed']} 个页签异常（白屏 {summary.get('blank', 0)} / 未切换 {summary.get('stuck', 0)}）"

    return {
        "success": success,
        "exit_code": exit_code,
        "passed": summary.get("passed", 0),
        "failed": summary.get("failed", 0),
        "total": summary.get("total", len(parsed["tabs"])),
        "tabs": parsed["tabs"],
        "summary": summary,
        "screen_visible": parsed["screen_visible"],
        "dpi_scale": parsed["dpi_scale"],
        "window_rect": parsed["window_rect"],
        "screenshots_dir": str(out_dir),
        "diagnosis": diagnosis,
        "errors": parsed["errors"],
        "duration_sec": duration,
        "command": cmd,
        "cwd": str(project_root),
        "stdout_tail": _tail(stdout.splitlines()),
        "stderr": stderr[-2000:],
    }
