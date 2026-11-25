# -*- coding: utf-8 -*-
"""MC 模组汉化器：模型综合能力评测探针（2026-11-14）。

目标：不再只比速度，而是按「术语准确度 / 未译率 / 占位符保真 / 速度 / 稳定性」
给候选模型综合打分，找出比当前 MiniCPM5-2B 更均衡的模型。

- 请求体与软件 lib/core/openai_translate.dart 逐字一致：
  systemPrompt 来自 config.json，user message 为
  「请翻译以下词条为简体中文，返回 JSON：\n」+ indent=2 的 JSON，
  temperature 0.3 / response_format json_object / 40 条一批 / 4 workers。
- 样本 160 条，四类各 40，按类交错分进 4 批，保证每批难度一致：
  ① MC 标准术语（带期望译名，可自动判分）
  ② UI 短词与缩写（小模型最容易原样返回）
  ③ 占位符 / § 颜色码 / 换行（保真率最关键）
  ④ 真实 mod 长文本（CraftPresence en_us.json）
- 只读配置，不写任何配置 / 词库 / 缓存 / jar；API Key 全程不打印。

用法（在 E:/mc_localizer_flutter 下）：
  python tool/model_quality_probe.py a    阶段 A：单批 40 条快速筛选（3 并发，超时 60s）
  python tool/model_quality_probe.py b    阶段 B：完整 160 条 4 并发一轮（超时 90s）
  python tool/model_quality_probe.py b2   阶段 B 第二轮（稳定性，模型取 b 的胜出者）
结果：%TEMP%/model_quality_a.json、model_quality_b.json、model_quality_b2.json
"""
import glob
import io
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor, as_completed

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

DATA_DIR = r"C:\Users\asus\AppData\Roaming\com.example\mc_localizer_flutter"
CUR_CFG = os.path.join(DATA_DIR, "config.json")  # 当前 AMD 免费端点
SF_CFG = os.path.join(DATA_DIR, "config.before_amd_minicpm_20261114_1000.json")  # 硅基流动付费基准
TEMP = os.environ.get("TEMP", ".")

JAR_GLOB = ("D:/PCL2/蛊真人/*/.minecraft/versions/"
            "DeceasedCraft - Urban Zombie Apocalypse/mods/CraftPresence*.jar")

# 占位符 / 格式码：翻译必须原样保留，否则 MC 里会显示错乱或崩溃
PH = re.compile(
    r"§[0-9A-Fa-fK-Ok-oRr]"
    r"|%\d*\$?(?:\.\d+)?[sdf]"
    r"|\{[^}]{0,40}\}"
    r"|<[^>]{0,40}>"
    r"|\\n|\\r|\\t"
)
ASCII = re.compile(r"[A-Za-z]")
ZH = re.compile(r"[\u4e00-\u9fff]")

# ① MC 标准术语（值 = 可接受的译名关键词，命中任一即算对）
TERMS = [
    ("Diamond Sword", ["钻石剑"]),
    ("Crafting Table", ["工作台"]),
    ("Furnace", ["熔炉"]),
    ("Creeper", ["苦力怕"]),
    ("Zombie", ["僵尸"]),
    ("Pickaxe", ["镐"]),
    ("Redstone", ["红石"]),
    ("Enchantment", ["附魔"]),
    ("Spawn", ["生成", "刷出"]),
    ("GUI", ["界面", "图形界面"]),
    ("Iron Ingot", ["铁锭"]),
    ("Golden Apple", ["金苹果"]),
    ("Ender Pearl", ["末影珍珠"]),
    ("Nether Portal", ["下界传送门", "地狱传送门"]),
    ("Obsidian", ["黑曜石"]),
    ("Cobblestone", ["圆石"]),
    ("Wooden Planks", ["木板"]),
    ("Torch", ["火把"]),
    ("Chest", ["箱子"]),
    ("Anvil", ["铁砧"]),
    ("Brewing Stand", ["酿造台"]),
    ("Experience Bottle", ["经验瓶", "附魔之瓶"]),
    ("Emerald", ["绿宝石"]),
    ("Lapis Lazuli", ["青金石"]),
    ("Bookshelf", ["书架"]),
    ("Enchanting Table", ["附魔台"]),
    ("Netherite Ingot", ["下界合金锭"]),
    ("Ender Chest", ["末影箱"]),
    ("Bow", ["弓"]),
    ("Arrow", ["箭"]),
    ("Shield", ["盾"]),
    ("Potion", ["药水"]),
    ("Skeleton", ["骷髅"]),
    ("Spider", ["蜘蛛"]),
    ("Enderman", ["末影人"]),
    ("Villager", ["村民"]),
    ("Blaze Rod", ["烈焰棒", "烈焰杆"]),
    ("Redstone Dust", ["红石粉"]),
    ("Diamond Ore", ["钻石矿石"]),
    ("Bedrock", ["基岩"]),
]

