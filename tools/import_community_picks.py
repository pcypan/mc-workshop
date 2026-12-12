#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把选出的 100 张 NameMC 热门皮肤接入内置资产。

产物：
* assets/builtin_skins/hot-<hash10>.png —— 皮肤本体（原样复制，不做任何重绘）
* tools/community_picks.json —— 清单条目，由 build_skin_manifest.py 读取

命名规则（为什么不用 hash 当名字）：内置库直接展示 name 字段，一串十六进制
对用户毫无意义。优先用「首次使用该皮肤的玩家名」作署名（NameMC 详情页可查，
页面同时声明该玩家不一定是作者，所以 credit 里如实写「首次使用玩家」而非
「作者」）；页面没有记录玩家的，退回榜单名次。

重复玩家名加序号，保证库内 name 唯一（UI 用 name 搜索，重名会互相干扰）。
"""
import json
import os
import shutil

SKIN_DIR = 'assets/builtin_skins'
RAW = 'D:/MCWorkshop/namemc_raw'
PICKS = 'build/hot_pick.json'
AUTHORS = 'build/authors_all.json'
OUT_JSON = 'tools/community_picks.json'


def main():
    picks = json.load(open(PICKS, encoding='utf-8'))
    authors = {x['hash']: (x.get('player') or '').strip()
               for x in json.load(open(AUTHORS, encoding='utf-8'))}

    used_names = {}
    entries = []
    copied = 0
    for p in picks:
        h = p['hash']
        short = h[:10]
        file = f'hot-{short}.png'
        src = os.path.join(RAW, f'{h}.png')
        dst = os.path.join(SKIN_DIR, file)
        if not os.path.exists(dst):
            shutil.copyfile(src, dst)
            copied += 1

        player = authors.get(h, '')
        if player:
            base = player
        else:
            base = f"Popular #{p['rank']}"
        n = used_names.get(base, 0) + 1
        used_names[base] = n
        name = base if n == 1 else f'{base} ({n})'

        credit = (
            f'NameMC 用户投稿皮肤 · 首次使用玩家 {player or "未记录"}'
            f' · 全时热搜 #{p["rank"]}（★{p["stars"]:,}）· hash {h}'
        )
        entries.append({
            'file': file,
            'name': name,
            'model': p['model'],
            'category': 'community-picks',
            'source': 'NameMC',
            'credit': credit,
            'hotRank': p['rank'],
            'hotStars': p['stars'],
            'hash': h,
        })

    entries.sort(key=lambda e: e['hotRank'])
    json.dump(entries, open(OUT_JSON, 'w', encoding='utf-8'),
              ensure_ascii=False, indent=1)
    print('复制 PNG', copied, '条', ' 条目', len(entries))
    print('有玩家名', sum(1 for e in entries if not e['name'].startswith('Popular #')))
    print('前3:', [(e['name'], e['hotRank']) for e in entries[:3]])


if __name__ == '__main__':
    main()
