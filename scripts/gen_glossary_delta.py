#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成「词库增量补丁」：把新生态（1.21+）缺的词条从三个来源捞出来。

三个来源（可只跑其中几个）：
  A. i18n-dict 最新快照 Dict-Mini.json
     https://github.com/VM-Chinese-translate-group/i18n-Dict-Extender/releases
     结构就是 {英文原文: [译名...]}，不需要 en_us 配对，是补新 mod 最省事的一路。
     CC BY-NC-SA 4.0，署名见 lib/core/i18ndict_builtin_glossary.dart 头注释。
  B. CFPA 1.21 语言包 × 本地 jar 的 en_us
     https://github.com/CFPAOrg/Minecraft-Mod-Language-Package/releases
     包内只有 assets/<modid>/lang/zh_cn.json（1170 个 mod），没有英文，
     所以必须拿本地 jar 里同 modid 的 en_us 按 key 配对才能变成 {英文: 中文}。
  C. jar 自举：jar 内自带 zh_cn + en_us 配对
     社区包里大量 mod 自带中文（COBBLEVERSE 实测 56% 的键），
     这些配对零网络即可沉淀成词条，供没有中文的同名/同系 mod 复用。

输出只含「现有四层词库里没有的 key」，不动内置词库，可安全叠加：
  python scripts/gen_glossary_delta.py --dict-mini <Dict-Mini.json> \
      --cfpa-zip <1.21.zip> --jar-dir <mods目录> [--jar-dir ...] \
      --out assets/delta121_builtin_glossary.json