# ② UI 短词 / 缩写 / 技术标识
UI = [
    "Enabled", "Disabled", "Yes", "No", "Cancel", "Save", "Load", "Settings",
    "Search", "Close", "Version", "Author", "Description", "Mod List",
    "Installed Mods", "FPS", "TPS", "GUI Scale", "Render Distance", "Key Bind",
    "Toggle", "Reset", "Apply", "Back", "Next", "OK", "Retry", "Confirm",
    "Delete", "Rename", "Warning", "Error", "Loading", "Please wait",
    "Offline", "Online", "Enabled by default", "Show Tooltips", "Auto Update",
    "Language",
]

# ③ 占位符 / 颜色码 / 换行
PLACEHOLDERS = [
    "%1$s has %2$d health remaining",
    "§6§lWarning: §r%s",
    "Crafted {0} items in %d seconds",
    "Level %d experience",
    "Line one\\nLine two\\nLine three",
    "Press <key> to open the menu",
    "%s's Inventory",
    "§aEnabled §7(§e%d§7)",
    "Transferred %1$s to %2$s",
    "Found %d mods, %s disabled",
    "Cannot place %s here",
    "§cError: §f%1$s (code %2$d)",
    "{name} has joined the game",
    "Duration: %d:%02d",
    "Right-click with %s to open",
    "§9[§b%1$s§9] §7%2$s",
    "Crafting %s...",
    "Too far away (max %d blocks)",
    "Selected: %s",
    "Energy: %d / %d FE",
    "Hold Shift for details\\nClick to configure",
    "Invalid value for {0}: %s",
    "§e§lTIP: §rUse %s to repair",
    "Chunk %1$d, %2$d loaded",
    "Biome: %s | Temperature: %.1f",
    "Welcome back, %s!",
    "Missing dependency: %1$s >= %2$s",
    "§4Do not press §l%s§r again",
    "Reloaded %d config files",
    "Mode: %s (default: %s)",
    "Inventory full: dropped %s",
    "Owner: {owner} | ID: {id}",
    "§b%1$s§f: §7%2$s",
    "Cooldown: %ds",
    "Radius %d -> %d blocks",
    "Press %s + %s to craft",
    "Saved %1$s to %2$s (%3$d bytes)",
    "§a+§7%d §aXP",
    "Tag <name> not found",
    "Update available: v%s",
]

AMD_MODELS = [
    "MiniCPM5-2B",              # 当前基线（最快、漏翻最多）
    "MiniCPM-V-4.7-35B-A3B",   # 35B MoE，上次稳定第二
    "DeepSeek-V4-Flash",        # 原用模型，术语可能更好但排队不稳
    "GLM-5.3-Flash",
    "MiMo-V2.6-Flash",
    "Qwen3.8-27B",
    "Gemma-4-31B-IT",
    "DeepSeek-V4.1-Flash",      # 上次 429，重试
]


def load(path):
    with io.open(path, encoding="utf-8") as f:
        return json.load(f)


