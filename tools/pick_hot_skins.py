#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从 NameMC 全时热搜榜里挑 100 张本地已有 PNG 的皮肤。

排序依据是榜单卡片上的**星标数**（fa-star，精确值），比页内 #rank 更稳：
翻页时 rank 解析偶尔重复，stars 是整数且递减。

约束：
* 只取 64×64 现代格式（64×32 旧格式在 1.7.x 已整体剔除，混进去会渲染错）；
* 按图片内容去重（不同 hash 可能同图）；
* 最后按星标高到低取 100 张。
"""
import hashlib
import json
import os
import struct

RAW = 'D:/MCWorkshop/namemc_raw'
OUT = 'build/hot_pick.json'
TARGET = 100


def png_size(path):
    with open(path, 'rb') as f:
        head = f.read(24)
    if len(head) < 24 or not head.startswith(b'\x89PNG'):
        return (0, 0)
    return struct.unpack('>II', head[16:24])


def main():
    pages = json.load(open('build/top_detail.json', encoding='utf-8'))
    rows = []
    for p in pages:
        for r in p['rows']:
            r['page'] = p['page']
            rows.append(r)
    # 星标高到低；同分用 rank 升序（越小越热）
    rows.sort(key=lambda r: (-r['stars'], r['rank']))

    picked, seen_md5, skipped = [], {}, {'nosize': 0, 'dup': 0, 'missing': 0}
    for r in rows:
        h = r['hash']
        path = os.path.join(RAW, f'{h}.png')
        if not os.path.exists(path):
            skipped['missing'] += 1
            continue
        w, ht = png_size(path)
        if (w, ht) != (64, 64):
            skipped['nosize'] += 1
            continue
        md5 = hashlib.md5(open(path, 'rb').read()).hexdigest()
        if md5 in seen_md5:
            skipped['dup'] += 1
            continue
        seen_md5[md5] = h
        picked.append({
            'hash': h,
            'rank': r['rank'],
            'stars': r['stars'],
            'model': r['model'] or 'classic',
            'page': r['page'],
            'md5': md5,
        })
        if len(picked) >= TARGET:
            break

    json.dump(picked, open(OUT, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print('候选总数', len(rows))
    print('剔除:', skipped)
    print('入选', len(picked))
    print('星标范围', picked[0]['stars'], '→', picked[-1]['stars'])
    print('对应榜内排名', picked[0]['rank'], '→', picked[-1]['rank'])
    print('model: classic', sum(1 for x in picked if x['model'] == 'classic'),
          ' slim', sum(1 for x in picked if x['model'] == 'slim'))


if __name__ == '__main__':
    main()
