"""CLI-Anything style harness for real-machine testing MC Mod Workshop."""
from __future__ import annotations

import json
import os
import shlex
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Callable

import click

from .core import ui as ui_backend
from .core.baseline import (
    BASELINE_DIR,
    batch_launch,
    compare_baseline,
    list_baselines,
    save_baseline,
)
from .core.diagnostics import archive_report, classify_launch
from .core.localize import localize
from .core.probes import probe_compose, probe_install, probe_launch_plan, probe_translation
from .core.runtime import (
    DEFAULT_EXE,
    DEFAULT_MC_DIR,
    DEFAULT_OUT_DIR,
    PROJECT_ROOT,
    capture_ui,
    launch_smoke,
    status,
)
from .core.tour import ui_tour
from .core.verify import verify as run_verify
from .utils.repl_skin import ReplSkin

__version__ = "0.4.2"


def _emit(data: dict[str, Any], as_json: bool, human: Callable[[dict[str, Any]], None]) -> None:
    if as_json:
        click.echo(json.dumps(data, ensure_ascii=False, indent=2, default=str))
    else:
        human(data)


def _print_generic(data: dict[str, Any]) -> None:
    if data.get("error"):
        click.echo(f"失败：{data['error']}")
        return
    for key in ("success", "exit_code", "duration_sec", "category", "passed", "failed", "count"):
        if key in data and isinstance(data[key], (bool, int, float, str)):
            click.echo(f"{key}: {data[key]}")
    for key, value in data.items():
        if key in {"success", "exit_code", "duration_sec", "category", "passed", "failed", "count", "error", "command", "stdout", "stderr", "lines", "stdout_tail"}:
            continue
        if isinstance(value, (str, int, float, bool)) or value is None:
            click.echo(f"{key}: {value}")


def _print_status(data: dict[str, Any]) -> None:
    click.echo(f"launch-smoke 就绪：{'是' if data['ready_for_launch_smoke'] else '否'}")
    click.echo(f"capture-ui   就绪：{'是' if data['ready_for_capture_ui'] else '否'}")
    for name, check in data["checks"].items():
        mark = "OK" if check["ok"] else "MISS"
        path = f"  {check['path']}" if check.get("path") else ""
        click.echo(f"  [{mark:4}] {name}{path}")
    macrocli = ui_backend.macrocli_path()
    click.echo(f"macrocli     : {macrocli or '未安装'}")


def _print_launch(data: dict[str, Any]) -> None:
    if data.get("error"):
        click.echo(f"启动失败：{data['error']}")
        return
    click.echo(f"成功：{'是' if data['success'] else '否'}  退出码：{data['exit_code']}")
    click.echo(f"进入主菜单：{'是' if data['reached_menu'] else '否'}  LWJGL：{'是' if data['saw_backend'] else '否'}")
    click.echo(f"耗时：{data['duration_sec']}s")
    if data.get("diagnosis"):
        click.echo(f"诊断：{data['diagnosis']}")
    if data.get("auth_401"):
        click.echo("注意：日志中出现认证 401（InvalidCredentialsException）")
    if data.get("crash_report"):
        click.echo(f"崩溃报告：{data['crash_report']}")
    if data.get("stderr"):
        click.echo("--- stderr ---")
        click.echo(data["stderr"])


def _print_capture(data: dict[str, Any]) -> None:
    if data.get("error"):
        click.echo(f"截图失败：{data['error']}")
        return
    click.echo(f"成功：{'是' if data['success'] else '否'}  退出码：{data['exit_code']}")
    if data.get("window_title"):
        click.echo(f"窗口：{data['window_title']}")
    if data.get("window_rect"):
        click.echo(f"矩形：{data['window_rect']}")
    click.echo(f"耗时：{data['duration_sec']}s")
    for item in data.get("screenshots", []):
        click.echo(f"截图：{item['path']}  {item.get('size_bytes', 0)} 字节")


def _print_report(data: dict[str, Any]) -> None:
    if data.get("error"):
        click.echo(f"报告失败：{data['error']}")
        return
    overall = data.get("overall", {})
    if overall:
        click.echo(f"综合判定：{overall.get('label', '?')} ({overall.get('category', '?')})")
    diagnosis = data.get("diagnosis", {})
    click.echo(f"归因：{diagnosis.get('label', '?')} ({diagnosis.get('category', '?')})")
    for evidence in diagnosis.get("evidence", []):
        click.echo(f"  证据：{evidence}")
    for suggestion in diagnosis.get("suggestions", []):
        click.echo(f"  建议：{suggestion}")
    click.echo(f"报告：{data['report']}")
    click.echo(f"原始数据：{data['results_json']}")


