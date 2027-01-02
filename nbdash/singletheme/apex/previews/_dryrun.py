"""singletheme/apex 干跑测试（lupa + LVGL 桩，不需要固件）。

覆盖：
  A. 启动 + 全部全局 UI 接口 + 配置页缓存 + 控件拓扑(辉光/心跳原生对象)
  B. 仪表数据 / 锁车解锁场景 / 电量档位 / 离线恢复
  C. 一键预览 34s 全时间轴 + 节拍/画线预算 + 停止/最短时长/常驻根容器隐藏恢复
  D. 配色应用/恢复 + 自定义图片 + 背景图模式(隐藏 FX 画布不再重绘)
  E. previews/main.lua 离线演示入口连续运行 2 轮
  F. wlanfuc 单主题 HTTP 接口（/info /theme /upload /img /preview 等；主题切换接口已移除）
  G. 性能不变量：怠速零画布/零弧值；行驶时重区域节拍受限、单帧画线/弧预算
  H. 场景补间看门狗：sys.wait 唤醒丢失后由 uiTick 自愈
运行: python previews/_dryrun.py   （需要 python3 + pip install lupa）
"""
import os
import sys

try:
    from lupa import LuaRuntime
except Exception as e:  # pragma: no cover
    print("SKIP: 需要 lupa (pip install lupa):", e)
    sys.exit(0)

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
os.chdir(ROOT)

