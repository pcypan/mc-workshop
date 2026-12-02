"""Wrappers for the project's existing Dart diagnostic probes.

These commands read real project state without launching the game, which makes
them useful as fast pre-flight checks inside the harness.
"""
from __future__ import annotations

import re
import subprocess
from pathlib import Path
from typing import Any

from .localize import parse_localize_stdout
from .runtime import PROJECT_ROOT, _executable, _run, _tail

PROBE_DIR = PROJECT_ROOT / "tool"


def _run_probe(
    script_name: str,
    args: list[str],
    *,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
    timeout: int = 120,
) -> dict[str, Any]:
    script = Path(project_root) / "tool" / script_name
    cmd = _executable(dart) + ["run", str(script)] + args
    if not script.is_file():
        return {"success": False, "exit_code": None, "error": f"未找到探针脚本: {script}", "command": cmd}
    try:
        completed, duration = _run(cmd, cwd=Path(project_root), timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        return {
            "success": False,
            "exit_code": None,
            "error": f"探针超时（{timeout}s）",
            "command": cmd,
            "stdout_tail": _tail((exc.stdout or "").splitlines()),
            "stderr": (exc.stderr or "")[-2000:],
        }
    lines = completed.stdout.splitlines()
    return {
        "success": completed.returncode == 0,
        "exit_code": completed.returncode,
        "duration_sec": duration,
        "command": cmd,
        "cwd": str(project_root),
        "stdout": completed.stdout,
        "stdout_tail": _tail(lines, 80),
        "stderr": completed.stderr[-2000:],
        "lines": lines,
    }


def _parse_translation(lines: list[str]) -> dict[str, Any]:
    cases: list[dict[str, str]] = []
    current: dict[str, str] | None = None
    for line in lines:
        match = re.match(r"^\[(.+)\]$", line.strip())
        if match:
            if current:
                cases.append(current)
            current = {"label": match.group(1)}
            continue
        if current is None:
            continue
        for key, prefix in (("source", "原文:"), ("output", "产出:"), ("verdict", "判定:")):
            if line.strip().startswith(prefix):
                current[key] = line.strip()[len(prefix):].strip()
    if current:
        cases.append(current)

    leaked = 0
    total = 0
    for line in lines:
        match = re.search(r"合计仍被当作译文的样例：(\d+)\s*/\s*(\d+)", line)
        if match:
            leaked, total = int(match.group(1)), int(match.group(2))

    injection = next((line.strip() for line in lines if "注入尝试产出:" in line), None)
    return {
        "cases": cases,
        "case_count": len(cases) or total,
        "leaked": leaked,
        "injection_gate": injection,
    }


def probe_translation(
    *,
    glossary: str | None = None,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
    timeout: int = 120,
) -> dict[str, Any]:
    """Run tool/probe_translation.dart and parse per-case verdicts."""
    args = [glossary] if glossary else []
    result = _run_probe("probe_translation.dart", args, dart=dart, project_root=project_root, timeout=timeout)
    if "lines" in result:
        result["parsed"] = _parse_translation(result.pop("lines"))
        result.pop("stdout", None)
    return result


def _parse_compose(lines: list[str]) -> dict[str, Any]:
    fuzzy = pending = multi = 0
    for line in lines:
        match = re.search(r"模糊预填\s*(\d+)\s*条，其中多词原文\s*(\d+)\s*条", line)
        if match:
            fuzzy, multi = int(match.group(1)), int(match.group(2))
        match = re.search(r"待译\s*(\d+)\s*条", line)
        if match:
            pending = int(match.group(1))
    combinations = [
        line.strip()
        for line in lines
        if re.match(r"^\s*\d+\s*×", line)
    ][:10]
    examples = [
        line.strip()
        for line in lines
        if line.startswith("  ") and "→" in line and "×" not in line
    ][:20]
    return {
        "fuzzy_filled": fuzzy,
        "multiword_fuzzy": multi,
        "pending": pending,
        "top_combinations": combinations,
        "examples": examples,
    }


def probe_compose(
    *,
    corpus: str,
    glossary: str | None = None,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
    timeout: int = 120,
) -> dict[str, Any]:
    """Run tool/probe_compose.dart and parse fuzzy composition stats."""
    result = _run_probe(
        "probe_compose.dart",
        [corpus] + ([glossary] if glossary else []),
        dart=dart,
        project_root=project_root,
        timeout=timeout,
    )
    if "lines" in result:
        result["parsed"] = _parse_compose(result.pop("lines"))
        result.pop("stdout", None)
    return result


def _parse_launch_plan(lines: list[str]) -> dict[str, Any]:
    instances: list[dict[str, Any]] = []
    section: str | None = None
    javas: list[str] = []
    java_count = 0
    picked_java: str | None = None
    required_java: str | None = None
    main_class: str | None = None
    missing: list[str] = []
    warnings: list[str] = []
    ready = False

    for line in lines:
        stripped = line.strip()
        if stripped in {"== 目录 ==", "== 实例 ==", "== Java 探测 ==", "== 启动计划 =="} or stripped.startswith("== 启动计划（"):
            section = stripped
            continue
        if section == "== 实例 ==" and stripped.startswith("- "):
            parts = [p.strip() for p in stripped[2:].split("|")]
            if len(parts) >= 5:
                instances.append(
                    {
                        "id": parts[0],
                        "loader": parts[1],
                        "mc_version": parts[2].replace("MC ", "", 1),
                        "java": parts[3],
                        "assets": parts[4],
                        "raw": stripped[2:],
                    }
                )
        if section == "== Java 探测 ==":
            if stripped.startswith("- "):
                javas.append(stripped[2:])
            match = re.match(r"共\s*(\d+)\s*个", stripped)
            if match:
                java_count = int(match.group(1))
        match = re.match(r"需要 Java\s*(\S+)\s*→\s*(.+)", stripped)
        if match:
            required_java, picked_java = match.group(1), match.group(2)
        if stripped.startswith("主类:"):
            main_class = stripped[3:].strip()
        if stripped.startswith("缺失文件:"):
            missing = []
        elif stripped.startswith("MISS "):
            missing.append(stripped[5:])
        if stripped.startswith("警告:"):
            warnings = []
        elif stripped.startswith("! "):
            warnings.append(stripped[2:])
        if stripped.startswith("ready="):
            ready = stripped.split("=", 1)[1].strip().lower() == "true"

    return {
        "instances": instances,
        "java_runtimes": javas,
        "java_count": java_count,
        "required_java": required_java,
        "picked_java": picked_java,
        "main_class": main_class,
        "missing_files": missing,
        "warnings": warnings,
        "ready": ready,
    }


def probe_install(
    *,
    pack: str | Path,
    data_dir: str | Path | None = None,
    work_dir: str | Path | None = None,
    game_dir: str | Path | None = None,
    include_optional: bool = False,
    no_deps: bool = False,
    dry_run: bool = False,
    cf_api_key: str | None = None,
    timeout: int = 1800,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
) -> dict[str, Any]:
    """Run tool/install_probe.dart: detect → unpack → PCL-style resource fetch."""
    pack = Path(pack)
    if not pack.exists():
        return {"success": False, "exit_code": None, "error": f"整合包不存在: {pack}"}
    script = Path(project_root) / "tool" / "install_probe.dart"
    if not script.is_file():
        return {"success": False, "exit_code": None, "error": f"未找到探针脚本: {script}"}

    cmd = _executable(dart) + ["run", str(script), str(pack)]
    if data_dir:
        cmd += ["--data-dir", str(data_dir)]
    if work_dir:
        cmd += ["--work-dir", str(work_dir)]
    if game_dir:
        cmd += ["--game-dir", str(game_dir)]
    if include_optional:
        cmd.append("--include-optional")
    if no_deps:
        cmd.append("--no-deps")
    if dry_run:
        cmd.append("--dry-run")
    cmd += ["--timeout", str(timeout)]
    # Key 不写进报告：命令回显必须脱敏。
    safe_cmd = list(cmd)
    if cf_api_key and cf_api_key.strip():
        cmd += ["--cf-api-key", cf_api_key.strip()]
        safe_cmd += ["--cf-api-key", "***"]

    try:
        completed, duration = _run(cmd, cwd=Path(project_root), timeout=timeout + 120)
        stdout, stderr, exit_code = completed.stdout, completed.stderr, completed.returncode
    except subprocess.TimeoutExpired as exc:
        return {
            "success": False,
            "exit_code": None,
            "error": f"harness 等待超时（外层 {timeout + 120}s）",
            "command": safe_cmd,
            "stdout_tail": _tail((exc.stdout or "").splitlines()),
            "stderr": (exc.stderr or "")[-2000:],
        }

    parsed = parse_localize_stdout(stdout)
    result = parsed["result"]
    success = exit_code == 0 and bool(result.get("ok")) and not parsed["errors"]
    diagnosis = parsed["errors"][0] if parsed["errors"] else ""
    if success and result.get("unresolved", 0):
        diagnosis = (
            f"{result['unresolved']} 个 Mod 直链解析失败；"
            "手动下载链接见 warnings"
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
        "duration_sec": duration,
        "command": safe_cmd,
        "cwd": str(project_root),
        "stdout_tail": _tail(stdout.splitlines()),
        "stderr": stderr[-2000:],
    }


def probe_launch_plan(
    *,
    mc_dir: str | None = None,
    instance: str | None = None,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
    timeout: int = 120,
) -> dict[str, Any]:
    """Run tool/launch_plan_probe.dart without launching the game."""
    args: list[str] = []
    if mc_dir:
        args.append(mc_dir)
    if instance:
        if not args:
            args.append("")
        args.append(instance)
    result = _run_probe(
        "launch_plan_probe.dart",
        args,
        dart=dart,
        project_root=project_root,
        timeout=timeout,
    )
    if "lines" in result:
        result["parsed"] = _parse_launch_plan(result.pop("lines"))
        result.pop("stdout", None)
    return result