def _print_tour(data: dict[str, Any]) -> None:
    if data.get("error"):
        click.echo(f"页签遍历失败：{data['error']}")
        return
    click.echo(f"通过：{data.get('passed', 0)}/{data.get('total', 0)}  失败：{data.get('failed', 0)}  耗时：{data.get('duration_sec', 0)}s")
    click.echo(f"屏幕可见：{'是' if data.get('screen_visible') else '否'}  DPI：{data.get('dpi_scale', 1.0):.2f}")
    for tab in data.get("tabs", []):
        mark = "OK" if tab["status"] == "ok" else tab["status"].upper()
        click.echo(f"  [{mark:5}] {tab['index']:2}. {tab['label']}  {tab['screenshot']}")
    if data.get("diagnosis"):
        click.echo(f"诊断：{data['diagnosis']}")
    click.echo(f"截图目录：{data.get('screenshots_dir', '')}")


def _repl() -> None:
    skin = ReplSkin("mcworkshop", version=__version__)
    skin.print_banner()
    skin.help(
        {
            "verify": "一键全流程实机测试（推荐）",
            "status": "检查实机测试环境是否就绪",
            "launch-smoke": "真实启动 Minecraft 并检测主菜单",
            "localize": "真实跑整合包汉化流水线（识别/补下/翻译/打包）",
            "capture-ui": "启动已安装 exe 并截取主窗口",
            "ui tour": "真机遍历 23 个页签，逐页截图并检测白屏/卡死",
            "probe launch-plan": "不启动游戏，扫描实例/Java/启动计划",
            "probe install": "整合包安装补下探针（识别/解包/补下，可 --dry-run）",
            "probe translation": "翻译质量错误形态探针",
            "probe compose": "模糊拼装质量探针",
            "report": "失败归因 + Markdown 报告归档",
            "ui click/wait/type": "macrocli 真机 UI 自动化",
            "baseline save/compare": "截图基线与 UI 回归对比",
            "batch launch": "多实例批量冒烟测试",
            "help": "显示帮助",
            "quit": "退出",
        }
    )
    while True:
        try:
            line = input(skin.prompt(project_name="mcworkshop"))
        except (EOFError, KeyboardInterrupt):
            break
        line = line.strip()
        if not line:
            continue
        if line.lower() in {"quit", "exit", "q"}:
            break
        if line == "help":
            continue
        try:
            cli.main(shlex.split(line), prog_name="cli-anything-mcworkshop", standalone_mode=False)
        except SystemExit as exc:
            if exc.code not in (0, None):
                skin.error(f"命令退出码 {exc.code}")
        except Exception as exc:  # noqa: BLE001 - REPL should never crash the shell
            skin.error(str(exc))
    skin.print_goodbye()


CONTEXT_SETTINGS = {"help_option_names": ["-h", "--help"]}


@click.group(invoke_without_command=True, context_settings=CONTEXT_SETTINGS)
@click.option("--json", "as_json", is_flag=True, help="输出机器可读 JSON")
@click.version_option(__version__, prog_name="cli-anything-mcworkshop")
@click.pass_context
def cli(ctx: click.Context, as_json: bool) -> None:
    """MC 模组工坊实机测试的 Agent-Native CLI。"""
    ctx.ensure_object(dict)
    ctx.obj["json"] = as_json
    if ctx.invoked_subcommand is None:
        data = status()
        if as_json:
            click.echo(json.dumps(data, ensure_ascii=False, indent=2))
        else:
            _repl()


def _print_verify(data: dict[str, Any]) -> None:
    click.echo(f"综合判定：{'通过' if data['passed'] else '未通过'}  ({data['overall']['category']})")
    for stage in data["stages"]:
        mark = "通过" if stage["success"] else ("跳过" if stage.get("optional") else "失败")
        click.echo(f"  [{mark}] {stage['name']}  {stage.get('duration_sec', 0)}s")
        if stage.get("error"):
            click.echo(f"         {stage['error']}")
    click.echo(f"报告：{data['report']}")
    click.echo(f"产物：{data['artifacts']}")