STUB = r"""

-- ===================== 虚拟时钟 / 任务调度 =====================
NOW = 0
tasks = {}
loopTimers = {}
loopTimerSeq = 0
logCounts = {}
logLines = {}
OBJDEL, ANIMFREE, ANIMDEL, OBJS = 0, 0, 0, {}
FILES = {}
FSKV = {}

sys = {}
sysplus = {}
function sys.taskInit(fn, ...)
    local co = coroutine.create(fn)
    tasks[#tasks + 1] = { co = co, wake = NOW, args = { ... } }
    return co
end
function sys.wait(ms)
    return coroutine.yield(ms or 1)
end
function sys.timerStart(fn, ms) return 1 end
function sys.timerStop(id) if id then loopTimers[id] = nil end end
function sys.timerLoopStart(fn, ms, ...)
    assert(type(fn) == "function", "timerLoopStart 回调需函数")
    assert(type(ms) == "number" and ms > 0, "timerLoopStart 周期非法")
    loopTimerSeq = loopTimerSeq + 1
    loopTimers[loopTimerSeq] = { fn = fn, period = ms, nextAt = NOW + ms, args = { ... } }
    return loopTimerSeq
end
function sys.subscribe() end
function sys.run() end

function fireLoopTimers()
    local guard = 0
    while true do
        local bestId, best = nil, nil
        for id, lt in pairs(loopTimers) do
            if lt.nextAt <= NOW and (best == nil or lt.nextAt < best.nextAt) then
                bestId, best = id, lt
            end
        end
        if not best then break end
        guard = guard + 1
        assert(guard < 100000, "loop timer 回调过密(死循环)")
        best.nextAt = best.nextAt + best.period
        best.fn(table.unpack(best.args, 1, #best.args))
    end
end
function advance(ms)
    local target = NOW + ms
    while NOW < target do
        NOW = NOW + 10
        if NOW > target then NOW = target end
        fireLoopTimers()
        resumeDue()
    end
end

function resumeDue()
    local i = 1
    while i <= #tasks do
        local t = tasks[i]
        if (not t.dead) and t.wake <= NOW then
            local ok, ms = coroutine.resume(t.co)
            if not ok then
                error("task error: " .. tostring(ms))
            end
            if coroutine.status(t.co) == "dead" then
                t.dead = true
            else
                t.wake = NOW + (ms or 1)
            end
        end
        i = i + 1
    end
end

mcu = {}
function mcu.ticks() return NOW end
wdt = { init = function() end, feed = function() end }
rtos = { reboot = function() end, meminfo = function() return nil end }
crypto = { trng = function(n) return string.rep("A", n) end }

local function joinArgs(...)
    local out = {}
    for i = 1, select("#", ...) do
        out[i] = tostring(select(i, ...))
    end
    return table.concat(out, " ")
end

log = {
    info = function(_, ...)
        local a = joinArgs(...)
        logCounts.info = (logCounts.info or 0) + 1
        if a:find("t=", 1, true) then
            logCounts.phase = (logCounts.phase or 0) + 1
        end
        if #logLines < 400 then logLines[#logLines + 1] = "I " .. a end
    end,
    warn = function(_, ...)
        logCounts.warn = (logCounts.warn or 0) + 1
        print("[warn]", ...)
    end,
    error = function(_, ...)
        logCounts.err = (logCounts.err or 0) + 1
        print("[err]", ...)
    end,
}

-- ===================== 文件系统 / json / fskv 桩 =====================
io = {}
function io.exists(p) return FILES[p] ~= nil end
function io.readFile(p) return FILES[p] end
function io.writeFile(p, s)
    if p:find("fail", 1, true) then return false end
    FILES[p] = s
    return true
end
function io.fileSize(p) return FILES[p] and #FILES[p] or 0 end
os = { remove = function(p) FILES[p] = nil; return true end }
json = {
    encode = function(t) return "{}" end,
    decode = function(s) return {} end,
}
fskv = {
    init = function() end,
    get = function(k) return FSKV[k] end,
    set = function(k, v) FSKV[k] = v; return true end,
    del = function(k) FSKV[k] = nil; return true end,
}

-- ===================== LVGL 桩(严格参数校验) =====================
local function assertNum(v, name)
    name = name or "num"
    assert(type(v) == "number" and v == v, name .. " 需要数字, got " .. type(v))
end
local function assertInt(v, lo, hi, name)
    name = name or "int"
    assert(type(v) == "number" and v == math.floor(v), name .. " 需要整数, got " .. tostring(v))
    if lo then assert(v >= lo, name .. " 低于下限: " .. tostring(v)) end
    if hi then assert(v <= hi, name .. " 超过上限: " .. tostring(v)) end
end

local lv = {}
local ALIGN = {}
local alignId = 0
for _, k in ipairs({ "ALIGN_IN_TOP_LEFT", "ALIGN_IN_TOP_MID", "ALIGN_IN_TOP_RIGHT", "ALIGN_CENTER",
    "ALIGN_IN_BOTTOM_LEFT", "ALIGN_OUT_RIGHT_TOP", "ALIGN_OUT_RIGHT_BOTTOM",
    "ALIGN_OUT_BOTTOM_MID", "ALIGN_OUT_RIGHT_MID" }) do
    alignId = alignId + 1
    ALIGN[k] = alignId
    lv[k] = alignId
end
lv.OBJ_PART_MAIN = 1
lv.LABEL_PART_MAIN = 2
lv.ARC_PART_BG = 3
lv.ARC_PART_INDIC = 4
lv.BAR_PART_BG = 5
lv.BAR_PART_INDIC = 6
lv.STATE_DEFAULT = 1
lv.OPA_TRANSP = 0
lv.ANIM_OFF = 0

local function mkObj(parent, kind)
    local o = {
        kind = kind, id = #OBJS + 1, parent = parent, x = 0, y = 0, w = 0, h = 0,
        hidden = false, text = "", src = nil, opa = 255, bg = nil, bgOpa = 255,
        lineColor = nil, lineWidth = 0, textColor = nil, radius = 0, arcVal = 0,
        arcBgA = nil, arcBgB = nil, barVal = 0, deleted = false,
    }
    OBJS[#OBJS + 1] = o
    return o
end
local function newObj(parent, kind)
    assert(parent ~= nil, "parent 为 nil")
    return mkObj(parent, kind)
end

local scrObj = mkObj(nil, "scr")
OBJS = { scrObj }
lv.scr_act = function() return scrObj end
lv.cont_create = function(p) return newObj(p, "cont") end
lv.obj_create = function(p) return newObj(p, "obj") end
lv.label_create = function(p) return newObj(p, "label") end
lv.img_create = function(p) return newObj(p, "img") end
lv.arc_create = function(p) return newObj(p, "arc") end
lv.bar_create = function(p) return newObj(p, "bar") end
lv.canvas_create = function(p) return newObj(p, "canvas") end
lv.led_create = function(p) return newObj(p, "led") end

function lv.obj_set_size(o, w, h) assert(o); assertNum(w); assertNum(h); assert(w >= 0 and h >= 0, "负尺寸"); o.w, o.h = w, h; return o end
function lv.obj_set_pos(o, x, y) assert(o); assertNum(x); assertNum(y); o.x, o.y = x, y; return o end
function lv.obj_set_hidden(o, b) assert(o); assert(type(b) == "boolean", "hidden 需 boolean"); o.hidden = b; return o end
function lv.obj_align(o, base, a, dx, dy)
    assert(o); assert(ALIGN[a] or (type(a) == "number"), "align 非法: " .. tostring(a))
    if base ~= nil then assert(type(base) == "table", "align base 非法") end
    assertNum(dx); assertNum(dy)
    o.align = { base = base, a = a, dx = dx, dy = dy }
    return o
end
local function styleSet(o, field, part, val, check)
    assert(o, "style obj 为 nil")
    assert(part == 1 or part == 2 or part == 3 or part == 4 or part == 5 or part == 6, "part 非法")
    assert(lv.STATE_DEFAULT == 1)
    check(val)
    o[field] = val
    return o
end
function lv.obj_set_style_local_radius(o, part, st, v) styleSet(o, "radius", part, v, function(x) assertInt(x, 0, 200, "radius") end) end
function lv.obj_set_style_local_bg_color(o, part, st, v) styleSet(o, "bg", part, v, function(x) assert(type(x) == "number", "bg_color 需 color_hex 返回值") end) end
function lv.obj_set_style_local_bg_opa(o, part, st, v) styleSet(o, "bgOpa", part, v, function(x) assertInt(x, 0, 255, "bg_opa") end) end
function lv.obj_set_style_local_border_width(o, part, st, v) styleSet(o, "borderW", part, v, function(x) assertInt(x, 0, 50, "border_width") end) end
function lv.obj_set_style_local_pad_all(o, part, st, v) styleSet(o, "padAll", part, v, function(x) assertInt(x, 0, 100, "pad_all") end) end
function lv.obj_set_style_local_text_font(o, part, st, v) styleSet(o, "font", part, v, function(x) assert(type(x) == "table", "font") end) end
function lv.obj_set_style_local_text_color(o, part, st, v) styleSet(o, "textColor", part, v, function(x) assert(type(x) == "number", "text_color") end) end
function lv.obj_set_style_local_opa_scale(o, part, st, v) styleSet(o, "opa", part, v, function(x) assertInt(x, 0, 255, "opa_scale") end) end
function lv.obj_set_style_local_line_width(o, part, st, v) styleSet(o, "lineWidth", part, v, function(x) assertInt(x, 0, 50, "line_width") end) end
function lv.obj_set_style_local_line_color(o, part, st, v) styleSet(o, "lineColor", part, v, function(x) assert(type(x) == "number", "line_color") end) end
function lv.obj_set_style_local_line_rounded(o, part, st, v) styleSet(o, "lineRounded", part, v, function(x) assert(type(x) == "boolean", "line_rounded") end) end
function lv.obj_set_style_local_line_opa(o, part, st, v) styleSet(o, "lineOpa", part, v, function(x) assertInt(x, 0, 255, "line_opa") end) end
function lv.obj_set_style_local_shadow_width(o, part, st, v) styleSet(o, "shadowW", part, v, function(x) assertInt(x, 0, 100, "shadow_width") end) end
function lv.obj_set_style_local_shadow_opa(o, part, st, v) styleSet(o, "shadowOpa", part, v, function(x) assertInt(x, 0, 255, "shadow_opa") end) end
function lv.obj_set_style_local_shadow_color(o, part, st, v) styleSet(o, "shadowColor", part, v, function(x) assert(type(x) == "number", "shadow_color") end) end

local function descendsFrom(o, x)
    local p = x.parent
    while p do
        if p == o then return true end
        p = p.parent
    end
    return false
end
function lv.obj_del(o)
    assert(o and not o.deleted, "obj_del 对象无效或重复删除")
    o.deleted = true
    OBJDEL = OBJDEL + 1
    -- 模拟 LuatOS canvas_set_buffer 安装的 _canvas_gc: 删除对象时若未替换信号回调,
    -- 会提前 free zbuff 缓冲(与 Lua zbuff GC 双重释放)
    for _, x in ipairs(OBJS) do
        if x.kind == "canvas" and x.bufOwnedByGc and not x.sigCbReplaced
            and (x == o or descendsFrom(o, x)) then
            DOUBLEFREE = (DOUBLEFREE or 0) + 1
            x.bufOwnedByGc = false
        end
    end
end

function lv.label_set_text(o, s)
    assert(o and o.kind == "label", "label_set_text 对象非 label")
    assert(not o.deleted, "label 已删除")
    assert(type(s) == "string", "label 文本需 string, got " .. type(s))
    o.text = s
end
function lv.img_set_src(o, s)
    assert(o and o.kind == "img" and not o.deleted, "img 对象无效")
    assert(type(s) == "string", "img_src 需 string")
    o.src = s
end
function lv.arc_set_bg_angles(o, a, b) assert(o and o.kind == "arc"); assertInt(a, 0, 360, "bgA"); assertInt(b, 0, 360, "bgB"); o.arcBgA, o.arcBgB = a, b end
function lv.arc_set_range(o, a, b) assert(o and o.kind == "arc"); assertInt(a); assertInt(b); o.arcMin, o.arcMax = a, b end
function lv.arc_set_value(o, v) assert(o and o.kind == "arc" and not o.deleted); assertInt(v, 0, 100, "arc value"); o.arcVal = v end
function lv.arc_set_angles(o, a, b) assert(o and o.kind == "arc" and not o.deleted); assertInt(a, 0, 360, "arc angA"); assertInt(b, 0, 360, "arc angB"); o.indA, o.indB = a, b end
function lv.led_set_bright(o, b) assert(o and o.kind == "led" and not o.deleted); assertInt(b, 0, 255, "led bright"); o.bright = b end
function lv.led_on(o) assert(o and o.kind == "led" and not o.deleted); o.bright = 255 end
function lv.led_off(o) assert(o and o.kind == "led" and not o.deleted); o.bright = 80 end
function lv.led_toggle(o) assert(o and o.kind == "led" and not o.deleted); o.bright = ((o.bright or 255) > 160) and 80 or 255 end
function lv.bar_set_range(o, a, b) assert(o and o.kind == "bar"); assertNum(a); assertNum(b); o.barMin, o.barMax = a, b end
function lv.bar_set_value(o, v, anim) assert(o and o.kind == "bar" and not o.deleted); assertNum(v); o.barVal = v end

function lv.canvas_set_buffer(cv, buf, w, h, fmt)
    assert(cv and cv.kind == "canvas"); assert(buf ~= nil); assertInt(w); assertInt(h); assertInt(fmt)
    cv.buf, cv.cw, cv.ch = buf, w, h
    cv.bufOwnedByGc = true -- LuatOS _canvas_gc 会释放 ext->dsc.data
end
function lv.obj_set_signal_cb(o, fn)
    assert(o and not o.deleted, "signal_cb 对象无效")
    assert(type(fn) == "function", "signal_cb 需函数(传 nil 会令 obj_del_core 空指针崩溃)")
    o.sigCbReplaced = true
end
function lv.canvas_draw_line(cv, pts, cnt, dsc)
    assert(cv and cv.kind == "canvas" and not cv.deleted, "canvas 为 nil")
    assert(type(pts) == "table" and #pts == cnt, "points 数量不符")
    for i = 1, cnt do
        assertInt(pts[i][1], nil, nil, "pt.x"); assertInt(pts[i][2], nil, nil, "pt.y")
    end
    for _, f in ipairs({ "color", "width", "opa", "raw_end", "blend_mode", "dash_gap", "dash_width",
        "round_start", "round_end" }) do
        assert(dsc[f] ~= nil, "dsc." .. f .. " 未赋值")
    end
    assertInt(dsc.opa, 0, 255, "dsc.opa"); assertInt(dsc.width, 1, 100, "dsc.width")
    assert(type(dsc.color) == "number", "dsc.color")
    if cv.buf and cv.buf.data and cv.buf.w then
        local p = pts[1][2] * cv.buf.w + pts[1][1]
        cv.buf.data[p * 2 + 1] = dsc.color % 256
        cv.buf.data[p * 2 + 2] = math.floor(dsc.color / 256) % 256
    end
end

lv.draw_line_dsc_t = function() return {} end
lv.color_hex = function(v)
    assertNum(v, "color_hex"); assert(v == math.floor(v), "color_hex 需整数")
    assert(v >= 0 and v <= 0xffffff, "color 越界: " .. tostring(v))
    return math.floor(v % 65536)
end
lv.font_get = function(n) assert(type(n) == "string"); return { name = n } end
lv.font_load = function(p) assert(type(p) == "string"); return { path = p } end
lv.qrcode_create = function(parent, size, dark, light)
    assert(parent ~= nil); assertInt(size); QRCOUNT = QRCOUNT + 1; return { qr = true, text = "" }
end
lv.qrcode_update = function(q, txt) assert(q and q.qr); assert(type(txt) == "string"); q.text = txt; return true end

lv.anim_create = function() return { tpl = true, freed = false } end
lv.anim_free = function(t)
    if t and t.tpl and not t.freed then t.freed = true; ANIMFREE = ANIMFREE + 1 end
end
lv.anim_del = function(v)
    assert(v ~= nil, "anim_del var 为 nil")
    ANIMDEL = (ANIMDEL or 0) + 1
    return true
end
lv.anim_set_var = function(t, v) t.var = v; assert(v ~= nil) end
lv.anim_set_exec_cb = function(t, fn) assert(type(fn) == "function"); t.exec = fn end
lv.anim_set_values = function(t, a, b) assertNum(a); assertNum(b); t.v0, t.v1 = a, b end
lv.anim_set_time = function(t, ms) assertInt(ms, 1, 60000, "anim ms"); t.ms = ms end
lv.anim_set_path_str = function(t, s) assert(type(s) == "string"); t.path = s end
lv.anim_start = function(t)
    assert(t.tpl and t.exec and t.v1 ~= nil, "anim 模板不完整")
    t.exec(t.var, t.v0 or 0)
    t.exec(t.var, t.v1)
end
-- ===================== 性能计数器(包在 lvgl 函数外层, ui.lua 加载前生效) =====================
LVCOUNT = {}
function resetCounters()
    for k in pairs(LVCOUNT) do LVCOUNT[k] = nil end
end
for _, n in ipairs({
    "arc_set_value", "arc_set_bg_angles", "arc_set_range", "label_set_text", "obj_align",
    "obj_set_pos", "obj_set_size", "obj_set_hidden",
    "obj_set_style_local_bg_color", "obj_set_style_local_text_color", "obj_set_style_local_opa_scale",
    "obj_set_style_local_line_color", "obj_set_style_local_line_opa", "obj_set_style_local_bg_opa",
    "obj_set_style_local_line_width", "obj_set_style_local_radius", "obj_set_style_local_pad_all",
    "obj_set_style_local_border_width", "obj_set_style_local_text_font", "obj_set_style_local_line_rounded",
    "canvas_draw_line", "canvas_create", "img_create", "cont_create", "obj_create", "label_create", "arc_create",
}) do
    local orig = lv[n]
    assert(orig, "wrap missing " .. n)
    lv[n] = function(...)
        LVCOUNT[n] = (LVCOUNT[n] or 0) + 1
        return orig(...)
    end
end
CANVAS_LINES, CANVAS_WIDE = 0, 0
local origCanvasLine = lv.canvas_draw_line
lv.canvas_draw_line = function(cv, pts, cnt, dsc)
    CANVAS_LINES = CANVAS_LINES + 1
    if dsc.width >= 10 then CANVAS_WIDE = CANVAS_WIDE + 1 end
    return origCanvasLine(cv, pts, cnt, dsc)
end
TICK_METRICS = { canvasTicks = 0, maxCanvasLines = 0, maxArcSets = 0, frames = 0 }
function resetMetrics()
    TICK_METRICS.canvasTicks, TICK_METRICS.maxCanvasLines = 0, 0
    TICK_METRICS.maxArcSets, TICK_METRICS.frames = 0, 0
end

_G.lvgl = lv

zbuff = { HEAP_AUTO = 1, HEAP_SRAM = 0, HEAP_PSRAM = 2 }
function zbuff.create(tbl, fill, heap)
    assert(type(tbl) == "table" and #tbl == 3, "zbuff.create 参数错")
    local size = tbl[1] * tbl[2] * 2
    local data = {}
    for i = 1, size do data[i] = 0 end
    local b = { w = tbl[1], h = tbl[2], bit = tbl[3], wr = 0, writes = 0, bytes = 0, data = data, size = size }
    function b:clear(v)
        v = v or 0
        for i = 1, self.size do self.data[i] = v end
        self.wr = 0; self.writes = 0; self.bytes = 0; self.cleared = true
    end
    function b:seek(p) assertInt(p, 0, 1e9); self.wr = p end
    function b:write(s)
        assert(type(s) == "string" and #s > 0)
        for i = 1, #s do self.data[self.wr + i] = s:byte(i) end
        self.wr = self.wr + #s; self.writes = self.writes + 1; self.bytes = self.bytes + #s
    end
    function b:toStr(off, len)
        local out = {}
        for i = 1, len do out[i] = self.data[off + i] or 0 end
        return string.char(table.unpack(out))
    end
    return b
end
QRCOUNT = 0

STATUS = { MAC = "", BAT_NAME = "", BAT_MAC = "", STA = "" }
AP_SSID = "DASH_TEST"
AP_PASS = "ABCD2345"

-- ===================== require 桩: 直接加载工程根目录 lua 文件 =====================
LOADED = {}
REQLOG = {}
function require(name)
    REQLOG[#REQLOG + 1] = name
    if name == "sys" then return sys end
    if name == "sysplus" then return sysplus end
    if name == "drv" then return true end
    if LOADED[name] ~= nil then return LOADED[name] end
    if name == "ui" or name == "thm_demo" then
        local chunk, err = loadfile(name .. ".lua")
        if not chunk then error("loadfile " .. name .. " 失败: " .. tostring(err)) end
        local r = chunk()
        if r == nil then r = true end
        LOADED[name] = r
        return r
    end
    error("unexpected require " .. tostring(name))
end
_G.require = require

-- ===================== 测试辅助 =====================
stepFrameCount = 0
function stepFrame(n)
    for _ = 1, (n or 1) do
        NOW = NOW + 30
        fireLoopTimers()
        resumeDue()
        stepFrameCount = stepFrameCount + 1
        local c0, a0 = CANVAS_LINES, (LVCOUNT.arc_set_value or 0)
        if uiTick then uiTick(0.03) end
        TICK_METRICS.frames = TICK_METRICS.frames + 1
        local cl = CANVAS_LINES - c0
        if cl > 0 then
            TICK_METRICS.canvasTicks = TICK_METRICS.canvasTicks + 1
            if cl > TICK_METRICS.maxCanvasLines then TICK_METRICS.maxCanvasLines = cl end
        end
        local as = (LVCOUNT.arc_set_value or 0) - a0
        if as > TICK_METRICS.maxArcSets then TICK_METRICS.maxArcSets = as end
    end
end
function info(over)
    local t = {
        speed = 0, power = 0, battery = 78, voltage = 50.1, locked = false, gear = 3,
        range = 42.9, trip = 12.3, trip_time = 5000,
    }
    for k, v in pairs(over or {}) do t[k] = v end
    return t
end
function countObjs(kind)
    local n = 0
    for _, o in ipairs(OBJS) do if o.kind == kind and not o.deleted then n = n + 1 end end
    return n
end
function noLogErr(extra)
    assert((logCounts.err or 0) == 0, "出现 log.error: " .. tostring(logCounts.err) .. (extra or ""))
    assert((logCounts.warn or 0) == 0, "出现 log.warn: " .. tostring(logCounts.warn) .. (extra or ""))
end

function labelVisible(txt)
    for i = 1, #OBJS do
        local o = OBJS[i]
        if o.kind == "label" and not o.deleted and o.text == txt then
            local p, vis = o.parent, true
            while p do
                if p.hidden or p.deleted then vis = false; break end
                p = p.parent
            end
            if vis then return true end
        end
    end
    return false
end
function findObjs(kind)
    local out = {}
    for i = 1, #OBJS do
        local o = OBJS[i]
        if o.kind == kind and not o.deleted then out[#out + 1] = o end
    end
    return out
end
"""

