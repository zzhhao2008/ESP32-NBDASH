"""multitheme 干跑测试（lupa + LVGL 桩，不需要固件）。

覆盖：
  A. 默认主题(def) 启动 + 全局 UI 接口转发 + 配置页/仪表盘切换
  B. 主题热切换（def → ntm → apex）+ fskv 持久化 + 配色/图片能力兜底 + 页面状态恢复
  C. 一键预览（四套主题各跑完整 34s 虚拟时间轴 + 手动停止 + 当前主题同款预览）
  D. 开机读取已保存配置 / UI_THEME_FORCE 覆盖 / 未知 id 回退默认
  E. previews/main.lua 离线演示入口连续运行 2 轮
  F. wlanfuc.lua 主题 HTTP 接口（/themes /setTheme /previewTheme /info）
运行: python previews/_dryrun.py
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
    if name == "ui" or name == "thm_ntm" or name == "thm_apex" or name == "thm_def" or name == "thm_pure" or name == "thm_demo" then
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
        if uiTick then uiTick(0.03) end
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
"""

TEST_A = r"""
print("== A. 默认主题(def) 启动 + UI 接口转发 ==")
require "ui"
assert(uiThemeCurrent() == "def", "无配置应默认 def, got " .. tostring(uiThemeCurrent()))
assert(LOADED.thm_def ~= nil and LOADED.thm_ntm == nil and LOADED.thm_apex == nil,
    "只应 require 当前主题 thm_def")
assert(type(setSta) == "function" and type(updateDash) == "function" and type(uiTick) == "function"
    and type(configShow) == "function" and type(uiThemeSelect) == "function"
    and type(uiThemePreview) == "function" and type(uiThemeList) == "function", "全局 API 齐全")
assert(countObjs("cont") >= 3, "默认主题应创建容器/控件")
local list = uiThemeList()
assert(#list == 4 and list[1].id == "ntm" and list[2].id == "apex" and list[3].id == "def" and list[4].id == "pure", "主题列表顺序")
assert(list[3].current == true and list[3].colors == true and list[3].images == true, "def 元数据")
assert(list[1].colors == false and list[1].images == false, "NTM 固定配色元数据")
assert(list[4].colors == false and list[4].images == false and list[4].name == "纯净", "PURE 固定配色元数据")

-- 配置页显隐 + 状态
configShow(true)
assert(cfgVisible() == true and dashVisible() == false, "configShow(true) 互斥")
setCfgSta("等待手机配置")
refreshCfg()
assert(QRCOUNT >= 2, "配置页应创建两个二维码, got " .. tostring(QRCOUNT))
configShow(false)
dashShow(true)
assert(dashVisible() == true and cfgVisible() == false, "dashShow(true) 互斥")
setSta("在线")
setSta("连接 车机")
updateDash(info({ speed = 32, power = 520, battery = 66 }))
stepFrame(10)
-- 锁车场景动画（默认主题有 sys.wait 任务）
updateDash(info({ locked = true, gear = 0 }))
stepFrame(40)
updateDash(info({ locked = false, speed = 58, power = 2400, battery = 18 }))
stepFrame(80)
dashClear("离线, 自动重连中…")
stepFrame(10)
noLogErr("A")
print("  PASS 默认主题启动/转发/场景/离线, 对象数=" .. #OBJS)
"""

