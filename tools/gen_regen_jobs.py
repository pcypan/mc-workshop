#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""为保留下来的 100 张自研皮肤生成「从扩写开始」的短提示词。

为什么要短：PromptExpander 的设计输入就是用户随手打的几个词（比如「蓝发赛博
剑客」）。给一整段配方描述会让扩写没有发挥空间，也偏离「用新生成器重画」的
本意。这里只给：名字 + 分类气质 + 1~3 个最显眼的配件词。

名字保留英文：内置库的 name 字段就是这些英文名，扩写模型对英文专名理解良好，
翻成中文反而可能丢语义（如 "Bladebearer" 译不准）。
"""
import json
import sys

RECIPE_FILES = [
    'tools/builtin_recipes.json',
    'tools/demo_recipes.json',
    'tools/character_recipes.json',
]

CAT_CN = {
    'manga-legends': '日漫风格',
    'super-heroes': '欧美超英风格',
    'game-protagonists': '游戏主角风格',
    'animation-classics': '动画经典风格',
    'casual-and-cozy': '日常休闲风格',
    'explorers-and-adventurers': '户外探险风格',
    'knights-and-warriors': '骑士战士风格',
    'sci-fi-and-tech': '科幻科技风格',
}


def build_prompt(item):
    rc = item['recipe']
    parts = [item['name'], CAT_CN.get(item.get('category', ''), '')]
    outer = rc.get('outer') or {}
    head = rc.get('head') or {}
    body = rc.get('body') or {}
    cape = rc.get('cape') or {}

    if cape.get('enabled') is True:
        parts.append('带披风')
    gs = outer.get('garmentStyle')
    if gs == 'sleeve':
        parts.append('宽袖外衣')
    elif gs == 'open':
        parts.append('开襟外套')
    elif gs == 'outline':
        parts.append('外套描边')
    if outer.get('hatStyle') not in (None, '', 'none'):
        parts.append('戴帽子')
    if head.get('crest') not in (None, '', 'none'):
        parts.append('有头冠或头盔')
    if head.get('beard') not in (None, '', 'none'):
        parts.append('有胡须')
    if head.get('eyeStyle') == 'detailed':
        parts.append('精致眼睛')
    if body.get('pattern') not in (None, '', 'none'):
        parts.append('衣服有纹样')
    return '，'.join([p for p in parts if p])


def main():
    only_sample = '--sample' in sys.argv
    entries = []
    for path in RECIPE_FILES:
        for it in json.load(open(path, encoding='utf-8')):
            entries.append(it)

    jobs = []
    for it in entries:
        jobs.append({
            'file': it['file'],
            'name': it['name'],
            'model': it.get('model', 'classic'),
            'category': it.get('category', ''),
            'prompt': build_prompt(it),
            'source_json': next(p for p in RECIPE_FILES
                                if any(x['file'] == it['file']
                                       for x in json.load(open(p, encoding='utf-8')))),
        })

    if only_sample:
        # 样本要覆盖：不同分类、有/无披风、slim/classic、配件丰富/朴素
        want = [
            'ashen-lord.png',              # 骑士+披风
            'astro-boy-frame.png',         # 动画 slim
            'bloom-florist.png',           # 日常 slim
            'crimson-castle-heir.png',     # 日漫+披风
            'verdant-bladebearer.png',     # 日漫+披风 classic
            'digital-partner.png',         # 动画 slim
            'ironfist-disciple.png',       # 超英
            'deepspace-courier.png',       # 科幻
            'dune-scout.png',              # 探险
            'glacier-climber.png',         # 探险/骑士
        ]
        by_file = {j['file']: j for j in jobs}
        jobs = [by_file[f] for f in want if f in by_file]

    out = 'build/regen_jobs_sample.json' if only_sample else 'build/regen_jobs_all.json'
    json.dump(jobs, open(out, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print(f'写出 {out}: {len(jobs)} 条')
    for j in jobs[:10]:
        print(' ', j['file'], '|', j['prompt'])


if __name__ == '__main__':
    main()
