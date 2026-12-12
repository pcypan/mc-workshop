#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""挑选要保留的 100 张内置皮肤（45 有披风全留 + 55 无披风按分类配额取优）。

为什么不按全局质量分直接砍 100 张：披风分布极不均（knights 14/20、toon 0/22），
全局排序会把某些分类砍空或全留，导致重生成后分类页面严重失衡。这里按分类
分配无披风名额，保证 8 个分类都还在。

质量分只用配方特征（不读 PNG）：配方是唯一数据源，且这些皮肤接下来会被
生成器整体重绘，像素层指标没有意义；配方丰富度才代表「这个主题值得保留」。

输出 build/keep_plan.json：{keep: [...], drop: [...]}，不改任何文件。
"""
import json
import os
import collections

SKIN_DIR = 'assets/builtin_skins'
RECIPE_FILES = [
    'tools/builtin_recipes.json',
    'tools/demo_recipes.json',
    'tools/character_recipes.json',
]
OUT = 'build/keep_plan.json'

# 目标：45 张披风全留 + 55 张无披风 = 100
N_NOCAPE_KEEP = 55

# 强制保留：走 canonical 模板、不在任何配方 JSON 里的奥特曼四款。
# 它们不参与重生成脚本（没有 recipe），剔掉后无法恢复，且 SOURCE.md 对它们
# 有单独的版权标注（唯一允许保留原角色名的例外）。
FORCE_KEEP = {
    'ultraman-tiga.png',
    'ultraman-zero.png',
    'ultraman-taro.png',
    'ultraman-classic.png',
}


def load_recipes():
    by_file = {}
    for path in RECIPE_FILES:
        for it in json.load(open(path, encoding='utf-8')):
            by_file[it['file']] = it
    return by_file


def richness(rc):
    """配方丰富度：越「有设计」分越高。"""
    if not rc:
        return 0.0
    s = 0.0
    pal = rc.get('palette') or {}
    # 有效色数（skin/hair/cloth 等默认项也算，因为它们在画面上可见）
    s += len([c for c in pal.values() if isinstance(c, str) and c.startswith('#')]) * 0.6

    head = rc.get('head') or {}
    body = rc.get('body') or {}
    outer = rc.get('outer') or {}
    cape = rc.get('cape') or {}

    # 头部配件：有造型的加分
    for k in ('crest', 'foreheadGem', 'beard', 'scar', 'glasses'):
        v = head.get(k)
        if v and v != 'none':
            s += 2.0
    if head.get('eyeStyle') == 'detailed':
        s += 3.0
    elif head.get('eyeStyle') not in (None, 'none'):
        s += 1.0
    if head.get('mouthStyle') and head.get('mouthStyle') != 'none':
        s += 0.5

    # 躯干纹样
    if body.get('pattern') and body.get('pattern') != 'none':
        s += 1.5
    if body.get('emblem') and body.get('emblem') != 'none':
        s += 1.5
    # 外层衣物有层次（非 full）
    gs = outer.get('garmentStyle')
    if gs and gs != 'full':
        s += 2.0
    if outer.get('hatStyle') and outer.get('hatStyle') != 'none':
        s += 1.5
    if cape.get('enabled') is True:
        s += 4.0
    # 着色与色阶
    if rc.get('shading') in ('ramp', 'cylinder'):
        s += 1.0
    s += float(rc.get('colorLimit') or 12) * 0.05
    return s


def main():
    manifest = json.load(open(os.path.join(SKIN_DIR, 'manifest.json'), encoding='utf-8'))
    recipes = load_recipes()

    by_cat = collections.defaultdict(lambda: {'cape': [], 'nocape': []})
    for m in manifest:
        cat = m.get('category') or ''
        item = dict(m)
        item['_score'] = richness((recipes.get(m['file']) or {}).get('recipe'))
        item['_has_recipe'] = m['file'] in recipes
        by_cat[cat]['cape' if m.get('cape') else 'nocape'].append(item)

    # 无披风名额按各分类无披风数量等比分配，最大余数法保证总和精确
    nocape_total = sum(len(v['nocape']) for v in by_cat.values())
    cats = sorted(by_cat)
    raw = {c: len(by_cat[c]['nocape']) / nocape_total * N_NOCAPE_KEEP for c in cats}
    quota = {c: int(raw[c]) for c in cats}
    remain = N_NOCAPE_KEEP - sum(quota.values())
    for c in sorted(cats, key=lambda x: -(raw[x] - int(raw[x])))[:remain]:
        quota[c] += 1

    # 强制保留先占掉所属分类的名额，避免「同分类里分数低但必须留」被挤掉
    forced_by_cat = collections.Counter()
    for c in cats:
        for it in by_cat[c]['nocape']:
            if it['file'] in FORCE_KEEP:
                forced_by_cat[c] += 1

    keep, drop = [], []
    report = []
    for c in cats:
        d = by_cat[c]
        n_cape = len(d['cape'])
        # 披风全留
        keep.extend(d['cape'])
        # 无披风：先放强制保留，再按分数取满剩余名额
        forced = [x for x in d['nocape'] if x['file'] in FORCE_KEEP]
        normal = [x for x in d['nocape'] if x['file'] not in FORCE_KEEP]
        rest_quota = max(0, quota[c] - len(forced))
        ranked = sorted(normal, key=lambda x: -x['_score'])
        k = ranked[:rest_quota]
        r = ranked[rest_quota:]
        keep.extend(forced)
        keep.extend(k)
        drop.extend(r)
        report.append((c, n_cape, len(d['nocape']), quota[c], len(forced) + len(k), len(r)))

    plan = {
        'keep': [x['file'] for x in keep],
        'drop': [x['file'] for x in drop],
    }
    os.makedirs('build', exist_ok=True)
    json.dump(plan, open(OUT, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

    print(f"{'分类':<28}{'披风':>5}{'无披风':>7}{'配额':>5}{'保留':>5}{'剔除':>5}")
    for c, nc, nn, q, nk, nr in report:
        keep_n = nc + nk
        print(f'{c:<28}{nc:>5}{nn:>7}{q:>5}{keep_n:>5}{nr:>5}')
    print('-' * 60)
    print(f'保留 {len(keep)}（披风 {sum(1 for x in keep if x.get("cape"))}）  剔除 {len(drop)}')
    missing = [x['file'] for x in keep if not x['_has_recipe']]
    print('保留里无配方的（canonical 模板）：', missing)
    # 保底检查：每分类至少 5 张
    lows = [(c, nc + q) for c, nc, nn, q, nk, nr in report if nc + q < 5]
    print('分类少于 5 张的：', lows or '无')


if __name__ == '__main__':
    main()