TEST_B = r"""
print("== B. 主题热切换 + 持久化 + 能力兜底 ==")
require "ui"
configShow(true)
setCfgSta("配置状态缓存")
-- 1) def → ntm
local ok, msg = uiThemeSelect("ntm")
assert(ok == true, "切换 ntm 失败: " .. tostring(msg))
assert(uiThemeCurrent() == "ntm" and FSKV.ui_theme == "ntm", "ntm 已切换并落盘")
assert(cfgVisible() == true and dashVisible() == false, "切换后恢复配置页显隐")
assert(OBJDEL >= 1, "旧主题根容器应被销毁")
-- NTM 固定配色: 不支持自定义配色/图片
local okA, msgA = uiThemeApply({ accent = "ff0000" })
assert(okA == false and tostring(msgA):find("固定配色") ~= nil, "NTM 不支持配色: " .. tostring(msgA))
local cur = uiThemeGet()
assert(cur.red == "ff2a1a" or cur.accent == "ff5f1f", "NTM 配色可读: " .. tostring(cur.red))
local okI, msgI = uiImageSave("car", "data")
assert(okI == false, "NTM 不支持自定义图片")
assert(uiImagePath("car") == "/luadb/car.png" and uiImagePath("bg") == nil, "NTM 图片路径占位")

-- 2) ntm → apex，切到仪表并喂数据
dashShow(true)
updateDash(info({ speed = 40, power = 800, battery = 70 }))
setSta("在线")
local ok2 = uiThemeSelect("apex")
assert(ok2 == true and uiThemeCurrent() == "apex" and FSKV.ui_theme == "apex", "切到 apex")
assert(dashVisible() == true and cfgVisible() == false, "切换后恢复仪表页显隐")
-- APEX 支持配色/图片
local okT, msgT = uiThemeApply({ accent = "ff5a36" })
assert(okT == true, "APEX 配色失败: " .. tostring(msgT))
assert(uiThemeGet().accent == "ff5a36", "APEX 配色更新")
assert(FILES["/ui_theme.json"] ~= nil, "配色落盘")
local okR = uiThemeReset()
assert(okR == true and uiThemeGet().accent == "00c896", "APEX 恢复默认配色")
local png = "\137PNG\r\n\26\n" .. string.rep("A", 64)
local okB, pathB = uiImageSave("bg", png)
assert(okB == true and pathB == "/ui_bg_1.png", "APEX 背景图保存: " .. tostring(pathB))
assert(uiImageInfo().bg.custom == true, "APEX 图片信息")
assert(uiImageReset("bg") == true, "APEX 移除背景图")

-- 3) 未知主题 / 当前主题 / 回到默认
local bad, bmsg = uiThemeSelect("nope")
assert(bad == false and tostring(bmsg):find("未知") ~= nil, "未知主题应拒绝")
assert(uiThemeCurrent() == "apex", "失败不改变当前主题")
local same, smsg = uiThemeSelect("apex")
assert(same == true and tostring(smsg):find("当前已是") ~= nil, "重复选择幂等")
local ok3 = uiThemeSelect("def")
assert(ok3 == true and uiThemeCurrent() == "def" and FSKV.ui_theme == "def", "切回 def")
assert(dashVisible() == true, "def 恢复仪表页")

-- 4) def → pure（固定配色 / 不支持自定义图片）
local ok4, msg4 = uiThemeSelect("pure")
assert(ok4 == true and uiThemeCurrent() == "pure" and FSKV.ui_theme == "pure", "切到 pure: " .. tostring(msg4))
assert(dashVisible() == true and cfgVisible() == false, "pure 恢复仪表页")
local okP1, msgP1 = uiThemeApply({ accent = "ff0000" })
assert(okP1 == false and tostring(msgP1):find("固定配色") ~= nil, "PURE 不支持配色: " .. tostring(msgP1))
local okP2 = uiImageSave("car", "data")
assert(okP2 == false, "PURE 不支持自定义图片")
updateDash(info({ speed = 60, power = 2600, battery = 70 }))
stepFrame(30)
local ok5 = uiThemeSelect("def")
assert(ok5 == true and uiThemeCurrent() == "def" and FSKV.ui_theme == "def", "pure 切回 def")
stepFrame(60)
noLogErr("B")
assert((DOUBLEFREE or 0) == 0, "canvas 删除前未解除 _canvas_gc → zbuff 双重释放")
print("  PASS 热切换/持久化/配色图片能力/页面恢复, obj_del=" .. OBJDEL .. " anim_del=" .. ANIMDEL)
"""

