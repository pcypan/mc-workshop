"""Screenshot baselines and multi-instance batch runs."""
from __future__ import annotations

import hashlib
import json
import shutil
from datetime import datetime
from pathlib import Path
from typing import Any

from .probes import probe_launch_plan
from .runtime import DEFAULT_MC_DIR, DEFAULT_OUT_DIR, PROJECT_ROOT, launch_smoke

BASELINE_DIR = DEFAULT_OUT_DIR / "baselines"


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def list_baselines() -> dict[str, Any]:
    BASELINE_DIR.mkdir(parents=True, exist_ok=True)
    items = []
    for image in sorted(BASELINE_DIR.glob("*.png")):
        meta_file = image.with_suffix(".json")
        meta = json.loads(meta_file.read_text(encoding="utf-8")) if meta_file.is_file() else {}
        items.append(
            {
                "name": image.stem,
                "path": str(image),
                "size_bytes": image.stat().st_size,
                "sha256": meta.get("sha256"),
                "created_at": meta.get("created_at"),
            }
        )
    return {"success": True, "count": len(items), "baselines": items}


def save_baseline(*, name: str, source: str | Path, note: str = "") -> dict[str, Any]:
    src = Path(source)
    if not src.is_file():
        return {"success": False, "error": f"截图不存在: {src}"}
    BASELINE_DIR.mkdir(parents=True, exist_ok=True)
    target = BASELINE_DIR / f"{name}.png"
    shutil.copy2(src, target)
    meta = {
        "name": name,
        "source": str(src),
        "note": note,
        "sha256": _sha256(target),
        "size_bytes": target.stat().st_size,
        "created_at": datetime.now().isoformat(timespec="seconds"),
    }
    target.with_suffix(".json").write_text(json.dumps(meta, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"success": True, "baseline": meta}


def compare_baseline(
    *,
    name: str,
    source: str | Path,
    threshold: float = 0.02,
    update: bool = False,
) -> dict[str, Any]:
    """Compare a screenshot with the saved baseline; optionally refresh it."""
    from PIL import Image, ImageChops

    src = Path(source)
    baseline = BASELINE_DIR / f"{name}.png"
    if not src.is_file():
        return {"success": False, "error": f"截图不存在: {src}"}
    if not baseline.is_file():
        return {"success": False, "error": f"基线不存在: {baseline}（先跑 baseline save）"}

    with Image.open(src) as current_image, Image.open(baseline) as baseline_image:
        current = current_image.convert("RGB")
        reference = baseline_image.convert("RGB")
        size_match = current.size == reference.size
        if size_match:
            diff = ImageChops.difference(current, reference).convert("L")
            histogram = diff.histogram()
            pixels = current.width * current.height
            cut = int(threshold * 255)
            changed = sum(histogram[cut + 1:])
            diff_ratio = round(changed / pixels, 6)
            mean_diff = round(sum(index * count for index, count in enumerate(histogram)) / pixels, 4)
            bbox = diff.getbbox()
            bounding_box = list(bbox) if bbox else None
        else:
            diff_ratio, mean_diff, bounding_box = 1.0, None, None

    result = {
        "success": True,
        "baseline": str(baseline),
        "source": str(src),
        "size_match": size_match,
        "threshold": threshold,
        "diff_ratio": diff_ratio,
        "mean_diff": mean_diff,
        "changed_bbox": bounding_box,
        "passed": diff_ratio <= threshold,
    }
    if update and not result["passed"]:
        refreshed = save_baseline(name=name, source=src, note=f"updated at {datetime.now().isoformat(timespec='seconds')}")
        result["baseline_updated"] = bool(refreshed.get("success"))
    return result


def batch_launch(
    *,
    mc_dir: str | Path = DEFAULT_MC_DIR,
    instances: list[str] | None = None,
    timeout: int = 180,
    dart: str = "dart",
    project_root: Path = PROJECT_ROOT,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Run launch-smoke across several instances, or preview the matrix."""
    mc_dir = Path(mc_dir)
    if instances:
        targets = instances
    else:
        probe = probe_launch_plan(mc_dir=str(mc_dir), dart=dart, project_root=project_root)
        if not probe.get("success"):
            return {"success": False, "error": "扫描实例失败", "probe": probe}
        targets = [item["id"].split("|")[0].strip() for item in probe["parsed"]["instances"]]

    if dry_run:
        return {
            "success": True,
            "dry_run": True,
            "mc_dir": str(mc_dir),
            "instances": targets,
            "count": len(targets),
            "plan": [
                {
                    "instance": instance,
                    "command": ["dart", "run", "tool/launch_smoke.dart", str(mc_dir), instance, str(timeout)],
                }
                for instance in targets
            ],
        }

    results: list[dict[str, Any]] = []
    for instance in targets:
        outcome = launch_smoke(
            mc_dir=mc_dir,
            instance=instance,
            timeout=timeout,
            dart=dart,
            project_root=project_root,
        )
        results.append(
            {
                "instance": instance,
                "success": outcome.get("success", False),
                "exit_code": outcome.get("exit_code"),
                "diagnosis": outcome.get("diagnosis"),
                "duration_sec": outcome.get("duration_sec"),
            }
        )
    passed = sum(1 for item in results if item["success"])
    return {
        "success": passed == len(results),
        "mc_dir": str(mc_dir),
        "count": len(results),
        "passed": passed,
        "failed": len(results) - passed,
        "results": results,
    }
