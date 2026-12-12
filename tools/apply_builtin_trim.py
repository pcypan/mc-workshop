#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""按 build/keep_plan.json 执行剔除：删 PNG + 删配方条目。

只删 plan 里 drop 的文件，只动三份配方 JSON 里对应的条目。
不碰 manifest（由 build_skin_manifest.py 重建）。
"""
import json
import os

SKIN_DIR = 'assets/builtin_skins'
RECIPE_FILES = [
    'tools/builtin_recipes.json',
    'tools/demo_recipes.json',
    'tools/character_recipes.json',
]

plan = json.load(open('build/keep_plan.json', encoding='utf-8'))
drop = set(plan['drop'])

removed_png = 0
removed_cape = 0
missing = []
for f in sorted(drop):
    p = os.path.join(SKIN_DIR, f)
    if os.path.exists(p):
        os.remove(p)
        removed_png += 1
    else:
        missing.append(f)
    # 无披风的皮肤理论上没有 _cape.png，保险起见也检查一下
    cape = os.path.join(SKIN_DIR, f.replace('.png', '_cape.png'))
    if os.path.exists(cape):
        os.remove(cape)
        removed_cape += 1

removed_recipes = {}
for path in RECIPE_FILES:
    items = json.load(open(path, encoding='utf-8'))
    before = len(items)
    kept = [x for x in items if x['file'] not in drop]
    removed_recipes[path] = before - len(kept)
    json.dump(kept, open(path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

print('删除 PNG:', removed_png, ' 附带披风:', removed_cape)
print('缺失（清单登记但磁盘没有）:', missing or '无')
print('配方条目删除:', removed_recipes)