TEST_C = r"""
print("== C. 一键预览: 四套主题完整 34s 虚拟时间轴 ==")
require "ui"
dashShow(true)
updateDash(info({ speed = 25, power = 400, battery = 70 }))
setSta("在线")
local activeBefore = uiThemeCurrent()
for _, id in ipairs({ "ntm", "apex", "def", "pure" }) do
    local taskBefore = #tasks
    local baseN = #OBJS
    local ok, msg = uiThemePreview(id)
    assert(ok == true, "预览 " .. id .. " 启动失败: " .. tostring(msg))
    local st = uiThemePreviewStatus()
    assert(st ~= nil and st.id == id and st.total == 34, "预览状态: " .. id)
    assert(uiThemeCurrent() == activeBefore, "预览不应改变当前主题")
    assert(dashVisible() == true, "预览期间当前主题状态保留")
    local beforeDel = OBJDEL
    local frames = 0
    while uiThemePreviewStatus() ~= nil and frames < 1300 do
        stepFrame(1)
        frames = frames + 1
        -- 3s 进入解锁场景: APEX/默认应立即从锁车画面切到仪表盘(不等补间任务)
        if frames == 115 then
            local seen = {}
            for i = baseN + 1, #OBJS do
                local o = OBJS[i]
                if o.kind == "label" and not o.deleted and o.text ~= "" then
                    local p, vis = o.parent, true
                    while p do
                        if p.hidden then vis = false; break end
                        p = p.parent
                    end
                    if vis then seen[o.text] = true end
                end
            end
            if id == "apex" or id == "def" then
                assert(seen["待机"], "预览 " .. id .. " 3.45s 仍在锁车画面, 未切到仪表盘")
                assert(not seen["已锁车"], "预览 " .. id .. " 锁车层应已隐藏")
            elseif id == "pure" then
                assert(seen["88"] and seen["自检"], "预览 pure 3.45s 应处于点火自检(88/自检)")
                assert(seen["在线"], "预览 pure 应显示连接状态")
            end
        end
    end
    assert(uiThemePreviewStatus() == nil, "预览应自动结束: " .. id)
    assert(OBJDEL > beforeDel, "预览结束应销毁临时根容器: " .. id)
    assert(frames >= 1100 and frames <= 1200, "34s 预览帧数异常: " .. frames)
    assert(#tasks == taskBefore, "预览不应创建补间任务(预览模式应直接切场景): " .. id)
end
noLogErr("C1")

-- 手动停止 + 重复停止 + 最短 5s + 当前主题同款预览
local okP = uiThemePreview("apex", 1) -- 秒数下限 5
assert(okP == true, "启动短预览")
local st = uiThemePreviewStatus()
assert(st and st.total == 5, "预览时长下限 5s")
stepFrame(30)
assert(uiThemePreviewStatus() ~= nil and uiThemePreviewStatus().left <= 5, "预览剩余时间")
local okStop, smsg = uiThemePreviewStop()
assert(okStop == true and uiThemePreviewStatus() == nil, "手动停止预览")
local again, amsg = uiThemePreviewStop()
assert(again == false and tostring(amsg):find("没有预览") ~= nil, "重复停止提示")
-- 当前主题 def 再预览 def（同模块双实例）
local okSame = uiThemePreview("def", 6)
assert(okSame == true and uiThemePreviewStatus().id == "def", "当前主题同款预览")
stepFrame(220)
assert(uiThemePreviewStatus() == nil, "同款预览自动结束")
-- 配置页状态下预览，结束后配置页仍在
configShow(true)
uiThemePreview("ntm", 5)
stepFrame(30)
assert(uiThemePreviewStatus() ~= nil, "配置页上可预览")
stepFrame(170)
assert(uiThemePreviewStatus() == nil and cfgVisible() == true and dashVisible() == false,
    "预览结束恢复配置页")
noLogErr("C2")
assert((DOUBLEFREE or 0) == 0, "预览销毁 canvas 未解除 _canvas_gc → zbuff 双重释放")
print("  PASS 预览四主题全时间轴/停止/同款/配置页恢复, obj_del=" .. OBJDEL .. " anim_free=" .. ANIMFREE .. " anim_del=" .. ANIMDEL)
"""

TEST_D = r"""
print("== D. 开机根据已保存配置 / UI_THEME_FORCE 选择主题 ==")
assert(FSKV.ui_theme == "ntm", "测试预置 ui_theme=ntm")
require "ui"
assert(uiThemeCurrent() == "ntm", "开机应加载已保存的 ntm")
assert(LOADED.thm_ntm ~= nil and LOADED.thm_apex == nil and LOADED.thm_def == nil,
    "只 require 保存的主题 thm_ntm")
noLogErr("D")
print("  PASS 开机读取 fskv ui_theme=ntm")
"""

TEST_D2 = r"""
print("== D2. UI_THEME_FORCE 强制主题优先 / 无效配置回退 ==")
FSKV.ui_theme = "bad_id"
_G.UI_THEME_FORCE = "apex"
require "ui"
assert(uiThemeCurrent() == "apex", "FORCE 应优先于 fskv")
assert(LOADED.thm_apex ~= nil and LOADED.thm_ntm == nil and LOADED.thm_def == nil, "只加载 apex")
noLogErr("D2")
print("  PASS UI_THEME_FORCE 优先")
"""

