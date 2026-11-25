"""启动已安装的 MC 模组工坊并截取主窗口（一次性完成，避免跨会话进程被回收）。"""
import ctypes
import os
import subprocess
import time
from ctypes import wintypes

from PIL import Image, ImageGrab

EXE = r"D:\MC 模组工坊\mc_localizer_flutter.exe"
OUT_DIR = r"E:\mc_localizer_flutter\Output"
OUT_GRAB = os.path.join(OUT_DIR, "_debug_grab.png")
OUT_PRINT = os.path.join(OUT_DIR, "界面截图_主界面.png")

user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32
try:
    user32.SetProcessDPIAware()
except Exception:
    pass

proc = subprocess.Popen([EXE], cwd=os.path.dirname(EXE))
print("启动进程 PID:", proc.pid)

WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.LPARAM, wintypes.LPARAM)


def find_window():
    found = []

    def cb(hwnd, _):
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
for _ in range(60):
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

gdi32.DeleteObject(bitmap)
gdi32.DeleteDC(memdc)
user32.ReleaseDC(hwnd, hdc)

proc.terminate()
try:
    proc.wait(timeout=5)
except Exception:
    pass
print("已关闭测试进程")