@cli.command("verify")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--exe", default=str(DEFAULT_EXE), show_default=True, help="已安装的 mc_localizer_flutter.exe")
@click.option("--out-dir", default=str(DEFAULT_OUT_DIR), show_default=True, help="产物与报告根目录")
@click.option("--mc-dir", default=str(DEFAULT_MC_DIR), show_default=True, help=".minecraft 目录")
@click.option("--instance", default=None, help="游戏实例 id；不传取第一个")
@click.option("--timeout", default=180, show_default=True, type=int, help="游戏启动冒烟超时秒数")
@click.option("--capture-timeout", default=45, show_default=True, type=int, help="截图等待窗口超时秒数")
@click.option("--baseline", default=None, help="基线名称；提供则做 UI 回归对比")
@click.option("--baseline-threshold", default=0.02, show_default=True, type=float)
@click.option("--skip-launch", is_flag=True, help="跳过游戏启动冒烟（快速模式）")
@click.option("--skip-probe", is_flag=True, help="跳过启动计划预检")
@click.option("--localize-pack", default=None, type=click.Path(exists=True), help="同时跑整合包汉化流水线（可选阶段）")
@click.option("--localize-work-dir", default=None, help="汉化复用已解包工作目录")
@click.option("--localize-data-dir", default=None, help="汉化应用数据目录")
@click.option("--localize-skip-fetch", is_flag=True, help="汉化跳过补下（复用工作目录）")
@click.option("--localize-timeout", default=1800, show_default=True, type=int)
@click.option("--no-close-stale", is_flag=True, help="不自动关闭已运行实例")
@click.option("--dart", default="dart", show_default=True)
@click.option("--python", default=sys.executable, show_default=True)
@click.option("--project-root", default=str(PROJECT_ROOT), show_default=True)
@click.pass_context
def verify_cmd(
    ctx: click.Context,
    json_flag: bool,
    exe: str,
    out_dir: str,
    mc_dir: str,
    instance: str | None,
    timeout: int,
    capture_timeout: int,
    baseline: str | None,
    baseline_threshold: float,
    skip_launch: bool,
    skip_probe: bool,
    localize_pack: str | None,
    localize_work_dir: str | None,
    localize_data_dir: str | None,
    localize_skip_fetch: bool,
    localize_timeout: int,
    no_close_stale: bool,
    dart: str,
    python: str,
    project_root: str,
) -> None:
    """一键完成实机测试：环境→截图→基线→探针→启动→报告。"""
    data = run_verify(
        exe=Path(exe),
        out_dir=Path(out_dir),
        mc_dir=Path(mc_dir),
        instance=instance,
        timeout=timeout,
        capture_timeout=capture_timeout,
        baseline_name=baseline,
        baseline_threshold=baseline_threshold,
        skip_launch=skip_launch,
        skip_probe=skip_probe,
        localize_pack=localize_pack,
        localize_work_dir=localize_work_dir,
        localize_data_dir=localize_data_dir,
        localize_skip_fetch=localize_skip_fetch,
        localize_timeout=localize_timeout,
        close_stale=not no_close_stale,
        dart=dart,
        python=python,
        project_root=Path(project_root),
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_verify)
    if not data["passed"]:
        ctx.exit(1)


@cli.command("status")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.pass_context
def status_cmd(ctx: click.Context, json_flag: bool) -> None:
    """检查 dart、Python、已安装 exe 和 Minecraft 目录是否就绪。"""
    _emit(status(), ctx.obj["json"] or json_flag, _print_status)


@cli.command("launch-smoke")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--mc-dir", default=str(DEFAULT_MC_DIR), show_default=True, help=".minecraft 目录")
@click.option("--instance", default=None, help="实例 id；不传则取第一个")
@click.option("--timeout", default=180, show_default=True, type=int, help="等待进入主菜单的秒数")
@click.option("--dart", default="dart", show_default=True, help="dart 可执行文件路径")
@click.option("--project-root", default=str(PROJECT_ROOT), show_default=True, help="Flutter 项目根目录")
@click.pass_context
def launch_smoke_cmd(
    ctx: click.Context,
    json_flag: bool,
    mc_dir: str,
    instance: str | None,
    timeout: int,
    dart: str,
    project_root: str,
) -> None:
    """真实启动 Minecraft，确认进入主菜单后自动结束。"""
    data = launch_smoke(
        mc_dir=Path(mc_dir),
        instance=instance,
        timeout=timeout,
        dart=dart,
        project_root=Path(project_root),
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_launch)
    if not data["success"]:
        ctx.exit(int(data["exit_code"] or 1))


