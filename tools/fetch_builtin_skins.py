"""重新抓取 MC Seed Maps 原创皮肤到 assets/builtin_skins/。

用法：python tools/fetch_builtin_skins.py
来源与授权边界见 assets/builtin_skins/SOURCE.md。
注意：站点只声明“原创、免费下载使用/可编辑”，未明确允许打包进第三方软件分发；
公开分发前请自行确认授权。
"""

import json
import os
import re
import struct
import urllib.request

BASE = "https://mcseedmaps.com"
CATS = [
    "casual-and-cozy",
    "explorers-and-adventurers",
    "knights-and-warriors",
    "sci-fi-and-tech",
]
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "builtin_skins")
HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
        "AppleWebKit/537.36 Chrome/124.0 Safari/537.36"
    )
}


def get(url):
    req = urllib.request.Request(url, headers=HEADERS)
    return urllib.request.urlopen(req, timeout=30).read()


def main():
    os.makedirs(OUT, exist_ok=True)
    seen = set()
    skins = []
    for cat in CATS:
        html = get(f"{BASE}/skins/{cat}").decode("utf-8", "ignore")
        html = html.replace('\\"', '"')
        pattern = r'\{"id":"([^"]+)","name":"([^"]+)","cat":"([^"]+)","model":"([^"]+)"'
        for m in re.finditer(pattern, html):
            sid, name, c, model = m.groups()
            if sid in seen:
                continue
            seen.add(sid)
            skins.append((sid, name, c, model))
        print(cat, "total unique:", len(skins))

    manifest = []
    for sid, name, cat, model in skins:
        data = get(f"{BASE}/skins/{sid}.png")
        if data[:8] != b"\x89PNG\r\n\x1a\n":
            print("SKIP not png:", sid)
            continue
        w, h = struct.unpack(">II", data[16:24])
        if (w, h) != (64, 64):
            print("SKIP size", w, h, sid)
            continue
        fn = f"{sid}.png"
        with open(os.path.join(OUT, fn), "wb") as f:
            f.write(data)
        manifest.append(
            {
                "file": fn,
                "name": name,
                "model": model,
                "category": cat,
                "source": "MC Seed Maps",
                "credit": "Original design by MC Seed Maps",
            }
        )

    with open(os.path.join(OUT, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    print("DONE", len(manifest), "skins")


if __name__ == "__main__":
    main()
