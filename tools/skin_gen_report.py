#!/usr/bin/env python3
"""皮肤生成埋点报告：把 skin_gen_log.jsonl 聚合成人可读的诊断输出。

## 为什么是 Python 而不是 Dart

`sink` 和聚合逻辑已经在 `lib/core/diagnostics/skin_gen_diagnostics.dart` 里用
Dart 实现并做了单测。这个脚本是**运维侧的另一半**：它不重复实现业务逻辑，
只做「换个角度读同一批数据」——统计、排序、找出值得注意的异常。
放进 test/ 会污染测试套件，写成 Dart exe 每次又得编译，都不合适。

两边的口径必须一致，尤其是 `gaps` 字段的判定（见 Dart 侧 `detectFieldGaps`）。
本脚本不重新判定，**只读 Dart 已经判好的结果**，所以不存在口径分叉。

## 用法

    python tools/skin_gen_report.py                      # 读默认数据目录
    python tools/skin_gen_report.py --data D:/MCWorkshop/userdata
    python tools/skin_gen_report.py --json               # 机器可读
    python tools/skin_gen_report.py --quiet              # 只输出关键结论

默认路径按 Windows 部署布局：`D:/MCWorkshop/userdata/skin_gen_log.jsonl`。
"""

from __future__ import annotations

import argparse
import json
import os
import statistics
import sys
from collections import Counter, defaultdict
from datetime import datetime
from pathlib import Path

# 字段缺失的中文说明。顺序与 Dart 侧 SkinFieldGap 枚举一致。
GAP_LABELS = {
    "shading": "着色方式 shading",
    "bodyBase": "躯干底色 body.base",
    "armsBase": "手臂底色 arms.base",
    "legsBase": "腿部底色 legs.base",
    "trimOutline": "外层描边 outer.trimOutline",
    "patternColor": "花纹色 patternColor",
}

TRIGGER_LABELS = {
    "create": "首次生成",
    "regenerate": "换一批",
    "retry": "重试",
    "tune": "微调",
}

DEFAULT_DATA_DIRS = [
    Path("D:/MCWorkshop/userdata"),
    Path(os.environ.get("LOCALAPPDATA", "")) / "MCWorkshop",
    Path.home() / "MCWorkshop" / "userdata",
]


def find_log(explicit: str | None) -> Path | None:
    """定位日志文件。显式路径优先，其次按常见部署布局猜。"""
    if explicit:
        p = Path(explicit)
        if p.is_dir():
            p = p / "skin_gen_log.jsonl"
        return p if p.exists() else None
    for d in DEFAULT_DATA_DIRS:
        if not str(d):
            continue
        p = d / "skin_gen_log.jsonl"
        if p.exists():
            return p
    return None


def load_records(path: Path) -> tuple[list[dict], int]:
    """读日志，返回 (有效记录, 坏行数)。坏行跳过，不让一条脏数据毁掉整份报告。"""
    records: list[dict] = []
    bad = 0
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            bad += 1
            continue
        if isinstance(obj, dict):
            records.append(obj)
        else:
            bad += 1
    return records, bad


def pct(n: int, total: int) -> str:
    return "—" if total == 0 else f"{n * 100 / total:.0f}%"


def build_summary(records: list[dict]) -> dict:
    """与 Dart 侧 SkinGenSummary.fromRecords 同一口径：
    **canonical 预设不经过模型，不计入猜错率分母。**"""
    model_runs = [r for r in records if not r.get("fromPreset")]
    preset = len(records) - len(model_runs)

    gaps = Counter()
    for r in model_runs:
        for g in r.get("gaps") or []:
            gaps[g] += 1

    ok = sum(1 for r in records if r.get("ok"))
    fails = [r for r in records if not r.get("ok")]

    expand_chars = [r["expandChars"] for r in model_runs
                    if isinstance(r.get("expandChars"), int)]
    expand_failed = sum(1 for r in model_runs if r.get("expandError"))
    recipe_ms = [r["recipeMs"] for r in model_runs
                 if isinstance(r.get("recipeMs"), int)]
    expand_ms = [r["expandMs"] for r in model_runs
                 if isinstance(r.get("expandMs"), int)]
    palettes = [r["paletteCount"] for r in records
                if isinstance(r.get("paletteCount"), int) and r["paletteCount"] > 0]

    triggers = Counter(r.get("trigger", "create") for r in records)
    models = Counter(r.get("model", "") for r in model_runs if r.get("model"))

    pattern_cleared = sum(r.get("patternCleared", 0) for r in model_runs)
    cape_on = sum(1 for r in model_runs if r.get("capeOverride") == "forcedOn")
    cape_off = sum(1 for r in model_runs if r.get("capeOverride") == "forcedOff")

    def stats(xs: list[int]) -> dict:
        if not xs:
            return {"n": 0}
        return {
            "n": len(xs),
            "min": min(xs),
            "median": statistics.median(xs),
            "max": max(xs),
            "mean": round(statistics.fmean(xs), 1),
        }

    return {
        "total": len(records),
        "ok": ok,
        "modelRuns": len(model_runs),
        "preset": preset,
        "gaps": dict(gaps),
        "gapRate": {k: round(v / len(model_runs), 4) if model_runs else 0
                    for k, v in gaps.items()},
        "expandChars": stats(expand_chars),
        "expandFailed": expand_failed,
        "expandMs": stats(expand_ms),
        "recipeMs": stats(recipe_ms),
        "palette": stats(palettes),
        "triggers": dict(triggers),
        "models": dict(models),
        "patternCleared": pattern_cleared,
        "capeForcedOn": cape_on,
        "capeForcedOff": cape_off,
        "fails": fails,
    }


