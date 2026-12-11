# 批量下载 NameMC 皮肤原始纹理（64×64 PNG）。
#
# 为什么必须带 Referer：s.namemc.com 对无 Referer 的请求返回 HTML 而不是图片
# （实测证实：不带 Referer 拿到 <!DOCTYPE html>，加上就拿到 64×64 PNG）。
#
# 并发控制在 4，每请求间留 120ms 间隔。591 张约 1 分钟。
# 失败的 hash 会写进 failed.txt，可重跑。

import concurrent.futures
import os
import sys
import time
import urllib.request

RAW_DIR = 'D:/MCWorkshop/namemc_raw'
UA = ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36')


def fetch(h, out_dir):
    path = os.path.join(out_dir, f'{h}.png')
    if os.path.exists(path) and os.path.getsize(path) > 200:
        return (h, 'skip', os.path.getsize(path))
    url = f'https://s.namemc.com/i/{h}.png'
    req = urllib.request.Request(url, headers={
        'User-Agent': UA,
        'Referer': f'https://zh-cn.namemc.com/skin/{h}',
        'Accept': 'image/avif,image/webp,image/png,image/*,*/*;q=0.8',
    })
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            data = r.read()
        # 必须校验是真 PNG，不是 HTML 错误页
        if not data.startswith(b'\x89PNG\r\n\x1a\n'):
            return (h, 'notpng', len(data))
        with open(path, 'wb') as f:
            f.write(data)
        return (h, 'ok', len(data))
    except Exception as e:
        return (h, 'err:' + type(e).__name__, 0)


def main():
    hs = [l.strip() for l in open(os.path.join(RAW_DIR, 'h.txt')) if l.strip()]
    os.makedirs(RAW_DIR, exist_ok=True)
    results = []
    done = [0]

    def worker(h):
        time.sleep(0.12)
        r = fetch(h, RAW_DIR)
        done[0] += 1
        if done[0] % 50 == 0:
            print(f'  {done[0]}/{len(hs)}', flush=True)
        return r

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
        for r in ex.map(worker, hs):
            results.append(r)

    stats = {}
    for h, st, sz in results:
        key = st.split(':')[0]
        stats[key] = stats.get(key, 0) + 1
    print('\n=== 下载统计 ===')
    for k, v in sorted(stats.items()):
        print(f'  {k:10s} {v}')

    failed = [h for h, st, _ in results if st not in ('ok', 'skip')]
    if failed:
        with open(os.path.join(RAW_DIR, 'failed.txt'), 'w') as f:
            f.write('\n'.join(failed))
        print(f'\n失败 {len(failed)} 个，已写 failed.txt')


if __name__ == '__main__':
    main()