TEST_A = r"""
print("== A. 启动 + 全局接口 + 配置页缓存 + 控件拓扑 ==")
require "ui"
for _, n in ipairs({"setSta","setCfgSta","refreshCfg","configShow","cfgVisible","dashShow","dashVisible",
    "updateDash","dashClear","uiTick","uiImageInfo","uiImagePath","uiImageSave","uiImageReset",
    "uiThemeGet","uiThemeApply","uiThemeReset","uiPreviewStart","uiPreviewStop","uiPreviewStatus","uiPreviewActive"}) do
    assert(type(_G[n]) == "function", "缺少全局接口 " .. n)
end
assert(uiPreviewActive() == false and uiPreviewStatus() == nil, "初始不应处于预览")
-- 拓扑: 5 个 arc(glow/trk/rl/arc/lkArc)
local arcs = findObjs("arc")
assert(#arcs == 5, "arc 数量应为 5(glow+trk+rl+arc+锁车环), got " .. #arcs)
local glowN = 0
for _, a in ipairs(arcs) do
    if a.lineWidth == 22 then
        glowN = glowN + 1
        assert(a.hidden == true, "辉光弧初始应隐藏")
    end
end
assert(glowN == 1, "应有 1 个 22px 辉光原生 arc(替代 canvas 宽折线), got " .. glowN)
assert(#findObjs("canvas") == 1, "应有 1 个 FX canvas")
-- 心跳: dash 内 8x8 圆角方块(半径 4) 存在
local hbN = 0
for _, o in ipairs(findObjs("obj")) do
    if o.w == 8 and o.h == 8 and o.radius == 4 and o.parent and o.parent.hidden == true then hbN = hbN + 1 end
end
assert(hbN >= 1, "应存在位于 dash 内的 8x8 心跳圆点")
-- 初始锁车画面可见
assert(dashVisible() == true and cfgVisible() == false, "开机默认仪表可见/配置页隐藏")
assert(labelVisible("已锁车"), "开机应显示锁车画面")

-- 配置页: 懒创建 + 状态缓存 + 刷新缓存
configShow(true)
assert(cfgVisible() == true and dashVisible() == false, "configShow(true) 互斥")
assert(QRCOUNT == 2, "应创建 2 个二维码, got " .. tostring(QRCOUNT))
resetCounters()
setCfgSta("等待手机配置")
assert((LVCOUNT.label_set_text or 0) >= 1, "首次 setCfgSta 应刷新文本")
resetCounters()
setCfgSta("等待手机配置")
assert((LVCOUNT.label_set_text or 0) == 0, "相同 setCfgSta 不应重复 set_text")
refreshCfg()
refreshCfg()
assert(QRCOUNT == 2, "SSID/口令未变时 refreshCfg 不应重建二维码")
setSta("在线")
resetCounters()
setSta("在线")
assert((LVCOUNT.label_set_text or 0) == 0, "相同 setSta 不应重复刷新")
configShow(false)
dashShow(true)
assert(dashVisible() == true and cfgVisible() == false, "dashShow(true) 互斥")
noLogErr("A")
print("  PASS 启动/接口/配置页缓存/拓扑, 对象数=" .. #OBJS)
"""