def print_report(path: Path, s: dict, bad: int, records: list[dict]) -> None:
    total = s["total"]
    model_runs = s["modelRuns"]

    print("=" * 66)
    print(f"皮肤生成诊断报告  ·  {path}")
    print("=" * 66)

    if total == 0:
        print("\n日志为空。跑几次皮肤生成后再来。")
        return

    # —— 概览 ——
    times = sorted(
        r.get("time", "") for r in records if isinstance(r.get("time"), str)
    )
    span = ""
    if len(times) >= 2:
        span = f"  ·  时间跨度 {times[0][:10]} → {times[-1][:10]}"
    print(f"\n【概览】共 {total} 次生成  ·  成功 {s['ok']}"
          f"  ·  失败 {total - s['ok']}{span}")
    print(f"  经过模型 {model_runs} 次  ·  本地预设 {s['preset']} 次"
          f"（预设不参与猜错率统计）")
    if bad:
        print(f"  ⚠ 跳过 {bad} 行无法解析的记录")

    if s["triggers"]:
        parts = [f"{TRIGGER_LABELS.get(k, k)} {v}" for k, v in
                 sorted(s["triggers"].items(), key=lambda kv: -kv[1])]
        print(f"  触发方式：{'  ·  '.join(parts)}")

    # —— 字段缺失（核心）——
    # shading 单独列出、不进主表：它本来就已被移出提示词，模型永远不可能给值，
    # 所以缺失率恒为 100%（不含预设）。把这个「结构性必然」混进主表会让人误以为
    # 模型在该字段上表现很差，实际是设计如此。
    print(f"\n【字段缺失率】分母 = 经过模型的 {model_runs} 次")
    print("  含义：模型没给值、由 normalizeRenderFields() 兜底补上的比例。")
    print("  比例高的字段，才是真正值得在决策槽里强调的。\n")
    if model_runs == 0:
        print("  暂无模型样本。")
    else:
        rows = []
        for key in GAP_LABELS:
            if key == "shading":
                continue  # 结构性必缺，见上方注释
            n = s["gaps"].get(key, 0)
            rows.append((key, n, s["gapRate"].get(key, 0)))
        # 已知盲区单独标注，避免被误读成「模型从不漏 trimOutline」。
        for key, n, rate in sorted(rows, key=lambda r: -r[2]):
            label = GAP_LABELS[key]
            bar = "█" * max(0, int(rate * 30))
            note = ""
            if key == "trimOutline":
                note = "  ← 已知盲区：默认值 true，对象层面测不出缺失"
            print(f"  {label:<22} {n:>4}  {rate * 100:>5.1f}%  {bar}{note}")

        # 结构性字段单列说明，避免被当成问题。
        sh = s["gaps"].get("shading", 0)
        print(f"\n  （不着色方式 shading {sh}/{model_runs} 恒为缺失——"
              f"该字段已移出提示词，由渲染侧统一注入 ramp，不是模型问题）")

    # —— 扩写 ——
    ec = s["expandChars"]
    print(f"\n【扩写】")
    if ec.get("n"):
        print(f"  字数：中位 {ec['median']:.0f}  ·  均值 {ec['mean']}"
              f"  ·  范围 {ec['min']}–{ec['max']}  ·  样本 {ec['n']}")
        print("  参考：平角色 60–80 词（约 350–500 字符），多部件可 150+ "
              "（约 800+ 字符）。")
        if ec["min"] < 200:
            print("  ⚠ 有扩写短于 200 字符，可能被截断或模型偷懒。")
        if ec["max"] > 2400:
            print("  ⚠ 有扩写超过 2400 字符，注意 clampExpandedText 是否在压尾。")
    else:
        print("  无扩写样本（可能都命中了本地预设或关掉了自动扩写）。")
    if s["expandFailed"]:
        print(f"  ⚠ 扩写失败 {s['expandFailed']} 次")

    # —— 耗时 ——
    rm, em = s["recipeMs"], s["expandMs"]
    print(f"\n【耗时】")
    if em.get("n"):
        print(f"  扩写  中位 {em['median']:.0f}ms  ·  "
              f"范围 {em['min']}–{em['max']}ms")
    if rm.get("n"):
        print(f"  配方  中位 {rm['median']:.0f}ms  ·  "
              f"范围 {rm['min']}–{rm['max']}ms")
        if rm["median"] > 30000:
            print("  ⚠ 配方中位耗时超过 30s，用户体感会明显卡。")

    # —— 调色板 ——
    pal = s["palette"]
    if pal.get("n"):
        print(f"\n【调色板】")
        print(f"  色数：中位 {pal['median']:.0f}  ·  范围 "
              f"{pal['min']}–{pal['max']}  ·  样本 {pal['n']}")
        print("  参考基线（208 份开发期配方）：中位 11，min 9，max 14。")
        if pal["max"] > 20:
            print("  ⚠ 有调色板超过 20 色，注意 colorLimit 是否失效。")
        if pal["min"] < 8:
            print("  ⚠ 有调色板少于 8 色，层次会不够。")

    # —— 本地兜底的痕迹 ——
    print(f"\n【本地兜底（模型没做到、代码补了）】")
    print(f"  纹样被清空：{s['patternCleared']} 处"
          f"{'  ← 模型在没点名花纹时脑补了纹样' if s['patternCleared'] else ''}")
    print(f"  披风强制改写：开 {s['capeForcedOn']}  ·  关 {s['capeForcedOff']}")

    # —— 模型分布 ——
    if s["models"]:
        print(f"\n【模型分布】")
        for m, n in sorted(s["models"].items(), key=lambda kv: -kv[1]):
            print(f"  {m:<32} {n:>4} 次")

    # —— 失败明细 ——
    if s["fails"]:
        print(f"\n【失败明细】")
        for r in s["fails"][-8:]:
            t = (r.get("time") or "")[:19].replace("T", " ")
            phase = r.get("failPhase") or "?"
            reason = (r.get("failReason") or "")[:90]
            print(f"  {t}  [{phase}] {reason}")
        if len(s["fails"]) > 8:
            print(f"  …… 另有 {len(s['fails']) - 8} 条")

    print()


