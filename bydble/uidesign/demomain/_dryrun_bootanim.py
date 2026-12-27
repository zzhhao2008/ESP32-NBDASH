"""开机动画干跑测试（lupa + LVGL/zbuff 软件桩）。

用一套纯 Lua 的 LVGL 桩把 ui.lua 里的开机动画真实跑一遍（canvas 逐像素 RGB565 栅格化，
等价于真机走 lv_canvas 软件绘制路径），校验：
  1. 加载即启动：覆盖层 / canvas / 车模 img 创建，probe 取底色成功，首帧即出画面
  2. 车辆运动：右驶入(单调左移、缓停到位) → 同速巡航(屏幕内 x 恒定、悬挂回弹, 对地仍行驶) → 左驶出(加速离屏)
  3. 气流粒子(暖金渐变, 纯黑底)：风强按对地车速(屏幕速度+镜头速度)算，中段镜头与车同速 → 风强恒在巡航档, 粒子全程持续
  4. 总时长 5s：按定时器周期(40ms)推进约 124 帧后自停、卸 canvas 信号回调、删整层、无残留对象、定时器停止
  5. 首次配置页在动画期间挂起，动画结束后自动补显（cfgbg + 2 个二维码）
  6. 兜底：固件缺 canvas/zbuff 时跳过动画且配置页不受影响
  7. 全程无 log.warn / log.error

运行: python demomain/_dryrun_bootanim.py [--save 输出目录]
"""
import os
import sys
import zlib
import struct

try:
    from lupa import LuaRuntime
except Exception as e:  # pragma: no cover
    print("SKIP: 需要 lupa (pip install lupa):", e)
    sys.exit(0)

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)  # bydble/uidesign