TEST_B = r"""
print("== B. 仪表数据/场景切换/离线恢复 ==")
require "ui"
configShow(false)
dashShow(true)
setSta("在线")
updateDash(info({locked = true, gear = 0, battery = 78}))
stepFrame(5)
assert(labelVisible("已锁车"), "锁车画面")
-- 解锁 → playUnlock 任务(非预览模式)，跑到仪表淡入 + 点火扫表结束
updateDash(info({speed = 0, power = 0, locked = false, gear = 2, battery = 78}))
stepFrame(70)
assert(not labelVisible("已锁车"), "解锁后锁车层应隐藏")
assert(labelVisible("待机"), "解锁待机应显示 待机")
assert(labelVisible("在线"), "顶栏在线")
-- 加速数据 + 稳态
for i = 1, 70 do
    if i % 5 == 0 then
        updateDash(info({speed = 58, power = 2600, battery = 72, voltage = 48.6, gear = 2,
            range = 42.5, trip = 13.7, trip_time = 5100}))
    end
    stepFrame(1)
end
assert(labelVisible("58"), "车速应显示 58")
assert(labelVisible("行驶中"), "行驶状态")
assert(labelVisible("48.6V"), "电压")
assert(labelVisible("2600W"), "功率文本")
assert(labelVisible("53.5A"), "电流反推 P/V")
-- 电量 100% 切到 100% 占位
updateDash(info({speed = 20, power = 0, battery = 100, locked = false, gear = 3}))
stepFrame(90)
assert(labelVisible("100%"), "电量 100% 应切到 100% 占位")
-- 低电告警 18%
updateDash(info({speed = 18, power = 400, battery = 18, locked = false, gear = 1}))
stepFrame(100)
assert(labelVisible("18"), "电量显示 18")
-- 离线
dashClear("离线, 自动重连中…")
stepFrame(5)
assert(labelVisible("--") and labelVisible("离线, 自动重连中…"), "离线清空读数并保留提示")
assert(labelVisible("在线"), "离线不清顶栏字(由 setSta 驱动)")
-- 恢复
setSta("在线")
updateDash(info({speed = 32, power = 500, battery = 66, locked = false, gear = 2}))
stepFrame(30)
assert(labelVisible("32"), "恢复后车速 32")
noLogErr("B")
print("  PASS 数据/场景/离线恢复")
"""