@cli.command("capture-ui")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--exe", default=str(DEFAULT_EXE), show_default=True, help="已安装的 mc_localizer_flutter.exe")
@click.option("--out-dir", default=str(DEFAULT_OUT_DIR), show_default=True, help="截图输出目录")
@click.option("--timeout", default=30, show_default=True, type=int, help="等待窗口出现的秒数")
@click.option("--python", default=sys.executable, show_default=True, help="运行截图脚本的 Python")
@click.option("--project-root", default=str(PROJECT_ROOT), show_default=True, help="Flutter 项目根目录")
@click.option("--keep-open", is_flag=True, help="截图后保留窗口供 UI 自动化复用")
@click.option("--no-close-stale", is_flag=True, help="不自动关闭已运行实例")
@click.pass_context
def capture_ui_cmd(
    ctx: click.Context,
    json_flag: bool,
    exe: str,
    out_dir: str,
    timeout: int,
    python: str,
    project_root: str,
    keep_open: bool,
    no_close_stale: bool,
) -> None:
    """启动已安装的模组工坊并截取主窗口。"""
    data = capture_ui(
        exe=Path(exe),
        out_dir=Path(out_dir),
        timeout=timeout,
        python=python,
        project_root=Path(project_root),
        keep_open=keep_open,
        close_stale=not no_close_stale,
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_capture)
    if not data["success"]:
        ctx.exit(int(data["exit_code"] or 1))


# ── probe: fast, no-game-play diagnostics ────────────────────────────────────

@cli.group("probe")
def probe_group() -> None:
    """不启动游戏的 Dart 层探针。"""


