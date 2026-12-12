"""NOS 氮气加速背景效果 —— 参数标定 & Lua 数据导出。
输出的 BMP 预览用于确认视觉，同时把色块表按 Lua 表格式打印出来，直接贴进 uidev/main.lua。
坐标/角度/分层与 Lua 侧 canvas_draw_line 三层 + 热芯 完全一致。
"""
import math, struct, zlib, random

W, H = 320, 240
TW, TH = 160, 240

RED_CORE = 0xFF3036
RED_HOT  = 0xFF6E64

# ---------------- 参数 ----------------
BAND_N   = 10
TILT_C   = 166.0    # 统一倾斜角（度）—— 指向左上方，左半屏向左流即沿轴流出
TILT_J   = 15.0     # 角度抖动
LEN_MIN, LEN_MAX = 130, 235
TH_MIN,  TH_MAX  = 6.0, 13.0
OPA_MIN, OPA_MAX = 115, 205

def gen_bands():
    random.seed(20261212)
    out = []
    for i in range(BAND_N):
        y = (i + 0.5) * TH / BAND_N + random.uniform(-15, 15)
        x = random.uniform(0, TW)
        a = TILT_C + random.uniform(-TILT_J, TILT_J)
        L = random.uniform(LEN_MIN, LEN_MAX)
        th = random.uniform(TH_MIN, TH_MAX)
        core = random.uniform(OPA_MIN, OPA_MAX)
        k = 1.0 - min(1.0, abs(y - TH / 2) / (TH / 2)) * 0.45   # 越靠中线越亮/越长
        core = min(232, core * (0.72 + 0.38 * k))
        L *= 0.82 + 0.28 * k
        out.append(dict(a=a, x=x, y=y, l=L, th=th, opa=core))
    # 细亮线（火花感）
    for i in range(5):
        out.append(dict(a=TILT_C + random.uniform(-12, 12),
                        x=random.uniform(0, TW), y=random.uniform(6, TH - 6),
                        l=random.uniform(70, 150), th=random.uniform(1.8, 3.2),
                        opa=random.uniform(150, 225)))
    return out

BANDS = gen_bands()

# ---------------- 软件光栅（模拟 lv_draw_line：法向宽度 + 垂直端面 + 抗锯齿） ----------------
def blend(px, x, y, col, cov):
    if x < 0 or y < 0 or x >= TW or y >= TH or cov <= 0:
        return
    i = y * TW + x
    r0, g0, b0 = px[i]
    r = int(r0 * (1 - cov) + (col >> 16 & 255) * cov)
    g = int(g0 * (1 - cov) + (col >> 8 & 255) * cov)
    b = int(b0 * (1 - cov) + (col & 255) * cov)
    px[i] = (r, g, b)

def draw_band(px, x1, y1, x2, y2, width, opa, col):
    dx, dy = x2 - x1, y2 - y1
    L = math.hypot(dx, dy)
    if L < 1e-6 or opa <= 0:
        return
    hw = width * 0.5
    xmin, xmax = min(x1, x2) - width, max(x1, x2) + width
    ymin, ymax = min(y1, y2) - width, max(y1, y2) + width
    for x in range(max(0, int(xmin)), min(TW, int(xmax) + 2)):
        for y in range(max(0, int(ymin)), min(TH, int(ymax) + 2)):
            pxc, pyc = x + 0.5, y + 0.5
            t = ((pxc - x1) * dx + (pyc - y1) * dy) / (L * L)
            px_, py_ = x1 + t * dx, y1 + t * dy
            d = math.hypot(pxc - px_, pyc - py_)
            cov = hw + 0.5 - d
            if t < 0 or t > 1:
                cov = 0
            cov = 0 if cov < 0 else (1 if cov > 1 else cov)
            if cov > 0:
                blend(px, x, y, col, cov * opa / 255.0)

OPA_SCALE = 0.82   # 整体亮度缩放（与 main.lua 的 BAND_OPA 一致）
HALO = 0.12