"""

import argparse
import json
import os
import re
import sys
import zipfile
from collections import Counter, defaultdict

RE_CN = re.compile(r"[\u4e00-\u9fff]")
RE_FORMAT = re.compile(r"[§&][0-9a-fA-Fk-orK-OR]")
RE_PH = re.compile(
    r"%\d+\$?[sdf]|%[sdf]|%,\d+|\{\d+\}|\$\{[^}]+\}|\$[A-Za-z_]+\$|<[^>]{1,20}>"
)
RE_WS = re.compile(r"\s+")
RE_RESIDUE = re.compile(r"[§&][0-9a-fA-Fk-orK-OR]|%|\$\{|<\w+>|\*\*")
RE_KEY_OK = re.compile(r"^[A-Za-z0-9_.:\- ()'/,&]{1,160}$")

MAX_EN_LEN = 80
MAX_ZH_LEN = 60


def clean(s: str) -> str:
    s = RE_FORMAT.sub("", s)
    s = RE_PH.sub("", s)
    s = RE_WS.sub(" ", s).strip()
    return s.strip(" .,:;!?，。！？：；、\"'").strip()


def acceptable(en: str, zh: str) -> bool:
    if not en or not zh or en == zh:
        return False
    if len(en) > MAX_EN_LEN or len(zh) > MAX_ZH_LEN:
        return False
    if not RE_CN.search(zh) or RE_RESIDUE.search(zh):
        return False
    if not re.search(r"[A-Za-z]", en):
        return False
    return True


def has_placeholder(s: str) -> bool:
    """原文或译文里带格式指示符 → 这是句子不是术语，整对丢弃。

    为什么不按老脚本那样「把 %d 抠掉再收」：抠掉占位符的键已经对不上模组里
    真正的英文（`(Loaded %d)` → `( Loaded )`），只能靠模糊替换命中，
    而译文同样被抠成「（已加载个模组）」——数字位置直接空掉，写进语言文件
    就是坏翻译。这类条目交给 API/人工，不进词库。
    """
    return bool(RE_PH.search(s) or "%%" in s or "${" in s)


def load_lang_bytes(raw: bytes) -> dict:
    """解析 json 或 .lang 两种语言文件，返回 {key: value}。"""
    text = raw.decode("utf-8-sig", errors="replace").strip()
    if text.startswith("{"):
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            return {}
        return {str(k): str(v) for k, v in data.items() if isinstance(v, str)}
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        if k.strip() and v.strip():
            out[k.strip()] = v.strip()
    return out


def scan_jar(path: str):
    """返回 (modid → en_map, modid → zh_map)。"""
    en_all, zh_all = {}, {}
    try:
        with zipfile.ZipFile(path) as z:
            for info in z.infolist():
                m = re.match(
                    r"assets/([^/]+)/lang/(en_us|zh_cn)\.(json|lang)$", info.filename
                )
                if not m:
                    continue
                modid, lang, _ext = m.groups()
                table = load_lang_bytes(z.read(info))
                if not table:
                    continue
                (en_all if lang == "en_us" else zh_all).setdefault(modid, {}).update(table)
    except (zipfile.BadZipFile, OSError):
        pass
    return en_all, zh_all


def load_existing_keys(root: str) -> set:
    keys = set()
    builtin_dart = os.path.join(root, "lib", "core", "builtin_glossary.dart")
    if os.path.isfile(builtin_dart):
        src = open(builtin_dart, encoding="utf-8").read()
        keys.update(re.findall(r'^\s*"([^"]+)"\s*:', src, re.M))
    for name in (
        "cfpa_builtin_glossary.json",
        "mc1710_builtin_glossary.json",
        "i18ndict_builtin_glossary.json",
    ):
        p = os.path.join(root, "assets", name)
        if os.path.isfile(p):
            keys.update(json.load(open(p, encoding="utf-8")).keys())
    return keys


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dict-mini")
    ap.add_argument("--cfpa-zip")
    ap.add_argument("--jar-dir", action="append", default=[])
    # 显式 jar 清单（每行一个绝对路径），由 refresh_glossary_delta.py 生成，
    # 用于跨实例去重后只扫唯一 jar，省一半以上 IO。
    ap.add_argument("--jar-list")
    ap.add_argument("--jar-file", action="append", default=[])
    ap.add_argument("--out", required=True)
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    args = ap.parse_args()

    existing = load_existing_keys(args.root)
    print(f"[info] 现有四层词库 key = {len(existing)}")

    stats = {}
    votes = defaultdict(Counter)  # 英文 → 中文票数（跨来源）

    def vote(en_raw, zh_raw, src):
        if has_placeholder(en_raw) or has_placeholder(zh_raw):
            stats[src]["placeholder"] += 1
            return False
        en, zh = clean(en_raw), clean(zh_raw)
        if not acceptable(en, zh):
            return False
        votes[en][zh] += 1
        stats[src]["ok"] += 1
        if en in existing:
            stats[src]["dup"] += 1
            return False
        return True

    # A. i18n-dict 最新快照
    if args.dict_mini:
        stats["A_DictMini"] = {"ok": 0, "dup": 0, "new": 0, "placeholder": 0}
        mini = json.load(open(args.dict_mini, encoding="utf-8"))
        print(f"[info] Dict-Mini 条目 = {len(mini)}")
        for key, vals in mini.items():
            if not isinstance(key, str) or not RE_KEY_OK.match(key):
                continue
            if not vals:
                continue
            first = vals[0] if isinstance(vals, list) else str(vals)
            if vote(key, first, "A_DictMini"):
                stats["A_DictMini"]["new"] += 1

    # B/C. jar 相关
    jar_pairs = {"B_CFPAxJar": {"ok": 0, "dup": 0, "new": 0, "placeholder": 0}, "C_JarBootstrap": {"ok": 0, "dup": 0, "new": 0, "placeholder": 0}}
    stats.update(jar_pairs)
    jar_en, jar_zh = {}, {}
    for d in args.jar_dir:
        if not os.path.isdir(d):
            print(f"[warn] 目录不存在 {d}")
            continue
        jars = [os.path.join(d, n) for n in os.listdir(d) if n.lower().endswith(".jar")]
        print(f"[info] 扫描 jar {len(jars)} 个：{d}")
        for p in jars:
            en_all, zh_all = scan_jar(p)
            for modid, table in en_all.items():
                jar_en.setdefault(modid, {}).update(table)
            for modid, table in zh_all.items():
                jar_zh.setdefault(modid, {}).update(table)
    file_jars = [p for p in args.jar_file if p]
    if args.jar_list and os.path.isfile(args.jar_list):
        with open(args.jar_list, encoding="utf-8") as fh:
            file_jars += [ln.strip() for ln in fh if ln.strip()]
    file_jars = [p for p in file_jars if os.path.isfile(p)]
    if file_jars:
        print(f"[info] 扫描清单 jar {len(file_jars)} 个（已去重）")
        for p in file_jars:
            en_all, zh_all = scan_jar(p)
            for modid, table in en_all.items():
                jar_en.setdefault(modid, {}).update(table)
            for modid, table in zh_all.items():
                jar_zh.setdefault(modid, {}).update(table)
    print(f"[info] jar 内 en_us modid = {len(jar_en)}，zh_cn modid = {len(jar_zh)}")

    # C. jar 自举
    for modid, en_map in jar_en.items():
        zh_map = jar_zh.get(modid)
        if not zh_map:
            continue
        for k, en in en_map.items():
            zh = zh_map.get(k)
            if zh is None:
                continue
            if vote(en, zh, "C_JarBootstrap"):
                stats["C_JarBootstrap"]["new"] += 1

    # B. CFPA zip × jar en_us
    if args.cfpa_zip:
        cfpa = 0
        with zipfile.ZipFile(args.cfpa_zip) as z:
            for info in z.infolist():
                m = re.match(r"assets/([^/]+)/lang/zh_cn\.(json|lang)$", info.filename)
                if not m:
                    continue
                modid = m.group(1)
                en_map = jar_en.get(modid)
                if not en_map:
                    continue
                zh_map = load_lang_bytes(z.read(info))
                for k, en in en_map.items():
                    zh = zh_map.get(k)
                    if zh is None:
                        continue
                    cfpa += 1
                    if vote(en, zh, "B_CFPAxJar"):
                        stats["B_CFPAxJar"]["new"] += 1
        print(f"[info] CFPA zip 可配对的键 = {cfpa}")

    # 归并：同英文取票数最多；票数与长度都相同时按文本排序定胜负，
    # 否则结果会随扫描顺序（jar 清单顺序）漂移，无法复现同一版资产。
    delta = {}
    for en, cnt in votes.items():
        if en in existing:
            continue
        best = sorted(cnt.items(), key=lambda kv: (-kv[1], len(kv[0]), kv[0]))[0][0]
        delta[en] = best

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    ordered = {k: delta[k] for k in sorted(delta, key=str.lower)}
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(ordered, fh, ensure_ascii=False, separators=(",", ":"))

    print("\n===== 各来源统计 =====")
    for k, v in stats.items():
        print(f"  {k}: 可收录={v['ok']} 已有={v['dup']} 带占位符丢弃={v['placeholder']} 新增={v['new']}")
    print(f"\n增量词条 = {len(delta)}  → {args.out}")
    print(f"文件大小 = {os.path.getsize(args.out) / 1024 / 1024:.2f} MB")


if __name__ == "__main__":
    main()

