# -*- coding: utf-8 -*-
"""统计内置皮肤配方里每个字段的取值分布，找「从没被真正设置过」的死槽位。

2026-12-13 改：把「只有一个取值」拆成两类，判据不再靠猜。

  A. 死槽 —— 全库只有一个取值，**且这个值就是 RecipeHead 等构造器的默认值**。
     写与不写产生同一张皮肤，删掉它能减短 schema，像素零变化。

  B. 写死 —— 全库只有一个取值，但**不是默认值**。这类字段不是没用，是被
     某个脚本无条件覆盖了（例如 assign_head_features 强制指定发型）。它不该
     从 schema 删，而该查「那条覆盖是否还有必要」。

原来的脚本把两类混在一张「候选删除」表里，导致默认值字段被误判。默认值现在
从 lib/core/skin_recipe.dart 的 `s('key', 'default')` 直接读出来，不手抄——手
抄的表会随代码漂移，而漂移的表比没有表更危险。
"""
import json
import io
import os
import re
import sys
from collections import Counter, defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'lib', 'core', 'skin_recipe.dart')

SECTION_CLASS = {
    'head': 'RecipeHead',
    'body': 'RecipeBody',
    'arms': 'RecipeArms',
    'legs': 'RecipeLegs',
    'outer': 'RecipeOuter',
    'cape': 'RecipeCape',
}
# 顶层三个走 _parseXxx 而不是 s()，默认值写在解析函数里。
TOP_DEFAULTS = {'noise': 0, 'colorLimit': 0, 'shading': 'flat'}


def _literal(tok):
    """把 Dart 构造器里的字面量默认值转成 Python 值。"""
    tok = tok.strip().rstrip(',')
    tok = re.sub(r'\s*//.*$', '', tok).strip()
    if tok in ('true', 'false'):
        return tok == 'true'
    if len(tok) >= 2 and tok[0] == tok[-1] and tok[0] in ('"', "'"):
        return tok[1:-1]
    try:
        return int(tok)
    except ValueError:
        pass
    try:
        return float(tok)
    except ValueError:
        return None


def load_defaults():
    """从 Dart 源里抓每个类的默认值。

    字符串默认值优先取 fromJson 的 `s('key', 'default')`——那是「读入时缺省
    会变成什么」，也就是像素意义上的真相。数值/布尔字段（edgeLight、recess、
    patternScale 这些）走构造器的 `this.k = v,`，因为 fromJson 对它们只用
    _parseXxx 或 ?? 兜底，抓不到字面量。
    """
    text = io.open(SRC, encoding='utf-8').read()
    blocks = {}
    marks = [(m.group(1), m.end()) for m in re.finditer(r'^class (\w+) \{', text, re.M)]
    for i, (name, start) in enumerate(marks):
        end = marks[i + 1][1] if i + 1 < len(marks) else len(text)
        blocks[name] = text[start:end]
    out = {}
    for sec, cls in SECTION_CLASS.items():
        blk = blocks.get(cls, '')
        if not blk:
            print('!! 找不到类 %s，%s 段没有默认值可对照' % (cls, sec))
            continue
        for k, v in re.findall(r"s\('(\w+)',\s*'([^']*)'\)", blk):
            out[sec + '.' + k] = v
        for k, v in re.findall(r'this\.(\w+) = ([^,\n]+),', blk):
            key = sec + '.' + k
            if key in out:
                continue
            lit = _literal(v)
            if lit is not None:
                out[key] = lit
    for k, v in TOP_DEFAULTS.items():
        out['(top).' + k] = v
    return out


path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    ROOT, 'assets', 'builtin_skins', 'manifest.json')
raw = json.load(io.open(path, encoding='utf-8'))
items = raw if isinstance(raw, list) else raw.get('skins') or raw.get('items') or []

defaults = load_defaults()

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

print('配方条数', n, ' 文件:', os.path.relpath(path, ROOT))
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

dead = []
pinned = []
unknown = []
for key, v, cnt in single:
    if key not in defaults:
        unknown.append((key, v, cnt))
        continue
    want = repr(defaults[key])
    if v == want:
        dead.append((key, v, cnt))
    else:
        pinned.append((key, v, want, cnt))

print('')
print('=== A. 死槽：恒等于默认值，写与不写像素相同（可删字段）===')
if not dead:
    print('  （无）')
for key, v, cnt in dead:
    print('  %-26s 恒为默认 %-22s (%d 条)' % (key, v, cnt))

print('')
print('=== B. 写死：恒为非默认值（查那条覆盖是否还有必要）===')
if not pinned:
    print('  （无）')
for key, v, want, cnt in pinned:
    print('  %-26s 恒为 %-20s 默认是 %-18s (%d 条)' % (key, v, want, cnt))

if unknown:
    print('')
    print('=== ? 源里没找到默认值（字段可能是 data-only，或类名改了）===')
    for key, v, cnt in unknown:
        print('  %-26s 恒为 %-22s (%d 条)' % (key, v, cnt))

# 反向检查：代码有默认值但全库一条都没写过的字段。这类最干净——连默认值
# 都不必讨论，schema 里留着只是占位。
missing = sorted(set(defaults) - set(vals))
if missing:
    print('')
    print('=== C. 全库零出现（连键都没有）===')
    for key in missing:
        print('  %-26s 默认 %s' % (key, repr(defaults[key])))
