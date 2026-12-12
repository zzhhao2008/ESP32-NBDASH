"""用 Windows GDI (ctypes) 把文字画到 320x240 底图上，输出 PNG 预览。
不依赖 PIL：像素自己合成，PNG 自己编码。
"""
import ctypes, ctypes.wintypes as wt, zlib, struct, importlib.util, sys

spec = importlib.util.spec_from_file_location("mock", "_mock_final.py")
m = importlib.util.module_from_spec(spec)
sys.argv = ["mock"]
spec.loader.exec_module(m)          # 复用色块表与光栅器

W, H, TW = m.W, m.H, m.TW
Lpx = m.render_tile(False)
Rpx = m.render_tile(True)

def compose_bg(off):
    scr = [(0, 0, 0)] * (W * H)
    for y in range(H):
        row = y * W
        for x in range(W):
            if x < TW:
                scr[row + x] = Lpx[y * TW + ((off + x) % TW)]
            else:
                scr[row + x] = Rpx[y * TW + ((x - TW - off) % TW)]
    return scr

def png_write(path, rgb, w, h):
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        for x in range(w):
            raw += bytes(rgb[y * w + x])
    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) +
                           chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b""))

# ---------------- GDI ----------------
gdi = ctypes.WinDLL("gdi32")
user = ctypes.WinDLL("user32")
gdi.CreateCompatibleDC.restype = wt.HDC
gdi.CreateCompatibleDC.argtypes = [wt.HDC]
gdi.CreateDIBSection.restype = wt.HBITMAP
gdi.CreateDIBSection.argtypes = [wt.HDC, ctypes.c_void_p, wt.UINT,
                                ctypes.POINTER(ctypes.c_void_p), wt.HANDLE, wt.DWORD]
gdi.CreateFontW.restype = wt.HFONT
gdi.CreateFontW.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
                            ctypes.c_int, wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD,
                            wt.DWORD, wt.DWORD, wt.DWORD, wt.DWORD, wt.LPCWSTR]
gdi.SelectObject.restype = wt.HGDIOBJ
gdi.SelectObject.argtypes = [wt.HDC, wt.HGDIOBJ]
gdi.SetTextColor.argtypes = [wt.HDC, wt.DWORD]
gdi.SetBkMode.argtypes = [wt.HDC, ctypes.c_int]
user.DrawTextW.argtypes = [wt.HDC, wt.LPCWSTR, ctypes.c_int, ctypes.c_void_p, wt.UINT]
user.DrawTextW.restype = ctypes.c_int
gdi.DeleteObject.argtypes = [wt.HGDIOBJ]
gdi.DeleteDC.argtypes = [wt.HDC]
gdi.CreateSolidBrush.argtypes = [wt.DWORD]
gdi.CreateSolidBrush.restype = wt.HGDIOBJ
user.FillRect.argtypes = [wt.HDC, ctypes.c_void_p, wt.HBRUSH]
user.FillRect.restype = ctypes.c_int
gdi.GetDIBits.argtypes = [wt.HDC, wt.HBITMAP, wt.UINT, wt.UINT, ctypes.c_void_p,
                          ctypes.c_void_p, wt.UINT]
user.GetDC.restype = wt.HDC

class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [("biSize", wt.DWORD), ("biWidth", wt.LONG), ("biHeight", wt.LONG),
                ("biPlanes", wt.WORD), ("biBitCount", wt.WORD),
                ("biCompression", wt.DWORD), ("biSizeImage", wt.DWORD),
                ("biXPelsPerMeter", wt.LONG), ("biYPelsPerMeter", wt.LONG),
                ("biClrUsed", wt.DWORD), ("biClrImportant", wt.DWORD)]

class BITMAPINFO(ctypes.Structure):
    _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", wt.DWORD * 3)]

def make_dib(scr):
    bmi = BITMAPINFO()
    bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    bmi.bmiHeader.biWidth = W
    bmi.bmiHeader.biHeight = -H          # top-down
    bmi.bmiHeader.biPlanes = 1
    bmi.bmiHeader.biBitCount = 32
    bmi.bmiHeader.biCompression = 0
    bits = ctypes.c_void_p()
    hdc = gdi.CreateCompatibleDC(None)
    hbmp = gdi.CreateDIBSection(hdc, ctypes.byref(bmi), 0, ctypes.byref(bits), None, 0)
    gdi.SelectObject(hdc, hbmp)
    # 写入像素（BGRA）
    buf = (ctypes.c_ubyte * (W * H * 4))()
    i = 0
    for y in range(H):
        for x in range(W):
            r, g, b = scr[y * W + x]
            buf[i] = b; buf[i+1] = g; buf[i+2] = r; buf[i+3] = 255
            i += 4
    ctypes.memmove(bits, buf, W * H * 4)
    return hdc, hbmp, bits

