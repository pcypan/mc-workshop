"""真机遍历 MC 模组工坊的 23 个页签，逐个截图并检测白屏/卡死。

由 harness 的 `ui tour` 命令驱动。不依赖 macrocli 视觉锚点：侧栏布局固定，
按分组坐标点击即可，且可折叠其他分组避免滚动。截图用 PrintWindow，
锁屏时仍能读到窗口内容；点击前会检测屏幕可见性，不可见则直接报环境错误。

输出协议（供 harness Python 解析）：
  SCREEN_VISIBLE <true|false>
  DPI_SCALE <float>
  WINDOW <left,top,right,bottom>
  TAB <index> <tabId> <label> <ok|blank|stuck|error> <path> <detail>
  RESULT <key>=<value> ...
  WARN <message>
  ERROR <message>
退出码：0 全通过；1 有页签失败；2 环境错误（窗口/脚本）；3 屏幕不可见。
"""
import argparse
import ctypes
import os
import subprocess
import time
from ctypes import wintypes
from pathlib import Path

from PIL import Image, ImageChops, ImageStat


# 侧栏布局常量（与 lib/ui/cockpit_sidebar.dart 一致，单位：逻辑像素）
SIDEBAR_WIDTH = 212
SIDEBAR_HEADER = 46
SCROLL_PAD_TOP = 10
GROUP_HEADER = 32
GROUP_GAP = 12
GROUP_EXPAND_GAP = 2
NAV_ITEM = 38

GROUPS = [
    ("开始", [(22, "工作台"), (9, "游戏中心"), (11, "原版游戏"), (3, "资源下载"), (23, "下载管理"), (25, "皮肤管理")]),
    ("汉化", [(10, "汉化工坊"), (0, "单文件"), (1, "批量"), (15, "整合包汉化"), (18, "FTB 任务"), (19, "Patchouli 手册"), (20, "光影包汉化"), (2, "术语表"), (6, "硬编码")]),
    ("游戏工具", [(16, "存档管理"), (17, "Mod 体检")]),
    ("系统", [(7, "设置"), (5, "统计"), (8, "日志"), (21, "失败与诊断"), (24, "帮助中心")]),
]


def parse_args():
    p = argparse.ArgumentParser(description="真机遍历模组工坊 23 个页签")
    p.add_argument("--exe", default=r"D:\MC 模组工坊\mc_localizer_flutter.exe")
    p.add_argument("--out-dir", default=r"E:\mc_localizer_flutter\Output\ui_tour")
    p.add_argument("--timeout", type=int, default=30, help="等待窗口出现的秒数")
    p.add_argument("--settle-ms", type=int, default=500, help="每次切换后的渲染等待")
    p.add_argument("--confidence", type=float, default=0.5, help="截图差异判定阈值")
    p.add_argument("--no-close-stale", action="store_true")
    return p.parse_args()


args = parse_args()
OUT = Path(args.out_dir)
OUT.mkdir(parents=True, exist_ok=True)

user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32
user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
user32.GetWindowThreadProcessId.restype = wintypes.DWORD
try:
    user32.SetProcessDPIAware()
except Exception:
    pass

WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.LPARAM, wintypes.LPARAM)


def visible_windows():
    found = []
    def cb(hwnd, _):
        if not user32.IsWindowVisible(hwnd):
            return True
        n = user32.GetWindowTextLengthW(hwnd)
        if n <= 0:
            return True
        buf = ctypes.create_unicode_buffer(n + 1)
        user32.GetWindowTextW(hwnd, buf, n + 1)
        if "模组工坊" not in buf.value and "MC" not in buf.value:
            return True
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(wintypes.HWND(hwnd), ctypes.byref(owner))
        found.append((hwnd, buf.value, owner.value))
        return True
    user32.EnumWindows(WNDENUMPROC(cb), 0)
    return found


if not args.no_close_stale:
    stale = visible_windows()
    for hwnd, _, pid in stale:
        user32.PostMessageW(hwnd, 0x0010, 0, 0)
    for _ in range(20):
        time.sleep(0.25)
        if not visible_windows():
            break

proc = subprocess.Popen([args.exe], cwd=os.path.dirname(args.exe))
target = None
for _ in range(max(1, args.timeout * 2)):
    time.sleep(0.5)
    found = []
    def cb(hwnd, _):
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(wintypes.HWND(hwnd), ctypes.byref(owner))
        if owner.value != proc.pid or not user32.IsWindowVisible(hwnd):
            return True
        n = user32.GetWindowTextLengthW(hwnd)
        if n <= 0:
            return True
        buf = ctypes.create_unicode_buffer(n + 1)
        user32.GetWindowTextW(hwnd, buf, n + 1)
        if "模组工坊" in buf.value or "MC" in buf.value:
            found.append((hwnd, buf.value))
        return True
    user32.EnumWindows(WNDENUMPROC(cb), 0)
    if found:
        target = found[0]
        break

if not target:
    print("ERROR 未找到应用窗口")
    proc.terminate()
    raise SystemExit(2)

hwnd, title = target
# 窗口刚创建时 PrintWindow 只能读到全黑；与 capture_app_ui.py 一致先等渲染。
time.sleep(3)
rect = wintypes.RECT()
user32.GetWindowRect(hwnd, ctypes.byref(rect))
left, top, right, bottom = rect.left, rect.top, rect.right, rect.bottom
print(f"WINDOW {left},{top},{right},{bottom}")

try:
    dpi = user32.GetDpiForWindow(hwnd)
    scale = dpi / 96.0
except Exception:
    scale = 1.0
