"""启动已安装的 MC 模组工坊并截取主窗口（一次性完成，避免跨会话进程被回收）。

CLI-Anything harness 会调用本脚本；直接运行仍保持原有默认行为。
"""
import argparse
import ctypes
import os
import subprocess
import time
from ctypes import wintypes

from PIL import Image, ImageGrab


def parse_args():
    parser = argparse.ArgumentParser(description="启动 MC 模组工坊并截取主窗口")
    parser.add_argument("--exe", default=r"D:\MC 模组工坊\mc_localizer_flutter.exe")
    parser.add_argument("--out-dir", default=r"E:\mc_localizer_flutter\Output")
    parser.add_argument("--timeout", type=int, default=30, help="等待窗口出现的秒数")
    parser.add_argument(
        "--keep-open",
        action="store_true",
        help="截图后保留应用窗口（供 UI 自动化复用）；默认截图结束即关闭",
    )
    parser.add_argument(
        "--no-close-stale",
        action="store_true",
        help="启动前不关闭已运行实例；默认会优雅关闭以免单实例锁导致误抓旧版",
    )
    parser.add_argument(
        "--delay",
        type=float,
        default=0,
        help="窗口出现后再等 N 秒才截图（等首屏网络数据加载完）",
    )
    return parser.parse_args()


args = parse_args()
EXE = args.exe
OUT_DIR = args.out_dir
OUT_GRAB = os.path.join(OUT_DIR, "_debug_grab.png")
OUT_PRINT = os.path.join(OUT_DIR, "界面截图_主界面.png")
os.makedirs(OUT_DIR, exist_ok=True)

user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32
# 必须按本次启动的 PID 精确找窗口：桌面上可能残留旧版实例，
# 只按标题取第一个匹配会把旧版界面当成待测版本，截图结果完全失真。
user32.GetWindowThreadProcessId.argtypes = [
    wintypes.HWND, ctypes.POINTER(wintypes.DWORD)
]
user32.GetWindowThreadProcessId.restype = wintypes.DWORD
try:
    user32.SetProcessDPIAware()
except Exception:
    pass

WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.LPARAM, wintypes.LPARAM)


def _visible_app_windows():
    """列出所有可见的「模组工坊」顶层窗口及其进程 PID。"""
    found = []

    def cb(hwnd, _):
        if not user32.IsWindowVisible(hwnd):
            return True
        n = user32.GetWindowTextLengthW(hwnd)
        if n <= 0:
            return True
        buf = ctypes.create_unicode_buffer(n + 1)
        user32.GetWindowTextW(hwnd, buf, n + 1)
        title = buf.value
        if "模组工坊" not in title and "MC" not in title:
            return True
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(wintypes.HWND(hwnd), ctypes.byref(owner))
        found.append((hwnd, title, owner.value))
        return True

    user32.EnumWindows(WNDENUMPROC(cb), 0)
    return found


def close_stale_instances():
    """优雅关闭已运行实例，避免单实例锁把本次启动挡在门外。"""
    stale = _visible_app_windows()
    if not stale:
        print("旧实例检查: 无")
        return
    for hwnd, title, pid in stale:
        print(f"旧实例检查: 发现 PID={pid} 窗口={title!r}，发送 WM_CLOSE")
        user32.PostMessageW(hwnd, 0x0010, 0, 0)  # WM_CLOSE
    for _ in range(20):
        time.sleep(0.25)
        if not _visible_app_windows():
            print("旧实例检查: 已关闭")
            return
    print("旧实例检查: 仍有窗口未关闭，继续启动（可能触发单实例锁）")


if not args.no_close_stale:
    close_stale_instances()

proc = subprocess.Popen([EXE], cwd=os.path.dirname(EXE))
print("启动进程 PID:", proc.pid)


def find_window():
    found = []

    def cb(hwnd, _):
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(wintypes.HWND(hwnd), ctypes.byref(owner))
        if owner.value != proc.pid:
            return True
        if user32.IsWindowVisible(hwnd):
            n = user32.GetWindowTextLengthW(hwnd)
            if n > 0:
                buf = ctypes.create_unicode_buffer(n + 1)
                user32.GetWindowTextW(hwnd, buf, n + 1)
                title = buf.value
                if "模组工坊" in title or "MC" in title:
                    found.append((hwnd, title))
        return True

    user32.EnumWindows(WNDENUMPROC(cb), 0)
    return found