def bgr(c):
    return (c & 0xFF) << 16 | (c & 0xFF00) | ((c >> 16) & 0xFF)

def text(hdc, s, font_name, px, bold, color, cy, align_center=True):
    weight = 700 if bold else 400
    hf = gdi.CreateFontW(-px, 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 5, 0, font_name)
    old = gdi.SelectObject(hdc, hf)
    gdi.SetTextColor(hdc, bgr(color))
    gdi.SetBkMode(hdc, 1)                # TRANSPARENT
    class RECT(ctypes.Structure):
        _fields_ = [("left", wt.LONG), ("top", wt.LONG), ("right", wt.LONG), ("bottom", wt.LONG)]
    r = RECT(0, cy - px, W, cy + px)
    flags = 0x1 | 0x10 | 0x4000          # DT_CENTER | DT_VCENTER | DT_SINGLELINE? (0x4000=DT_VCENTER)
    user.DrawTextW(hdc, ctypes.c_wchar_p(s), -1, ctypes.byref(r), flags)
    gdi.SelectObject(hdc, old)
    gdi.DeleteObject(hf)

def frame(off, speed_txt, power, boost, blink_on, tag):
    scr = compose_bg(off)
    pw, ph, pimg = m.load_png(r"D:/Workspace/ESP32-NBDASH/uidev/nos.png")
    ox, oy = (W - pw) // 2, 8
    for y in range(ph):
        for x in range(pw):
            o = (y * pw + x) * 4
            a = pimg[o + 3]
            if a == 0:
                continue
            X, Y = ox + x, oy + y
            if 0 <= X < W and 0 <= Y < H:
                r0, g0, b0 = scr[Y * W + X]
                scr[Y * W + X] = (int(r0 * (1 - a / 255) + pimg[o] * a / 255),
                                  int(g0 * (1 - a / 255) + pimg[o+1] * a / 255),
                                  int(b0 * (1 - a / 255) + pimg[o+2] * a / 255))
    hdc, hbmp, bits = make_dib(scr)

    white = 0xF2F6FA
    red = 0xFF4A52
    hot = 0xFF6E64
    dim = 0x8A949E

    text(hdc, speed_txt, "Consolas", 48, True, red if (boost and blink_on) else white, 96)
    text(hdc, "KM/H", "Microsoft YaHei", 13, False, hot if boost else dim, 133)

    # 功率条
    gdi.CreateSolidBrush.restype = wt.HGDIOBJ
    tb = gdi.CreateSolidBrush(bgr(0x2A1014))
    fb = gdi.CreateSolidBrush(bgr(0xFF3A40))
    class RECT2(ctypes.Structure):
        _fields_ = [("left", wt.LONG), ("top", wt.LONG), ("right", wt.LONG), ("bottom", wt.LONG)]
    rr = RECT2(90, 154, 230, 159)
    user.FillRect(hdc, ctypes.byref(rr), tb)
    wfill = 90 + int(140 * (power - 3000) / 2000)
    rr2 = RECT2(90, 154, wfill, 159)
    user.FillRect(hdc, ctypes.byref(rr2), fb)
    gdi.DeleteObject(tb); gdi.DeleteObject(fb)

    text(hdc, "氮气功率", "Microsoft YaHei", 13, False, hot if boost else dim, 171)
    text(hdc, "%d W" % power, "Microsoft YaHei", 20, True, hot if boost else white, 194)

    # 取回像素
    bmi = BITMAPINFO()
    bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    bmi.bmiHeader.biWidth = W
    bmi.bmiHeader.biHeight = -H
    bmi.bmiHeader.biPlanes = 1
    bmi.bmiHeader.biBitCount = 32
    out = (ctypes.c_ubyte * (W * H * 4))()
    gdi.GetDIBits(hdc, hbmp, 0, H, out, ctypes.byref(bmi), 0)
    rgb = [(out[(y * W + x) * 4 + 2], out[(y * W + x) * 4 + 1], out[(y * W + x) * 4]) for y in range(H) for x in range(W)]
    png_write(tag, rgb, W, H)
    gdi.DeleteObject(hbmp)
    gdi.DeleteDC(hdc)
    print("saved", tag)

frame(26, "42", 3670, False, False, "preview_1_normal.png")
frame(96, "94", 4860, True,  True,  "preview_2_boost_red.png")
frame(96, "94", 4860, True,  False, "preview_3_boost_white.png")