STUB = r"""
-- ===================== 虚拟时钟 / 定时器 =====================
NOW = 1000
TIMER = nil
mcu = { ticks = function() return NOW end }
sys = {}
function sys.timerLoopStart(fn, ms)
    TIMER = { fn = fn, ms = ms, stopped = false, calls = 0 }
    return TIMER
end
function sys.timerStop(id)
    if id then id.stopped = true end
    if TIMER == id then TIMER = id end
end

-- ===================== 日志 =====================
WARNS, ERRS = {}, {}
log = {
    info = function() end, debug = function() end,
    warn = function(...) WARNS[#WARNS + 1] = table.concat({ ... }, " ") end,
    error = function(...) ERRS[#ERRS + 1] = table.concat({ ... }, " ") end,
}

-- ===================== 屏幕 / 对象树 =====================
local SW, SH = 320, 240
OBJS, DELETED = {}, {}
local SCREEN = { kind = "screen", w = SW, h = SH, children = {}, x = 0, y = 0, alive = true }

lvgl = {}
lvgl.OBJ_PART_MAIN, lvgl.LABEL_PART_MAIN = 0, 0
lvgl.ARC_PART_BG, lvgl.ARC_PART_INDIC = 0, 1
lvgl.BAR_PART_BG, lvgl.BAR_PART_INDIC = 0, 1
lvgl.STATE_DEFAULT, lvgl.OPA_TRANSP, lvgl.OPA_COVER = 0, 0, 255
lvgl.ANIM_OFF, lvgl.ANIM_ON = 0, 1
for _, k in ipairs({ "CENTER", "IN_TOP_LEFT", "IN_TOP_MID", "IN_TOP_RIGHT", "IN_BOTTOM_LEFT",
    "IN_BOTTOM_MID", "IN_BOTTOM_RIGHT", "OUT_RIGHT_MID", "OUT_RIGHT_TOP", "OUT_BOTTOM_MID", "OUT_LEFT_MID" }) do
    lvgl["ALIGN_" .. k] = k
end
function lvgl.color_hex(v) assert(type(v) == "number", "color_hex 需要数字"); return v end
function lvgl.font_get(n) return { font = n } end
function lvgl.font_load(p) return { path = p } end
function lvgl.scr_act() return SCREEN end

local function mk(kind, parent)
    local o = { kind = kind, parent = parent, w = 0, h = 0, x = 0, y = 0, hidden = false, alive = true, children = {} }
    OBJS[#OBJS + 1] = o
    if parent and parent.children then parent.children[#parent.children + 1] = o end
    return o
end
function lvgl.obj_create(p, c) return mk("obj", p) end
function lvgl.arc_create(p, c) return mk("arc", p) end
function lvgl.bar_create(p, c) return mk("bar", p) end
function lvgl.label_create(p, c) return mk("label", p) end
function lvgl.img_create(p, c) return mk("img", p) end
function lvgl.qrcode_create(p, s, a, b) return mk("qr", p) end
function lvgl.qrcode_update(o, s) o.qr = s end
function lvgl.img_set_src(o, s) o.src = s end
function lvgl.label_set_text(o, s) o.text = s end
function lvgl.obj_set_size(o, w, h) o.w, o.h = w, h end
function lvgl.obj_set_pos(o, x, y) assert(type(x) == "number" and type(y) == "number", "pos 需数字"); o.x, o.y = x, y end
function lvgl.obj_set_hidden(o, b) o.hidden = b and true or false end
function lvgl.obj_align(o, base, al, dx, dy) o.al = al; o.dx, o.dy = dx, dy; o.base = base end
function lvgl.obj_set_signal_cb(o, cb) o.signal = cb; SIGNAL_SET = (SIGNAL_SET or 0) + 1 end
function lvgl.obj_del(o)
    if o.dead then return end
    o.alive = false; o.dead = true
    DELETED[#DELETED + 1] = o
    if o.children then
        for i = 1, #o.children do lvgl.obj_del(o.children[i]) end
    end
end
for _, n in ipairs({ "obj_set_style_local_radius", "obj_set_style_local_bg_color",
    "obj_set_style_local_border_width", "obj_set_style_local_pad_all", "obj_set_style_local_bg_opa",
    "obj_set_style_local_line_width", "obj_set_style_local_line_color", "obj_set_style_local_line_rounded",
    "obj_set_style_local_text_color", "obj_set_style_local_text_font", "obj_set_style_local_opa_scale" }) do
    lvgl[n] = function(o, part, st, v)
        assert(o and o.alive, n .. " 对象已失效")
        assert(part ~= nil and st ~= nil, n .. " 缺 part/state")
        assert(v ~= nil, n .. " 值为 nil")
    end
end
lvgl.arc_set_bg_angles = function(o, a, b) end
lvgl.arc_set_range = function(o, a, b) end
lvgl.arc_set_value = function(o, v) o.value = v end
lvgl.bar_set_range = function(o, a, b) end
lvgl.bar_set_value = function(o, v, an) o.value = v end

-- ===================== zbuff + canvas 软件栅格化 (RGB565 小端) =====================
local W, H = 320, 240
zbuff = { HEAP_AUTO = 0 }
function zbuff.create(dims, init, heap)
    return {
        w = dims[1], h = dims[2], pix = {}, pos = 0,
        clear = function(self, v)
            for i = 1, W * H do self.pix[i] = 0 end
        end,
        seek = function(self, p) self.pos = p end,
        write = function(self, s)
            local pix, idx = self.pix, math.floor(self.pos / 2) + 1
            for i = 1, #s, 2 do
                local lo, hi = string.byte(s, i), string.byte(s, i + 1)
                pix[idx] = lo + hi * 256
                idx = idx + 1
            end
            self.pos = self.pos + #s
        end,
        toStr = function(self, off, len)
            local out = {}
            for k = 0, len - 1 do
                local bi = off + k
                local v = self.pix[math.floor(bi / 2) + 1] or 0
                out[#out + 1] = string.char(math.floor(v / 256 ^ (bi % 2)) % 256)
            end
            return table.concat(out)
        end,
    }
end
DRAW_CALLS, CANVAS, SIGNAL_SET = 0, nil, 0

local function to565(r, g, b)
    return math.floor(r * 31 / 255) * 2048 + math.floor(g * 63 / 255) * 32 + math.floor(b * 31 / 255)
end
local function un565(v)
    return (math.floor(v / 2048) * 255 + 15) // 31, ((math.floor(v / 32) % 64) * 255 + 31) // 63,
        ((v % 32) * 255 + 15) // 31
end
function lvgl.draw_line_dsc_t()
    return { width = 1, opa = 255, color = 0, dash_width = 0, dash_gap = 0, blend_mode = 0,
        round_start = 0, round_end = 0, raw_end = 0 }
end
function lvgl.canvas_create(p, c)
    local o = mk("canvas", p)
    return o
end
function lvgl.canvas_set_buffer(cv, buf, w, h, cf)
    cv.buf, cv.bw, cv.bh, cv.cf = buf, w, h, cf
    CANVAS = cv
end

-- 混合一个像素 (src 8bit RGB + opa, dst RGB565)
local function putPix(buf, x, y, r, g, b, opa)
    if x < 0 or x >= W or y < 0 or y >= H then return end
    local i = y * W + x + 1
    local pix = buf.pix
    if opa >= 255 then
        pix[i] = to565(r, g, b)
    elseif opa > 0 then
        local dr, dg, db = un565(pix[i])
        local nr = (r * opa + dr * (255 - opa) + 127) // 255
        local ng = (g * opa + dg * (255 - opa) + 127) // 255
        local nb = (b * opa + db * (255 - opa) + 127) // 255
        pix[i] = to565(nr, ng, nb)
    end
end

local function drawThick(buf, x1, y1, x2, y2, w, opa, r, g, b)
    if y1 == y2 then
        local xa, xb = math.min(x1, x2), math.max(x1, x2)
        for yy = y1, y1 + w - 1 do
            for xx = xa, xb do putPix(buf, xx, yy, r, g, b, opa) end
        end
    elseif x1 == x2 then
        local ya, yb = math.min(y1, y2), math.max(y1, y2)
        for yy = ya, yb do
            for xx = x1, x1 + w - 1 do putPix(buf, xx, yy, r, g, b, opa) end
        end
    else
        local dx, dy = math.abs(x2 - x1), math.abs(y2 - y1)
        local sx = (x1 < x2) and 1 or -1
        local sy = (y1 < y2) and 1 or -1
        local err = dx - dy
        local x, y = x1, y1
        while true do
            for oy = 0, w - 1 do
                for ox = 0, w - 1 do putPix(buf, x + ox, y + oy, r, g, b, opa) end
            end
            if x == x2 and y == y2 then break end
            local e2 = err * 2
            if e2 > -dy then err = err - dy; x = x + sx end
            if e2 < dx then err = err + dx; y = y + sy end
        end
    end
end

function lvgl.canvas_draw_line(cv, pts, n, dsc)
    DRAW_CALLS = DRAW_CALLS + 1
    if not (cv and cv.alive and cv.buf) then error("canvas_draw_line: canvas 未绑定或已删除") end
    assert(n == 2, "canvas_draw_line 仅支持 2 点")
    local x1, y1, x2, y2 = pts[1][1], pts[1][2], pts[2][1], pts[2][2]
    for _, v in ipairs({ x1, y1, x2, y2 }) do
        assert(type(v) == "number" and v == math.floor(v), "canvas_draw_line 点需为整数")
    end
    local col = dsc.color
    assert(type(col) == "number", "dsc.color 需为数字")
    local opa = dsc.opa or 255
    if opa > 255 then opa = 255 end
    local w = dsc.width or 1
    if w < 1 then w = 1 end
    drawThick(cv.buf, x1, y1, x2, y2, w, opa, math.floor(col / 65536) % 256, math.floor(col / 256) % 256, col % 256)
end

-- 取当前 canvas 画面为 RGB888 十六进制串 (规避 lupa 字符串 utf-8 解码; Python 侧 bytes.fromhex → PNG)
local HEX2 = {}
for i = 0, 255 do HEX2[i] = string.format("%02x", i) end
function lua_snapshot_hex()
    if not (CANVAS and CANVAS.buf) then return nil end
    local buf, out = CANVAS.buf, {}
    for i = 1, W * H do
        local r, g, b = un565(buf.pix[i])
        out[i] = HEX2[r] .. HEX2[g] .. HEX2[b]
    end
    return table.concat(out)
end

-- ===================== 测试辅助 =====================
function find_img(src)
    for i = #OBJS, 1, -1 do
        local o = OBJS[i]
        if o.kind == "img" and o.src == src and o.alive then return o end
    end
end
function alive_count()
    local n = 0
    for i = 1, #OBJS do if OBJS[i].alive then n = n + 1 end end
    return n
end
function count_kind(kind, alive_only)
    local n = 0
    for i = 1, #OBJS do
        if OBJS[i].kind == kind and (not alive_only or OBJS[i].alive) then n = n + 1 end
    end
    return n
end
function step_tick(dt)
    NOW = NOW + dt
    local tm = TIMER
    if tm and not tm.stopped then
        tm.calls = tm.calls + 1
        tm.fn()
    end
end
"""