@probe_group.command("install")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--cf-api-key", default=None, help="CurseForge API Key（默认读环境变量 CURSEFORGE_API_KEY；报告中脱敏）")
@click.option("--pack", required=True, type=click.Path(exists=True), help="整合包 .zip / .mrpack / 目录")
@click.option("--data-dir", default=None, help="应用数据目录")
@click.option("--work-dir", default=None, help="复用已解包目录（不删不解包）")
@click.option("--game-dir", default=None, help="必要依赖安装目录")
@click.option("--include-optional", is_flag=True, help="连 optional Mod 一起补下")
@click.option("--no-deps", is_flag=True, help="不下载 Minecraft/加载器")
@click.option("--dry-run", is_flag=True, help="只识别+分析+解析直链，不实际下载")
@click.option("--timeout", default=1800, show_default=True, type=int)
@click.option("--dart", default="dart", show_default=True)
@click.pass_context
def probe_install_cmd(
    ctx: click.Context,
    json_flag: bool,
    cf_api_key: str | None,
    pack: str,
    data_dir: str | None,
    work_dir: str | None,
    game_dir: str | None,
    include_optional: bool,
    no_deps: bool,
    dry_run: bool,
    timeout: int,
    dart: str,
) -> None:
    """整合包安装补下探针：识别→解包→PCL 式补下（不翻译不打包）。"""
    data = probe_install(
        pack=pack,
        data_dir=data_dir,
        work_dir=work_dir,
        game_dir=game_dir,
        include_optional=include_optional,
        no_deps=no_deps,
        dry_run=dry_run,
        cf_api_key=cf_api_key or os.environ.get("CURSEFORGE_API_KEY"),
        timeout=timeout,
        dart=dart,
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(int(data.get("exit_code") or 1))


@probe_group.command("launch-plan")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--mc-dir", default=str(DEFAULT_MC_DIR), show_default=True, help=".minecraft 目录")
@click.option("--instance", default=None, help="实例 id")
@click.option("--dart", default="dart", show_default=True)
@click.pass_context
def probe_launch_cmd(ctx: click.Context, json_flag: bool, mc_dir: str, instance: str | None, dart: str) -> None:
    """扫描实例、探测 Java、生成启动计划（不启动游戏）。"""
    data = probe_launch_plan(mc_dir=mc_dir, instance=instance, dart=dart)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data["success"]:
        ctx.exit(int(data["exit_code"] or 1))


@probe_group.command("translation")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--glossary", default=None, help="真实词库路径（可选）")
@click.option("--dart", default="dart", show_default=True)
@click.pass_context
def probe_translation_cmd(ctx: click.Context, json_flag: bool, glossary: str | None, dart: str) -> None:
    """翻译质量错误形态探针：哪些英文残留会漏进译文。"""
    data = probe_translation(glossary=glossary, dart=dart)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data["success"]:
        ctx.exit(int(data["exit_code"] or 1))


@probe_group.command("compose")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--corpus", required=True, help="语料 JSON 路径")
@click.option("--glossary", default=None, help="词库 JSON 路径（可选）")
@click.option("--dart", default="dart", show_default=True)
@click.pass_context
def probe_compose_cmd(ctx: click.Context, json_flag: bool, corpus: str, glossary: str | None, dart: str) -> None:
    """模糊拼装质量探针：统计多词拼装的产出与频次。"""
    data = probe_compose(corpus=corpus, glossary=glossary, dart=dart)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data["success"]:
        ctx.exit(int(data["exit_code"] or 1))


# ── localize: real modpack localization pipeline ─────────────────────────────

def _print_localize(data: dict[str, Any]) -> None:
    if data.get("error"):
        click.echo(f"汉化失败：{data['error']}")
        return
    click.echo(f"成功：{'是' if data['success'] else '否'}  退出码：{data['exit_code']}  耗时：{data['duration_sec']}s")
    click.echo(f"整合包：{data.get('pack', '?')}")
    for phase in data.get("phase_summary", []):
        click.echo(f"  [{phase['name']:10}] {int(phase['ratio'] * 100):3}%  {phase['detail']}")
    result = data.get("result", {})
    if result:
        click.echo(f"Mod：{result.get('localizedMods', '?')}  新译：{result.get('appliedKeys', '?')}  手册：{result.get('manualBooks', '?')} 本")
        click.echo(f"产物：{data.get('packed_path') or '无'}")
    for warning in data.get("warnings", []):
        click.echo(f"  注意：{warning}")
    if data.get("diagnosis"):
        click.echo(f"诊断：{data['diagnosis']}")


@cli.command("localize")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--pack", required=True, type=click.Path(exists=True), help="整合包 .zip / .mrpack / 目录")
@click.option("--data-dir", default=None, help="应用数据目录（默认按脚本内置）")
@click.option("--work-dir", default=None, help="复用已解包工作目录（不删不解包）")
@click.option("--game-dir", default=None, help="必要依赖安装目录")
@click.option("--skip-fetch", is_flag=True, help="跳过补下，只跑汉化+打包")
@click.option("--include-optional", is_flag=True, help="连 optional Mod 一起补下")
@click.option("--no-deps", is_flag=True, help="不下载 Minecraft/加载器")
@click.option("--api-key", default=None, help="显式 API Key（不给则从系统凭据库读取）")
@click.option("--timeout", default=1800, show_default=True, type=int, help="整体超时秒数")
@click.option("--dart", default="dart", show_default=True)
@click.pass_context
def localize_cmd(
    ctx: click.Context,
    json_flag: bool,
    pack: str,
    data_dir: str | None,
    work_dir: str | None,
    game_dir: str | None,
    skip_fetch: bool,
    include_optional: bool,
    no_deps: bool,
    api_key: str | None,
    timeout: int,
    dart: str,
) -> None:
    """真实跑整合包汉化：识别→解包→补下→翻译→重打包。"""
    data = localize(
        pack=pack,
        data_dir=data_dir,
        work_dir=work_dir,
        game_dir=game_dir,
        skip_fetch=skip_fetch,
        include_optional=include_optional,
        no_deps=no_deps,
        api_key=api_key,
        timeout=timeout,
        dart=dart,
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_localize)
    if not data.get("success"):
        ctx.exit(int(data.get("exit_code") or 1))


# ── report: failure classification and archiving ─────────────────────────────

@cli.command("report")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--launch-json", type=click.Path(exists=True, dir_okay=False), default=None, help="launch-smoke --json 输出文件")
@click.option("--capture-json", type=click.Path(exists=True, dir_okay=False), default=None, help="capture-ui --json 输出文件")
@click.option("--probe-json", type=click.Path(exists=True, dir_okay=False), default=None, help="probe launch-plan --json 输出文件")
@click.option("--localize-json", type=click.Path(exists=True, dir_okay=False), default=None, help="localize --json 输出文件")
@click.option("--run", is_flag=True, help="现场跑一次 launch-smoke（可选 --capture）")
@click.option("--capture", is_flag=True, help="配合 --run：同时截图")
@click.option("--mc-dir", default=str(DEFAULT_MC_DIR), show_default=True)
@click.option("--instance", default=None)
@click.option("--timeout", default=180, show_default=True, type=int)
@click.option("--out-dir", default=str(DEFAULT_OUT_DIR), show_default=True, help="报告归档根目录")
@click.pass_context
def report_cmd(
    ctx: click.Context,
    json_flag: bool,
    launch_json: str | None,
    capture_json: str | None,
    probe_json: str | None,
    localize_json: str | None,
    run: bool,
    capture: bool,
    mc_dir: str,
    instance: str | None,
    timeout: int,
    out_dir: str,
) -> None:
    """失败归因，生成 Markdown 报告并归档截图与日志。"""
    def load(path: str | None) -> dict[str, Any] | None:
        if not path:
            return None
        try:
            return json.loads(Path(path).read_text(encoding="utf-8"))
        except Exception as exc:  # noqa: BLE001
            raise click.ClickException(f"无法读取结果文件 {path}: {exc}") from exc

    launch = load(launch_json)
    capture_data = load(capture_json)
    probe_data = load(probe_json)
    localize_data = load(localize_json)
    if run:
        launch = launch_smoke(mc_dir=Path(mc_dir), instance=instance, timeout=timeout)
        if capture:
            capture_data = capture_ui(out_dir=Path(out_dir))
    if launch is None and capture_data is None and probe_data is None and localize_data is None:
        raise click.ClickException("请提供至少一个 --*-json 文件，或使用 --run")

    meta = {"instance": instance, "mc_dir": mc_dir, "mode": "run" if run else "files"}
    data = archive_report(
        out_dir=Path(out_dir),
        launch=launch,
        capture=capture_data,
        probe=probe_data,
        localize=localize_data,
        meta=meta,
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_report)


# ── ui: real GUI automation through macrocli ─────────────────────────────────

@cli.group("ui")
def ui_group() -> None:
    """macrocli 驱动的真机 UI 操作（点击/输入/截图）。"""


@ui_group.command("tour")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--exe", default=str(DEFAULT_EXE), show_default=True, help="已安装的 mc_localizer_flutter.exe")
@click.option("--out-dir", default=str(Path(DEFAULT_OUT_DIR) / "ui_tour"), show_default=True, help="逐页截图输出目录")
@click.option("--timeout", default=30, show_default=True, type=int, help="等待窗口出现的秒数")
@click.option("--settle-ms", default=500, show_default=True, type=int, help="每次切换后的渲染等待毫秒")
@click.option("--python", default=sys.executable, show_default=True, help="运行截图脚本的 Python")
@click.option("--no-close-stale", is_flag=True, help="不自动关闭已运行实例")
@click.pass_context
def ui_tour_cmd(
    ctx: click.Context,
    json_flag: bool,
    exe: str,
    out_dir: str,
    timeout: int,
    settle_ms: int,
    python: str,
    no_close_stale: bool,
) -> None:
    """真机遍历全部页签：逐个打开、截图、检测白屏与卡死。"""
    data = ui_tour(
        exe=Path(exe),
        out_dir=Path(out_dir),
        timeout=timeout,
        settle_ms=settle_ms,
        python=python,
        no_close_stale=no_close_stale,
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_tour)
    if not data.get("success"):
        ctx.exit(1)


@ui_group.command("templates")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--add", default=None, help="从截图新增模板：--add NAME --source IMG --box x,y,w,h")
@click.option("--source", default=None, help="截图路径（配合 --add）")
@click.option("--box", default=None, help="裁剪框 x,y,w,h（配合 --add）")
@click.pass_context
def ui_templates_cmd(ctx: click.Context, json_flag: bool, add: str | None, source: str | None, box: str | None) -> None:
    """列出 UI 视觉模板，或从截图裁剪新模板。"""
    if add:
        if not source or not box:
            raise click.ClickException("使用 --add 时还需要 --source 和 --box x,y,w,h")
        x, y, width, height = (int(part) for part in box.split(","))
        data = ui_backend.add_template(name=add, source=source, box=(x, y, x + width, y + height))
    else:
        data = ui_backend.list_templates()
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)