def draw_band_layers(px, x1, y1, x2, y2, th, opa):
    opa = opa * OPA_SCALE
    draw_band(px, x1, y1, x2, y2, th * 2.4, opa * HALO,        RED_CORE)
    draw_band(px, x1, y1, x2, y2, th * 1.6, opa * 0.36,        RED_CORE)
    draw_band(px, x1, y1, x2, y2, th * 1.0, opa,               RED_CORE)
    draw_band(px, x1, y1, x2, y2, th * 0.42, opa * 0.55,       RED_HOT)

def render_tile(mirror=False):
    px = [(0, 0, 0)] * (TW * TH)
    for b in BANDS:
        a = math.radians(b["a"])
        dx, dy = math.cos(a) * b["l"], math.sin(a) * b["l"]
        for k in (-1, 0, 1):
            x1 = b["x"] - dx / 2 + k * TW
            x2 = b["x"] + dx / 2 + k * TW
            if max(x1, x2) + b["th"] < 0 or min(x1, x2) - b["th"] > TW:
                continue
            draw_band_layers(px, x1, b["y"] - dy / 2, x2, b["y"] + dy / 2, b["th"], b["opa"])
    if mirror:
        m = [(0, 0, 0)] * (TW * TH)
        for y in range(TH):
            row = y * TW
            for x in range(TW):
                m[row + x] = px[row + TW - 1 - x]
        px = m
    return px

# ---------------- nos.png ----------------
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
                bb = prev[x]; c = prev[x-bpp] if x >= bpp else 0
                p = a + bb - c; pa, pb, pc = abs(p-a), abs(p-bb), abs(p-c)
                pr = a if (pa <= pb and pa <= pc) else (bb if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        img[y*stride:(y+1)*stride] = line; prev = line
    return w, h, img

def save_bmp(path, rgb, w, h):
    row = (w * 3 + 3) & ~3; pad = row - w * 3; data = bytearray()
    for y in range(h - 1, -1, -1):
        for x in range(w):
            r, g, b = rgb[y * w + x]
            data += bytes((b, g, r))
        data += b"\0" * pad
    hdr = struct.pack("<2sIHHI", b"BM", 14 + 40 + len(data), 0, 0, 54)
    info = struct.pack("<IiiHHIIiiII", 40, w, h, 1, 24, 0, len(data), 2835, 2835, 0, 0)
    open(path, "wb").write(hdr + info + bytes(data))

def compose(Lpx, Rpx, off, png, speed, tag):
    scr = [(0, 0, 0)] * (W * H)
    for y in range(H):
        row = y * W
        for x in range(W):
            if x < TW:
                scr[row + x] = Lpx[y*TW + ((off + x) % TW)]
            else:
                scr[row + x] = Rpx[y*TW + ((x - TW - off) % TW)]
    pw, ph, pimg = png
    ox, oy = (W - pw) // 2, 6
    for y in range(ph):
        for x in range(pw):
            o = (y * pw + x) * 4; a = pimg[o+3]
            if a == 0: continue
            X, Y = ox + x, oy + y
            if 0 <= X < W and 0 <= Y < H:
                r0, g0, b0 = scr[Y*W + X]
                scr[Y*W + X] = (int(r0*(1-a/255)+pimg[o]*a/255),
                                int(g0*(1-a/255)+pimg[o+1]*a/255),
                                int(b0*(1-a/255)+pimg[o+2]*a/255))
    col = (255, 60, 64) if speed > 70 else (240, 246, 250)
    dw, dh, cy = 36, 44, 100
    for d in range(3):
        bx = 160 - dw * 3 // 2 + d * dw + 3
        for y in range(cy - dh // 2, cy + dh // 2):
            for x in range(bx, bx + dw - 6):
                scr[y*W + x] = col
    save_bmp(tag, scr, W, H)

png = load_png(r"D:/Workspace/ESP32-NBDASH/uidev/nos.png")
Lpx = render_tile(False)
Rpx = render_tile(True)
compose(Lpx, Rpx, 0,  png, 42, "mock_f0.bmp")
compose(Lpx, Rpx, 44, png, 92, "mock_f44.bmp")

# ---------------- 导出 Lua 表 ----------------
print("local BANDS = {")
for b in BANDS:
    print("    { a=%6.1f, x=%5.1f, y=%5.1f, l=%5.1f, th=%4.1f, opa=%3d },"
          % (b["a"], b["x"], b["y"], b["l"], b["th"], int(b["opa"])))
print("}")
