"""MacroCLI-backed real GUI automation for the MC Mod Workshop window.

The harness generates small YAML macros and executes them through
`cli-anything-macrocli`, so the installed macrocli backends (visual_anchor /
gui_macro) remain the single source of truth for clicking and typing.
"""
from __future__ import annotations

import json
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

from .runtime import _executable, _run, _tail

PACKAGE_ROOT = Path(__file__).resolve().parents[3]
MACRO_ROOT = PACKAGE_ROOT / "macros"
TEMPLATE_DIR = MACRO_ROOT / "templates"
GENERATED_DIR = MACRO_ROOT / "generated"


VENV_MACROCLI_DIR = PACKAGE_ROOT / ".venv-macrocli" / "Scripts"


def macrocli_path() -> str | None:
    # Prefer the bundled Python 3.12 venv: the system Python 3.14 alpha has a
    # broken numpy C-extension and crashes the visual_anchor backend.
    candidates = sorted(VENV_MACROCLI_DIR.glob("cli-anything-macrocli.*"))
    if candidates:
        return str(candidates[0])
    found = shutil.which("cli-anything-macrocli")
    if found:
        return found
    fallback = Path("D:/python/Scripts/cli-anything-macrocli.exe")
    return str(fallback) if fallback.is_file() else None


def list_templates() -> dict[str, Any]:
    TEMPLATE_DIR.mkdir(parents=True, exist_ok=True)
    items = [
        {"name": path.stem, "path": str(path), "size_bytes": path.stat().st_size}
        for path in sorted(TEMPLATE_DIR.glob("*.png"))
    ]
    return {"success": True, "templates": items, "count": len(items)}


def add_template(*, name: str, source: str | Path, box: tuple[int, int, int, int]) -> dict[str, Any]:
    """Crop a UI template from an existing screenshot."""
    from PIL import Image

    TEMPLATE_DIR.mkdir(parents=True, exist_ok=True)
    src = Path(source)
    if not src.is_file():
        return {"success": False, "error": f"截图不存在: {src}"}
    target = TEMPLATE_DIR / f"{name}.png"
    with Image.open(src) as image:
        crop = image.crop(box)
        crop.save(target)
    return {
        "success": True,
        "name": name,
        "path": str(target),
        "box": list(box),
        "size": list(crop.size),
    }


def _parse_macrocli_output(stdout: str) -> dict[str, Any]:
    decoder = json.JSONDecoder()
    candidates: list[dict[str, Any]] = []
    for index, char in enumerate(stdout):
        if char != "{":
            continue
        try:
            value, _ = decoder.raw_decode(stdout[index:])
        except json.JSONDecodeError:
            continue
        if isinstance(value, dict):
            candidates.append(value)
    if not candidates:
        return {"success": False, "error": "macrocli 未返回 JSON", "stdout_tail": _tail(stdout.splitlines())}
    return candidates[-1]


def run_yaml(*, macro_file: str | Path, params: list[str] | None = None, dry_run: bool = False) -> dict[str, Any]:
    """Run any macro YAML through macrocli and return its structured result."""
    macrocli = macrocli_path()
    if not macrocli:
        return {"success": False, "error": "未找到 cli-anything-macrocli；请安装 macrocli harness"}
    path = Path(macro_file)
    if not path.is_file():
        return {"success": False, "error": f"宏文件不存在: {path}"}
    cmd = _executable(macrocli) + ["--json"]
    if dry_run:
        cmd.append("--dry-run")
    cmd += ["macro", "run", "generated", "--macro-file", str(path)]
    for pair in params or []:
        cmd += ["--param", pair]
    try:
        completed, duration = _run(cmd, cwd=PACKAGE_ROOT, timeout=120)
    except subprocess.TimeoutExpired as exc:
        return {
            "success": False,
            "error": "macrocli 执行超时（120s）",
            "command": cmd,
            "stdout_tail": _tail((exc.stdout or "").splitlines()),
        }
    parsed = _parse_macrocli_output(completed.stdout)
    parsed.setdefault("success", completed.returncode == 0 and not parsed.get("error"))
    parsed["command"] = cmd
    parsed["duration_sec"] = duration
    parsed["exit_code"] = completed.returncode
    parsed["stderr"] = completed.stderr[-1000:]
    return parsed


