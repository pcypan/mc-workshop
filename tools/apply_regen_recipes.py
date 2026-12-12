#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把重生成的新配方回写到 tools/*_recipes.json。

为什么必须回写：assets 里的 PNG 只是渲染产物，配方 JSON 才是数据源。
若不回写，之后任何人跑 render_builtin_recipes.dart 都会把图重绘回旧配方，
新画质会被静默覆盖。

只替换 recipe 字段，file/name/model/category 原样保留，条目顺序不变。
"""
import json
import sys

RECIPE_FILES = [
    'tools/builtin_recipes.json',
    'tools/demo_recipes.json',
    'tools/character_recipes.json',
]
REGEN = 'build/regen/all.json'


def main():
    regen = {e['file']: e for e in json.load(open(REGEN, encoding='utf-8'))
             if e.get('ok') is True}
    print(f'新配方 {len(regen)} 条')
    total = 0
    for path in RECIPE_FILES:
        items = json.load(open(path, encoding='utf-8'))
        hit = 0
        for it in items:
            e = regen.get(it['file'])
            if not e:
                continue
            it['recipe'] = e['recipe']
            hit += 1
        if hit:
            json.dump(items, open(path, 'w', encoding='utf-8'),
                      ensure_ascii=False, indent=1)
        total += hit
        print(f'{path}: {hit}/{len(items)} 条已更新')
    print(f'合计更新 {total} 条')
    if total != len(regen):
        print('!! 有条目未匹配到配方库', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
