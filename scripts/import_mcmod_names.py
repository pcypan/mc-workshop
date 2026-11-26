#!/usr/bin/env python3
"""从 MC百科公开分类页批量提取「中英名称对照」，可合并进 resource_names.json。

数据来源：https://www.mcmod.cn/class/category/<分类>-<页>.html
列表项的链接文字形如 `[缩写]中文名 (English Name)`，一次请求即可同时拿到
中文名、英文名与缩写，无需逐详情页抓取。全站约 35 个分类、5,273 页。

合规与礼貌：
- robots.txt 未禁止分类页，站点也提供 sitemap；但请务必限速使用，
  不要对站点造成压力。默认只试跑 10 页，全量由使用者自行决定。
- 数据来自 MC百科条目，与已内置的 PCL WikiEntries 同源；本软件须继续
  免费非商业分发，商用前需另行取得数据权利人授权。

用法：
  # 小批量试跑：抓前 10 页，只输出独立 JSON，不碰现有表
  python scripts/import_mcmod_names.py

  # 指定分类与页数，直接合并进运行时表（已有数据/用户来源受保护）
  python scripts/import_mcmod_names.py --categories 1,2,3 --max-pages 200 \
      --target userdata/resource_names.json

  # 全量（5,273 页，约 30 分钟）——会向站点发五千多次请求，请自行判断
  python scripts/import_mcmod_names.py --all \
      --target userdata/resource_names.json

合并规则与 Dart 端 ModNameTable.put 完全一致：
- source=user 的已有记录绝不覆盖；
- 中文名按来源优先级覆盖（user > mcmod > modrinth > builtin），
  低优先级不能盖掉高优先级已有的中文；
- 其余身份字段只补空，不抹掉翻译前锁定的 SHA1 / modId；
- 同一 class id 去重，写入 wiki:<slug> 与 center:mcmod:<id> 两个键；
- 与 Dart 端不同的一点：本脚本是离线批处理，运行前应关闭软件，
  避免与运行中的页面同时写同一份表。
"""

from __future__ import annotations

import argparse
import html
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
from collections import OrderedDict
from typing import Dict, Iterable, List, Optional, Tuple

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")
except AttributeError:  # pragma: no cover - 老版本 Python
    pass

BASE = "https://www.mcmod.cn"
CATEGORY_URL = BASE + "/class/category/{cid}-{page}.html"
UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " \
     "(KHTML, like Gecko) Chrome/125.0 Safari/537.36"

LINK_RE = re.compile(
    r'<a\b[^>]*href="(?P<href>/?class/\d+\.html)"[^>]*>(?P<label>.*?)</a>',
    re.S | re.I,
)
CLASS_ID_RE = re.compile(r"/class/(\d+)\.html")
TAIL_PAGE_TPL = r'/class/category/{cid}-(\d+)\.html"[^>]*>\s*尾页'
TAG_RE = re.compile(r"<[^>]+>")
# [缩写]中文名 (English Name)：英文名括号放在最后，中文名里带括号也能匹配。
NAME_RE = re.compile(
    r"^(?:\[(?P<abbr>[^\]]+)\]\s*)?"
    r"(?P<zh>.*?)\s*\((?P<en>[^()]*[A-Za-z][^()]*)\)\s*$"
)
RATE_LIMIT_MARKERS = ("搜索太频繁", "访问太频繁", "操作太频繁", "请求过于频繁")


def slugify(text: str) -> str:
    """英文名/缩写 → 稳定 slug（小写、连字符分隔）。"""
    s = text.strip().lower()
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")
    return s


def strip_tags(raw: str) -> str:
    text = html.unescape(TAG_RE.sub("", raw))
    return re.sub(r"\s+", " ", text).strip()


def parse_name(label: str) -> Optional[Tuple[str, str, str]]:
    """从链接文字解析 (缩写, 中文名, 英文名)；无法判定中英对照时返回 None。"""
    text = strip_tags(label)
    if not text or "MC百科" in text:
        return None
    m = NAME_RE.match(text)
    if m is None:
        return None
    zh = m.group("zh").strip(" -:：")
    en = m.group("en").strip()
    abbr = (m.group("abbr") or "").strip()
    # 必须有汉字 + 英文字母，避免把纯英文标题或纯中文说明当成对照。
    if not re.search(r"[\u4e00-\u9fff]", zh):
        return None
    if not re.search(r"[A-Za-z]", en):
        return None
    return abbr, zh, en