@ui_group.command("click")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--template", required=True, help="模板名（可用 ui templates 查看）")
@click.option("--confidence", default=0.85, show_default=True, type=float)
@click.option("--timeout-ms", default=8000, show_default=True, type=int)
@click.option("--dry-run", is_flag=True, help="只生成宏，不真正点击")
@click.pass_context
def ui_click_cmd(ctx: click.Context, json_flag: bool, template: str, confidence: float, timeout_ms: int, dry_run: bool) -> None:
    """在屏幕上找到模板图片并点击其中心。"""
    data = ui_backend.click_template(name=template, confidence=confidence, timeout_ms=timeout_ms, dry_run=dry_run)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(1)


@ui_group.command("wait")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--template", required=True, help="模板名")
@click.option("--timeout-ms", default=10000, show_default=True, type=int)
@click.option("--dry-run", is_flag=True)
@click.pass_context
def ui_wait_cmd(ctx: click.Context, json_flag: bool, template: str, timeout_ms: int, dry_run: bool) -> None:
    """等待某个 UI 模板出现在屏幕上。"""
    data = ui_backend.wait_template(name=template, timeout_ms=timeout_ms, dry_run=dry_run)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(1)


@ui_group.command("type")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--text", required=True, help="要键入的文本")
@click.option("--dry-run", is_flag=True)
@click.pass_context
def ui_type_cmd(ctx: click.Context, json_flag: bool, text: str, dry_run: bool) -> None:
    """向当前焦点窗口键入文本。"""
    data = ui_backend.type_text(text=text, dry_run=dry_run)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(1)


