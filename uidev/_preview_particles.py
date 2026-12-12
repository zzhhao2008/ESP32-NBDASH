"""粒子特效预览：与 main.lua 同一套参数/几何，离线渲染两帧 + GDI 文字合成 PNG。"""
import ctypes, ctypes.wintypes as wt, math, random, struct, zlib, os

# ---------- 与 main.lua 一致的粒子参数 ----------
W, H = 320, 240
CX, CY = 160, 112
SPAWN_MIN, SPAWN_MAX = 16, 130
V_MIN, V_MAX = 70, 300
P_MAX = 80
LIFE_MIN, LIFE_MAX = 0.55, 1.25
R0_MIN, R0_MAX = 16, 30
ACC = 0.9
TRAIL_T1, TRAIL_T2 = 0.028, 0.095
A_MIN, A_MAX = 170, 255
EDGE_FADE = 36
ICON_DX = 7

parts = []
spawnAcc = 0.0


def clamp(v, lo, hi):
    return lo if v < lo else (hi if v > hi else v)


def edge_fade(x, y):
    f = 1.0
    if x < EDGE_FADE: f = x / EDGE_FADE
    if x > W - EDGE_FADE: f = min(f, (W - x) / EDGE_FADE)
    if y < EDGE_FADE: f = min(f, y / EDGE_FADE)
    if y > H - EDGE_FADE: f = min(f, (H - y) / EDGE_FADE)
    return max(0.0, f)


def spawn(k):
    ang = random.random() * math.pi * 2
    ca, sa = math.cos(ang), math.sin(ang)
    sp = (V_MIN + (V_MAX - V_MIN) * k) * (0.65 + 0.70 * random.random())
    r0 = R0_MIN + (R0_MAX - R0_MIN) * random.random()
    a0 = (A_MIN + (A_MAX - A_MIN) * random.random()) * (0.55 + 0.45 * k)
    parts.append(dict(x=CX + ca * r0, y=CY + sa * r0, vx=ca * sp, vy=sa * sp,
                      age=0.0, life=LIFE_MIN + (LIFE_MAX - LIFE_MIN) * random.random(),
                      a0=a0, w=4 if random.random() < 0.30 else 2))


def step(dt, k):
    global spawnAcc
    spawnAcc += (SPAWN_MIN + (SPAWN_MAX - SPAWN_MIN) * k) * dt
    while spawnAcc >= 1:
        spawnAcc -= 1
        if len(parts) < P_MAX: spawn(k)
    for i in range(len(parts) - 1, -1, -1):
        p = parts[i]
        p["age"] += dt
        if p["age"] >= p["life"]:
            parts.pop(i); continue
        acc = 1 + ACC * dt
        p["vx"] *= acc; p["vy"] *= acc
        p["x"] += p["vx"] * dt; p["y"] += p["vy"] * dt
        if p["x"] < -8 or p["x"] > W + 8 or p["y"] < -8 or p["y"] > H + 8:
            parts.pop(i)


def render():
    scr = [[0, 0, 0] for _ in range(W * H)]

    def blend(x, y, cov, opa):
        if x < 0 or y < 0 or x >= W or y >= H or cov <= 0: return
        i = y * W + x
        a = cov * opa / 255.0
        if a <= 0: return
        r0, g0, b0 = scr[i]
        scr[i] = [int(r0 * (1 - a) + 255 * a), int(g0 * (1 - a) + 255 * a),
                  int(b0 * (1 - a) + 255 * a)]

    def line(x1, y1, x2, y2, w, opa):
        dx, dy = x2 - x1, y2 - y1
        L2 = dx * dx + dy * dy
        hw = w * 0.5
        xmin = int(min(x1, x2) - w) ; xmax = int(max(x1, x2) + w) + 1
        ymin = int(min(y1, y2) - w) ; ymax = int(max(y1, y2) + w) + 1
        for x in range(max(0, xmin), min(W, xmax)):
            for y in range(max(0, ymin), min(H, ymax)):
                px, py = x + 0.5, y + 0.5
                if L2 < 1e-9:
                    d = math.hypot(px - x1, py - y1)
                else:
                    t = ((px - x1) * dx + (py - y1) * dy) / L2
                    t = clamp(t, 0, 1)
                    d = math.hypot(px - (x1 + t * dx), py - (y1 + t * dy))
                cov = hw + 0.5 - d
                cov = clamp(cov, 0, 1)
                if cov > 0: blend(x, y, cov, opa)

    for p in parts:
        fade = (clamp(p["age"] / 0.05, 0, 1)
                * clamp((p["life"] - p["age"]) / (p["life"] * 0.4), 0, 1)
                * edge_fade(p["x"], p["y"]))
        a = p["a0"] * fade
        if a <= 8: continue
        tf = clamp(p["age"] / TRAIL_T2, 0, 1)
        hf = clamp(p["age"] / TRAIL_T1, 0, 1)
        xt = p["x"] - p["vx"] * TRAIL_T2 * tf; yt = p["y"] - p["vy"] * TRAIL_T2 * tf
        xh = p["x"] - p["vx"] * TRAIL_T1 * hf; yh = p["y"] - p["vy"] * TRAIL_T1 * hf
        if a > 40: line(xt, yt, xh, yh, 1, a * 0.32)
        line(xh, yh, p["x"], p["y"], p["w"], a)
    return scr