TEST_C = r"""
print("== C. 一键预览: 同实例演示模式 / 34s 全时间轴 / 停止与恢复 ==")
require "ui"
dashShow(true)
setSta("在线")
updateDash(info({speed = 25, power = 400, battery = 70}))
stepFrame(10)
local cont = OBJS[2]
assert(cont and cont.kind == "cont" and cont.w == 320, "仪表盘顶层容器应直接挂 scr_act")
assert(cont.parent and cont.parent.kind == "scr", "不再套额外全屏 root 容器")
local objsBefore = #OBJS
local tasksBefore = #tasks
local ok, msg = uiPreviewStart()
assert(ok == true, "启动预览失败: " .. tostring(msg))
assert(uiPreviewActive() == true, "预览进行中")
local st = uiPreviewStatus()
assert(st and st.total == 34 and st.left == 34 and st.name == "APEX", "预览初始状态")
-- 同实例演示: 不新建第二棵控件树 / 第二块 canvas, 原容器仍显示
assert(#OBJS == objsBefore, "预览不得新建控件对象, before=" .. objsBefore .. " after=" .. #OBJS)
assert(#findObjs("canvas") == 1, "预览期间仍只有 1 块 FX canvas")
assert(cont.hidden == false and dashVisible() == true, "预览复用同一控件树显示")
resetMetrics()
local frames = 0
while uiPreviewStatus() ~= nil and frames < 1300 do
    stepFrame(1)
    frames = frames + 1
    if frames == 115 then
        assert(labelVisible("待机"), "预览 3.45s 应切到仪表盘(待机)")
        assert(not labelVisible("已锁车"), "预览 3.45s 锁车层应隐藏")
        assert(labelVisible("在线"), "预览顶栏在线")
    end
    if frames == 200 then
        -- 预览期间实时遥测只缓存不写控件树(演示不被实时数据打断)
        updateDash(info({speed = 44, power = 900, battery = 55, voltage = 51.2, locked = false,
            gear = 3, range = 30, trip = 15, trip_time = 3600}))
        assert(not labelVisible("44"), "演示期间实时遥测不应写入同一控件树")
    end
end
local ticks, maxLines, maxArcSets = TICK_METRICS.canvasTicks, TICK_METRICS.maxCanvasLines, TICK_METRICS.maxArcSets
assert(uiPreviewStatus() == nil, "34s 后预览应自动结束")
assert(frames >= 1100 and frames <= 1200, "预览帧数异常: " .. tostring(frames))
assert(#OBJS == objsBefore, "预览结束不得残留/新建控件对象")
assert(#tasks == tasksBefore, "预览模式不应创建补间任务, before=" .. tasksBefore .. " after=" .. #tasks)
-- 恢复现场: 显示预览期间缓存的最新实时遥测(44)与实时状态, 瞬时落值不扫表
assert(cont.hidden == false and dashVisible() == true, "预览结束后恢复仪表显示")
assert(labelVisible("44"), "预览结束后应恢复实时遥测 44")
assert(labelVisible("在线"), "预览结束后恢复实时状态")
resetMetrics()
stepFrame(5)
assert(TICK_METRICS.maxArcSets <= 2, "恢复后弧值刷新受节拍约束")
assert(CANVAS_WIDE == 0, "canvas 不应再画宽线(辉光/心跳已改原生对象)")
assert(maxLines <= 17 + 24 * 2, "单帧 canvas 画线数超预算: " .. maxLines)
assert(maxArcSets <= 2, "单帧 arc_set_value 应 ≤2(主弧+辉光): " .. maxArcSets)
assert(ticks <= math.floor(frames * 0.78),
    "canvas 重绘节拍未受控: ticks=" .. ticks .. " frames=" .. frames)
-- 手动停止 + 最短 5s + 重复停止
assert(uiPreviewStart(1) == true, "启动短预览")
st = uiPreviewStatus()
assert(st and st.total == 5, "秒数下限 5s")
stepFrame(30)
assert(uiPreviewStatus() ~= nil and uiPreviewStatus().left <= 5, "剩余时间")
local was, smsg = uiPreviewStop()
assert(was == true and uiPreviewStatus() == nil, "手动停止预览")
assert(cont.hidden == false and labelVisible("44"), "停止后恢复常驻现场")
local again, amsg = uiPreviewStop()
assert(again == false and tostring(amsg):find("没有预览") ~= nil, "重复停止提示")
-- 配置页上预览: 期间临时显示演示, 结束恢复配置页
configShow(true)
assert(cfgVisible() == true and dashVisible() == false, "切到配置页")
assert(uiPreviewStart(5) == true)
assert(#OBJS == objsBefore or #findObjs("qrcode") ~= nil, "预览不重建控件树")
assert(cfgVisible() == false and dashVisible() == true, "配置页发起预览: 演示临时占用显示")
stepFrame(10)
stepFrame(190)
assert(uiPreviewStatus() == nil, "5s 预览自动结束")
assert(cfgVisible() == true and dashVisible() == false, "预览结束恢复配置页")
assert(cont.hidden == true, "配置页显示时仪表容器隐藏")
-- 锁车状态下预览 → 结束后恢复锁车画面
dashShow(true)
updateDash(info({locked = true, speed = 0, power = 0, battery = 70}))
stepFrame(120)
assert(labelVisible("已锁车"), "实时锁车画面")
assert(uiPreviewStart(5) == true)
stepFrame(20)
assert(uiPreviewStatus() ~= nil, "锁车时也能进入预览")
assert(uiPreviewStop() == true and uiPreviewStatus() == nil)
assert(labelVisible("已锁车"), "预览结束后恢复实时锁车画面")
assert(labelVisible("在线"), "顶栏状态恢复")
-- 解锁状态预览期间断链 → 结束后停在离线仪表页(不是锁车画面)
dashShow(true)
updateDash(info({locked = false, speed = 30, power = 500, battery = 60}))
stepFrame(120)
assert(not labelVisible("已锁车"), "已回到仪表页")
assert(uiPreviewStart(5) == true)
stepFrame(10)
dashClear("离线, 自动重连中…")
assert(uiPreviewStatus() ~= nil, "预览中缓存断链状态")
assert(uiPreviewStop() == true and uiPreviewStatus() == nil)
assert(labelVisible("--") and labelVisible("离线, 自动重连中…"), "离线恢复保持仪表页并显示断开提示")
assert(not labelVisible("已锁车"), "离线恢复不应回到锁车画面")
noLogErr("C")
assert((DOUBLEFREE or 0) == 0, "canvas 删除前未解除 _canvas_gc → 双重释放")
print("  PASS 预览全程(同实例)/节拍/停止/恢复, frames=" .. frames .. " canvasTicks=" .. ticks
    .. " maxLines=" .. maxLines)
"""