def _write_yaml(name: str, steps: list[str], description: str) -> Path:
    GENERATED_DIR.mkdir(parents=True, exist_ok=True)
    path = GENERATED_DIR / f"{name}.yaml"
    body = "\n".join(
        [
            f"name: {name}",
            'version: "1.0"',
            f"description: {json.dumps(description, ensure_ascii=False)}",
            "steps:",
            *steps,
            "",
        ]
    )
    path.write_text(body, encoding="utf-8")
    return path


def click_template(*, name: str, confidence: float = 0.85, timeout_ms: int = 8000, dry_run: bool = False) -> dict[str, Any]:
    template = TEMPLATE_DIR / f"{name}.png"
    if not template.is_file():
        return {"success": False, "error": f"模板不存在: {template.name}（可用 ui templates 查看）"}
    steps = [
        "  - backend: visual_anchor",
        "    action: click_image",
        "    params:",
        f"      template: {json.dumps(str(template))}",
        f"      confidence: {confidence}",
        f"      timeout_ms: {timeout_ms}",
    ]
    macro_file = _write_yaml(f"click_{name}", steps, f"点击 UI 模板 {name}")
    result = run_yaml(macro_file=macro_file, dry_run=dry_run)
    result["template"] = str(template)
    result["macro_file"] = str(macro_file)
    return result


def wait_template(*, name: str, confidence: float = 0.85, timeout_ms: int = 10000, dry_run: bool = False) -> dict[str, Any]:
    template = TEMPLATE_DIR / f"{name}.png"
    if not template.is_file():
        return {"success": False, "error": f"模板不存在: {template.name}"}
    steps = [
        "  - backend: visual_anchor",
        "    action: wait_image",
        "    params:",
        f"      template: {json.dumps(str(template))}",
        f"      confidence: {confidence}",
        f"      timeout_ms: {timeout_ms}",
    ]
    macro_file = _write_yaml(f"wait_{name}", steps, f"等待 UI 模板 {name} 出现")
    result = run_yaml(macro_file=macro_file, dry_run=dry_run)
    result["template"] = str(template)
    result["macro_file"] = str(macro_file)
    return result


def type_text(*, text: str, interval_ms: int = 30, dry_run: bool = False) -> dict[str, Any]:
    steps = [
        "  - backend: visual_anchor",
        "    action: type_text",
        "    params:",
        f"      text: {json.dumps(text, ensure_ascii=False)}",
        f"      interval_ms: {interval_ms}",
    ]
    macro_file = _write_yaml("type_text", steps, "键入文本")
    return run_yaml(macro_file=macro_file, dry_run=dry_run)


def hotkey(*, keys: str, dry_run: bool = False) -> dict[str, Any]:
    steps = [
        "  - backend: visual_anchor",
        "    action: hotkey",
        "    params:",
        f"      keys: {json.dumps(keys)}",
    ]
    macro_file = _write_yaml("hotkey", steps, "发送快捷键")
    return run_yaml(macro_file=macro_file, dry_run=dry_run)


def capture_region(*, output: str, x: int, y: int, width: int, height: int, dry_run: bool = False) -> dict[str, Any]:
    target = Path(output)
    target.parent.mkdir(parents=True, exist_ok=True)
    steps = [
        "  - backend: visual_anchor",
        "    action: capture_region",
        "    params:",
        f"      output: {json.dumps(str(target))}",
        f"      x: {x}",
        f"      y: {y}",
        f"      width: {width}",
        f"      height: {height}",
    ]
    macro_file = _write_yaml("capture_region", steps, "截取屏幕区域")
    result = run_yaml(macro_file=macro_file, dry_run=dry_run)
    result["output"] = str(target)
    return result


def replay_compiled(*, macro_file: str | Path, dry_run: bool = False) -> dict[str, Any]:
    compiled = Path(macro_file)
    if not compiled.is_file():
        return {"success": False, "error": f"编译宏不存在: {compiled}"}
    steps = [
        "  - backend: gui_macro",
        "    action: replay",
        "    params:",
        f"      macro_file: {json.dumps(str(compiled))}",
        "      layout_strict: false",
    ]
    yaml_file = _write_yaml("replay_compiled", steps, "回放坐标宏")
    result = run_yaml(macro_file=yaml_file, dry_run=dry_run)
    result["compiled_macro"] = str(compiled)
    return result