@ui_group.command("hotkey")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--keys", required=True, help="快捷键，如 ctrl+s")
@click.option("--dry-run", is_flag=True)
@click.pass_context
def ui_hotkey_cmd(ctx: click.Context, json_flag: bool, keys: str, dry_run: bool) -> None:
    """发送键盘快捷键。"""
    data = ui_backend.hotkey(keys=keys, dry_run=dry_run)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(1)


@ui_group.command("run")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--macro-file", required=True, type=click.Path(exists=True, dir_okay=False), help="macrocli YAML 宏文件")
@click.option("--param", "params", multiple=True, help="key=value，可重复")
@click.option("--dry-run", is_flag=True)
@click.pass_context
def ui_run_cmd(ctx: click.Context, json_flag: bool, macro_file: str, params: tuple[str, ...], dry_run: bool) -> None:
    """运行任意 macrocli YAML 宏。"""
    data = ui_backend.run_yaml(macro_file=macro_file, params=list(params), dry_run=dry_run)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(1)


@ui_group.command("replay")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--macro-file", required=True, type=click.Path(exists=True, dir_okay=False), help="编译坐标宏 JSON")
@click.option("--dry-run", is_flag=True)
@click.pass_context
def ui_replay_cmd(ctx: click.Context, json_flag: bool, macro_file: str, dry_run: bool) -> None:
    """回放 gui_macro 编译坐标宏。"""
    data = ui_backend.replay_compiled(macro_file=macro_file, dry_run=dry_run)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data.get("success"):
        ctx.exit(1)


# ── baseline & batch ─────────────────────────────────────────────────────────

@cli.group("baseline")
def baseline_group() -> None:
    """截图基线与 UI 回归对比。"""


@baseline_group.command("save")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--name", required=True, help="基线名称")
@click.option("--source", required=True, type=click.Path(exists=True, dir_okay=False), help="截图路径")
@click.option("--note", default="", help="备注")
@click.pass_context
def baseline_save_cmd(ctx: click.Context, json_flag: bool, name: str, source: str, note: str) -> None:
    """把一张截图保存为基线。"""
    data = save_baseline(name=name, source=source, note=note)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data["success"]:
        ctx.exit(1)


@baseline_group.command("list")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.pass_context
def baseline_list_cmd(ctx: click.Context, json_flag: bool) -> None:
    """列出已保存的截图基线。"""
    _emit(list_baselines(), ctx.obj["json"] or json_flag, _print_generic)