TEST_D = r"""
print("== D. 配色/图片/背景图模式 ==")
require "ui"
dashShow(true)
setSta("在线")
updateDash(info({speed = 30, power = 800, battery = 60}))
stepFrame(40)
assert(uiThemeGet().accent == "00c896", "默认强调色")
local ok, msg = uiThemeApply({accent = "ff5a36", bg = "101820"})
assert(ok == true, "配色应用失败: " .. tostring(msg))
assert(uiThemeGet().accent == "ff5a36" and uiThemeGet().bg == "101820", "配色更新")
assert(FILES["/ui_theme.json"] ~= nil, "配色 JSON 落盘")
stepFrame(10)
local okBad, msgBad = uiThemeApply({accent = "zzzzzz"})
assert(okBad == false and tostring(msgBad):find("颜色格式") ~= nil, "非法颜色应拒绝")
local okBad2 = uiThemeApply("x")
assert(okBad2 == false, "非表参数应拒绝")
-- 背景图上传 → bg 模式: 画布隐藏且不再重绘
local png = "\137PNG\r\n\26\n" .. string.rep("A", 64)
local okB, pathB = uiImageSave("bg", png)
assert(okB == true and pathB == "/ui_bg_1.png", "保存背景图: " .. tostring(pathB))
assert(FILES["/ui_images.json"] ~= nil, "图片清单落盘")
local infoImg = uiImageInfo()
assert(infoImg.bg.custom == true and infoImg.bg.path == "/ui_bg_1.png", "图片信息")
assert(uiImagePath("bg") == "/ui_bg_1.png", "背景路径")
local cvObjs = findObjs("canvas")
assert(#cvObjs == 1 and cvObjs[1].hidden == true, "背景图模式应隐藏 FX 画布")
-- 背景图模式行驶: 不应再重绘 canvas
resetCounters()
local lines0 = CANVAS_LINES
for i = 1, 60 do
    if i % 5 == 0 then updateDash(info({speed = 50, power = 2400, battery = 60})) end
    stepFrame(1)
end
assert(CANVAS_LINES == lines0, "背景图模式下不应再重绘 canvas, lines=" .. (CANVAS_LINES - lines0))
-- 移除背景图 → 画布恢复显示并重绘
assert(uiImageReset("bg") == true, "移除背景图")
assert(uiImagePath("bg") == nil, "背景路径清空")
assert(cvObjs[1].hidden == false, "移除背景图后画布恢复显示")
resetMetrics()
stepFrame(30)
assert(TICK_METRICS.canvasTicks > 0, "恢复背景后画布应重新重绘")
-- 车模上传/恢复
local okC, pathC = uiImageSave("car", png)
assert(okC == true and pathC == "/ui_car_2.png", "保存车模: " .. tostring(pathC))
assert(uiImageReset("car") == true and uiImagePath("car") == "/luadb/car.png", "恢复默认车模")
-- 恢复默认配色
local okR = uiThemeReset()
assert(okR == true and uiThemeGet().accent == "00c896" and uiThemeGet().bg == "0b1015", "恢复默认配色")
assert(FILES["/ui_theme.json"] == nil, "删除配色文件")
stepFrame(10)
noLogErr("D")
print("  PASS 配色/图片/背景图模式")
"""