def simulate(k, frames, seed):
    random.seed(seed)
    del parts[:]
    globals()["spawnAcc"] = 0.0
    for _ in range(frames):
        step(0.04, k)


def png_write(path, rgb, w, h):
    import zlib, struct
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


# ---------- nos.png 解码 ----------
def load_png(path):
    d = open(path, "rb").read()
    i, idat, w, h = 8, b"", 0, 0
    while i < len(d):
        ln = struct.unpack(">I", d[i:i+4])[0]
        typ = d[i+4:i+8]; data = d[i+8:i+8+ln]; i += 12 + ln
        if typ == b"IHDR": w, h = struct.unpack(">II", data[:8])
        elif typ == b"IDAT": idat += data
    raw = zlib.decompress(idat)
    bpp, stride = 4, w * 4
    img = bytearray(h * stride); pos = 0; prev = bytearray(stride)
    for y in range(h):
        f = raw[pos]; pos += 1
        line = bytearray(raw[pos:pos+stride]); pos += stride
        if f == 1:
            for x in range(bpp, stride): line[x] = (line[x] + line[x-bpp]) & 255
        elif f == 2:
            for x in range(stride): line[x] = (line[x] + prev[x]) & 255
        elif f == 3:
            for x in range(stride):
                a = line[x-bpp] if x >= bpp else 0
                line[x] = (line[x] + ((a + prev[x]) >> 1)) & 255
        elif f == 4:
            for x in range(stride):
                a = line[x-bpp] if x >= bpp else 0
                b = prev[x]; c = prev[x-bpp] if x >= bpp else 0
                p = a + b - c; pa, pb, pc = abs(p-a), abs(p-b), abs(p-c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        img[y*stride:(y+1)*stride] = line; prev = line
    return w, h, img


# ---------- GDI 文字 ----------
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
gdi.DeleteObject.argtypes = [wt.HGDIOBJ]
gdi.DeleteDC.argtypes = [wt.HDC]
gdi.CreateSolidBrush.argtypes = [wt.DWORD]
gdi.CreateSolidBrush.restype = wt.HGDIOBJ
gdi.GetDIBits.argtypes = [wt.HDC, wt.HBITMAP, wt.UINT, wt.UINT, ctypes.c_void_p,
                          ctypes.c_void_p, wt.UINT]
user.DrawTextW.argtypes = [wt.HDC, wt.LPCWSTR, ctypes.c_int, ctypes.c_void_p, wt.UINT]
user.DrawTextW.restype = ctypes.c_int
user.FillRect.argtypes = [wt.HDC, ctypes.c_void_p, wt.HBRUSH]
user.FillRect.restype = ctypes.c_int

class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [("biSize", wt.DWORD), ("biWidth", wt.LONG), ("biHeight", wt.LONG),
                ("biPlanes", wt.WORD), ("biBitCount", wt.WORD),
                ("biCompression", wt.DWORD), ("biSizeImage", wt.DWORD),
                ("biXPelsPerMeter", wt.LONG), ("biYPelsPerMeter", wt.LONG),
                ("biClrUsed", wt.DWORD), ("biClrImportant", wt.DWORD)]

class BITMAPINFO(ctypes.Structure):
    _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", wt.DWORD * 3)]


def bgr(c):
    return (c & 0xFF) << 16 | (c & 0xFF00) | ((c >> 16) & 0xFF)


def text(hdc, s, font_name, px, bold, col, cy):
    weight = 700 if bold else 400
    hf = gdi.CreateFontW(-px, 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 5, 0, font_name)
    old = gdi.SelectObject(hdc, hf)
    gdi.SetTextColor(hdc, bgr(col))
    gdi.SetBkMode(hdc, 1)
    class RECT(ctypes.Structure):
        _fields_ = [("left", wt.LONG), ("top", wt.LONG),
                    ("right", wt.LONG), ("bottom", wt.LONG)]
    r = RECT(0, cy - px, W, cy + px)
    user.DrawTextW(hdc, ctypes.c_wchar_p(s), -1, ctypes.byref(r), 0x1 | 0x10 | 0x4000)
    gdi.SelectObject(hdc, old)
    gdi.DeleteObject(hf)


def compose_with_text(scr, speed, power, boost, blink_on, tag):
    pw, ph, pimg = load_png(r"D:/Workspace/ESP32-NBDASH/uidev/nos.png")
    # 图标光学居中：图像几何中心 64，内容浓密部分中心 57 => 右移 7px
    ox = (W - pw) // 2 + ICON_DX
    oy = 28
    for y in range(ph):
        for x in range(pw):
            o = (y * pw + x) * 4
            a = pimg[o + 3]
            if a == 0: continue
            X, Y = ox + x, oy + y
            if 0 <= X < W and 0 <= Y < H:
                r0, g0, b0 = scr[Y * W + X]
                scr[Y * W + X] = [int(r0 * (1 - a / 255) + pimg[o] * a / 255),
                                  int(g0 * (1 - a / 255) + pimg[o+1] * a / 255),
                                  int(b0 * (1 - a / 255) + pimg[o+2] * a / 255)]

    bmi = BITMAPINFO()
    bmi.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    bmi.bmiHeader.biWidth = W
    bmi.bmiHeader.biHeight = -H
    bmi.bmiHeader.biPlanes = 1
    bmi.bmiHeader.biBitCount = 32
    bits = ctypes.c_void_p()
    hdc = gdi.CreateCompatibleDC(None)
    hbmp = gdi.CreateDIBSection(hdc, ctypes.byref(bmi), 0, ctypes.byref(bits), None, 0)
    gdi.SelectObject(hdc, hbmp)
    buf = (ctypes.c_ubyte * (W * H * 4))()
    i = 0
    for y in range(H):
        for x in range(W):
            r, g, b = scr[y * W + x]
            buf[i] = b; buf[i+1] = g; buf[i+2] = r; buf[i+3] = 255
            i += 4
    ctypes.memmove(bits, buf, W * H * 4)

    white = 0xF2F6FA; red = 0xFF4A52; hot = 0xFF6E64; dim = 0x8A949E
    text(hdc, speed, "Consolas", 48, True, red if (boost and blink_on) else white, 111)
    text(hdc, "KM/H", "Microsoft YaHei", 13, False, hot if boost else dim, 151)
    tb = gdi.CreateSolidBrush(bgr(0x2A1014))
    fb = gdi.CreateSolidBrush(bgr(0xFF3A40))
    class R2(ctypes.Structure):
        _fields_ = [("left", wt.LONG), ("top", wt.LONG),
                    ("right", wt.LONG), ("bottom", wt.LONG)]
    user.FillRect(hdc, ctypes.byref(R2(90, 166, 230, 171)), tb)
    wfill = 90 + int(140 * (power - 3000) / 2000)
    user.FillRect(hdc, ctypes.byref(R2(90, 166, wfill, 171)), fb)
    gdi.DeleteObject(tb); gdi.DeleteObject(fb)
    text(hdc, "氮气功率", "Microsoft YaHei", 13, False, hot if boost else dim, 181)
    text(hdc, "%d W" % power, "Microsoft YaHei", 20, True, hot if boost else white, 201)

    out = (ctypes.c_ubyte * (W * H * 4))()
    gdi.GetDIBits(hdc, hbmp, 0, H, out, ctypes.byref(bmi), 0)
    rgb = [[out[(y * W + x) * 4 + 2], out[(y * W + x) * 4 + 1], out[(y * W + x) * 4]]
           for y in range(H) for x in range(W)]
    png_write(tag, rgb, W, H)
    gdi.DeleteObject(hbmp)
    gdi.DeleteDC(hdc)
    print("saved", tag, " 粒子数:", len(parts))


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    os.chdir(here)
    simulate(0.12, 45, 7)      # 低速
    compose_with_text(render(), "42", 3670, False, False, "p_1_idle.png")
    simulate(1.0, 55, 21)      # 满速
    compose_with_text(render(), "94", 4860, True, True, "p_2_boost_red.png")
    simulate(1.0, 55, 33)
    compose_with_text(render(), "94", 4860, True, False, "p_3_boost_white.png")