target = None
for _ in range(max(1, args.timeout * 2)):
    time.sleep(0.5)
    wins = find_window()
    if wins:
        target = wins[0]
        break

if not target:
    print("未找到应用窗口")
    proc.terminate()
    raise SystemExit(1)

hwnd, title = target
print("找到窗口:", repr(title), "handle=", hwnd)
if args.delay > 0:
    print(f"等待 {args.delay} 秒后再截图…")
    time.sleep(args.delay)

rect = wintypes.RECT()
user32.GetWindowRect(hwnd, ctypes.byref(rect))
width, height = rect.right - rect.left, rect.bottom - rect.top
print("窗口矩形:", (rect.left, rect.top, rect.right, rect.bottom), "尺寸:", (width, height))

# 方式一：强制置前后截屏（Alt 键技巧绕过 Windows 前台锁定）
VK_MENU = 0x12
user32.ShowWindow(hwnd, 9)
user32.keybd_event(VK_MENU, 0, 0, 0)
user32.SetForegroundWindow(hwnd)
user32.BringWindowToTop(hwnd)
user32.keybd_event(VK_MENU, 0, 2, 0)
time.sleep(3)
img_grab = ImageGrab.grab(
    bbox=(rect.left, rect.top, rect.right, rect.bottom), all_screens=True
)
img_grab.save(OUT_GRAB)
print("屏幕抓取已保存:", OUT_GRAB)

# 方式二：PrintWindow 直接读取窗口绘制内容（不依赖前台）
class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [
        ("biSize", wintypes.DWORD),
        ("biWidth", wintypes.LONG),
        ("biHeight", wintypes.LONG),
        ("biPlanes", wintypes.WORD),
        ("biBitCount", wintypes.WORD),
        ("biCompression", wintypes.DWORD),
        ("biSizeImage", wintypes.DWORD),
        ("biXPelsPerMeter", wintypes.LONG),
        ("biYPelsPerMeter", wintypes.LONG),
        ("biClrUsed", wintypes.DWORD),
        ("biClrImportant", wintypes.DWORD),
    ]


hdc = user32.GetWindowDC(hwnd)
memdc = gdi32.CreateCompatibleDC(hdc)
bitmap = gdi32.CreateCompatibleBitmap(hdc, width, height)
gdi32.SelectObject(memdc, bitmap)
ok = user32.PrintWindow(hwnd, memdc, 2)  # PW_RENDERFULLCONTENT
print("PrintWindow 返回:", ok)

bmi = BITMAPINFOHEADER()
bmi.biSize = ctypes.sizeof(BITMAPINFOHEADER)
bmi.biWidth = width
bmi.biHeight = -height  # 自顶向下
bmi.biPlanes = 1
bmi.biBitCount = 32
bmi.biCompression = 0

buf = ctypes.create_string_buffer(width * height * 4)
gdi32.GetDIBits(memdc, bitmap, 0, height, buf, ctypes.byref(bmi), 0)
img_print = Image.frombuffer("RGBA", (width, height), buf, "raw", "BGRA", 0, 1).convert(
    "RGB"
)
img_print.save(OUT_PRINT)
print("窗口直取已保存:", OUT_PRINT, "尺寸:", img_print.size)

# 屏幕可见性诊断：全屏抓图（ImageGrab）在锁屏会话里只有壁纸，
# 而 PrintWindow 仍能读到窗口内容。两图差异过大即说明 UI 自动化
# 依赖的屏幕合成层不可用，避免 macrocli 视觉锚点干等超时。
try:
    from PIL import ImageChops, ImageStat

    if img_grab.size == img_print.size:
        diff = ImageChops.difference(img_grab.convert("RGB"), img_print.convert("RGB"))
        mean_diff = sum(ImageStat.Stat(diff).mean) / 3
        visible = mean_diff < 40
        print(
            "屏幕可见性:",
            "可见" if visible else "不可见（全屏抓图与窗口内容差异过大，疑似锁屏；UI 自动化不可用）",
            f"平均差异={mean_diff:.1f}",
        )
    else:
        print("屏幕可见性: 无法判定（两图尺寸不同）")
except Exception as exc:  # 诊断失败不影响截图主流程
    print("屏幕可见性: 诊断失败", exc)

gdi32.DeleteObject(bitmap)
gdi32.DeleteDC(memdc)
user32.ReleaseDC(hwnd, hdc)

if args.keep_open:
    print("已保留应用窗口（--keep-open）:", proc.pid)
else:
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except Exception:
        pass
    print("已关闭测试进程")