TEST_E = r"""
print("== E. previews/main.lua 离线演示(2 轮 34s) ==")
assert(loadfile("previews/main.lua"))()
assert(uiThemeCurrent() == "ntm", "previews/main.lua 默认 THEME=ntm")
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
print("== F. wlanfuc 主题 HTTP 接口 ==")
require "ui"
-- main.lua 提供的桩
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
_G.require_orig = require
-- wlanfuc 内部没有 require，直接 loadfile
assert(loadfile("wlanfuc.lua"))()
-- 推进 wlanfuc 初始化(循环定时器状态机)直到 httpsrv.start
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
-- GET /themes
local j = call("GET", "/themes")
assert(j and j.code == 1 and j.data and j.data.current == "def", "/themes 当前主题")
assert(#j.data.themes == 4 and j.data.preview == nil, "/themes 列表")
-- POST /setTheme?id=pure（固定配色主题）
j = call("POST", "/setTheme?id=pure", "")
assert(j.code == 1 and uiThemeCurrent() == "pure", "POST /setTheme pure")
j = call("POST", "/theme", '{"accent":"ff0000"}')
assert(j.code == 0 and tostring(j.msg):find("固定配色") ~= nil, "PURE /theme POST 拒绝")
-- POST /setTheme?id=ntm
j = call("POST", "/setTheme?id=ntm", "")
assert(j.code == 1 and uiThemeCurrent() == "ntm" and j.data.current == "ntm", "POST /setTheme")
assert(FSKV.ui_theme == "ntm", "/setTheme 落盘")
j = call("GET", "/setTheme?id=apex")
assert(j.code == 0 and tostring(j.msg):find("POST") ~= nil, "/setTheme 拒绝 GET")
j = call("POST", "/setTheme?id=nope", "")
assert(j.code == 0, "/setTheme 未知主题")
-- POST /previewTheme
j = call("POST", "/previewTheme?id=apex&sec=5", "")
assert(j.code == 1 and j.data.preview ~= nil and j.data.preview.id == "apex", "启动预览接口")
assert(uiThemePreviewStatus() ~= nil and uiThemePreviewStatus().total == 5, "预览状态同步")
stepFrame(30)
j = call("GET", "/themes")
assert(j.data.preview ~= nil and j.data.preview.left <= 5, "/themes 预览倒计时")
j = call("POST", "/previewTheme?id=stop", "")
assert(j.code == 1 and j.data.preview == nil, "停止预览接口")
-- /theme POST 在 NTM 固定配色下应失败
j = call("POST", "/theme", '{"accent":"ff0000"}')
assert(j.code == 0 and tostring(j.msg):find("固定配色") ~= nil, "NTM /theme POST 拒绝")
-- /info 暴露 theme
j = call("GET", "/info")
assert(j.code == 1 and j.data.theme == "ntm" and j.data.preview == nil, "/info 泄露/缺失 theme")
print("  PASS 主题 HTTP 路由全部通过")
"""

TEST_G = r"""
print("== G. 纯净主题: 原生 arc/LED / 点火扫表 / 超表底功率 / 离线 ==")
require "ui"
assert(uiThemeSelect("pure") == true and uiThemeCurrent() == "pure", "切到 pure")
local function countLive(kind)
    local n = 0
    for _, o in ipairs(OBJS) do
        if o.kind == kind and not o.deleted then
            local p, dead = o, false
            while p do
                if p.deleted then dead = true; break end
                p = p.parent
            end
            if not dead then n = n + 1 end
        end
    end
    return n
end
assert(countLive("led") == 13, "pure 应使用 13 颗 LED(9 刻度 + 心跳 + 3 引导), got " .. countLive("led"))
assert(countLive("canvas") == 0, "pure 不应再创建 canvas, got " .. countLive("canvas"))
assert(countLive("arc") == 3, "pure 应只使用 3 个原生 arc(主弧+辉光+功率), got " .. countLive("arc"))
configShow(false)
dashShow(true)
setSta("在线")
updateDash(info({ speed = 0, power = 0, locked = true }))
stepFrame(5)
-- 解锁 → 点火扫表（0.68s 内显示 88 / 自检）
updateDash(info({ speed = 0, power = 0, locked = false }))
stepFrame(5)
local function labelVisible(txt)
    for i = 1, #OBJS do
        local o = OBJS[i]
        if o.kind == "label" and not o.deleted and o.text == txt then
            local p, vis = o.parent, true
            while p do
                if p.hidden then vis = false; break end
                p = p.parent
            end
            if vis then return true end
        end
    end
    return false
end
assert(labelVisible("88") and labelVisible("自检"), "pure 解锁应进入点火自检")
stepFrame(40)
-- 驱动超过表底 3.0kW（数字按实际显示, 弧饱和）
updateDash(info({ speed = 76, power = 4400, locked = false }))
stepFrame(30)
assert(labelVisible("4.4"), "pure 驱动功率显示实际值 4.4")
-- 回收超过表底 1.0kW
updateDash(info({ speed = 30, power = -1300, locked = false }))
stepFrame(30)
assert(labelVisible("回收") and labelVisible("1.3"), "pure 回收显示 回收 1.3")
-- 离线降级
setSta("断开, 自动重连")
dashClear("离线, 自动重连中…")
stepFrame(10)
assert(labelVisible("--") and labelVisible("离线 · 重连中"), "pure 离线应显示 -- 与离线状态")
-- 恢复在线
setSta("在线")
updateDash(info({ speed = 20, power = 500, locked = false }))
stepFrame(20)
assert(labelVisible("在线"), "pure 恢复在线状态")
-- 配置引导页（lazy 创建 / 状态回填 / 显隐互斥）
configShow(true)
assert(cfgVisible() == true and dashVisible() == false, "pure 配置页互斥")
setCfgSta("请短按车上的 P 键", 0xf7b64a)
refreshCfg()
stepFrame(3)
assert(labelVisible("首次配置"), "pure 配置页标题")
configShow(false)
dashShow(true)
setSta("在线")
stepFrame(3)
noLogErr("G")
assert((DOUBLEFREE or 0) == 0, "pure 运行中不应触发 canvas 双重释放")
-- 热切换销毁 pure 实例（canvas 信号回调必须已解除）
assert(uiThemeSelect("def") == true and uiThemeCurrent() == "def")
stepFrame(5)
assert((DOUBLEFREE or 0) == 0, "pure 销毁 canvas 未解除 _canvas_gc → zbuff 双重释放")
print("  PASS 纯净主题 原生 arc/LED 点火/超表底/离线/恢复/销毁")
"""