LOAD = r"""
math.randomseed(20261227)
ui = {}
STATUS = { MAC = "A4CF12BEEF01", BAT_MAC = "", BAT_NAME = "DEMO" }
scanResults = {}
assert(loadfile("../tools.lua"))()
assert(loadfile("../ui.lua"))()
"""


def write_png(path, rgb, w=320, h=240):
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        raw.extend(rgb[y * w * 3:(y + 1) * w * 3])
    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def load_car_rgba(path):
    """纯 Python 解 RGBA PNG → (w, h, bytearray RGBA)"""
    d = open(path, "rb").read()
    assert d[:8] == b"\x89PNG\r\n\x1a\n"
    pos, idat, w = 8, b"", None
    while pos < len(d):
        ln = struct.unpack(">I", d[pos:pos + 4])[0]
        typ = d[pos + 4:pos + 8]
        data = d[pos + 8:pos + 8 + ln]
        pos += 12 + ln
        if typ == b"IHDR":
            w, h, bd, ct, _, _, il = struct.unpack(">IIBBBBB", data)
            assert bd == 8 and ct == 6 and il == 0, "仅支持 8bit RGBA 非隔行 PNG"
        elif typ == b"IDAT":
            idat += data
    raw = zlib.decompress(idat)
    bpp, stride = 4, w * 4
    rows, prev, i = [], bytearray(stride), 0
    for _ in range(h):
        f = raw[i]; i += 1
        line = bytearray(raw[i:i + stride]); i += stride
        if f == 1:
            for x in range(bpp, stride):
                line[x] = (line[x] + line[x - bpp]) & 255
        elif f == 2:
            for x in range(stride):
                line[x] = (line[x] + prev[x]) & 255
        elif f == 3:
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                line[x] = (line[x] + ((a + prev[x]) >> 1)) & 255
        elif f == 4:
            for x in range(stride):
                a = line[x - bpp] if x >= bpp else 0
                b = prev[x]
                c = prev[x - bpp] if x >= bpp else 0
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pr = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                line[x] = (line[x] + pr) & 255
        rows.append(line)
        prev = line
    return w, h, rows