def parse_page(html_text: str) -> Tuple[Dict[str, dict], int]:
    """解析一页：返回 {class_id: 记录} 与该分类总页数。"""
    records: Dict[str, dict] = {}
    for m in LINK_RE.finditer(html_text):
        href = m.group("href")
        idm = CLASS_ID_RE.search(href)
        if idm is None:
            continue
        cid = idm.group(1)
        if cid in records:
            continue
        parsed = parse_name(m.group("label"))
        if parsed is None:
            continue
        abbr, zh, en = parsed
        # 缩写优先作为 slug：本地 mod 文件名多为 jei / sodium 这类短名。
        key = slugify(abbr) or slugify(en)
        if len(key) < 2:
            key = slugify(en)
        if not key:
            continue
        records[cid] = {
            "english": en,
            "chinese": zh,
            "modId": "",
            "slug": key,
            "projectId": "mcmod",
            "originalSha1": "",
            "source": "mcmod",
            "updatedAt": int(time.time() * 1000),
        }
    return records, 0


def parse_tail_page(html_text: str, category: int) -> int:
    m = re.search(TAIL_PAGE_TPL.format(cid=category), html_text)
    return int(m.group(1)) if m else 1


def fetch_page(category: int, page: int, delay: float, timeout: int) -> str:
    """抓一页；限流/网络错误退避重试。仍失败则抛异常由上层统计并停止。"""
    url = CATEGORY_URL.format(cid=category, page=page)
    last_error = ""
    for attempt in range(3):
        try:
            req = urllib.request.Request(
                url,
                headers={"User-Agent": UA, "Accept-Language": "zh-CN,zh;q=0.9"},
            )
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw = resp.read()
            text = raw.decode("utf-8", errors="replace")
            limited = any(marker in text for marker in RATE_LIMIT_MARKERS)
            if limited:
                last_error = "MC百科限流页"
            elif "<html" not in text.lower():
                last_error = "返回内容不是 HTML"
            else:
                if delay > 0:
                    time.sleep(delay)
                return text
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last_error = f"{type(exc).__name__}: {exc}"
        if attempt < 2:
            time.sleep(1.5 * (2**attempt))
    raise RuntimeError(f"{url} 抓取失败：{last_error}")


def parse_categories(spec: str) -> List[int]:
    if not spec.strip():
        return list(range(1, 36))
    out: List[int] = []
    for part in spec.split(","):
        part = part.strip()
        if not part:
            continue
        if "-" in part:
            a, b = part.split("-", 1)
            out.extend(range(int(a), int(b) + 1))
        else:
            out.append(int(part))
    return sorted(set(out))


# 与 Dart 端 mod_names.dart 的 sourcePriority 保持一致。
SOURCE_PRIORITY = {
    "user": 4,
    "mcmod": 3,
    "modrinth": 2,
    "builtin": 1,
}


def source_priority(source: str) -> int:
    return SOURCE_PRIORITY.get(source, 2)


def merge_into_target(target: str, new_records: Dict[str, dict]) -> Tuple[int, int, int]:
    """把新记录合并到 resource_names.json；返回 (新增, 更新, 保护跳过)。"""
    data: dict = {"format": 1, "records": {}}
    if os.path.exists(target):
        try:
            with open(target, encoding="utf-8") as fh:
                loaded = json.load(fh)
            if isinstance(loaded, dict):
                data = loaded
                if not isinstance(data.get("records"), dict):
                    data["records"] = {}
        except (OSError, ValueError):
            print(f"警告：{target} 损坏，将按空表重建。", file=sys.stderr)

    records = data["records"]
    added = updated = protected = 0
    for key, incoming in new_records.items():
        old = records.get(key)
        in_source = str(incoming.get("source") or "modrinth")
        # 用户来源不可覆盖，除非新记录本身也是用户来源（与 Dart put 一致）。
        if (
            isinstance(old, dict)
            and old.get("source") == "user"
            and in_source != "user"
        ):
            protected += 1
            continue
        if isinstance(old, dict):
            merged = dict(old)
            old_source = str(old.get("source") or "modrinth")
            # 中文按来源优先级决定；其余字段只补空，不抹掉已有身份字段。
            in_zh = str(incoming.get("chinese") or "")
            if in_zh and (
                not merged.get("chinese")
                or source_priority(in_source) >= source_priority(old_source)
            ):
                merged["chinese"] = in_zh
                merged["source"] = in_source
            for field in ("english", "modId", "slug", "projectId", "originalSha1"):
                if not merged.get(field) and incoming.get(field):
                    merged[field] = incoming[field]
            # 只有中文/来源实际被改写时才推进时间戳，与 Dart put 的
            # 「无实质变化保留 updatedAt」语义一致。
            if merged.get("chinese") != old.get("chinese") or merged.get(
                "source"
            ) != old.get("source"):
                merged["updatedAt"] = incoming["updatedAt"]
            else:
                merged["updatedAt"] = int(old.get("updatedAt") or 0)
            records[key] = merged
            updated += 1
        else:
            records[key] = incoming
            added += 1

    parent = os.path.dirname(os.path.abspath(target))
    if parent:
        os.makedirs(parent, exist_ok=True)
    tmp = target + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=2)
    os.replace(tmp, target)
    return added, updated, protected


