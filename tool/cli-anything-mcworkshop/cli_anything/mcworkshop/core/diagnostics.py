"""Failure classification and Markdown report archiving for real-machine tests."""
from __future__ import annotations

import json
import re
import shutil
from datetime import datetime
from pathlib import Path
from typing import Any

CATEGORY_LABELS = {
    "auth_401": "微软认证失效（401）",
    "log4j": "Log4j 配置加载失败",
    "no_instance": "未扫描到可用实例",
    "missing_files": "启动依赖文件缺失",
    "java": "Java 运行时问题",
    "crash": "游戏进程崩溃",
    "timeout": "等待主菜单超时",
    "ok": "通过",
    "unknown": "未归类失败",
}


def _text(result: dict[str, Any] | None) -> str:
    if not result:
        return ""
    parts = [
        json.dumps(result, ensure_ascii=False),
        " ".join(result.get("stdout_tail") or []),
        result.get("stderr") or "",
        result.get("diagnosis") or "",
        result.get("error") or "",
    ]
    return "\n".join(parts)


def classify_launch(result: dict[str, Any] | None) -> dict[str, Any]:
    """Turn a launch-smoke result into a structured, actionable diagnosis."""
    if not result:
        return {
            "category": "not_provided",
            "label": "未提供启动结果",
            "evidence": ["本次没有 launch-smoke 结果，无法判定游戏启动链路"],
            "suggestions": ["如需验证游戏启动，先跑 launch-smoke --json 并把结果喂给 report"],
        }
    if result.get("success"):
        return {"category": "ok", "label": CATEGORY_LABELS["ok"], "evidence": [], "suggestions": []}

    text = _text(result)
    evidence: list[str] = []
    suggestions: list[str] = []
    category = "unknown"

    if result.get("auth_401") or "InvalidCredentialsException" in text or "Status: 401" in text:
        category = "auth_401"
        evidence.append("日志出现 InvalidCredentialsException / Status: 401")
        suggestions.append("在启动器中重新登录微软账号，或改为离线/外置登录后再测")
    if re.search(r"Log4j.*(failed|error|Reconfiguration)", text, re.IGNORECASE):
        if category == "unknown":
            category = "log4j"
        evidence.append("日志出现 Log4j Reconfiguration failed")
        suggestions.append("检查实例 log4j2.xml / 版本 JSON 的 logging 配置是否被整合包覆盖")
    if "没有扫描到实例" in text or "no instances" in text.lower():
        category = "no_instance"
        evidence.append("指定 .minecraft 目录没有 versions/<id>/<id>.json 实例")
        suggestions.append("用 --mc-dir 指向包含 versions 的真实实例目录，例如整合包内的 .minecraft")
    if "MISS " in text or "missingFiles" in text and "0" not in text:
        if category == "unknown":
            category = "missing_files"
        evidence.append("启动计划报告缺失文件")
        suggestions.append("先跑 probe launch-plan 查看 MISS 清单，补齐依赖文件或换实例")
    if re.search(r"ClassNotFoundException|NoClassDefFoundError|UnsupportedClassVersion", text):
        category = "crash"
        evidence.append("出现 Java 类缺失或版本不兼容异常")
        suggestions.append("用 probe launch-plan 确认 Java 主版本与实例要求一致")
    if "超时" in result.get("diagnosis", "") or "timeout" in result.get("diagnosis", "").lower():
        if category == "unknown":
            category = "timeout"
        evidence.append(result.get("diagnosis") or "等待主菜单超时")
        suggestions.append("结合日志中的认证/Log4j 错误判断是卡在登录还是渲染初始化")

    if not evidence:
        evidence.append(result.get("diagnosis") or result.get("error") or "进程未能在超时前进入主菜单")
    if not suggestions:
        suggestions.append("查看原始日志；必要时先跑 probe launch-plan 做不启动游戏的预检")
    return {
        "category": category,
        "label": CATEGORY_LABELS.get(category, CATEGORY_LABELS["unknown"]),
        "evidence": evidence,
        "suggestions": suggestions,
    }