print(f"DPI_SCALE {scale:.3f}")


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [
        ("biSize", wintypes.DWORD), ("biWidth", wintypes.LONG), ("biHeight", wintypes.LONG),
        ("biPlanes", wintypes.WORD), ("biBitCount", wintypes.WORD), ("biCompression", wintypes.DWORD),
        ("biSizeImage", wintypes.DWORD), ("biXPelsPerMeter", wintypes.LONG), ("biYPelsPerMeter", wintypes.LONG),
        ("biClrUsed", wintypes.DWORD), ("biClrImportant", wintypes.DWORD),
    ]


def print_window_capture():
    w, h = right - left, bottom - top
    hdc = user32.GetWindowDC(hwnd)
    memdc = gdi32.CreateCompatibleDC(hdc)
    bitmap = gdi32.CreateCompatibleBitmap(hdc, w, h)
    gdi32.SelectObject(memdc, bitmap)
    user32.PrintWindow(hwnd, memdc, 2)
    bmi = BITMAPINFOHEADER()
    bmi.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    bmi.biWidth = w
    bmi.biHeight = -h
    bmi.biPlanes = 1
    bmi.biBitCount = 32
    buf = ctypes.create_string_buffer(w * h * 4)
    gdi32.GetDIBits(memdc, bitmap, 0, h, buf, ctypes.byref(bmi), 0)
    img = Image.frombuffer("RGBA", (w, h), buf, "raw", "BGRA", 0, 1).convert("RGB")
    gdi32.DeleteObject(bitmap)
    gdi32.DeleteDC(memdc)
    user32.ReleaseDC(hwnd, hdc)
    return img


def click(x, y):
    user32.SetCursorPos(int(x), int(y))
    user32.mouse_event(0x0002, 0, 0, 0, 0)  # LEFTDOWN
    time.sleep(0.06)
    user32.mouse_event(0x0004, 0, 0, 0, 0)  # LEFTUP


def screen_visible():
    try:
        from PIL import ImageGrab
        grab = ImageGrab.grab(bbox=(left, top, right, bottom), all_screens=True)
        pw = print_window_capture()
        if grab.size != pw.size:
            return False
        stat = ImageStat.Stat(pw.convert("L"))
        if stat.stddev[0] < 3:
            return False
        diff = ImageChops.difference(grab.convert("RGB"), pw.convert("RGB"))
        mean = sum(ImageStat.Stat(diff).mean) / 3
        return mean < 40
    except Exception:
        return False


initial = print_window_capture()
initial_path = OUT / "tour_initial.png"
initial.save(initial_path)
print(f"INITIAL_SHOT {initial_path}")

visible = screen_visible()
print(f"SCREEN_VISIBLE {str(visible).lower()}")
if not visible:
    print("ERROR 屏幕不可见（锁屏或远程会话），UI 点击不可用")
    proc.terminate()
    raise SystemExit(3)

# 折叠所有分组，使 4 个组标题位于固定位置。
for gi in range(len(GROUPS)):
    gy = top + (SCROLL_PAD_TOP + gi * (GROUP_HEADER + GROUP_GAP) + GROUP_HEADER / 2) * scale
    click(left + SIDEBAR_WIDTH / 2 * scale, gy)
    time.sleep(0.15)

passed = failed = blank = stuck = 0
tabs = []
last_image = None
index = 0
for gi, (gname, items) in enumerate(GROUPS):
    group_y = top + (SCROLL_PAD_TOP + gi * (GROUP_HEADER + GROUP_GAP) + GROUP_HEADER / 2) * scale
    click(left + SIDEBAR_WIDTH / 2 * scale, group_y)  # 展开本组
    time.sleep(0.2)
    for ji, (tab_id, label) in enumerate(items):
        item_y = top + (SCROLL_PAD_TOP + gi * (GROUP_HEADER + GROUP_GAP) + GROUP_HEADER
                        + GROUP_EXPAND_GAP + ji * NAV_ITEM + NAV_ITEM / 2) * scale
        click(left + SIDEBAR_WIDTH / 2 * scale, item_y)
        time.sleep(args.settle_ms / 1000)
        img = print_window_capture()
        shot = OUT / f"tab_{tab_id:02d}_{index:02d}.png"
        img.save(shot)

        stat = ImageStat.Stat(img.convert("L"))
        is_blank = stat.stddev[0] < 3
        mean_diff = 0.0
        if last_image is not None and img.size == last_image.size:
            diff = ImageChops.difference(img, last_image)
            mean_diff = sum(ImageStat.Stat(diff).mean) / 3
        is_stuck = mean_diff < 0.5 and not is_blank

        if is_blank:
            status, blank = "blank", blank + 1
            failed += 1
        elif is_stuck:
            status, stuck = "stuck", stuck + 1
            failed += 1
        else:
            status, passed = "ok", passed + 1
        detail = f"stddev={stat.stddev[0]:.1f} diff={mean_diff:.2f}"
        print(f"TAB {index} {tab_id} {label} {status} {shot} {detail}")
        tabs.append({"index": index, "tab": tab_id, "label": label, "status": status,
                     "screenshot": str(shot), "detail": detail})
        last_image = img
        index += 1
    click(left + SIDEBAR_WIDTH / 2 * scale, group_y)  # 折叠本组
    time.sleep(0.15)

print(f"RESULT total={index} passed={passed} failed={failed} blank={blank} stuck={stuck}")
proc.terminate()
try:
    proc.wait(timeout=5)
except Exception:
    pass
raise SystemExit(1 if failed else 0)
