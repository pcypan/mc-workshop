"""Wrap tool/localize_smoke.dart as a structured real-machine localize test.

The Dart script runs the *same* core pipeline as the app UI (detect → unpack →
fetch → translate → repack), really downloads mods and really calls the
translation API. This module only spawns it and parses its PHASE/RESULT/ERROR
stdout lines into a CLI-Anything style result dict.
"""
from __future__ import annotations

import subprocess
import time
from pathlib import Path
from typing import Any

from .runtime import PROJECT_ROOT, _executable, _run, _tail

LOCALIZE_SCRIPT = PROJECT_ROOT / "tool" / "localize_smoke.dart"


def _parse_value(raw: str) -> Any:
    """Parse a RESULT key=value token into a Python value."""
    lowered = raw.lower()
    if lowered in ("true", "false"):
        return lowered == "true"
    try:
        return int(raw)
    except ValueError:
        pass
    try:
        return float(raw)
    except ValueError:
        pass
    return raw


def parse_localize_stdout(stdout: str) -> dict[str, Any]:
    """Parse structured PHASE/RESULT/ERROR/WARN lines from the Dart script."""
    phases: list[dict[str, Any]] = []
    result: dict[str, Any] = {}
    errors: list[str] = []
    warnings: list[str] = []
    for line in stdout.splitlines():
        if line.startswith("PHASE "):
            parts = line[6:].split(maxsplit=2)
            if len(parts) >= 2:
                try:
                    ratio = float(parts[1])
                except ValueError:
                    ratio = 0.0
                phases.append({
                    "name": parts[0],
                    "ratio": ratio,
                    "detail": parts[2] if len(parts) > 2 else "",
                })
        elif line.startswith("RESULT "):
            for token in line[7:].split():
                if "=" in token:
                    key, value = token.split("=", 1)
                    result[key] = _parse_value(value)
        elif line.startswith("ERROR "):
            errors.append(line[6:].strip())
        elif line.startswith("WARN "):
            warnings.append(line[5:].strip())

    # Latest phase per name, in first-seen order, so callers get a clean summary.
    names: list[str] = []
    by_name: dict[str, dict[str, Any]] = {}
    for p in phases:
        if p["name"] not in by_name:
            names.append(p["name"])
        by_name[p["name"]] = p
    phase_summary = [by_name[n] for n in names]
    return {
        "phases": phases,
        "phase_summary": phase_summary,
        "result": result,
        "errors": errors,
        "warnings": warnings,
    }


def localize(
    *,
    pack: str | Path,
    data_dir: str | Path | None = None,
    work_dir: str | Path | None = None,
    game_dir: str | Path | None = None,
    skip_fetch: bool = False,
    include_optional: bool = False,
    no_deps: bool = False,
    api_key: str | None = None,
    timeout: int = 1800,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
) -> dict[str, Any]:
    """Run the localize smoke script and return a structured result."""
    pack = Path(pack)
    if not pack.exists():
        return {"success": False, "error": f"整合包不存在: {pack}", "exit_code": None}

    if not LOCALIZE_SCRIPT.is_file():
        return {"success": False, "error": f"未找到脚本: {LOCALIZE_SCRIPT}", "exit_code": None}

    cmd = _executable(dart) + ["run", str(LOCALIZE_SCRIPT), str(pack)]
    if data_dir:
        cmd += ["--data-dir", str(data_dir)]
    if work_dir:
        cmd += ["--work-dir", str(work_dir)]
    if game_dir:
        cmd += ["--game-dir", str(game_dir)]
    if skip_fetch:
        cmd.append("--skip-fetch")
    if include_optional:
        cmd.append("--include-optional")
    if no_deps:
        cmd.append("--no-deps")
    if api_key:
        cmd += ["--api-key", api_key]
    cmd += ["--timeout", str(timeout)]

    started = time.monotonic()
    try:
        completed, duration = _run(cmd, cwd=project_root, timeout=timeout + 120)
        stdout = completed.stdout
        stderr = completed.stderr
        exit_code = completed.returncode
    except subprocess.TimeoutExpired as exc:
        stdout = exc.stdout or ""
        stderr = exc.stderr or ""
        return {
            "success": False,
            "exit_code": None,
            "error": f"harness 等待超时（外层 {timeout + 120}s）",
            "command": cmd,
            "stdout_tail": _tail(stdout.splitlines()),
            "stderr": stderr[-2000:],
            "duration_sec": round(time.monotonic() - started, 2),
        }

    parsed = parse_localize_stdout(stdout)
    result = parsed["result"]
    success = exit_code == 0 and bool(result.get("ok")) and not parsed["errors"]
    diagnosis = parsed["errors"][0] if parsed["errors"] else (
        "重打包产物缺失" if success and not result.get("packedPath") else ""
    )
    return {
        "success": success,
        "exit_code": exit_code,
        "pack": str(pack),
        "result": result,
        "phase_summary": parsed["phase_summary"],
        "phase_count": len(parsed["phases"]),
        "errors": parsed["errors"],
        "warnings": parsed["warnings"],
        "diagnosis": diagnosis,
        "packed_path": result.get("packedPath"),
        "packed_bytes": result.get("packedBytes"),
        "applied_keys": result.get("appliedKeys"),
        "duration_sec": duration,
        "command": cmd,
        "cwd": str(project_root),
        "stdout_tail": _tail(stdout.splitlines()),
        "stderr": stderr[-2000:],
    }