def build_output_records(by_id: Dict[str, dict]) -> "OrderedDict[str, dict]":
    """每条记录写两个键：内置对照键 + 资源获取页键（键里的 id 是百科 class id）。"""
    out: "OrderedDict[str, dict]" = OrderedDict()
    for class_id, rec in by_id.items():
        out[f"wiki:{rec['slug']}"] = rec
        out[f"center:mcmod:{class_id}"] = rec
    return out


def main(argv: Optional[Iterable[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument(
        "--categories",
        default="",
        help="分类编号，如 1,2,3 或 1-5；默认 1-35 全部",
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="跑全部分类全部页（约 5,273 页，会发五千多次请求）",
    )
    parser.add_argument(
        "--max-pages",
        type=int,
        default=10,
        help="总抓取页数上限，默认 10（小批量试跑）",
    )
    parser.add_argument("--delay", type=float, default=0.4, help="每次请求后间隔秒数")
    parser.add_argument("--timeout", type=int, default=20, help="单次请求超时秒数")
    parser.add_argument(
        "--out",
        default="mcmod_names_import.json",
        help="独立结果 JSON 路径（默认 mcmod_names_import.json）",
    )
    parser.add_argument(
        "--target",
        default="",
        help="可选：直接合并进指定的 resource_names.json",
    )
    args = parser.parse_args(list(argv) if argv is not None else None)

    categories = parse_categories(args.categories)
    max_pages = 10_000 if args.all else max(1, args.max_pages)
    by_id: Dict[str, dict] = {}
    pages_done = 0
    failures = 0

    print(
        f"计划：分类 {len(categories)} 个，最多 {max_pages} 页，"
        f"间隔 {args.delay}s；分类 {categories[:12]}{'…' if len(categories) > 12 else ''}"
    )
    for category in categories:
        if pages_done >= max_pages:
            break
        page = 1
        tail = None
        while page <= (tail or max_pages) and pages_done < max_pages:
            try:
                text = fetch_page(category, page, args.delay, args.timeout)
            except RuntimeError as exc:
                failures += 1
                print(f"警告：{exc}", file=sys.stderr)
                if failures >= 5:
                    print("连续失败过多，提前停止（已抓结果仍会写出）。", file=sys.stderr)
                    break
                page += 1
                continue
            records, _ = parse_page(text)
            by_id.update(records)
            pages_done += 1
            if tail is None:
                tail = parse_tail_page(text, category)
                print(f"分类 {category}：共 {tail} 页")
            if pages_done % 25 == 0:
                print(f"进度：{pages_done} 页，已解析 {len(by_id)} 条对照")
            page += 1
        if failures >= 5:
            break

    records = build_output_records(by_id)
    payload = {
        "source": "MC百科分类页公开列表",
        "pagesFetched": pages_done,
        "entries": len(by_id),
        "records": records,
    }
    out_dir = os.path.dirname(os.path.abspath(args.out))
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as fh:
        json.dump(payload, fh, ensure_ascii=False, indent=2)

    print(f"完成：抓取 {pages_done} 页，去重后 {len(by_id)} 条对照 → {args.out}")
    if args.target:
        added, updated, protected = merge_into_target(args.target, records)
        print(
            f"合并进 {args.target}：新增 {added}、补全 {updated}、"
            f"保护用户来源跳过 {protected}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