def classify_overall(
    *,
    launch: dict[str, Any] | None,
    capture: dict[str, Any] | None,
    probe: dict[str, Any] | None,
    stages: list[dict[str, Any]] | None = None,
    localize: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Aggregate every provided test result into one verdict.

    Previously the report only looked at launch.success, so a capture-only run
    was always reported as failed. Now each provided artifact contributes.
    """
    checks: list[tuple[str, bool | None]] = []
    evidence: list[str] = []
    if launch is not None:
        checks.append(("启动冒烟", bool(launch.get("success"))))
        if not launch.get("success"):
            evidence.append("启动冒烟未通过")
    else:
        evidence.append("未提供启动结果（不代表失败）")
    if capture is not None:
        checks.append(("界面截图", bool(capture.get("success"))))
        if not capture.get("success"):
            evidence.append("界面截图未通过")
    if probe is not None:
        checks.append(("启动计划预检", bool(probe.get("success"))))
        if not probe.get("success"):
            evidence.append("启动计划预检未通过")
    if localize is not None:
        checks.append(("整合包汉化", bool(localize.get("success"))))
        if not localize.get("success"):
            evidence.append("整合包汉化未通过")
    for stage in stages or []:
        if stage.get("optional") and not stage.get("provided", True):
            continue
        if "success" in stage:
            checks.append((stage.get("name", "阶段"), bool(stage["success"])))
            if not stage["success"]:
                evidence.append(f"{stage.get('name', '阶段')}未通过")

    failed = [name for name, ok in checks if not ok]
    passed_count = sum(1 for _, ok in checks if ok)
    if not checks:
        category, label = "not_provided", "未提供任何测试结果"
    elif failed:
        category, label = "failed", f"未通过（{len(failed)}/{len(checks)} 项：{'、'.join(failed)}）"
    else:
        category, label = "ok", f"通过（{passed_count}/{len(checks)} 项）"
    return {
        "category": category,
        "label": label,
        "evidence": evidence or [f"共 {len(checks)} 项检查全部通过"],
        "checks": [{"name": name, "passed": ok} for name, ok in checks],
    }


def _fmt_list(items: list[str], empty: str = "（无）") -> str:
    return "\n".join(f"- {item}" for item in items) if items else empty


def build_report(
    *,
    launch: dict[str, Any] | None = None,
    capture: dict[str, Any] | None = None,
    probe: dict[str, Any] | None = None,
    meta: dict[str, Any] | None = None,
    stages: list[dict[str, Any]] | None = None,
    localize: dict[str, Any] | None = None,
) -> str:
    """Render a human-readable Markdown report from structured results."""
    diagnosis = classify_launch(launch)
    overall = classify_overall(launch=launch, capture=capture, probe=probe, stages=stages, localize=localize)
    meta = meta or {}
    lines = [
        "# MC 模组工坊实机测试报告",
        "",
        f"生成时间：{meta.get('generated_at', datetime.now().isoformat(timespec='seconds'))}",
        f"测试实例：{meta.get('instance') or '默认'}",
        f"综合判定：**{overall['label']}** (`{overall['category']}`)",
        "",
        "## 检查项汇总",
        "",
        _fmt_list(
            [f"{'通过' if item['passed'] else '未通过'}：{item['name']}" for item in overall["checks"]],
            "（无）",
        ),
        "",
        "## 失败归因",
        "",
        f"- 分类：**{diagnosis['label']}** (`{diagnosis['category']}`)",
        "- 证据：",
        _fmt_list(diagnosis["evidence"]),
        "- 建议：",
        _fmt_list(diagnosis["suggestions"]),
        "",
        "## Minecraft 启动冒烟",
        "",
    ]
    if launch:
        lines += [
            f"- 成功：{'是' if launch.get('success') else '否'}",
            f"- 退出码：{launch.get('exit_code')}",
            f"- 进入主菜单：{'是' if launch.get('reached_menu') else '否'}",
            f"- 耗时：{launch.get('duration_sec')} 秒",
            f"- 原始诊断：{launch.get('diagnosis') or '（无）'}",
        ]
        if launch.get("crash_report"):
            lines.append(f"- 崩溃报告：{launch['crash_report']}")
        lines.append("")
        lines.append("<details><summary>日志尾部</summary>")
        lines.append("")
        lines.append("```text")
        lines.extend(launch.get("stdout_tail") or [])
        lines.append("```")
        lines.append("")
        lines.append("</details>")
    else:
        lines.append("（未提供启动结果）")
        lines.append("")

    lines += ["## 界面截图", ""]
    if capture:
        lines.append(f"- 成功：{'是' if capture.get('success') else '否'}")
        lines.append(f"- 窗口：{capture.get('window_title') or '（未找到）'}")
        for item in capture.get("screenshots") or []:
            lines.append(f"- 截图：`{item['path']}`（{item.get('size_bytes', 0)} 字节）")
    else:
        lines.append("（未提供截图结果）")
    lines.append("")

    lines += ["## 启动计划预检", ""]
    if probe and probe.get("success"):
        parsed = probe.get("parsed", {})
        lines += [
            f"- 扫描到实例：{len(parsed.get('instances', []))}",
            f"- Java 运行时：{parsed.get('java_count')}",
            f"- 主类：{parsed.get('main_class') or '（无）'}",
            f"- 缺失文件：{len(parsed.get('missing_files', []))}",
            f"- ready：{parsed.get('ready')}",
            "",
            _fmt_list(parsed.get("warnings", [])),
        ]
    else:
        lines.append("（未提供预检结果）")
    lines.append("")

    lines += ["## 整合包汉化", ""]
    if localize:
        result = localize.get("result", {})
        lines += [
            f"- 成功：{'是' if localize.get('success') else '否'}",
            f"- 整合包：{localize.get('pack') or '（无）'}",
            f"- 退出码：{localize.get('exit_code')}",
            f"- 耗时：{localize.get('duration_sec')} 秒",
            f"- Mod 数：{result.get('localizedMods', '（无）')}",
            f"- 新译词条：{result.get('appliedKeys', '（无）')}",
            f"- 手册：{result.get('manualBooks', '（无）')} 本 / 任务书 {result.get('manualFtbFiles', '（无）')} 份",
            f"- 产物：`{localize.get('packed_path') or '（无）'}`",
        ]
        if localize.get("diagnosis"):
            lines.append(f"- 诊断：{localize['diagnosis']}")
        if localize.get("warnings"):
            lines.append("- 注意：")
            lines.extend(_fmt_list(localize["warnings"]).splitlines())
        lines.append("")
        lines.append("<details><summary>阶段进度</summary>")
        lines.append("")
        for phase in localize.get("phase_summary") or []:
            lines.append(f"- {phase['name']} {int(phase['ratio'] * 100)}% {phase['detail']}")
        lines.append("")
        lines.append("</details>")
    else:
        lines.append("（未提供汉化结果）")
    lines.append("")
    return "\n".join(lines)


def archive_report(
    *,
    out_dir: Path,
    launch: dict[str, Any] | None = None,
    capture: dict[str, Any] | None = None,
    probe: dict[str, Any] | None = None,
    meta: dict[str, Any] | None = None,
    stages: list[dict[str, Any]] | None = None,
    localize: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Write report.md + results.json and copy screenshots/logs into an archive folder."""
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    target = Path(out_dir) / "reports" / stamp
    target.mkdir(parents=True, exist_ok=True)
    diagnosis = classify_launch(launch)
    overall = classify_overall(launch=launch, capture=capture, probe=probe, stages=stages, localize=localize)
    report_meta = dict(meta or {})
    report_meta["generated_at"] = datetime.now().isoformat(timespec="seconds")
    report = build_report(launch=launch, capture=capture, probe=probe, meta=report_meta, stages=stages, localize=localize)
    report_path = target / "report.md"
    report_path.write_text(report, encoding="utf-8")
    (target / "results.json").write_text(
        json.dumps(
            {
                "meta": report_meta,
                "diagnosis": diagnosis,
                "overall": overall,
                "launch": launch,
                "capture": capture,
                "probe": probe,
                "localize": localize,
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )
    if launch:
        log = "\n".join(launch.get("stdout_tail") or []) + "\n--- stderr ---\n" + (launch.get("stderr") or "")
        (target / "launch.log").write_text(log, encoding="utf-8")
    artifacts: list[str] = []
    if capture:
        for item in capture.get("screenshots") or []:
            src = Path(item["path"])
            if src.is_file():
                dst = target / src.name
                shutil.copy2(src, dst)
                artifacts.append(str(dst))
    return {
        "success": True,
        "report": str(report_path),
        "results_json": str(target / "results.json"),
        "archived_screenshots": artifacts,
        "diagnosis": diagnosis,
        "overall": overall,
    }
