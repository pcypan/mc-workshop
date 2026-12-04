"""窗口枚举与截图（纯 ctypes + Pillow，不依赖 pywin32）。

为什么不用屏幕抓图：本机在锁屏 / 远程会话下 `ImageGrab` 只能拿到壁纸，
而 PrintWindow(PW_RENDERFULLCONTENT) 仍能读到窗口自身绘制的内容。
两者一起用还能反过来诊断「屏幕合成层是否可用」。
"""

from __future__ import annotations

import ctypes
from ctypes import wintypes
from pathlib import Path

user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32

WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)


class _BITMAPINFOHEADER(ctypes.Structure):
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


def enum_windows() -> list[dict]:
    """列出可见的顶层窗口：hwnd / title / pid / rect。"""
    out: list[dict] = []

    def _cb(hwnd, _lparam):
        if not user32.IsWindowVisible(hwnd):
            return True
        length = user32.GetWindowTextLengthW(hwnd)
        if length == 0:
            return True
        buf = ctypes.create_unicode_buffer(length + 1)
        user32.GetWindowTextW(hwnd, buf, length + 1)
        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        rect = wintypes.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(rect))
        out.append(
            {
                "hwnd": int(hwnd),
                "title": buf.value,
                "pid": int(pid.value),
                "rect": [rect.left, rect.top, rect.right, rect.bottom],
                "width": rect.right - rect.left,
                "height": rect.bottom - rect.top,
            }
        )
        return True

    user32.EnumWindows(WNDENUMPROC(_cb), 0)
    return out


def find_window(keyword: str) -> dict | None:
    """按标题子串找窗口，返回最靠前的一个。"""
    key = keyword.lower()
    for w in enum_windows():
        if key in w["title"].lower() and w["width"] > 100 and w["height"] > 100:
            return w
    return None


def _is_blank(img) -> bool:
    """判断是否空图：整幅几乎同色（标准差极小）。

    PCL.Proto 这类 WPF/Avalonia 应用用硬件合成层，`PrintWindow` 带
    PW_RENDERFULLCONTENT 仍可能返回纯白；不检测就会把空板当成功截图。
    """
    from PIL import ImageStat

    stat = ImageStat.Stat(img.convert("L"))
    return stat.stddev[0] < 2.0


def _grab(hwnd: int, width: int, height: int, flag: int):
    from PIL import Image

    hdc = user32.GetWindowDC(hwnd)
    memdc = gdi32.CreateCompatibleDC(hdc)
    bitmap = gdi32.CreateCompatibleBitmap(hdc, width, height)
    gdi32.SelectObject(memdc, bitmap)
    ok = user32.PrintWindow(hwnd, memdc, flag)

    header = _BITMAPINFOHEADER()
    header.biSize = ctypes.sizeof(_BITMAPINFOHEADER)
    header.biWidth = width
    header.biHeight = -height  # 负值 = 自顶向下
    header.biPlanes = 1
    header.biBitCount = 32
    header.biCompression = 0

    buf = ctypes.create_string_buffer(width * height * 4)
    gdi32.GetDIBits(memdc, bitmap, 0, height, buf, ctypes.byref(header), 0)

    img = Image.frombuffer("RGBA", (width, height), buf, "raw", "BGRA", 0, 1).convert("RGB")

    gdi32.DeleteObject(bitmap)
    gdi32.DeleteDC(memdc)
    user32.ReleaseDC(hwnd, hdc)
    return bool(ok), img


def capture(hwnd: int, out_path: Path, flags: tuple[int, ...] = (2, 0, 1)) -> dict:
    """截图并保存 PNG。

    依次尝试多个 PrintWindow flag，跳过空白结果；全部空白时仍保存最后一张，
    并在返回里标 `blank=True`，调用方据此判断「窗口内容不可直取」。
    """
    from PIL import Image  # noqa: F401  延迟导入，未装 Pillow 时只有截图不可用

    rect = wintypes.RECT()
    user32.GetWindowRect(hwnd, ctypes.byref(rect))
    width = rect.right - rect.left
    height = rect.bottom - rect.top
    if width <= 0 or height <= 0:
        return {"ok": False, "error": f"窗口尺寸异常 {width}x{height}"}

    last_img = None
    used_flag = None
    ok = False
    blank = True
    for flag in flags:
        flag_ok, img = _grab(hwnd, width, height, flag)
        last_img = img
        used_flag = flag if used_flag is None else used_flag
        if not _is_blank(img):
            ok, used_flag, blank = flag_ok, flag, False
            break
        if flag_ok:
            ok = True

    assert last_img is not None
    out_path.parent.mkdir(parents=True, exist_ok=True)
    last_img.save(out_path)
    return {
        "ok": ok,
        "blank": blank,
        "flag": used_flag,
        "width": width,
        "height": height,
        "path": str(out_path),
    }
