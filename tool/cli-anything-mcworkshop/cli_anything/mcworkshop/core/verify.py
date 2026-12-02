"""One-command real-machine verification pipeline.

Chains the harness' existing single-purpose commands into a single run with a
unified PASS/FAIL verdict and a single archived report:

    status -> probe launch-plan -> capture-ui -> baseline compare
           -> ui templates -> launch-smoke -> report

This module never reimplements the underlying checks; it only orchestrates
them and collects their structured results.
"""
from __future__ import annotations

import json
import time
from datetime import datetime
from pathlib import Path
from typing import Any, Callable

from .baseline import compare_baseline
from .diagnostics import archive_report, classify_overall
from .localize import localize
from .probes import probe_launch_plan
from .runtime import (
    DEFAULT_EXE,
    DEFAULT_MC_DIR,
    DEFAULT_OUT_DIR,
    PROJECT_ROOT,
    capture_ui,
    launch_smoke,
    status,
)
from .ui import list_templates

STAGE_ORDER = [
    "status",
    "probe_launch_plan",
    "capture_ui",
    "baseline",
    "ui_templates",
    "launch_smoke",
    "report",
]


def _stage(
    name: str,
    run: Callable[[], dict[str, Any]],
    *,
    optional: bool = False,
    predicate: Callable[[dict[str, Any]], bool] | None = None,
) -> tuple[dict[str, Any], dict[str, Any] | None]:
    """Run one stage, never letting an exception abort the whole pipeline."""
    started = time.monotonic()
    try:
        data = run()
        success = predicate(data) if predicate else bool(data.get("success"))
        error = data.get("error")
    except Exception as exc:  # noqa: BLE001 - a failed stage must be reported
        data, success, error = {"error": str(exc)}, False, str(exc)
    result = {
        "name": name,
        "success": success,
        "optional": optional,
        "duration_sec": round(time.monotonic() - started, 2),
        "error": error,
    }
    return result, data


def verify(
    *,
    exe: Path = DEFAULT_EXE,
    out_dir: Path = DEFAULT_OUT_DIR,
    run_dir: Path | None = None,
    mc_dir: Path = DEFAULT_MC_DIR,
    instance: str | None = None,
    timeout: int = 180,
    capture_timeout: int = 45,
    baseline_name: str | None = None,
    baseline_threshold: float = 0.02,
    skip_launch: bool = False,
    skip_probe: bool = False,
    localize_pack: str | None = None,
    localize_work_dir: str | None = None,
    localize_data_dir: str | None = None,
    localize_skip_fetch: bool = False,
    localize_timeout: int = 1800,
    dart: str = "dart",
    python: str | None = None,
    project_root: Path = PROJECT_ROOT,
    close_stale: bool = True,
) -> dict[str, Any]:
    """Run the full real-machine pipeline and return a single structured result."""
    started = time.monotonic()
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    artifacts = Path(run_dir) if run_dir else Path(out_dir) / "verify" / stamp
    artifacts.mkdir(parents=True, exist_ok=True)

    stages: list[dict[str, Any]] = []
    results: dict[str, dict[str, Any]] = {}

    def record(name: str, run: Callable[[], dict[str, Any]], **kwargs: Any) -> dict[str, Any] | None:
        stage, data = _stage(name, run, **kwargs)
        stages.append(stage)
        if data is not None:
            results[name] = data
            (artifacts / f"{name}.json").write_text(
                json.dumps(data, ensure_ascii=False, indent=2, default=str),
                encoding="utf-8",
            )
            stage["artifact"] = str(artifacts / f"{name}.json")
        return data

    status_data = record(
        "status",
        status,
        predicate=lambda data: bool(
            data.get("ready_for_capture_ui") and data.get("ready_for_launch_smoke")
        ),
    )
    env_ok = bool(status_data and status_data.get("ready_for_capture_ui"))

    probe_data = None
    if not skip_probe:
        probe_data = record(
            "probe_launch_plan",
            lambda: probe_launch_plan(mc_dir=str(mc_dir), instance=instance, dart=dart),
            optional=True,
        )

    capture_data = None
    if env_ok:
        capture_data = record(
            "capture_ui",
            lambda: capture_ui(
                exe=exe,
                out_dir=artifacts,
                timeout=capture_timeout,
                python=python,
                project_root=project_root,
                close_stale=close_stale,
            ),
        )
    else:
        stages.append(
            {
                "name": "capture_ui",
                "success": False,
                "optional": False,
                "error": "环境检查未通过，跳过截图",
                "duration_sec": 0,
            }
        )

    baseline_data = None
    if baseline_name and capture_data and capture_data.get("success"):
        main_shot = next(
            (
                Path(item["path"])
                for item in capture_data.get("screenshots", [])
                if "界面截图" in item["path"]
            ),
            None,
        )
        if main_shot:
            baseline_data = record(
                "baseline",
                lambda: compare_baseline(
                    name=baseline_name,
                    source=main_shot,
                    threshold=baseline_threshold,
                ),
                optional=True,
                predicate=lambda data: bool(data.get("success") and data.get("passed")),
            )

    templates_data = record("ui_templates", list_templates, optional=True)

    launch_data = None
    if not skip_launch:
        launch_data = record(
            "launch_smoke",
            lambda: launch_smoke(
                mc_dir=mc_dir,
                instance=instance,
                timeout=timeout,
                dart=dart,
                project_root=project_root,
            ),
        )

    localize_data = None
    if localize_pack:
        localize_data = record(
            "localize",
            lambda: localize(
                pack=localize_pack,
                work_dir=localize_work_dir,
                data_dir=localize_data_dir,
                skip_fetch=localize_skip_fetch,
                timeout=localize_timeout,
                dart=dart,
                project_root=project_root,
            ),
            optional=True,
        )

    report_data = archive_report(
        out_dir=artifacts,
        launch=launch_data,
        capture=capture_data,
        probe=probe_data,
        localize=localize_data,
        meta={
            "instance": instance,
            "mc_dir": str(mc_dir),
            "exe": str(exe),
            "mode": "verify",
            "skipped_launch": skip_launch,
            "skipped_probe": skip_probe,
            "localize_pack": localize_pack,
        },
        stages=stages,
    )
    stages.append(
        {
            "name": "report",
            "success": True,
            "optional": False,
            "duration_sec": 0,
            "artifact": report_data["report"],
        }
    )
    (artifacts / "report.json").write_text(
        json.dumps(report_data, ensure_ascii=False, indent=2, default=str),
        encoding="utf-8",
    )

    overall = classify_overall(
        launch=launch_data,
        capture=capture_data,
        probe=probe_data,
        localize=localize_data,
        stages=stages,
    )
    failed = [stage["name"] for stage in stages if not stage["success"] and not stage.get("optional")]
    optional_failed = [stage["name"] for stage in stages if not stage["success"] and stage.get("optional")]
    passed = not failed
    return {
        "success": passed,
        "passed": passed,
        "failed_stages": failed,
        "optional_failed_stages": optional_failed,
        "overall": overall,
        "stages": stages,
        "report": report_data["report"],
        "results_json": report_data["results_json"],
        "artifacts": str(artifacts),
        "duration_sec": round(time.monotonic() - started, 2),
    }
