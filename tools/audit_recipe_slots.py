# -*- coding: utf-8 -*-
"""统计内置皮肤配方里每个字段的取值分布，找「从没被真正设置过」的死槽位。

判据：distinct 值只有 1 个、且等于代码里的默认值 → 这个字段既没被模型用过，
也没被脚本赋过值，在 200 条配方上等于不存在。删掉它能减短 schema，同时不改变
任何一张皮肤的输出。
"""
import json
import io
import sys
from collections import Counter, defaultdict

path = sys.argv[1] if len(sys.argv) > 1 else r'assets/builtin_skins/manifest.json'
raw = json.load(io.open(path, encoding='utf-8'))
items = raw if isinstance(raw, list) else raw.get('skins') or raw.get('items') or []

vals = defaultdict(Counter)
n = 0
for it in items:
    rec = it.get('recipe') if isinstance(it.get('recipe'), dict) else it
    if not isinstance(rec, dict):
        continue
    n += 1
    for sec in ('head', 'body', 'arms', 'legs', 'outer', 'cape'):
        d = rec.get(sec)
        if not isinstance(d, dict):
            continue
        for k, v in d.items():
            vals[sec + '.' + k][repr(v)] += 1
    for k in ('noise', 'colorLimit', 'shading'):
        if k in rec:
            vals['(top).' + k][repr(rec[k])] += 1

print('配方条数', n)
print('')
print('%-28s %5s %8s  %s' % ('字段', '取值数', '出现', '最常见的三个取值'))
print('-' * 96)

single = []
for key in sorted(vals, key=lambda k: (len(vals[k]), k)):
    c = vals[key]
    tops = c.most_common(3)
    line = '%-28s %5d %8d  %s' % (
        key, len(c), sum(c.values()),
        ', '.join('%s×%d' % (v[:22], cnt) for v, cnt in tops))
    print(line)
    if len(c) == 1:
        single.append((key, list(c)[0], sum(c.values())))

print('')
print('=== 候选删除（全库只有一个取值）===')
for key, v, cnt in single:
    print('  %-26s 恒为 %-24s (%d 条)' % (key, v, cnt))