@baseline_group.command("compare")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--name", required=True, help="基线名称")
@click.option("--source", required=True, type=click.Path(exists=True, dir_okay=False), help="待比较截图")
@click.option("--threshold", default=0.02, show_default=True, type=float, help="允许的差异像素比例")
@click.option("--update", is_flag=True, help="差异超阈值时用新截图刷新基线")
@click.pass_context
def baseline_compare_cmd(ctx: click.Context, json_flag: bool, name: str, source: str, threshold: float, update: bool) -> None:
    """对比截图与基线，用于检测 UI 回归。"""
    data = compare_baseline(name=name, source=source, threshold=threshold, update=update)
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data["success"] or not data["passed"]:
        ctx.exit(1)


@cli.group("batch")
def batch_group() -> None:
    """多实例批量测试。"""


@batch_group.command("launch")
@click.option("--json", "json_flag", is_flag=True, help="输出机器可读 JSON")
@click.option("--mc-dir", default=str(DEFAULT_MC_DIR), show_default=True, help=".minecraft 目录")
@click.option("--instances", default=None, help="逗号分隔的实例 id；不传则扫描全部")
@click.option("--timeout", default=180, show_default=True, type=int)
@click.option("--dart", default="dart", show_default=True)
@click.option("--project-root", default=str(PROJECT_ROOT), show_default=True)
@click.option("--dry-run", is_flag=True, help="只列出将要执行的矩阵，不真跑")
@click.pass_context
def batch_launch_cmd(
    ctx: click.Context,
    json_flag: bool,
    mc_dir: str,
    instances: str | None,
    timeout: int,
    dart: str,
    project_root: str,
    dry_run: bool,
) -> None:
    """对多个 Minecraft 实例批量执行启动冒烟。"""
    ids = [item.strip() for item in instances.split(",") if item.strip()] if instances else None
    data = batch_launch(
        mc_dir=Path(mc_dir),
        instances=ids,
        timeout=timeout,
        dart=dart,
        project_root=Path(project_root),
        dry_run=dry_run,
    )
    _emit(data, ctx.obj["json"] or json_flag, _print_generic)
    if not data["success"]:
        ctx.exit(1)


@cli.command(
    "mp",
    context_settings=dict(ignore_unknown_options=True, allow_extra_args=True),
)
@click.argument("sub", required=False, default="check")
@click.argument("rest", nargs=-1, type=click.UNPROCESSED)
@click.option("--dart", default="dart", show_default=True)
@click.option("--project-root", default=str(PROJECT_ROOT), show_default=True)
@click.pass_context
def mp_cmd(
    ctx: click.Context,
    sub: str,
    rest: tuple[str, ...],
    dart: str,
    project_root: str,
) -> None:
    """联机测试：check / peers / lan / join / host / stop。

    参数原样透传给 `tool/mp_cli.dart`，示例：

    \b
      cli-anything-mcworkshop mp check --json
      cli-anything-mcworkshop mp join --room U/PTKB-W281-NWCH-8RX5 --wait 60
      cli-anything-mcworkshop mp lan --mc-dir "D:\\MC 模组工坊\\.minecraft"
      cli-anything-mcworkshop mp host --port 52642 --seconds 600
      cli-anything-mcworkshop mp stop
    """
    args = [sub, *rest]
    as_json = bool(ctx.obj.get("json")) or "--json" in args
    if as_json and "--json" not in args:
        args.append("--json")
    cmd = [_resolve_dart(dart), "run", "tool/mp_cli.dart", *args]
    proc = subprocess.run(cmd, cwd=project_root)
    ctx.exit(proc.returncode)


def _resolve_dart(dart: str) -> str:
    """Windows 上 `dart` 是 .bat 包装，CreateProcess 直接跑会报 WinError 2。

    优先用 Flutter 自带的 dart.exe；找不到再退回 PATH 里的 dart.exe / dart。
    """
    if dart and dart != "dart":
        return dart
    candidates = [
        Path("E:/flutter/bin/cache/dart-sdk/bin/dart.exe"),
        Path("C:/flutter/bin/cache/dart-sdk/bin/dart.exe"),
    ]
    for cand in candidates:
        if cand.exists():
            return str(cand)
    for name in ("dart.exe", "dart"):
        found = shutil.which(name)
        if found:
            return found
    return dart


if __name__ == "__main__":
    cli()
