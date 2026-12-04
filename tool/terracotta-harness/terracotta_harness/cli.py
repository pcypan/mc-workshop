"""陶瓦 harness 命令行。

命令：
  status    安装位置、实例、存档、进程、窗口
  launch    启动 PCL.Proto
  stop      结束 PCL.Proto
  windows   列出可见窗口（找标题用）
  capture   窗口截图（PrintWindow，不依赖前台）
  log       读 26.3 latest.log 尾部
  lan       最近一次 LAN 发布端口
  conn      进服 / 被踢特征
  check     房主侧自检：进程 + 窗口 + 难度 + LAN
"""

from __future__ import annotations

import gzip
import json
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Callable

import click

from . import mclog, paths, window

JSON_INDENT = 2


def _emit(data: dict[str, Any], as_json: bool, human: Callable[[], None]) -> None:
    if as_json:
        click.echo(json.dumps(data, ensure_ascii=False, indent=JSON_INDENT, default=str))
    else:
        human()


def _proc_pids(name: str) -> list[int]:
    try:
        r = subprocess.run(
            ["tasklist", "/FI", f"IMAGENAME eq {name}", "/FO", "CSV", "/NH"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        pids: list[int] = []
        for line in (r.stdout or "").splitlines():
            cells = line.split('","')
            if len(cells) > 1:
                raw = cells[1].replace('"', "").strip()
                if raw.isdigit():
                    pids.append(int(raw))
        return pids
    except Exception:
        return []


def _difficulty(level_dat: Path) -> str | None:
    if not level_dat.exists():
        return None
    raw = level_dat.read_bytes()
    try:
        raw = gzip.decompress(raw)
    except OSError:
        pass
    text = raw.decode("utf-8", errors="replace")
    for key in ("peaceful", "easy", "normal", "hard"):
        if key in text:
            return key
    return None


def _find_log(root: Path, instance: str) -> Path:
    """实例目录优先，其次 .minecraft/logs。"""
    candidates = [paths.latest_log(root, instance), paths.game_log(root, instance)]
    existing = [p for p in candidates if p.exists()]
    if not existing:
        return candidates[0]
    return max(existing, key=lambda p: p.stat().st_mtime)


@click.group()
@click.option("--json", "as_json", is_flag=True, help="输出机器可读 JSON")
@click.option("--root", default=None, help="陶瓦根目录（默认走 paths.DEFAULT_ROOT）")
@click.option("--instance", default=paths.DEFAULT_INSTANCE, show_default=True)
@click.pass_context
def cli(ctx: click.Context, as_json: bool, root: str | None, instance: str) -> None:
    """PCL.Proto（陶瓦）实机测试 harness。"""
    ctx.ensure_object(dict)
    ctx.obj["json"] = as_json
    ctx.obj["root"] = paths.resolve_root(root)
    ctx.obj["instance"] = instance


@cli.command("status")
@click.pass_context
def status_cmd(ctx: click.Context) -> None:
    """安装位置、实例、存档、进程、窗口。"""
    root: Path = ctx.obj["root"]
    instance: str = ctx.obj["instance"]
    exe = paths.exe_path(root)
    pids = _proc_pids(paths.EXE_NAME)
    win = window.find_window("PCL")
    log = _find_log(root, instance)

    data = {
        "success": exe.exists(),
        "root": str(root),
        "root_exists": root.is_dir(),
        "exe": str(exe),
        "exe_exists": exe.exists(),
        "exe_size": exe.stat().st_size if exe.exists() else 0,
        "mc_dir": str(paths.mc_dir(root)),
        "mc_dir_exists": paths.mc_dir(root).is_dir(),
        "instances": paths.list_instances(root),
        "instance": instance,
        "saves": paths.list_saves(root, instance),
        "log": str(log),
        "log_exists": log.exists(),
        "running": bool(pids),
        "pids": pids,
        "window": win,
    }
    _emit(data, ctx.obj["json"], lambda: (
        click.echo(f"根目录   : {root}{'' if root.is_dir() else '  ❌ 不存在'}"),
        click.echo(f"启动器   : {exe.name} {'✅' if exe.exists() else '❌ 缺失'}"),
        click.echo(f"实例     : {', '.join(data['instances']) or '无'}（当前 {instance}）"),
        click.echo(f"存档     : {', '.join(data['saves']) or '无'}"),
        click.echo(f"进程     : {'运行中 ' + str(pids) if pids else '未运行'}"),
        click.echo(f"窗口     : {win['title']!r} {win['width']}x{win['height']}" if win else "窗口     : 未找到"),
        click.echo(f"日志     : {log if log.exists() else '无'}"),
    ))
    if not exe.exists():
        ctx.exit(3)


@cli.command("launch")
@click.option("--wait", default=20, show_default=True, type=int, help="等窗口出现的秒数")
@click.option("--keep", is_flag=True, help="已在运行时不重复启动")
@click.pass_context
def launch_cmd(ctx: click.Context, wait: int, keep: bool) -> None:
    """启动 PCL.Proto 并等待窗口出现。"""
    root: Path = ctx.obj["root"]
    exe = paths.exe_path(root)
    if not exe.exists():
        click.echo(f"❌ 找不到 {exe}", err=True)
        ctx.exit(3)

    pids = _proc_pids(paths.EXE_NAME)
    started = False
    if pids and keep:
        click.echo(f"已在运行：{pids}")
    else:
        if pids:
            click.echo(f"已有实例 {pids}，仍将启动新进程")
        subprocess.Popen([str(exe)], cwd=str(root))
        started = True
        click.echo("已启动，等待窗口…")

    deadline = time.time() + max(wait, 1)
    win = None
    while time.time() < deadline:
        win = window.find_window("PCL")
        if win:
            break
        time.sleep(1)

    data = {
        "success": bool(win),
        "started": started,
        "pids": _proc_pids(paths.EXE_NAME),
        "window": win,
    }
    _emit(data, ctx.obj["json"], lambda: click.echo(
        f"窗口已就绪：{win['title']!r} {win['width']}x{win['height']}" if win
        else f"❌ {wait}s 内没等到窗口"
    ))
    if not win:
        ctx.exit(4)


@cli.command("stop")
@click.pass_context
def stop_cmd(ctx: click.Context) -> None:
    """结束 PCL.Proto 进程。"""
    pids = _proc_pids(paths.EXE_NAME)
    if not pids:
        click.echo("未在运行")
        return
    for pid in pids:
        subprocess.run(["taskkill", "/PID", str(pid), "/F"], capture_output=True)
    time.sleep(1)
    remain = _proc_pids(paths.EXE_NAME)
    _emit(
        {"success": not remain, "killed": pids, "remaining": remain},
        ctx.obj["json"],
        lambda: click.echo(f"{'✅ 已结束 ' + str(pids) if not remain else '❌ 残留 ' + str(remain)}"),
    )
    if remain:
        ctx.exit(1)


@cli.command("windows")
@click.pass_context
def windows_cmd(ctx: click.Context) -> None:
    """列出可见窗口，用于确认标题关键字。"""
    wins = window.enum_windows()
    _emit(wins, ctx.obj["json"], lambda: [
        click.echo(f"{w['pid']:>7}  {w['width']:>5}x{w['height']:<5} {w['title']}") for w in wins
    ])


@cli.command("capture")
@click.option("--keyword", default="PCL", show_default=True, help="窗口标题关键字")
@click.option("--out", default=None, help="输出 PNG 路径")
@click.option("--delay", default=0, show_default=True, type=int, help="截图前等待秒数")
@click.pass_context
def capture_cmd(ctx: click.Context, keyword: str, out: str | None, delay: int) -> None:
    """截图陶瓦窗口（PrintWindow，不依赖窗口是否在前台）。"""
    if delay > 0:
        time.sleep(delay)
    win = window.find_window(keyword)
    if not win:
        click.echo(f"❌ 没找到标题含 {keyword!r} 的窗口", err=True)
        ctx.exit(4)
    out_path = Path(out) if out else (
        paths.resolve_root().parent / f"capture_{int(time.time())}.png"
    )
    res = window.capture(win["hwnd"], out_path)
    data = {"success": res.get("ok", False), "window": win, **res}

    def _human() -> None:
        size = f"{res.get('width')}x{res.get('height')}"
        if res.get("blank"):
            click.echo(
                f"⚠️  {out_path}  {size} — 窗口内容不可直取（硬件合成层），存下来的是空板"
            )
        else:
            click.echo(f"✅ {out_path}  {size} (PrintWindow flag={res.get('flag')})")

    _emit(data, ctx.obj["json"], _human)


@cli.command("log")
@click.option("--lines", default=40, show_default=True, type=int)
@click.pass_context
def log_cmd(ctx: click.Context, lines: int) -> None:
    """读 MC 日志尾部。"""
    log = _find_log(ctx.obj["root"], ctx.obj["instance"])
    tail = mclog.tail(log, lines)
    _emit(
        {"success": bool(tail), "log": str(log), "lines": tail},
        ctx.obj["json"],
        lambda: click.echo("\n".join(tail) if tail else f"没有日志：{log}"),
    )
    if not tail:
        ctx.exit(3)


@cli.command("lan")
@click.pass_context
def lan_cmd(ctx: click.Context) -> None:
    """最近一次 LAN 发布端口。"""
    log = _find_log(ctx.obj["root"], ctx.obj["instance"])
    data = mclog.lan_state(log)
    _emit(data, ctx.obj["json"], lambda: click.echo(
        f"✅ LAN 已发布，端口 {data['lan_port']}" if data["alive"]
        else ("❌ LAN 未发布" if data["exists"] else f"❌ 没有日志：{log}")
    ))
    if not data["alive"]:
        ctx.exit(1)


@cli.command("conn")
@click.pass_context
def conn_cmd(ctx: click.Context) -> None:
    """进服 / 被踢特征。"""
    log = _find_log(ctx.obj["root"], ctx.obj["instance"])
    data = mclog.connection_state(log)
    _emit(data, ctx.obj["json"], lambda: click.echo(
        f"进服记录 {data['joined_count']} 次" + (f"；被踢：{data['kick_reason']}" if data["kicked"] else "")
    ))


@cli.command("check")
@click.pass_context
def check_cmd(ctx: click.Context) -> None:
    """房主侧自检：进程 + 窗口 + 存档难度 + LAN。"""
    root: Path = ctx.obj["root"]
    instance: str = ctx.obj["instance"]
    pids = _proc_pids(paths.EXE_NAME)
    win = window.find_window("PCL")
    log = _find_log(root, instance)
    lan = mclog.lan_state(log)
    saves = paths.list_saves(root, instance)
    difficulty = None
    if saves:
        difficulty = _difficulty(
            paths.instance_dir(root, instance) / "saves" / saves[0] / "level.dat"
        )

    problems: list[str] = []
    if not paths.exe_path(root).exists():
        problems.append("启动器缺失")
    if not lan["alive"]:
        problems.append("LAN 未发布（进世界 → Esc → World Options → Multiplayer → Lan: ON）")
    if difficulty in ("normal", "hard"):
        problems.append(f"世界难度={difficulty}，主机挂机会掉线，建议改 peaceful")
    if not pids:
        problems.append("PCL.Proto 未运行")

    data = {
        "success": not problems,
        "running": bool(pids),
        "pids": pids,
        "window": win,
        "instance": instance,
        "saves": saves,
        "difficulty": difficulty,
        "lan": lan,
        "problems": problems,
    }
    _emit(data, ctx.obj["json"], lambda: (
        click.echo(f"进程   : {'运行中' if pids else '未运行'}"),
        click.echo(f"窗口   : {win['title']!r}" if win else "窗口   : 未找到"),
        click.echo(f"难度   : {difficulty or '未知'}"),
        click.echo(f"LAN    : {lan['lan_port'] if lan['alive'] else '未发布'}"),
        click.echo(f"结论   : {'✅ 房主侧就绪' if not problems else '❌ ' + '；'.join(problems)}"),
    ))
    if problems:
        ctx.exit(1)


if __name__ == "__main__":
    # click 的 group 选项必须写在子命令前，但 `status --json` 更符合直觉。
    # 这里把 --json 一律提到最前，两种写法都能用。
    argv = sys.argv[1:]
    if "--json" in argv:
        argv = ["--json"] + [a for a in argv if a != "--json"]
        sys.argv = [sys.argv[0], *argv]
    cli()