def real_terms(need=40):
    """从真实 jar 的 en_us.json 里优先挑含占位符/颜色码的长文本。"""
    jars = [p for p in glob.glob(JAR_GLOB)
            if not p.endswith("_zh_cn.jar") and "disabled" not in p.lower()]
    plain, fancy, seen = [], [], set()
    for jar in jars[:1]:
        with zipfile.ZipFile(jar) as z:
            names = sorted([n for n in z.namelist()
                            if "/lang/" in n and n.endswith(".json")],
                           key=lambda n: (0 if "en_us" in n.lower() else 1, n))
            for name in names:
                try:
                    d = json.loads(z.read(name).decode("utf-8-sig"))
                except Exception:
                    continue
                if not isinstance(d, dict):
                    continue
                for v in d.values():
                    if not isinstance(v, str):
                        continue
                    s = v.strip()
                    if not (8 <= len(s) <= 180) or not ASCII.search(s) or s in seen:
                        continue
                    seen.add(s)
                    (fancy if PH.search(s) else plain).append(s)
    return (fancy + plain)[:need]


def build_sample():
    real = real_terms(40)
    groups = [[x[0] for x in TERMS], UI, PLACEHOLDERS, real]
    flat, batches = {}, [dict() for _ in range(4)]
    for gi, group in enumerate(groups):
        for i, src in enumerate(group):
            key = "k%d_%d" % (i // 10, gi * 10 + i % 10)
            flat[key] = src
            batches[i // 10][key] = src
    return flat, batches, {"term": [x[0] for x in TERMS], "expect": dict(TERMS), "real": real}


def parse_json(s):
    s = s.strip()
    if s.startswith("```"):
        s = s.split("```")[1]
        if s.lstrip().startswith("json"):
            s = s.lstrip()[4:]
    a, b = s.find("{"), s.rfind("}")
    if a >= 0 and b > a:
        s = s[a:b + 1]
    return json.loads(s)


def one_call(base, model, key, subset, prompt, timeout=90):
    user_msg = "请翻译以下词条为简体中文，返回 JSON：\n" + json.dumps(
        subset, ensure_ascii=False, indent=2)
    payload = {"model": model,
               "messages": [{"role": "system", "content": prompt},
                            {"role": "user", "content": user_msg}],
               "temperature": 0.3,
               "response_format": {"type": "json_object"}}
    req = urllib.request.Request(
        base.rstrip("/") + "/chat/completions",
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json",
                 "Authorization": "Bearer " + key},
        method="POST")
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = json.loads(resp.read().decode("utf-8"))
        return {"ok": True, "sec": time.perf_counter() - t0,
                "part": parse_json(body["choices"][0]["message"]["content"])}
    except urllib.error.HTTPError as e:
        return {"ok": False, "sec": time.perf_counter() - t0,
                "err": "HTTP %s: %s" % (e.code, e.read().decode("utf-8", "replace")[:140])}
    except Exception as e:
        return {"ok": False, "sec": time.perf_counter() - t0,
                "err": "%s: %s" % (type(e).__name__, str(e)[:140])}


def evaluate(part, flat, meta):
    """返回质量指标字典；只统计真正返回了译文的键。"""
    hit = sum(1 for k in flat if isinstance(part.get(k), str))
    zh = identical = ph_total = ph_kept = 0
    english_src = 0
    term_hit = term_total = 0
    no_zh_diff = 0
    for k, src in flat.items():
        out = part.get(k)
        if not isinstance(out, str):
            continue
        if ZH.search(out):
            zh += 1
        elif out.strip() != src.strip():
            no_zh_diff += 1
        if ASCII.search(src):
            english_src += 1
            if out.strip() == src.strip():
                identical += 1
        for tok in PH.findall(src):
            ph_total += 1
            if tok in out:
                ph_kept += 1
        if src in meta["expect"]:
            term_total += 1
            if any(w in out for w in meta["expect"][src]):
                term_hit += 1
    return {
        "hit": hit, "n": len(flat), "zh": zh, "identical": identical,
        "no_zh_diff": no_zh_diff, "english_src": english_src,
        "ph_kept": ph_kept, "ph_total": ph_total,
        "term_hit": term_hit, "term_total": term_total,
        "term_rate": term_hit / term_total if term_total else 0,
        "untranslated_rate": identical / english_src if english_src else 0,
        "ph_rate": ph_kept / ph_total if ph_total else 1,
        "zh_rate": zh / len(flat),
    }


def score(q, wall, ok_batches):
    """综合分（满分 100）：术语 30 + 未译 25 + 占位符 20 + 速度 25。
    速度基准取当前 MiniCPM5-2B 的 12s / 4 并发一轮；4 批未全成功则打折。"""
    s = (30 * q["term_rate"]
         + 25 * (1 - q["untranslated_rate"])
         + 20 * q["ph_rate"]
         + 25 * min(1.0, 12.0 / wall if wall else 0))
    return round(s * (ok_batches / 4), 1)


def run_round(label, base, model, key, batches, prompt, timeout=90):
    t0 = time.perf_counter()
    with ThreadPoolExecutor(max_workers=4) as ex:
        futs = [ex.submit(one_call, base, model, key, b, prompt, timeout)
                for b in batches]
        rs = [f.result() for f in as_completed(futs)]
    wall = time.perf_counter() - t0
    merged, ok = {}, 0
    for r in rs:
        if r["ok"]:
            ok += 1
            merged.update(r["part"])
        else:
            print("    %s 失败：%s" % (label, r["err"]))
    return merged, wall, ok, [round(r["sec"], 1) for r in rs]


def show(label, q, wall, ok, meta, merged, flat):
    s = score(q, wall, ok)
    print("  %-30s %6.2fs | 成功 %d/4 | 术语 %2d/%-2d | 未译 %2d/%d (%.1f%%) "
          "| 占位符 %d/%d (%.1f%%) | 中文 %d/%d | 综合 %.1f"
          % (label, wall, ok, q["term_hit"], q["term_total"],
             q["identical"], q["english_src"], 100 * q["untranslated_rate"],
             q["ph_kept"], q["ph_total"], 100 * q["ph_rate"],
             q["zh"], q["n"], s))
    return s


def main():
    phase = (sys.argv[1] if len(sys.argv) > 1 else "a").lower()
    cur, sf = load(CUR_CFG), load(SF_CFG)
    prompt = cur.get("systemPrompt") or ""
    flat, batches, meta = build_sample()
    print("样本 %d 条 = 术语 %d + UI %d + 占位符 %d + 真实长文本 %d；%d 批 x %d 条"
          % (len(flat), len(meta["term"]), len(UI), len(PLACEHOLDERS),
             len(meta["real"]), len(batches), len(batches[0])))
    print("占位符 token 总数 %d（按源文本逐个计数）"
          % sum(len(PH.findall(v)) for v in flat.values()))

    if phase == "a":
        print("\n=== 阶段 A：单批 40 条快速筛选（跨模型 3 并发，超时 60s）===")
        targets = [(m, m, cur["openaiBase"], cur["openaiKey"])
                   for m in AMD_MODELS]
        # 展示标签带 SF: 前缀，真正发给接口的 model 必须剥掉前缀
        targets.append(("SF:" + sf["openaiModel"], sf["openaiModel"],
                        sf["openaiBase"], sf["openaiKey"]))
        results = {}
        with ThreadPoolExecutor(max_workers=3) as ex:
            futs = {ex.submit(one_call, base, model, key, batches[0], prompt, 60): label
                    for label, model, base, key in targets}
            for f in as_completed(futs):
                label = futs[f]
                r = f.result()
                results[label] = r
                if r["ok"]:
                    q = evaluate(r["part"], batches[0], meta)
                    print("  %-30s %6.2fs | 返回 %2d/40 | 中文 %2d | "
                          "术语 %2d/10 | 未译 %2d | 占位符 %d/%d"
                          % (label, r["sec"], q["hit"], q["zh"], q["term_hit"],
                             q["identical"], q["ph_kept"], q["ph_total"]))
                else:
                    print("  %-30s %6.2fs | 失败 %s" % (label, r["sec"], r["err"][:110]))
        out = os.path.join(TEMP, "model_quality_a.json")
        with io.open(out, "w", encoding="utf-8") as f:
            json.dump({k: {"ok": v["ok"], "sec": v["sec"],
                           "part": v.get("part"), "err": v.get("err")}
                       for k, v in results.items()}, f, ensure_ascii=False, indent=2)
        print("\n阶段 A 结果：%s" % out)
        return

    # 阶段 B / B2：完整 160 条 4 并发一轮
    if phase == "b":
        a = load(os.path.join(TEMP, "model_quality_a.json"))
        good = []
        for m, r in a.items():
            if r["ok"] and r.get("part"):
                q = evaluate(r["part"], batches[0], meta)
                if q["hit"] >= 38 and q["zh"] >= 25:
                    good.append((m, q["term_hit"] * 3 - q["identical"] * 2 + q["zh"]))
        good.sort(key=lambda x: -x[1])
        # A 阶段所有达标的 AMD 模型全测（最多 6 个），避免同分随机截断
        picked = [m for m, _ in good if not m.startswith("SF:")][:6]
        if "MiniCPM5-2B" not in picked:
            picked.append("MiniCPM5-2B")
        sf_label = "SF:" + sf["openaiModel"]
        if sf_label in a and a[sf_label].get("ok") and sf_label not in picked:
            picked.append(sf_label)
        rounds = 1
        print("\n阶段 B 候选（A 阶段达标模型 + 基线）：%s" % ", ".join(picked))
    else:
        b = load(os.path.join(TEMP, "model_quality_b.json"))
        # 复测对象：AMD 免费侧质量最好的非基线模型（吃过 429，必须验稳）
        amd_best = next((r["model"] for r in b["ranking"]
                         if not r["model"].startswith("SF:")
                         and r["model"] != "MiniCPM5-2B" and r["ok"] == 4), None)
        picked = [m for m in (amd_best, "MiniCPM5-2B",
                              "SF:" + sf["openaiModel"]) if m]
        rounds = 2
        print("\n阶段 B2 稳定性复测（%d 轮）：%s" % (rounds, ", ".join(picked)))

    all_rounds, first_details = [], {}
    for rnd in range(1, rounds + 1):
        print("\n=== %s 第 %d/%d 轮：完整 160 条 4 并发（软件真实并发度，超时 120s）==="
              % ("阶段 B" if phase == "b" else "阶段 B2", rnd, rounds))
        ranking, details = [], {}
        for label in picked:
            if label.startswith("SF:"):
                model, base, key = label[3:], sf["openaiBase"], sf["openaiKey"]
            else:
                model, base, key = label, cur["openaiBase"], cur["openaiKey"]
            merged, wall, ok, secs = run_round(label, base, model, key,
                                               batches, prompt, 120)
            q = evaluate(merged, flat, meta)
            s = show(label, q, wall, ok, meta, merged, flat)
            ranking.append({"model": label, "score": s, "wall": round(wall, 2),
                            "ok": ok, "batch_secs": secs, "q": q})
            details[label] = merged
        ranking.sort(key=lambda x: -x["score"])
        print("\n第 %d 轮综合排名：" % rnd)
        for i, r in enumerate(ranking, 1):
            print("  %d. %-30s %.1f 分（%.2fs / 4 并发）"
                  % (i, r["model"], r["score"], r["wall"]))
        all_rounds.append({"round": rnd, "ranking": ranking})
        if rnd == 1:
            first_details = details
    out = os.path.join(TEMP, "model_quality_b.json" if phase == "b" else "model_quality_b2.json")
    with io.open(out, "w", encoding="utf-8") as f:
        json.dump({"ranking": all_rounds[0]["ranking"], "rounds": all_rounds,
                   "translations": first_details,
                   "sample": flat, "expect": meta["expect"]},
                  f, ensure_ascii=False, indent=2)
    print("\n结果：%s" % out)


if __name__ == "__main__":
    main()
