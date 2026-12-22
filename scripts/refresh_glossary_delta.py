#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""发版前一条命令刷新「词库增量补丁」。

做三件事，按顺序：
  1) 查官方有没有更新：i18n-dict（A）与 CFPA 1.21 语言包（B）各取「最新且带目标资产」的
     release，和本地 state.json 比 tag；没变就直接用缓存，变了才下载（走 gh-proxy 镜像）。
  2) 本地 jar 自举（C）：扫本机各整合包实例 jar 里的 en_us × zh_cn 配对。
     同一文件名只扫一次（跨实例去重），清单落到 build/glossary_cache/jar_list.txt。
  3) 调 gen_glossary_delta.py 生成，再与 assets/delta_builtin_glossary.json 做差异对比。
     默认只报告、不写回；加 --apply 才写资产并同步计数常量与测试断言。

常用：
  python scripts/refresh_glossary_delta.py              # 只体检：看官方更新 + 新产出条数 + 差异
  python scripts/refresh_glossary_delta.py --apply      # 写回资产并改 460035/30145 这类常量
  python scripts/refresh_glossary_delta.py --offline    # 完全用缓存，不联网
  python scripts/refresh_glossary_delta.py --jar-dir <目录>   # 额外纳入某个 mods 目录

注意：C 源里的 zh_cn 可能是本工具自己写进 jar 的（本工具托管的实例），
--skip-tool-managed 可以只取社区原包，避免把自己的译文当原始译料回收。
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from datetime import datetime

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(ROOT, "build", "glossary_cache")
STATE_PATH = os.path.join(CACHE, "state.json")
ASSET = os.path.join(ROOT, "assets", "delta_builtin_glossary.json")
GLOSSARY_DART = os.path.join(ROOT, "lib", "core", "glossary.dart")
GEN = os.path.join(ROOT, "scripts", "gen_glossary_delta.py")

UA = {"User-Agent": "mc-localizer-glossary-refresh"}
MIRRORS = ["https://gh-proxy.com/", "https://ghfast.top/", ""]

# A: i18n-dict 只要 Dict-Mini.json（{英文: [译名...]}，不必和英文配对）
SRC_A = {
    "key": "A_DictMini",
    "repo": "VM-Chinese-translate-group/i18n-Dict-Extender",
    "asset": re.compile(r"^Dict-Mini\.json$"),
    "file": "Dict-Mini.json",
}
# B: CFPA 1.21 语言包。注意 CFPA 的 "latest" 是陈旧的 autobuild 滚动版，
#    必须列出 release 列表按 published_at 取最新且带目标资产的 Snapshot。
SRC_B = {
    "key": "B_CFPA",
    "repo": "CFPAOrg/Minecraft-Mod-Language-Package",
    "asset": re.compile(r"^Minecraft-Mod-Language-Modpack-1-21\.zip$"),
    "file": "cfpa121.zip",
}

DEFAULT_JAR_ROOTS = [
    r"D:\MCWorkshop\.minecraft\versions",
    r"D:\mc_cov_test\pack\overrides",
]


# ---------------------------------------------------------------- 基础工具
def say(msg=""):
    print(msg, flush=True)


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.1f} {unit}" if unit != "B" else f"{int(n)} B"
        n /= 1024