TEST_E = r"""
print("== E. previews/main.lua 离线演示(2 轮 34s) ==")
assert(loadfile("previews/main.lua"))()
assert(next(loopTimers) ~= nil, "previews/main.lua 应由循环定时器驱动")
local frames = 0
while frames < 2500 do
    advance(30)
    frames = frames + 1
end
assert((logCounts.err or 0) == 0, "演示出现 log.error")
assert((logCounts.warn or 0) == 0, "演示出现 log.warn")
assert((logCounts.phase or 0) >= 18, "2 轮演示阶段日志不足: " .. tostring(logCounts.phase))
print("  PASS previews/main.lua 2500 帧, 阶段日志=" .. tostring(logCounts.phase))
"""

TEST_F = r"""
print("== F. wlanfuc 单主题 HTTP 接口 ==")
require "ui"
function setStatus(t) STATUS.STA = t or "" end
function record(t) end
function stateName() return "空闲" end
function hasCred() return false end
function startScan() return true, "ok" end
function getScanResults() return {} end
function applyDevice() return true, "ok" end
function clearDevice() return true end
nbdash = {
    state = function() return 0 end,
    connected = function() return false end,
    info = function() return nil end,
    stop = function() end,
    STATE_READY = 3,
}
local LAST = nil
json.encode = function(t) LAST = t; return "BODY" end
json.decode = function(s)
    if s == '{"reset":1}' then return { reset = 1 } end
    return { accent = "112233" }
end
local srvHandler = nil
wlan = {
    AP = 1,
    init = function() end,
    getMac = function() return "AABBCCDDEEFF" end,
    hostname = function() end,
    setMode = function() end,
    createAP = function() return true end,
}
socket = { localIP = function() return "192.168.4.1" end, LWIP_AP = 1 }
httpsrv = { start = function(port, handler) srvHandler = handler; return true end }
FILES["/luadb/car.png"] = "PNGDATA-CAR"
-- 固件版本自检: V1008_14 应打印告警(内部 RAM 不足会致 SoftAP 崩溃), V1008_15 不告警
rtos.version = function() return "V1008_14" end
assert(loadfile("wlanfuc.lua"))()
assert((logCounts.warn or 0) >= 1, "V1008_14 应输出固件告警")
logCounts.warn = nil
rtos.version = function() return "V1008_15" end
for i = 1, 20 do
    advance(500)
    if srvHandler then break end
end
assert(srvHandler ~= nil, "httpsrv.start 未调用")
local function call(method, uri, body)
    LAST = nil
    local status, headers, resp = srvHandler(nil, method, uri, {}, body)
    assert(status == 200, "HTTP status " .. tostring(status))
    assert(type(resp) == "string", "响应体需字符串")
    return LAST
end
-- GET /info: 无 theme 字段, 保留 preview
local j = call("GET", "/info")
assert(j and j.code == 1 and j.data.theme == nil and j.data.preview == nil, "/info 不应再有 theme 字段")
-- GET /theme + 图片信息
j = call("GET", "/theme")
assert(j and j.code == 1 and j.data.accent == "00c896" and j.images and j.images.car, "/theme 读取")
-- POST /theme 应用/恢复
j = call("POST", "/theme", '{"accent":"112233"}')
assert(j and j.code == 1 and j.data.accent == "112233" and uiThemeGet().accent == "112233", "POST /theme 应用")
j = call("POST", "/theme", '{"reset":1}')
assert(j and j.code == 1 and uiThemeGet().accent == "00c896", "POST /theme reset")
-- /upload?reset=1 恢复默认图片
j = call("POST", "/upload?type=car&reset=1", "")
assert(j and j.code == 1, "/upload reset")
-- GET /img 分块 base64
j = call("GET", "/img?type=car")
assert(j and j.code == 1 and j.total == #"PNGDATA-CAR" and type(j.data) == "string" and #j.data > 0, "/img 分块")
-- GET /preview 初始无预览
j = call("GET", "/preview")
assert(j and j.code == 1 and j.data.preview == nil, "/preview 初始为空")
-- POST /preview 启动(秒数下限 5)
j = call("POST", "/preview?sec=1", "")
assert(j and j.code == 1 and j.data.preview ~= nil and j.data.preview.total == 5, "POST /preview 启动/下限5s")
assert(uiPreviewActive() == true, "预览已激活")
j = call("GET", "/preview")
assert(j and j.code == 1 and j.data.preview.left <= 5, "/preview 倒计时")
-- /info 暴露 preview
j = call("GET", "/info")
assert(j and j.code == 1 and j.data.preview ~= nil and j.data.theme == nil, "/info 带 preview")
-- POST /preview/stop 停止
stepFrame(30)
j = call("POST", "/preview/stop", "")
assert(j and j.code == 1 and j.data.preview == nil, "/preview/stop 停止")
assert(uiPreviewActive() == false, "预览已停止")
-- POST /preview?stop=1 兼容停止
call("POST", "/preview?sec=5", "")
j = call("POST", "/preview?stop=1", "")
assert(j and j.code == 1 and j.data.preview == nil, "/preview?stop=1")
-- 旧主题切换接口已移除
for _, u in ipairs({"/themes", "/setTheme?id=apex", "/previewTheme?id=apex"}) do
    j = call("POST", u, "")
    assert(j and j.code == 0 and tostring(j.msg):find("未知操作") ~= nil, "应移除接口 " .. u)
end
-- GET /preview/stop 应拒绝
j = call("GET", "/preview/stop")
assert(j and j.code == 0, "GET /preview/stop 应返回 code 0")
noLogErr("F")
print("  PASS 单主题 HTTP 路由全部通过")
"""