def compose(rgb, car, x, y):
    """把车模 RGBA 叠到 RGB888 画面上（canvas 之上）"""
    cw, ch, rows = car
    out = bytearray(rgb)
    for yy in range(ch):
        ty = y + yy
        if ty < 0 or ty >= 240:
            continue
        row = rows[yy]
        for xx in range(cw):
            tx = x + xx
            if tx < 0 or tx >= 320:
                continue
            a = row[xx * 4 + 3]
            if a == 0:
                continue
            di = (ty * 320 + tx) * 3
            if a == 255:
                out[di] = row[xx * 4]; out[di + 1] = row[xx * 4 + 1]; out[di + 2] = row[xx * 4 + 2]
            else:
                ia = 255 - a
                out[di] = (row[xx * 4] * a + out[di] * ia + 127) // 255
                out[di + 1] = (row[xx * 4 + 1] * a + out[di + 1] * ia + 127) // 255
                out[di + 2] = (row[xx * 4 + 2] * a + out[di + 2] * ia + 127) // 255
    return bytes(out)


def run(save_dir=None):
    P = 0
    def ok(cond, msg):
        nonlocal P
        assert cond, "FAIL: " + msg
        P += 1
        print("  ok -", msg)

    os.chdir(HERE)
    lua = LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()
    lua.execute(STUB)
    lua.execute(LOAD)

    OBJS = g.OBJS
    TIMER = g.TIMER
    ok(TIMER is not None and not TIMER.stopped, "加载即启动开机动画定时器 (周期 %dms)" % TIMER.ms)
    ok(g.CANVAS is not None and g.CANVAS.bw == 320 and g.CANVAS.bh == 240, "canvas 已按 320x240 绑定 zbuff")
    car = g.find_img("/luadb/car.png")
    ok(car is not None, "车模 img 使用 /luadb/car.png")
    ok(car.x == 324 and car.y == 20, "车模初始位于画外右侧 (x=%d,y=%d)" % (car.x, car.y))
    ok(g.count_kind("canvas", True) == 1, "存在 1 个 canvas 对象")
    # 根容器(全屏不透明覆盖层) 在屏幕最上层: 应该是 SCREEN 最后创建的子对象
    root = car.parent
    ok(root is not None and root.kind == "obj" and root.w == 320 and root.h == 240, "动画根容器 320x240 存在")
    ok(root.x == 0 and root.y == 0, "根容器铺满 (0,0)")
    ok(g.DRAW_CALLS > 0, "首帧立即绘制 (画线 %d 次)" % g.DRAW_CALLS)

    # 首次配置页: 动画期间挂起
    g.startConfigScr()
    ok(g.find_img("/luadb/cfgbg.png") is None, "动画期间 startConfigScr 挂起, 不创建二维码页")
    ok(g.count_kind("qr", True) == 0, "动画期间无二维码对象")

    car_rgba = load_car_rgba(os.path.join(ROOT, "car.png"))
    assert car_rgba[0] == 240 and car_rgba[1] == 200

    # 推进 5s+ : 按定时器周期(40ms)一帧
    STEP = TIMER.ms
    xs, ys, calls, times = [], [], [], []
    winds, nstreaks = [], []
    total_draw = g.DRAW_CALLS
    boot_ref = lua.eval('''(function()
        local i, b = 1, nil
        while true do
            local n, v = debug.getupvalue(TIMER.fn, i)
            if not n then break end
            if n == "boot" then b = v end
            i = i + 1
        end
        return function() return b end
    end)()''')
    shot_times = { 240: "t0240_enter", 600: "t0600_enter", 1500: "t1500_cruise", 2400: "t2400_cruise",
                   3900: "t3900_exit", 4500: "t4500_exit", 4880: "t4880_tail" }
    shots = {}
    shots_done = set()
    t = 0
    finished_at = None
    while t < 6400:
        g.step_tick(STEP)
        t = g.NOW - 1000
        tm = g.TIMER
        if tm is None or tm.stopped:
            if finished_at is None:
                finished_at = t
            break
        c = g.find_img("/luadb/car.png")
        assert c is not None, "动画运行中车模不应消失 (t=%d)" % t
        xs.append(c.x); ys.append(c.y); times.append(t); calls.append(g.DRAW_CALLS - total_draw)
        total_draw = g.DRAW_CALLS
        b = boot_ref()
        winds.append(b.wind); nstreaks.append(len(b.streaks))
        for st, name in shot_times.items():
            if name not in shots_done and t >= st:
                shots_done.add(name)
                raw = bytes.fromhex(g.lua_snapshot_hex())
                shots[name] = compose(raw, car_rgba, c.x, c.y)
                if save_dir:
                    os.makedirs(save_dir, exist_ok=True)
                    write_png(os.path.join(save_dir, name + ".png"), shots[name])

    print("  帧数=%d  动画结束于 t=%dms" % (len(xs), finished_at))
    ok(finished_at is not None and 4940 <= finished_at <= 5060, "总时长约 5s (结束于 %dms)" % finished_at)
    ok(len(xs) >= 110, "有效动画帧数 %d" % len(xs))

    # ---- 运动校验 ----
    # 驶入阶段 (t<1500): 单调左移, 末段速度趋缓
    x_enter = [(tt, x) for tt, x in zip(times, xs) if tt < 1500]
    ok(all(b[1] <= a[1] for a, b in zip(x_enter, x_enter[1:])), "驶入阶段 x 单调左移")
    ok(x_enter[0][1] > 240 and x_enter[-1][1] <= 60, "驶入: 从 x=%d 到位 x=%d" % (x_enter[0][1], x_enter[-1][1]))
    ok(any(x == 40 for x in xs), "驶入最终精确停在居中位 x=40")
    # 同速巡航阶段 (1500<=t<3300): 屏幕内 x 恒为 40(镜头跟车), y 出现下沉回弹
    hold = [(tt, y) for tt, x, y in zip(times, xs, ys) if 1500 <= tt < 3300]
    ok(all(x == 40 for tt, x in zip(times, xs) if 1500 <= tt < 3300), "巡航阶段屏幕内 x 恒为 40 (镜头与车同速)")
    ok(any(y > 20 for tt, y in hold) and any(y < 20 for tt, y in hold) and all(16 <= y <= 24 for tt, y in hold),
       "到位瞬间悬挂下沉(y max=%d)后回弹(y min=%d), 幅度克制" % (max(y for _, y in hold), min(y for _, y in hold)))
    ok(abs(hold[-1][1] - 20) <= 1, "巡航结束前回弹归位 (y=%d)" % hold[-1][1])
    # 驶出阶段 (t>=3300): x 单调左移并离屏
    x_exit = [(tt, x) for tt, x in zip(times, xs) if 3300 <= tt < 4700]
    ok(all(b[1] <= a[1] for a, b in zip(x_exit, x_exit[1:])), "驶出阶段 x 单调左移")
    ok(min(xs) <= -240, "驶出后车模完全离开左侧 (x=%d)" % min(xs))
    ok(all(y == 20 for tt, y in zip(times, ys) if tt >= 3300), "驶出阶段 y 归位 20")

    # ---- 粒子/风强校验 (画线次数 = 粒子 + 微风带 + 浮尘) ----
    def avg_calls(t0, t1):
        sel = [c for tt, c in zip(times, calls) if t0 <= tt <= t1]
        return sum(sel) / max(1, len(sel))
    enter_c = avg_calls(240, 1200)
    hold_c = avg_calls(2400, 3150)
    exit_c = avg_calls(3900, 4550)
    print("  每帧画线: 驶入段 %.0f  巡航段 %.0f  驶出段 %.0f" % (enter_c, hold_c, exit_c))
    ok(enter_c > 50, "驶入阶段气流粒子密集 (每帧 %.0f 次画线)" % enter_c)
    ok(hold_c > enter_c * 0.8, "巡航阶段气流持续不停 (%.0f 次, 约为驶入段的 %.0f%%)" % (hold_c, hold_c * 100 / enter_c))
    ok(exit_c > 55, "驶出阶段气流随加速增强 (%.0f 次)" % exit_c)
    ok(max(calls) <= 180, "单帧画线上限可控 (峰值 %d)" % max(calls))

    # ---- 风强连续性 / 粒子持续供应 (中段 = 镜头与车同速, 不是停车) ----
    def series(arr, t0, t1):
        return [v for tt, v in zip(times, arr) if t0 <= tt <= t1]
    w_enter = series(winds, 200, 1480)
    w_hold = series(winds, 1600, 3280)
    w_exit = series(winds, 3400, 4650)
    w_tail = series(winds, 4920, 5000)
    ns_enter = series(nstreaks, 200, 1480)
    ns_hold = series(nstreaks, 1600, 3280)
    cruise = (250.0 / 520.0) ** 0.8
    print("  风强: 驶入 %.3f~%.3f  巡航 %.3f~%.3f (理论 %.3f)  驶出峰值 %.3f  尾流峰值 %.3f" % (
        min(w_enter), max(w_enter), min(w_hold), max(w_hold), cruise, max(w_exit), max(w_tail)))
    ok(min(w_enter) > 0.5 and max(w_enter) > 0.65, "驶入段风强随对地车速由高缓降, 抵达时不停风")
    ok(abs(min(w_hold) - cruise) < 0.02 and abs(max(w_hold) - cruise) < 0.02,
       "巡航段风强恒定在巡航档 (%.3f~%.3f), 中段不回落" % (min(w_hold), max(w_hold)))
    ok(min(w_exit) > cruise and max(w_exit) > 0.95, "驶出段风强由巡航档顺势增强至满风")
    ok(max(w_tail) < 0.1, "尾流段风强收束归零 (峰值 %.3f)" % max(w_tail))
    ok(min(ns_enter) >= 10 and min(ns_hold) >= 12,
       "气流线全程持续存在 (驶入每帧 %d~%d 条, 巡航 %d~%d 条)" % (
           min(ns_enter), max(ns_enter), min(ns_hold), max(ns_hold)))
    hold_min = min(c for tt, c in zip(times, calls) if 1700 <= tt <= 3280)
    ok(hold_min >= 35, "巡航段每一帧都有持续气流 (最低 %d 次画线)" % hold_min)

    # ---- 结束清理 ----
    ok(g.DRAW_CALLS == total_draw, "动画结束后不再绘制")
    ok(TIMER.stopped, "定时器已停止")
    ok(g.count_kind("canvas", True) == 0, "canvas 对象已删除")
    ok(g.SIGNAL_SET >= 1, "删除 canvas 前已替换 signal_cb (防 zbuff 缓冲二次释放)")
    ok(root.alive is False and root.dead is True, "动画根容器已删除")
    ok(g.count_kind("qr", True) == 2, "动画结束后首次配置页自动补显 (2 个二维码)")
    ok(g.find_img("/luadb/cfgbg.png") is not None, "配置页背景 cfgbg.png 已创建")
    ok(len(g.WARNS) == 0 and len(g.ERRS) == 0, "全程无 warn/error 日志: %s %s" % (list(g.WARNS), list(g.ERRS)))

    # 帧画面基本内容校验: 驶入/驶出画面 vs 巡航画面亮像素数量
    def nonbg(shot):
        bg = bytes([0, 0, 0])
        n = 0
        for i in range(0, len(shot), 3):
            if abs(shot[i] - bg[0]) + abs(shot[i + 1] - bg[1]) + abs(shot[i + 2] - bg[2]) > 24:
                n += 1
        return n
    if shots:
        names = sorted(shots)
        stats = {k: nonbg(shots[k]) for k in names}
        print("  非背景像素: " + "  ".join("%s=%d" % (k, v) for k, v in stats.items()))
        ok(stats.get("t0240_enter", 0) > 3000 and stats.get("t2400_cruise", 0) > 12000,
           "驶入帧与巡航帧均有实际画面内容")
        ok(stats.get("t4880_tail", 0) < stats.get("t2400_cruise", 0) * 0.2, "尾流淡出帧已基本回到纯底色")

    # ---- 兜底: 缺 canvas/zbuff 的固件 ----
    lua2 = LuaRuntime(unpack_returned_tuples=True)
    lua2.execute(STUB)
    lua2.execute("lvgl.canvas_create = nil; lvgl.canvas_draw_line = nil; lvgl.draw_line_dsc_t = nil; zbuff = nil")
    lua2.execute(LOAD)
    g2 = lua2.globals()
    ok(g2.TIMER is None, "缺 canvas/zbuff 时不启动动画定时器")
    g2.startConfigScr()
    ok(g2.count_kind("qr", True) == 2, "缺 canvas/zbuff 时首次配置页直接显示")
    ok(len(g2.WARNS) >= 1, "缺 canvas/zbuff 时给出 warn 提示: %s" % list(g2.WARNS))

    # ---- 兜底: 动画中用户已配置设备, 不调用 startConfigScr → 结束后不应误显示配置页 ----
    lua3 = LuaRuntime(unpack_returned_tuples=True)
    lua3.execute(STUB)
    lua3.execute(LOAD)
    g3 = lua3.globals()
    g3_TIMER_MS = g3.TIMER.ms
    for _ in range(200):
        g3.step_tick(g3_TIMER_MS)
        if g3.TIMER is None or g3.TIMER.stopped:
            break
    ok(g3.count_kind("qr", True) == 0, "未请求配置页时, 动画结束不弹配置页")
    ok(g3.count_kind("canvas", True) == 0, "动画层清理干净")

    print("ALL PASS: %d 项断言" % P)


if __name__ == "__main__":
    save = None
    if "--save" in sys.argv:
        save = sys.argv[sys.argv.index("--save") + 1]
    run(save)