def load_state():
    if os.path.isfile(STATE_PATH):
        try:
            return json.load(open(STATE_PATH, encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            pass
    return {}


def save_state(state):
    os.makedirs(CACHE, exist_ok=True)
    state["updated_at"] = datetime.now().astimezone().isoformat(timespec="seconds")
    with open(STATE_PATH, "w", encoding="utf-8") as fh:
        json.dump(state, fh, ensure_ascii=False, indent=2)


# ---------------------------------------------------------------- 官方更新探测
def api_json(url):
    req = urllib.request.Request(url, headers=UA)
    with urllib.request.urlopen(req, timeout=40) as resp:
        return json.loads(resp.read().decode("utf-8"))


def pick_latest(src):
    """返回 (tag, published_at, asset_name, size, browser_download_url)。"""
    releases = api_json(
        f"https://api.github.com/repos/{src['repo']}/releases?per_page=30"
    )
    hits = []
    for rel in releases:
        if rel.get("draft"):
            continue
        for a in rel.get("assets", []):
            if src["asset"].match(a["name"]):
                hits.append((rel["published_at"], rel["tag_name"], a))
                break
    if not hits:
        return None
    hits.sort(key=lambda t: t[0], reverse=True)
    published, tag, asset = hits[0]
    return tag, published, asset["name"], asset["size"], asset["browser_download_url"]


def download(url, dest, expect_size=0):
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    part = dest + ".part"
    last_err = None
    for prefix in MIRRORS:
        target = prefix + url if prefix else url
        try:
            req = urllib.request.Request(target, headers=UA)
            t0 = time.time()
            with urllib.request.urlopen(req, timeout=90) as resp, open(part, "wb") as fh:
                total, got, tick = expect_size, 0, time.time()
                while True:
                    chunk = resp.read(1 << 18)
                    if not chunk:
                        break
                    fh.write(chunk)
                    got += len(chunk)
                    if time.time() - tick > 2:
                        tick = time.time()
                        pct = f"{got * 100 // total}%" if total else "?"
                        say(f"    {human(got)} / {human(total)} ({pct})")
            if expect_size and os.path.getsize(part) != expect_size:
                raise IOError(
                    f"大小不符 {os.path.getsize(part)} != {expect_size}"
                )
            os.replace(part, dest)
            say(f"    完成 {human(os.path.getsize(dest))}，{time.time() - t0:.1f}s，"
                f"源={(prefix or 'github 直连')}")
            return True
        except (urllib.error.URLError, OSError, IOError) as exc:
            last_err = exc
            say(f"    × {(prefix or 'github 直连')} 失败：{exc}")
            if os.path.exists(part):
                os.remove(part)
    say(f"    × 全部镜像失败：{last_err}")
    return False


def ensure_source(src, state, offline):
    """确保 <cache>/<file> 是最新版；返回本地路径或 None。"""
    cached = os.path.join(CACHE, src["file"])
    rec = state.get(src["key"], {})
    if offline:
        if os.path.isfile(cached):
            say(f"  [offline] 复用缓存 {src['file']}（{human(os.path.getsize(cached))}）")
            return cached
        say(f"  [offline] 缺缓存 {src['file']}，跳过该源")
        return None
    try:
        info = pick_latest(src)
    except (urllib.error.URLError, OSError) as exc:
        say(f"  ! 查询 GitHub API 失败：{exc}")
        if os.path.isfile(cached):
            say(f"  → 退回缓存 {src['file']}")
            return cached
        return None
    if not info:
        say("  ! 未找到匹配资产的 release")
        return cached if os.path.isfile(cached) else None
    tag, published, name, size, url = info
    say(f"  最新：{tag}（{published[:10]}） {name} {human(size)}")
    if rec.get("tag") == tag and os.path.isfile(cached) and \
            os.path.getsize(cached) == size:
        say("  → 与本地一致，跳过下载")
        return cached
    if rec.get("tag") and rec["tag"] != tag:
        say(f"  → 有更新：{rec['tag']} → {tag}")
    if os.path.isfile(cached):
        os.remove(cached)
    if not download(url, cached, size):
        return None
    state[src["key"]] = {
        "tag": tag,
        "published_at": published,
        "asset": name,
        "bytes": size,
        "fetched_at": datetime.now().astimezone().isoformat(timespec="seconds"),
    }
    save_state(state)
    return cached


# ---------------------------------------------------------------- jar 池
def made_label(root, mods):
    """给 jar 池一个短名字：实例名，或样本包目录名（pack/overrides）。"""
    parent = os.path.dirname(mods)
    if "versions" in root.lower():
        return os.path.relpath(parent, root)
    # 样本包根下直接就是 mods/，标签取 mods 的父目录名 + 上一级（pack/overrides）
    grand = os.path.basename(os.path.dirname(parent))
    return f"{grand}/{os.path.basename(parent)}".strip("/")


def discover_jars(roots, skip_tool_managed):
    """返回 [(jar 路径, 来源标签)]，同名 jar 只留一份（优先体积大的）。"""
    picked = {}
    pools = []
    for root in roots:
        if not os.path.isdir(root):
            continue
        # 根目录本身就带 mods/（样本包 overrides）
        entries = [root] if os.path.basename(root) == "mods" else \
            [os.path.join(root, n) for n in sorted(os.listdir(root))]
        for entry in entries:
            mods = entry if os.path.basename(entry) == "mods" else \
                os.path.join(entry, "mods")
            if not os.path.isdir(mods):
                continue
            tool_managed = os.path.isfile(
                os.path.join(os.path.dirname(mods), ".mcworkshop-pack.json")
            )
            if tool_managed and skip_tool_managed:
                pools.append({"mods": mods, "label": made_label(root, mods),
                              "count": 0, "tool": True, "skipped": True})
                continue
            jars = [os.path.join(mods, n) for n in os.listdir(mods)
                    if n.lower().endswith(".jar")]
            pools.append({"mods": mods, "label": made_label(root, mods),
                          "count": len(jars), "tool": tool_managed,
                          "skipped": False})
            for p in jars:
                name = os.path.basename(p).lower()
                size = os.path.getsize(p)
                prev = picked.get(name)
                if prev is None or size > prev[1]:
                    picked[name] = (p, size, made_label(root, mods))
    return picked, pools


# ---------------------------------------------------------------- 生成与对比
def run_generator(dict_mini, cfpa_zip, jar_list_path, out_path):
    cmd = [sys.executable, GEN, "--out", out_path, "--root", ROOT]
    if dict_mini:
        cmd += ["--dict-mini", dict_mini]
    if cfpa_zip:
        cmd += ["--cfpa-zip", cfpa_zip]
    if jar_list_path:
        cmd += ["--jar-list", jar_list_path]
    say("  执行：" + " ".join(os.path.basename(c) if c.startswith(ROOT) else c
                             for c in cmd))
    proc = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8",
                          errors="replace")
    for line in (proc.stdout or "").splitlines():
        say("  | " + line)
    if proc.returncode != 0:
        say("  × 生成失败：")
        say(proc.stderr or "")
        raise SystemExit(1)
    return out_path


def diff_report(new_path):
    new = json.load(open(new_path, encoding="utf-8")) if os.path.isfile(new_path) else {}
    old = json.load(open(ASSET, encoding="utf-8")) if os.path.isfile(ASSET) else {}
    added = [k for k in new if k not in old]
    removed = [k for k in old if k not in new]
    changed = [k for k in new if k in old and new[k] != old[k]]
    say("")
    say("===== 与现有资产对比 =====")
    say(f"  现有 {len(old)} 条 → 新版 {len(new)} 条  "
        f"(净 {len(new) - len(old):+d})")
    say(f"  新增 {len(added)} / 消失 {len(removed)} / 译文变更 {len(changed)}")
    lines = []
    for title, keys, get in (
        ("新增", added[:60], lambda k: f"+ {k}  →  {new[k]}"),
        ("消失", removed[:60], lambda k: f"- {k}  →  {old[k]}"),
        ("变更", changed[:60], lambda k: f"~ {k}  {old[k]} → {new[k]}"),
    ):
        if keys:
            lines.append(f"--- {title}（最多列 60 条）")
            lines += [get(k) for k in keys]
    if lines:
        path = os.path.join(CACHE, "delta_diff.txt")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
        say(f"  明细：{path}")
        for ln in lines[:24]:
            say("    " + ln)
        if len(lines) > 24:
            say(f"    …（共 {len(lines)} 行，见文件）")
    return len(old), len(new), len(added), len(removed), len(changed)


def bump_constants(old_total, new_total, old_delta, new_delta):
    """同步 kBuiltinEffectiveGlossaryCount 与测试里的硬编码断言。"""
    touched = []

    src = open(GLOSSARY_DART, encoding="utf-8").read()
    new_src, n = re.subn(
        r"(kBuiltinEffectiveGlossaryCount\s*=\s*)(\d+)", rf"\g<1>{new_total}", src
    )
    if n and new_src != src:
        open(GLOSSARY_DART, "w", encoding="utf-8", newline="").write(new_src)
        touched.append(f"lib/core/glossary.dart  ({old_total} → {new_total})")

    for dirpath, _dirs, files in os.walk(os.path.join(ROOT, "test")):
        for name in files:
            if not name.endswith(".dart"):
                continue
            p = os.path.join(dirpath, name)
            text = open(p, encoding="utf-8").read()
            orig = text
            hits = []
            if str(old_total) in text:
                text = text.replace(str(old_total), str(new_total))
                hits.append(f"{old_total}→{new_total}")
            if old_delta != new_delta and str(old_delta) in text:
                text = text.replace(str(old_delta), str(new_delta))
                hits.append(f"{old_delta}→{new_delta}")
            if text != orig:
                open(p, "w", encoding="utf-8", newline="").write(text)
                touched.append(f"{os.path.relpath(p, ROOT)}  ({', '.join(hits)})")
    return touched


def current_constants():
    src = open(GLOSSARY_DART, encoding="utf-8").read()
    m = re.search(r"kBuiltinEffectiveGlossaryCount\s*=\s*(\d+)", src)
    total = int(m.group(1)) if m else 0
    delta = len(json.load(open(ASSET, encoding="utf-8"))) if os.path.isfile(ASSET) else 0
    return total, delta


# ---------------------------------------------------------------- 主流程
def main():
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except AttributeError:
        pass

    ap = argparse.ArgumentParser()
    ap.add_argument("--apply", action="store_true", help="写回资产并同步常量/测试断言")
    ap.add_argument("--offline", action="store_true", help="只用缓存，不查官方更新")
    ap.add_argument("--jar-dir", action="append", default=[], help="额外的整合包根目录或 mods 目录")
    ap.add_argument("--jar-root", action="append", default=[], help="自动扫描根（默认见脚本）")
    ap.add_argument("--skip-tool-managed", action="store_true",
                    help="跳过本工具托管的实例，避免回收自己写进 jar 的译文")
    ap.add_argument("--no-jars", action="store_true", help="跳过 C 源")
    ap.add_argument("--out", default=os.path.join(CACHE, "delta.json"))
    args = ap.parse_args()

    os.makedirs(CACHE, exist_ok=True)
    state = load_state()
    t0 = time.time()
    say("=" * 68)
    say("词库增量补丁刷新")
    say(f"项目 {ROOT}")
    say(f"缓存 {CACHE}")
    say("=" * 68)

    say("\n[1/4] 检查官方更新")
    say(f"  A i18n-dict  {SRC_A['repo']}")
    dict_mini = ensure_source(SRC_A, state, args.offline)
    say(f"  B CFPA 1.21  {SRC_B['repo']}")
    cfpa_zip = ensure_source(SRC_B, state, args.offline)

    say("\n[2/4] 汇总本地 jar（C 源）")
    jar_list_path = None
    if args.no_jars:
        say("  已跳过（--no-jars）")
    else:
        roots = args.jar_root or DEFAULT_JAR_ROOTS
        roots = roots + args.jar_dir
        picked, pools = discover_jars(roots, args.skip_tool_managed)
        for pool in pools:
            state_txt = "跳过" if pool["skipped"] else \
                ("本工具托管" if pool["tool"] else "社区原包")
            say(f"  {pool['label']:<32} jar={pool['count']:<5} {state_txt}")
        jar_list_path = os.path.join(CACHE, "jar_list.txt")
        with open(jar_list_path, "w", encoding="utf-8") as fh:
            for name in sorted(picked):
                fh.write(picked[name][0] + "\n")
        total_mb = sum(v[1] for v in picked.values()) / 1048576
        say(f"  去重后唯一 jar {len(picked)} 个，{total_mb:.0f} MB → {jar_list_path}")
        recycled = [p for p in pools if p["tool"] and not p["skipped"]]
        if recycled:
            say(f"  · 注意：{len(recycled)} 个池由本工具托管过，C 源会把本工具历史写入的 "
                f"zh_cn 当译料回收；只要社区原包请加 --skip-tool-managed")
        prev_jars = state.get("jars", {}).get("unique")
        if prev_jars is not None and prev_jars != len(picked):
            say(f"  · 与上次相比 jar 池 {prev_jars} → {len(picked)}")
        state["jars"] = {
            "unique": len(picked),
            "bytes": sum(v[1] for v in picked.values()),
            "pools": [{"label": p["label"], "count": p["count"],
                       "tool": p["tool"], "skipped": p["skipped"]} for p in pools],
            "scanned_at": datetime.now().astimezone().isoformat(timespec="seconds"),
        }
        save_state(state)

    say("\n[3/4] 生成增量层")
    run_generator(dict_mini, cfpa_zip, jar_list_path, args.out)

    say("\n[4/4] 差异对比")
    old_n, new_n, added, removed, changed = diff_report(args.out)

    if args.apply:
        if new_n == 0:
            say("\n× 新产出为空，拒绝写回")
            raise SystemExit(1)
        old_total, old_delta = current_constants()
        shutil.copyfile(args.out, ASSET)
        new_total = old_total - old_delta + new_n
        say(f"\n[apply] 资产已写入 assets/delta_builtin_glossary.json（{new_n} 条）")
        for line in bump_constants(old_total, new_total, old_delta, new_n):
            say(f"[apply] 更新 {line}")
        say(f"[apply] kBuiltinEffectiveGlossaryCount = {new_total}")
        say("[apply] 下一步建议：")
        say("    E:\\flutter\\bin\\flutter.bat analyze")
        say("    E:\\flutter\\bin\\flutter.bat test test/delta_glossary_probe_test.dart")
    else:
        say("\n（仅体检，未写回。确认无误后加 --apply）")

    say("")
    say(f"耗时 {time.time() - t0:.1f}s")


if __name__ == "__main__":
    main()
