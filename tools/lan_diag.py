"""MC 局域网发现链路诊断（Windows）。

用途：复现「联机房间里进游戏，多人列表看不到局域网世界」这条链路上的
三个可能断点，逐项给出结论：

  1. 组播收：模拟 MC 客户端监听 224.0.2.60:4445，能不能收到本机发的包；
  2. 网卡清单：每个 IPv4 网卡都向该组播组发一包，看实际从哪张卡出去
     （Windows 会挑 metric 最小的网卡，这是跨机失败的常见原因）；
  3. 端口可达：房主虚拟 IP:游戏端口能否 TCP 建连（连通说明组网本身没问题）。

仅诊断，不改任何配置。用法：
    python tools/lan_diag.py                # 只做 1、2
    python tools/lan_diag.py 10.126.126.1 25565   # 追加 3
"""

import socket
import struct
import sys
import threading
import time

GROUP = '224.0.2.60'
PORT = 4445
PAYLOAD = b'[MOTD]MC\u6c49\u5316\u542f\u52a8\u5668 \u00b7 \u623f\u4e3b\u4e16\u754c[/MOTD][AD]59999[/AD]'


def list_ipv4():
    """枚举本机 IPv4（不经第三方库）。"""
    out = []
    try:
        import subprocess
        txt = subprocess.run(
            ['powershell', '-NoProfile', '-Command',
             "Get-NetIPAddress -AddressFamily IPv4 | "
             "Select-Object -Property InterfaceIndex,IPAddress | "
             "ForEach-Object { \"$($_.InterfaceIndex) $($_.IPAddress)\" }"],
            capture_output=True, text=True, timeout=15,
        ).stdout
        for line in txt.splitlines():
            parts = line.split()
            if len(parts) == 2 and parts[1].count('.') == 3:
                out.append(parts[1].strip())
    except Exception as e:  # noqa: BLE001
        print('  枚举网卡失败：', e)
    return out


def probe_receive(duration=4.0):
    """1. 模拟 MC 客户端：绑定 4445 + 加入组播，看能收到几包。"""
    recv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    recv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    recv.bind(('0.0.0.0', PORT))
    mreq = struct.pack('4s4s', socket.inet_aton(GROUP), socket.inet_aton('0.0.0.0'))
    recv.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)
    recv.settimeout(0.5)

    got = []

    def listen():
        end = time.time() + duration
        while time.time() < end:
            try:
                data, addr = recv.recvfrom(2048)
                got.append((addr, data))
            except socket.timeout:
                pass

    th = threading.Thread(target=listen, daemon=True)
    th.start()
    time.sleep(0.3)

    snd = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    snd.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 1)
    for _ in range(3):
        snd.sendto(PAYLOAD, (GROUP, PORT))
        time.sleep(0.6)
    th.join(timeout=duration + 2)
    recv.close()
    snd.close()
    return got


def probe_per_interface(addrs):
    """2. 每张网卡单独指定 IP_MULTICAST_IF 发包，看接收端能否收到。"""
    results = {}
    for ip in addrs:
        recv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
        recv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            recv.bind(('0.0.0.0', PORT))
            recv.setsockopt(
                socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP,
                struct.pack('4s4s', socket.inet_aton(GROUP), socket.inet_aton('0.0.0.0')),
            )
        except OSError as e:
            results[ip] = f'监听失败：{e}'
            recv.close()
            continue
        recv.settimeout(1.2)

        snd = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
        ok = ''
        try:
            snd.bind((ip, 0))
            snd.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(ip))
            snd.sendto(PAYLOAD, (GROUP, PORT))
            data, addr = recv.recvfrom(2048)
            ok = f'收到（源 {addr[0]}）'
        except OSError as e:
            ok = f'未收到 / 发送失败：{e}'
        finally:
            snd.close()
            recv.close()
        results[ip] = ok
    return results


def probe_tcp(host, port, timeout=3.0):
    """3. 房主端口 TCP 可达性。"""
    try:
        s = socket.create_connection((host, int(port)), timeout=timeout)
        s.close()
        return True, '可连通'
    except Exception as e:  # noqa: BLE001
        return False, f'连不上：{e}'


def main():
    print('=' * 60)
    print('MC 局域网发现诊断')
    print('=' * 60)
    addrs = list_ipv4()
    print(f'\n[网卡] 本机 IPv4 共 {len(addrs)} 个：')
    for ip in addrs:
        print('   ', ip)

    print('\n[1] 模拟 MC 客户端收包（不指定网卡，系统自选出口）')
    got = probe_receive()
    if got:
        srcs = sorted({a[0] for a, _ in got})
        print(f'    收到 {len(got)} 包，源地址：{srcs}')
        print('    → 本机内组播环路正常（MC 能看到本机发的世界）')
    else:
        print('    ❌ 一包都没收到 → 本机内组播环路断了，MC 必然看不到 LAN 世界')

    print('\n[2] 逐网卡指定出口发包')
    for ip, res in probe_per_interface(addrs).items():
        print(f'    {ip:<16} {res}')

    if len(sys.argv) >= 3:
        host, port = sys.argv[1], sys.argv[2]
        print(f'\n[3] TCP 探测 {host}:{port}')
        ok, msg = probe_tcp(host, port)
        print(f'    {"✅" if ok else "❌"} {msg}')
        print(f'    → {"组网与端口都通，问题只在局域网发现这一环" if ok else "连不上：先看 EasyTier 是否在线"}')

    print('\n完成。')


if __name__ == '__main__':
    main()
