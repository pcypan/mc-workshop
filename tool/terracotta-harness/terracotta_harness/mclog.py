"""MC 日志解析：LAN 发布端口、进服/掉线特征。"""

from __future__ import annotations

import re
from pathlib import Path

_LAN_RE = re.compile(r"Published LAN server on port (\d+)")
_JOIN_RE = re.compile(r"logged in with entity id")
_KICK_MARKERS = (
    "Invalid signature for profile public key",
    "Failed to verify Services signature",
    "lost connection",
    "Invalid session",
)


def read_lines(path: Path, limit: int | None = None) -> list[str]:
    if not path.exists():
        return []
    text = path.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()
    return lines[-limit:] if limit else lines


def lan_state(path: Path) -> dict:
    """取最近一次 LAN 发布；其后若有 Stopping server 则视为已失效。"""
    lines = read_lines(path)
    port: int | None = None
    lan_line = -1
    stop_line = -1
    for i, line in enumerate(lines):
        m = _LAN_RE.search(line)
        if m:
            port = int(m.group(1))
            lan_line = i
        if "Stopping server" in line or "Stopping singleplayer server" in line:
            stop_line = i
    alive = port is not None and lan_line > stop_line
    return {
        "log": str(path),
        "exists": path.exists(),
        "line_count": len(lines),
        "lan_port": port if alive else None,
        "raw_port": port,
        "alive": alive,
        "published_at_line": lan_line,
        "stopped_at_line": stop_line,
    }


def connection_state(path: Path) -> dict:
    """房主侧看的是「有没有人进来」，房客侧看的是「进没进去 / 有没有被踢」。"""
    lines = read_lines(path)
    joined = [i for i, l in enumerate(lines) if _JOIN_RE.search(l)]
    kicked = ""
    for line in lines:
        for marker in _KICK_MARKERS:
            if marker in line:
                kicked = line.strip()
                break
        if kicked:
            break
    return {
        "log": str(path),
        "joined_count": len(joined),
        "last_join_line": lines[joined[-1]].strip() if joined else None,
        "kicked": bool(kicked),
        "kick_reason": kicked or None,
    }


def tail(path: Path, lines: int = 40) -> list[str]:
    return read_lines(path, limit=lines)