def main() -> int:
    ap = argparse.ArgumentParser(description="皮肤生成埋点诊断报告")
    ap.add_argument("--data", help="userdata 目录或 jsonl 路径")
    ap.add_argument("--json", action="store_true", help="输出机器可读 JSON")
    ap.add_argument("--quiet", action="store_true", help="只输出关键结论")
    args = ap.parse_args()

    path = find_log(args.data)
    if path is None:
        if args.json:
            print(json.dumps({"error": "未找到 skin_gen_log.jsonl"}, ensure_ascii=False))
        else:
            print("未找到 skin_gen_log.jsonl。", file=sys.stderr)
            print("用 --data 指定 userdata 目录，例如：", file=sys.stderr)
            print("  python tools/skin_gen_report.py --data D:/MCWorkshop/userdata",
                  file=sys.stderr)
        return 1

    records, bad = load_records(path)
    s = build_summary(records)

    if args.json:
        out = {k: v for k, v in s.items() if k != "fails"}
        out["fails"] = [
            {"time": r.get("time"), "phase": r.get("failPhase"),
             "reason": r.get("failReason")}
            for r in s["fails"]
        ]
        out["badLines"] = bad
        print(json.dumps(out, ensure_ascii=False, indent=2))
        return 0

    if args.quiet:
        print(f"共 {s['total']} 次 · 模型 {s['modelRuns']} 次 · "
              f"成功 {s['ok']}")
        for key in GAP_LABELS:
            if key == "shading":
                continue  # 结构性必缺，不是模型问题
            n = s["gaps"].get(key, 0)
            if n:
                print(f"  {GAP_LABELS[key]}：{s['gapRate'][key] * 100:.0f}% ({n})")
        return 0

    print_report(path, s, bad, records)
    return 0


if __name__ == "__main__":
    sys.exit(main())
