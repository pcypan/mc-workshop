# 缺口字段的真实使用率：208 份开发期配方里，那些"无槽驱动"的字段模型实际选了什么。
#
# 这是决定"要不要为它新增决策槽"的唯一依据：如果某字段模型已经 90% 选得对，
# 那就没有新增槽的必要；如果它 90% 都是默认值/空值，说明模型根本没在做决策。
import json
import os
from collections import Counter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FILES = ['tools/character_recipes.json', 'tools/builtin_recipes.json',
         'tools/demo_recipes.json', 'tools/stress_recipes.json']


def load():
    recs = []
    for f in FILES:
        p = os.path.join(ROOT, f)
        if os.path.exists(p):
            recs += json.load(open(p, encoding='utf-8'))
    return recs


def dist(recs, part, key):
    c = Counter()
    for r in recs:
        sec = (r.get('recipe') or {}).get(part) or {}
        v = sec.get(key, '<MISSING>')
        if isinstance(v, bool):
            v = str(v).lower()
        c[str(v)] += 1
    return c


def classify_color(c):
    """颜色字段分成 有值 / none / 缺失 三类。"""
    out = Counter()
    for k, n in c.items():
        if k == '<MISSING>':
            out['缺失'] += n
        elif k in ('none', 'auto', 'false'):
            out['空值/关闭'] += n
        else:
            out['有值'] += n
    return out


def main():
    recs = load()
    n = len(recs)
    print(f'样本 {n} 份开发期配方\n')

    print('=== 头部缺口字段 ===')
    for key in ['crestStyle', 'foreheadGem']:
        c = dist(recs, 'head', key)
        print(f'  {key:14} {dict(c.most_common(5))}')
    for key in ['mouthStyle']:
        c = dist(recs, 'head', key)
        top = c.most_common(1)[0]
        print(f'  {key:14} {dict(c.most_common(6))}  -> 最常用 {top[0]} 占 {top[1]/n*100:.0f}%')
    for key in ['scar', 'beard', 'nose', 'faceAccent']:
        c = classify_color(dist(recs, 'head', key))
        empty = c.get('空值/关闭', 0) + c.get('缺失', 0)
        print(f'  {key:14} 有值 {c.get("有值",0):3}/{n} ({c.get("有值",0)/n*100:4.1f}%)  '
              f'空/缺 {empty:3} ({empty/n*100:4.1f}%)')

    print('\n=== 外层缺口字段 ===')
    for key in ['hatStyle', 'glassesStyle', 'cuffStyle', 'armStyle', 'legStyle']:
        c = dist(recs, 'outer', key)
        top = c.most_common(1)[0]
        print(f'  {key:14} {dict(c.most_common(5))}  -> 最常用 {top[0]} 占 {top[1]/n*100:.0f}%')
    for key in ['trimOutline', 'recess']:
        c = dist(recs, 'outer', key)
        print(f'  {key:14} {dict(c.most_common(5))}')

    print('\n=== 披风 ===')
    c = dist(recs, 'cape', 'enabled')
    on = c.get('true', 0)
    print(f'  enabled       开启 {on}/{n} ({on/n*100:.0f}%)')
    c2 = dist(recs, 'cape', 'style')
    print(f'  style         {dict(c2.most_common(5))}')


if __name__ == '__main__':
    main()