TEST_H = r"""
print("== H. 场景补间看门狗: sys.wait 唤醒丢失后由 uiTick 自愈 ==")
require "ui"
assert(uiThemeCurrent() == "def", "默认 def")
configShow(false)
dashShow(true)
updateDash(info({ locked = true }))
stepFrame(5)
local function carImg()
    for _, o in ipairs(OBJS) do
        if o.kind == "img" and not o.deleted and o.src == "/luadb/car.png" then return o end
    end
end
local car = carImg()
assert(car ~= nil, "def 应创建车模 img")
assert(car.hidden == false, "锁车画面应显示车模")
-- 解锁 → playUnlock 建 sys.wait 补间任务；把新任务全部标 dead 模拟唤醒消息丢失
local before = #tasks
updateDash(info({ locked = false }))
assert(#tasks > before, "解锁应启动 playUnlock 补间任务")
for i = before + 1, #tasks do tasks[i].dead = true end
assert(car.hidden == false, "补间刚开始车模尚未隐藏")
-- 推过 4000ms 兜底截止时刻(不跑挂起任务，只走 uiTick)
for i = 1, 140 do
    NOW = NOW + 30
    uiTick(0.03)
end
assert(car.hidden == true, "兜底截止后应直接落到仪表场景(车模隐藏)")
assert((logCounts.err or 0) == 0, "不应有 log.error")
print("  PASS 场景补间看门狗兜底(车模隐藏/仪表落位)")
"""

CASES = [
    ("A", TEST_A, {}),
    ("B", TEST_B, {}),
    ("C", TEST_C, {}),
    ("D", TEST_D, {"ui_theme": "ntm"}),
    ("D2", TEST_D2, {"ui_theme": "bad_id"}),
    ("G", TEST_G, {}),
    ("E", TEST_E, {}),
    ("F", TEST_F, {}),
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

# 静态守护: 主刷新/演示/AP 启动不得再依赖 sys.wait 的一次性定时器唤醒
mcode = code_only("main.lua")
assert "sys.wait(" not in mcode, "main.lua 不得再用 sys.wait 驱动刷新循环/看门狗"
assert "sys.timerLoopStart(uiRefreshTick" in mcode, "main.lua 刷新循环需由循环定时器驱动"
assert "sys.wait(" not in code_only("previews/main.lua"), "previews/main.lua 不得依赖 sys.wait"
wcode = code_only("wlanfuc.lua")
assert "sys.wait(500)" not in wcode and "sys.wait(1000)" not in wcode, "wlanfuc 启动不得依赖 sys.wait"

failed = 0
for name, code, fskv_init in CASES:
    lua = LuaRuntime(unpack_returned_tuples=True)
    try:
        lua.execute(STUB)
        if fskv_init:
            # 预置 fskv
            for k, v in fskv_init.items():
                lua.execute(f"FSKV[{k!r}] = {v!r}")
        lua.execute(code)
    except Exception as e:
        failed += 1
        print(f"FAIL [{name}]: {e}")

if failed:
    print(f"\nFAILED: {failed} 个用例失败")
    sys.exit(1)
print("\nALL PASS: multitheme 全部干跑用例通过")