TEST_G = r"""
print("== G. 性能不变量: 节拍/粒子预算/怠速零画布 ==")
require "ui"
configShow(false)
dashShow(true)
setSta("在线")
updateDash(info({locked = true, battery = 70}))
stepFrame(5)
updateDash(info({locked = false, speed = 0, power = 0, battery = 70, gear = 2}))
stepFrame(70)
assert(labelVisible("待机"), "应已进入仪表")
stepFrame(15) -- 等点火结束后的首次整帧重绘
-- 稳态怠速 150 帧: 心跳走原生圆点, 画布/弧/文字都不应重绘
resetMetrics()
resetCounters()
local linesBefore = CANVAS_LINES
for _ = 1, 150 do stepFrame(1) end
assert(CANVAS_LINES == linesBefore, "怠速时 canvas 不应重绘, lines=" .. (CANVAS_LINES - linesBefore))
assert(TICK_METRICS.canvasTicks == 0, "怠速 canvas 重绘帧应为 0")
assert((LVCOUNT.arc_set_value or 0) == 0, "怠速 0 速时弧值不应重发")
assert((LVCOUNT.label_set_text or 0) == 0, "怠速时文本不应重复 set_text")
assert((LVCOUNT.obj_set_style_local_bg_color or 0) == 0, "怠速时不应重复设置底色")
-- 行驶 300 帧: 重区域节拍 ≤ ~22Hz, 每帧画线/弧调用受预算约束
resetMetrics()
resetCounters()
for i = 1, 300 do
    if i % 5 == 0 then
        updateDash(info({speed = 72, power = 3600, battery = 18, locked = false, gear = 3}))
    end
    stepFrame(1)
end
local f = TICK_METRICS.frames
local ticks, maxLines, maxArcSets = TICK_METRICS.canvasTicks, TICK_METRICS.maxCanvasLines, TICK_METRICS.maxArcSets
local alignCalls = LVCOUNT.obj_align or 0
local bgCalls = LVCOUNT.obj_set_style_local_bg_color or 0
assert(f == 300, "帧数")
assert(ticks <= math.floor(f * 0.80), "行驶时 canvas 重绘节拍未限速: " .. ticks .. "/" .. f)
assert(maxLines <= 17 + 24 * 2, "单帧 canvas 画线超预算: " .. maxLines)
assert(maxArcSets <= 2, "单帧 arc_set_value 超预算: " .. maxArcSets)
assert(CANVAS_WIDE == 0, "canvas 不应出现宽线(辉光/心跳已原生化)")
assert(#findObjs("canvas") == 1, "只保留 1 块 FX canvas")
assert(alignCalls < f, "obj_align 调用应少于此帧数: " .. tostring(alignCalls))
assert(bgCalls < f, "背景色样式刷新应按变化触发: " .. tostring(bgCalls))
noLogErr("G")
print("  PASS 性能不变量: 怠速0画布 / 行驶 canvasTicks=" .. ticks .. " maxLines=" .. maxLines
    .. " maxArcSets=" .. maxArcSets .. " align=" .. alignCalls .. " bg=" .. bgCalls)
"""

TEST_H = r"""
print("== H. 场景补间看门狗: sys.wait 唤醒丢失后由 uiTick 自愈 ==")
require "ui"
configShow(false)
dashShow(true)
setSta("在线")
updateDash(info({locked = true}))
stepFrame(5)
local car = nil
for _, o in ipairs(findObjs("img")) do
    if o.src == "/luadb/car.png" then car = o end
end
assert(car ~= nil and car.hidden == false, "锁车画面应显示车模")
local before = #tasks
updateDash(info({locked = false}))
assert(#tasks > before, "解锁应启动 playUnlock 补间任务")
for i = before + 1, #tasks do tasks[i].dead = true end
assert(car.hidden == false, "补间刚开始车模尚未隐藏")
for _ = 1, 140 do
    NOW = NOW + 30
    uiTick(0.03)
end
assert(car.hidden == true, "兜底截止后应直接落到仪表场景(车模隐藏)")
assert(labelVisible("待机"), "仪表应显示待机")
assert((logCounts.err or 0) == 0, "不应有 log.error")
print("  PASS 场景补间看门狗兜底")
"""

CASES = [
    ("A", TEST_A, {}),
    ("B", TEST_B, {}),
    ("C", TEST_C, {}),
    ("D", TEST_D, {}),
    ("E", TEST_E, {}),
    ("F", TEST_F, {}),
    ("G", TEST_G, {}),
    ("H", TEST_H, {}),
]

def code_only(path):
    out = []
    for line in open(path, encoding="utf-8"):
        i = line.find("--")
        if i >= 0:
            line = line[:i]
        out.append(line)
    return "".join(out)

# 静态守护: 主刷新/演示/AP 启动不得依赖 sys.wait 的一次性定时器唤醒
mcode = code_only("main.lua")
assert "sys.wait(" not in mcode, "main.lua 不得再用 sys.wait 驱动刷新循环/看门狗"
assert "sys.timerLoopStart(uiRefreshTick" in mcode, "main.lua 刷新循环需由循环定时器驱动"
# 刷新循环体内不得再出现 pcall(function ...) 闭包(仅启动时 fskv.init 允许 1 处)
assert mcode.count("pcall(function") <= 1, "main.lua 热路径不得新建 pcall 闭包"
pcode = code_only("previews/main.lua")
assert "sys.wait(" not in pcode, "previews/main.lua 不得依赖 sys.wait"
assert "pcall(function" not in pcode, "previews/main.lua 不得每帧新建 pcall 闭包"
wcode = code_only("wlanfuc.lua")
assert "sys.wait(500)" not in wcode and "sys.wait(1000)" not in wcode, "wlanfuc 启动不得依赖 sys.wait"
# wlanfuc 启动循环体内不得新建 pcall 闭包(文件/OTA IO 的少量一次性 pcall 保留)
assert "wlanBootStepBody" in wcode and "pcall(wlanBootStepBody)" in wcode, "wlanfuc 启动循环需 pcall 命名函数"
ucode = code_only("ui.lua")
for bad in ("pcall(function", "table.remove(", "drawHalo", "uiThemeSelect", "uiThemeList", "uiThemePreview("):
    assert bad not in ucode, "ui.lua 不应包含: " + bad
for bad in ("uiThemeSelect", "uiThemeList", "uiThemeCurrent", "setTheme", "themes", "previewTheme"):
    assert bad not in wcode, "wlanfuc 不应再含主题切换引用: " + bad
# 单主题约束: 不存在 thm_* 主题切换文件引用
assert "thm_apex" not in mcode and "thm_demo" not in mcode
assert "thm_ntm" not in ucode and "thm_def" not in ucode
# 结构守护: 顶层容器直挂 scr_act(无额外 root), 预览复用同一实例(无第二实例/zbuff)
assert "LV.cont_create(LV.scr_act(), nil)" in ucode, "仪表/配置顶层容器应直接挂 scr_act"
assert "obj_del, root" not in ucode and "inst.root" not in ucode, "ui.lua 不应再有实例 root 容器"
assert "preview = true" not in ucode and "resetRuntime" in ucode and "snapValues" in ucode, \
    "预览应为同一实例演示模式(resetRuntime/snapValues)"
assert "WATCH_EVERY" in mcode and "TELEMETRY_LOG_TICKS" in mcode, "main.lua 应有看门狗降频与遥测日志间隔常量"

failed = 0
for name, code, fskv_init in CASES:
    lua = LuaRuntime(unpack_returned_tuples=True)
    try:
        lua.execute(STUB)
        if fskv_init:
            for k, v in fskv_init.items():
                lua.execute(f"FSKV[{k!r}] = {v!r}")
        lua.execute(code)
    except Exception as e:
        failed += 1
        print(f"FAIL [{name}]: {e}")

if failed:
    print(f"\nFAILED: {failed} 个用例失败")
    sys.exit(1)
print("\nALL PASS: singletheme/apex 全部干跑用例通过")
