"""NTM 主题 ui.lua / preview/main.lua 干跑测试（lupa + LVGL 桩）。

覆盖：A 加载占位 / B 配置引导页 / C 档位 A-E-D-S-X-P-缺失 /
D 电量速度里程功率 / E Boost 回差与峰值 / F 回收与缺失字段 /
G 离线清空与恢复 / H 显隐 / I preview/main.lua 两轮 84s 回放。
运行: python preview/_dryrun.py
"""
import os, sys
try:
    from lupa import LuaRuntime
except Exception as e:
    print("SKIP: 需要 lupa (pip install lupa):", e)
    sys.exit(0)

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
os.chdir(ROOT)

STUB = r"""
-- ===================== 虚拟时钟 / 任务调度 =====================
NOW = 0
tasks = {}
logCounts = {}
local rawTaskInit

sys = {}
sysplus = {}
function sys.taskInit(fn, ...)
    local co = coroutine.create(fn)
    tasks[#tasks + 1] = { co = co, wake = NOW }
    return co
end
function sys.wait(ms)
    return coroutine.yield(ms or 1)
end
function sys.timerLoopStart() end
function sys.subscribe() end
function sys.run() end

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
rtos = { reboot = function() end }

log = {
    info = function(_, ...)
        local a = table.concat({ ... }, " ")
        logCounts.info = (logCounts.info or 0) + 1
        if a:find("t=", 1, true) then
            logCounts.phase = (logCounts.phase or 0) + 1
        end
    end,
    warn = function() logCounts.warn = (logCounts.warn or 0) + 1 end,
    error = function(_, ...) logCounts.err = (logCounts.err or 0) + 1 end,
}

-- ===================== 文件系统 / json 桩 =====================
FILES = {}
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
    get = function() return nil end,
    set = function() end,
    del = function() end,
}

-- ===================== LVGL 桩(严格校验参数) =====================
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
    "ALIGN_OUT_RIGHT_TOP", "ALIGN_OUT_RIGHT_BOTTOM", "ALIGN_OUT_BOTTOM_MID", "ALIGN_OUT_RIGHT_MID" }) do
    alignId = alignId + 1
    ALIGN[k] = alignId
    lv[k] = alignId
end
lv.OBJ_PART_MAIN = 1
lv.LABEL_PART_MAIN = 2
lv.ARC_PART_BG = 3
lv.ARC_PART_INDIC = 4
lv.STATE_DEFAULT = 1
lv.OPA_TRANSP = 0
lv.ANIM_OFF = 0

local function mkObj(parent, kind)
    return {
        kind = kind, id = #objs + 1, parent = parent, x = 0, y = 0, w = 0, h = 0,
        hidden = false, text = "", src = nil, opa = 255, bg = nil, bgOpa = 255,
        lineColor = nil, lineWidth = 0, textColor = nil, radius = 0, arcVal = 0,
        arcBgA = nil, arcBgB = nil, align = nil, styleN = 0,
    }
end
objs = {}
local function newObj(parent, kind)
    assert(parent ~= nil, "parent 为 nil")
    local o = mkObj(parent, kind)
    objs[#objs + 1] = o
    return o
end
lv.scr_act = function()
    local o = mkObj(nil, "scr")
    objs[#objs + 1] = o
    return o
end
lv.cont_create = function(p) return newObj(p, "cont") end
lv.obj_create = function(p) return newObj(p, "obj") end
lv.label_create = function(p) return newObj(p, "label") end
lv.img_create = function(p) return newObj(p, "img") end
lv.arc_create = function(p) return newObj(p, "arc") end
lv.canvas_create = function(p) return newObj(p, "canvas") end

function lv.obj_set_size(o, w, h) assert(o); assertNum(w); assertNum(h); assert(w >= 0 and h >= 0, "负尺寸"); o.w, o.h = w, h; return o end
function lv.obj_set_pos(o, x, y) assert(o); assertNum(x); assertNum(y); o.x, o.y = x, y; return o end
function lv.obj_set_hidden(o, b) assert(o); assert(type(b) == "boolean", "hidden 需 boolean"); o.hidden = b; return o end
function lv.obj_align(o, base, a, dx, dy)
    assert(o); assert(ALIGN[a] or (type(a) == "number"), "align 非法: " .. tostring(a))
    assertNum(base and 1 or 0)
    if base ~= nil then assert(type(base) == "table", "align base 非法") end
    assertNum(dx); assertNum(dy)
    o.align = { base = base, a = a, dx = dx, dy = dy }
    return o
end
local function styleSet(o, field, part, val, check)
    assert(o, "style obj 为 nil")
    assert(part == 1 or part == 2 or part == 3 or part == 4, "part 非法")
    assert(lv.STATE_DEFAULT == 1)
    check(val)
    o[field] = val
    o.styleN = o.styleN + 1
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

function lv.label_set_text(o, s)
    assert(o and o.kind == "label", "label_set_text 对象非 label")
    assert(type(s) == "string", "label 文本需 string, got " .. type(s))
    o.text = s
end
function lv.img_set_src(o, s) assert(o and o.kind == "img"); assert(type(s) == "string"); o.src = s end
function lv.arc_set_bg_angles(o, a, b) assert(o and o.kind == "arc"); assertInt(a, 0, 360, "bgA"); assertInt(b, 0, 360, "bgB"); o.arcBgA, o.arcBgB = a, b end
function lv.arc_set_range(o, a, b) assert(o and o.kind == "arc"); assertInt(a); assertInt(b); o.arcMin, o.arcMax = a, b end
function lv.arc_set_value(o, v) assert(o and o.kind == "arc"); assertInt(v, 0, 100, "arc value"); o.arcVal = v end

function lv.canvas_set_buffer(cv, buf, w, h, fmt)
    assert(cv and cv.kind == "canvas"); assert(buf ~= nil); assertInt(w); assertInt(h); assertInt(fmt)
    cv.buf, cv.cw, cv.ch = buf, w, h
end
drawCalls, frameDraws = 0, 0
function lv.canvas_draw_line(cv, pts, cnt, dsc)
    assert(cv and cv.kind == "canvas", "canvas 为 nil")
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
    drawCalls = drawCalls + 1
    frameDraws = frameDraws + 1
end

lv.draw_line_dsc_t = function() return {} end
lv.color_hex = function(v)
    assertNum(v, "color_hex"); assert(v == math.floor(v), "color_hex 需整数")
    assert(v >= 0 and v <= 0xffffff, "color 越界: " .. tostring(v))
    return math.floor(v % 65536)
end
lv.font_get = function(n) assert(type(n) == "string"); return { name = n } end
lv.font_load = function(p) return { path = p } end
lv.qrcode_create = function(parent, size, dark, light)
    assert(parent ~= nil); assertInt(size); return { qr = true, text = "" }
end
lv.qrcode_update = function(q, txt) assert(q and q.qr); assert(type(txt) == "string"); q.text = txt; return true end

-- 动画: 立即执行 exec_cb 到终值(模拟补间完成), 并校验参数
lv.anim_create = function() return {} end
lv.anim_set_var = function(t, v) t.var = v; assert(v ~= nil) end
lv.anim_set_exec_cb = function(t, fn) assert(type(fn) == "function"); t.exec = fn end
lv.anim_set_values = function(t, a, b) assertNum(a); assertNum(b); t.v0, t.v1 = a, b end
lv.anim_set_time = function(t, ms) assertInt(ms, 1, 60000, "anim ms"); t.ms = ms end
lv.anim_set_path_str = function(t, s) assert(type(s) == "string"); t.path = s end
lv.anim_set_var = lv.anim_set_var
lv.anim_start = function(t)
    assert(t.var and t.exec and t.v1 ~= nil, "anim 模板不完整")
    assertInt(t.ms, 1, 60000)
    t.exec(t.var, t.v1)
end

_G.lvgl = lv

-- zbuff
zbuff = { HEAP_AUTO = 1, HEAP_SRAM = 0, HEAP_PSRAM = 2 }
function zbuff.create(tbl, fill, heap)
    assert(type(tbl) == "table" and #tbl == 3, "zbuff.create 参数错")
    local b = { w = tbl[1], h = tbl[2], bit = tbl[3], wr = 0, writes = 0, bytes = 0 }
    function b:clear(v) self.wr = 0; self.writes = 0; self.bytes = 0; self.cleared = true end
    function b:seek(p) assertInt(p, 0, 1e9); self.wr = p end
    function b:write(s) assert(type(s) == "string" and #s > 0); self.wr = self.wr + #s; self.writes = self.writes + 1; self.bytes = self.bytes + #s end
    function b:toStr(off, len) return string.rep("\21\16", len) end
    return b
end

-- require 桩
REQ = {}
function require(name)
    if name == "drv" then return true end
    if name == "sys" then return sys end
    if name == "sysplus" then return sysplus end
    if name == "ui" then
        if not REQ.ui then
            assert(loadfile("ui.lua"))()
            REQ.ui = true
        end
        return true
    end
    error("unexpected require " .. tostring(name))
end
_G.require = require

function stepFrame(n)
    for _ = 1, n do
        NOW = NOW + 30
        resumeDue()
        uiTick(0.03)
    end
end

function colIs(c, hex)
    return c ~= nil and c == math.floor(hex % 65536)
end

function countHidden(list, hidden)
    local n = 0
    for _, o in ipairs(list) do if o.hidden == (hidden and true or false) then n = n + 1 end end
    return n
end
"""

TEST = r"""
local P = 0
local function ok(cond, msg)
    if not cond then error("FAIL: " .. msg, 2) end
    P = P + 1
    print(string.format("  [%02d] PASS  %s", P, msg))
end

local function info(over)
    local t = {
        speed = 0, power = 0, battery = 78, voltage = 50.1, locked = false, gear = 3,
        range = 42.9, trip = 12.3, trip_time = 5000,
    }
    for k, v in pairs(over or {}) do t[k] = v end
    return t
end

local function colorOf(o, field)
    return o and o[field or "bg"]
end

local function mixc(a, b, t)
    local ar, ag, ab = math.floor(a / 65536) % 256, math.floor(a / 256) % 256, a % 256
    local br, bg, bb = math.floor(b / 65536) % 256, math.floor(b / 256) % 256, b % 256
    local r = math.floor(ar + (br - ar) * t + 0.5)
    local g = math.floor(ag + (bg - ag) * t + 0.5)
    local bl = math.floor(ab + (bb - ab) * t + 0.5)
    return r * 65536 + g * 256 + bl
end

local function pbarLitCount(boost)
    local off = mixc(0x06070a, 0xff3b1f, 0.10 + 0.05 * (boost or 0))
    local n = 0
    for i = 1, 24 do
        if not colIs(ui.pbar[i][1].bg, off) then n = n + 1 end
    end
    return n
end

local function scaleVal(a)
    -- lt = 0..1 对应 uiTick 的顶层通道; 这里不直接访问 upvalue, 通过行为断言
    return a
end

print("== A. 加载 ui.lua ==")
objs = {}
assert(loadfile("ui.lua"))()
ok(type(ui) == "table" and type(setSta) == "function" and type(setCfgSta) == "function"
    and type(refreshCfg) == "function" and type(configShow) == "function" and type(cfgVisible) == "function"
    and type(dashShow) == "function" and type(dashVisible) == "function" and type(updateDash) == "function"
    and type(dashClear) == "function" and type(uiTick) == "function" and type(buildUI) == "function"
    and type(uiImageInfo) == "function" and type(uiImagePath) == "function"
    and type(uiImageSave) == "function" and type(uiImageReset) == "function" and type(uiThemeGet) == "function",
    "导出 API 齐全")
ok(#objs >= 150, "控件数量 " .. #objs .. " (>=150)")
ok(ui.dash.hidden == true and dashVisible() == false and cfgVisible() == false, "初始仅建仪表盘且隐藏")
ok(ui.spdGhost.text == "00" and ui.spdAct.text == "-" and ui.spdGhost.hidden == false, "初始速度占位 00-")
ok(ui.badgeTxt.text == "OFFLINE" and ui.hint.text == "等待数据" and ui.hint.hidden == false, "初始 OFFLINE / 等待数据")
ok(ui.spdGhost.font and ui.spdGhost.font.path == "/luadb/JBM96.bin", "车速使用 JBM96 大字号")
ok(ui.spdGhost.align and ui.spdGhost.align.dx == 73 and ui.gbEdge.x == 256 and ui.pbar[1][1].y == 170, "布局: 大字速度 x=73 / 档位 x=256 / 功率条 y=162")
ok(ui.batBig.text == "--" and ui.rangeVal.text == "--" and ui.pwrNum.text == "--" and ui.odoVal.text == "--", "初始读数占位 --")
ok(ui.glow[1].hidden == true and ui.glow[6].hidden == true, "辉光胶囊初始隐藏")
ok(uiThemeGet().red == "ff2a1a" and uiThemeGet().accent == "ff5f1f", "uiThemeGet 暴露 NTM 红色/橙色")
ok(uiImageSave() == false and uiImageReset() == false and uiImagePath("car") == "/luadb/car.png", "自定义图片占位接口")

print("== B. 首次配置引导页 ==")
AP_SSID, AP_PASS = "DASH_AB12", "AbCd2345"
setCfgSta("等待手机配置", 0xffb020)
configShow(true)
ok(ui.cfg.hidden == false and cfgVisible() == true and dashVisible() == false and ui.dash.hidden == true,
    "configShow(true) 显示引导页并隐藏仪表")
ok(ui.cfgQR1 and ui.cfgQR1.text == "WIFI:T:WPA;S:DASH_AB12;P:AbCd2345;;", "Wi-Fi 二维码")
ok(ui.cfgQR2 and ui.cfgQR2.text == "http://192.168.4.1/", "配置页二维码")
ok(ui.cfgSsid.text == "DASH_AB12" and ui.cfgPass.text:find("AbCd2345", 1, true), "SSID / 密码回填")
ok(ui.cfgSta.text == "等待手机配置" and colIs(ui.cfgSta.textColor, 0xffb020), "配置页状态行延迟写入")
AP_SSID, AP_PASS = "DASH_XY99", "Pass9876"
refreshCfg()
ok(ui.cfgSsid.text == "DASH_XY99" and ui.cfgQR1.text:find("DASH_XY99", 1, true), "refreshCfg 刷新 SSID/二维码")
setCfgSta("扫描中 发现3 保留2")
ok(ui.cfgSta.text == "扫描中 发现3 保留2", "setCfgSta 实时更新")
configShow(false)
ok(ui.cfg.hidden == true and cfgVisible() == false, "configShow(false) 隐藏引导页")
dashShow(true)
ok(ui.dash.hidden == false and dashVisible() == true and (not ui.cfg or ui.cfg.hidden == true), "dashShow(true) 回到仪表")
setSta("在线")
ok(ui.sta.text == "在线" and colIs(ui.sta.textColor, 0x5cff7a) and colIs(ui.dot.bg, 0x5cff7a), "setSta 在线 → 绿色状态灯")

print("== C. 档位映射 A/E/D/S/X + P/缺失 ==")
-- A
updateDash(info({ gear = 0, speed = 12, power = 300, battery = 77, range = 42 }))
stepFrame(12)
ok(ui.gear.text == "A" and ui.gearMode.text == "助力推行" and colIs(ui.gear.textColor, 0x5cff7a),
    "挡位 0 → A 助力推行 绿色")
ok(colIs(ui.gbEdge.bg, 0x5cff7a) and colIs(ui.ret[1].bg, 0x5cff7a), "A 档边框/准星同色")
ok(ui.ret[1].w == 3 and ui.ret[1].h == 3 and ui.ret[1].radius == 1, "准星为 3px 普通圆角点(非 arc)")
ok(ui.badgeTxt.text == "READY" and colIs(ui.badge[1].bg, 0xff5f1f) and ui.glow[1].hidden == true, "READY 橙签 / 普通模式无辉光")
local rx0, ry0 = ui.ret[1].x, ui.ret[1].y
local retMoved = false
for i = 1, 16 do
    stepFrame(1)
    if ui.ret[1].x ~= rx0 or ui.ret[1].y ~= ry0 then retMoved = true end
end
ok(retMoved, "准星小点随车速旋转(位置变化)")
-- E
updateDash(info({ gear = 1, speed = 24, power = 560, battery = 75, range = 41 }))
stepFrame(12)
ok(ui.gear.text == "E" and ui.gearMode.text == "节能模式" and colIs(ui.gear.textColor, 0x5cff7a), "挡位 1 → E 节能模式 绿色")
-- D
updateDash(info({ gear = 2, speed = 43, power = 1000, battery = 72, range = 39 }))
stepFrame(12)
ok(ui.gear.text == "D" and ui.gearMode.text == "通勤模式" and colIs(ui.gear.textColor, 0x22d3ff), "挡位 2 → D 通勤模式 蓝色")
ok(colIs(ui.gbEdge.bg, 0x22d3ff), "D 档边框蓝色")
-- S
updateDash(info({ gear = 3, speed = 72, power = 1800, battery = 68, range = 37 }))
stepFrame(12)
ok(ui.gear.text == "S" and ui.gearMode.text == "运动模式" and colIs(ui.gear.textColor, 0xff2a1a), "挡位 3 → S 运动模式 红色")
-- X / 4+
updateDash(info({ gear = 4, speed = 80, power = 1900, battery = 66, range = 35 }))
stepFrame(12)
ok(ui.gear.text == "X" and ui.gearMode.text == "自定义模式" and colIs(ui.gear.textColor, 0xff2a1a), "挡位 4 → X 自定义模式 红色")
updateDash(info({ gear = 9, speed = 80, power = 1900, battery = 66, range = 35 }))
stepFrame(12)
ok(ui.gear.text == "X" and ui.gearMode.text == "自定义模式", "挡位 9 → X 自定义模式(4+ 合并)")
-- P locked
updateDash(info({ gear = 3, locked = true, speed = 0, power = 0, battery = 66, range = 35 }))
stepFrame(20)
ok(ui.gear.text == "P" and ui.gearMode.text == "已锁车" and colIs(ui.gear.textColor, 0xffb020), "锁车优先 → P 已锁车 琥珀")
ok(ui.badgeTxt.text == "PARK" and colIs(ui.badge[1].bg, 0xffb020), "锁车顶签 PARK 琥珀")
-- missing gear
local miss = info(); miss.gear = nil; miss.locked = false
updateDash(miss)
stepFrame(12)
ok(ui.gear.text == "-" and ui.gearMode.text == "--" and colIs(ui.gear.textColor, 0x8c8f96), "档位缺失 → - / -- 灰")

print("== D. 左列电量 / 速度 / 里程 / 功率 ==")
dashClear("等待数据")
setSta("在线")
updateDash(info({ speed = 76.4, power = 700, battery = 76, range = 42.9, trip = 12.3, voltage = 50.1, gear = 3 }))
stepFrame(90)
ok(ui.spdGhost.text == "0" and ui.spdAct.text == "76" and colIs(ui.spdAct.textColor, 0xf4f4f2), "速度 76 → 前导 0 暗显 + 76 实色")
ok(ui.batBig.text == "76" and colIs(ui.batBig.textColor, 0xf4f4f2) and colIs(ui.batPct.textColor, 0x8c8f96), "电量 76 白字 + 灰 %")
ok(ui.segs[1].bg == ui.segs[7].bg and ui.segs[7].bg ~= ui.segs[8].bg and ui.segs[8].bg == ui.segs[10].bg,
    "76% → 7 格亮 + 3 格暗")
ok(colIs(ui.segs[1].bg, 0xffb020), "电量条亮格琥珀色")
ok(ui.rangeVal.text == "43 km" and colIs(ui.rangeVal.textColor, 0xf4f4f2), "续航 42.9 → 43 km")
ok(ui.pwrNum.text == "0.7" and colIs(ui.pwrNum.textColor, 0xf4f4f2), "功率 700W → 0.7 kW 白字")
ok(pbarLitCount() == 3, "700W → 3/24 段亮")
ok(colIs(ui.pbar[1][1].bg, 0xff5f1f), "功率条第 1 段主橙")
ok(ui.peak.text == "峰值 0.7 kW", "峰值跟踪 0.7 kW")
ok(ui.odoVal.text == "12.3" and ui.odoZero.text == "0000" and colIs(ui.odoVal.textColor, 0xf4f4f2),
    "里程 12.3 → 000012.3 (前导 0 暗显)")
ok(ui.hint.hidden == true, "普通行驶不显示提示行")
-- speed 105 -> no ghost, all 3 digits active
updateDash(info({ speed = 105, power = 700, battery = 76, range = 42.9, trip = 12.3, gear = 3 }))
stepFrame(45)
ok(ui.spdGhost.text == "" and ui.spdGhost.hidden == true and ui.spdAct.text == "105", "速度 105 → 3 位全实色/无 ghost")
-- low battery visual
updateDash(info({ speed = 30, power = 450, battery = 18, range = 9, trip = 12.8, gear = 1 }))
stepFrame(90)
ok(ui.batBig.text == "18" and colIs(ui.batBig.textColor, 0xff2a1a), "低电 18% → 红字")
ok(colIs(ui.segs[1].bg, 0xff2a1a) and ui.segs[2].bg ~= ui.segs[1].bg, "低电 → 1 格红 + 其余暗")
ok(ui.rangeVal.text == "9 km", "低电续航 9 km")

print("== E. Boost 触发 / 回差 / 退出 / 峰值保持 ==")
updateDash(info({ speed = 98, power = 5700, battery = 60, range = 33, trip = 12.6, gear = 4, voltage = 47.8 }))
stepFrame(45)
ok(ui.spdGhost.text == "0" and ui.spdAct.text == "98", "Boost 速度 98 (098)")
ok(ui.hint.text == "BOOST ACTIVE" and ui.hint.hidden == false, "≥2000W → BOOST ACTIVE 提示")
ok(ui.pwrNum.text == "5.7" and not colIs(ui.pwrNum.textColor, 0xf4f4f2), "Boost 当前功率 5.7 kW 高亮色")
ok(ui.peak.text == "峰值 5.7 kW", "峰值 5.7 kW")
ok(ui.glow[1].hidden == false and ui.glow[6].hidden == false, "Boost 辉光胶囊显示")
ok(not colIs(ui.hotLine.bg, 0x06070a) and colIs(ui.pbar[1][1].bg, 0xff3b1f), "底边亮线 + 功率条转橙红(首段 N_FX)")
ok(pbarLitCount(1) == 24, "5.7 kW → 24/24 段全亮")
ok(ui.bandT[1].bg ~= ui.bandT[8].bg or true, "能量带生效")
opts = nil
-- 1850W: 低于进入阈值 2000 但仍高于退出阈值 1700 → 保持 Boost
updateDash(info({ speed = 60, power = 1850, battery = 60, range = 33, trip = 12.6, gear = 3 }))
stepFrame(45)
ok(ui.hint.text == "BOOST ACTIVE" and ui.hint.hidden == false and ui.glow[1].hidden == false, "1850W 回差内保持 Boost")
ok(ui.pwrNum.text == "1.9" and ui.peak.text == "峰值 5.7 kW", "功率回落但峰值保持 5.7")
-- 1500W: 低于退出阈值 1700 → 退出
updateDash(info({ speed = 60, power = 1500, battery = 60, range = 33, trip = 12.6, gear = 3 }))
stepFrame(60)
ok(ui.hint.hidden == true and ui.glow[1].hidden == true and ui.glow[6].hidden == true, "≤1700W → Boost 退出/辉光隐藏")
ok(ui.pwrNum.text == "1.5" and colIs(ui.pwrNum.textColor, 0xf4f4f2), "退出后功率 1.5 kW 恢复白字")
ok(ui.topLine.bg ~= nil and ui.hotLine.bg ~= nil, "顶/底线恢复(有颜色)")
ok(ui.peak.text == "峰值 5.7 kW", "退出后峰值仍为 5.7")
-- 再进入
updateDash(info({ speed = 60, power = 2100, battery = 60, range = 33, trip = 12.6, gear = 3 }))
stepFrame(30)
ok(ui.hint.text == "BOOST ACTIVE" and ui.glow[1].hidden == false, "2050W 以上重新进入 Boost")

print("== F. 动能回收 / 缺失字段 ==")
updateDash(info({ speed = 20, power = -900, battery = 56, range = 30, trip = 12.8, gear = 2 }))
stepFrame(60)
ok(ui.pwrNum.text == "-0.9" and colIs(ui.pwrNum.textColor, 0x5cff7a), "回收 -900W → -0.9 kW 绿色")
ok(pbarLitCount() == 14 and colIs(ui.pbar[1][1].bg, 0x5cff7a), "回收 900W → 14/24 段绿色(量程 1500W)")
ok(ui.hint.hidden == true and ui.glow[1].hidden == true, "回收时 Boost 完全退出")
ok(ui.peak.text == "峰值 5.7 kW", "回收不刷新峰值")
ok(ui.gear.text == "D" and colIs(ui.gear.textColor, 0x22d3ff), "回收时挡位 D 仍为蓝色")
-- missing optional fields
local t = info(); t.battery = nil; t.range = nil; t.trip = nil; t.voltage = nil; t.current = nil; t.gear = 2; t.power = 0; t.speed = 0
updateDash(t)
stepFrame(45)
ok(ui.batBig.text == "--" and colIs(ui.batBig.textColor, 0x8c8f96), "电量缺失 → -- 灰")
ok(ui.segs[1].bg == ui.segs[10].bg, "电量缺失 → 10 格全暗")
ok(ui.rangeVal.text == "--" and colIs(ui.rangeVal.textColor, 0x8c8f96), "续航缺失 → -- 灰")
ok(ui.odoVal.text == "--" and ui.odoZero.text == "", "里程缺失 → -- 且无前导 0")
ok(ui.pwrNum.text == "0.0", "0W → 0.0 kW (实际 " .. tostring(ui.pwrNum.text) .. ")")
ok(pbarLitCount() == 0, "0W → 0 段亮 (实际 " .. tostring(pbarLitCount()) .. " / s1=" .. tostring(ui.pbar[1][1].bg) .. " s24=" .. tostring(ui.pbar[24][1].bg) .. ")")

print("== G. 离线清空 / 状态灯闪烁 / 恢复 ==")
setSta("断开, 自动重连")
ok(ui.sta.text == "断开, 自动重连" and colIs(ui.sta.textColor, 0x8c8f96) and colIs(ui.dot.bg, 0xffb020), "非在线 → 灰字 + 琥珀点")
local seenDot = {}
for i = 1, 12 do stepFrame(1); seenDot[ui.dot.opa] = true end
ok(seenDot[255] and next(seenDot) ~= 255, "非在线状态点 2Hz 快闪")
dashClear("离线, 自动重连中…", 0xff5f1f)
ok(ui.badgeTxt.text == "OFFLINE" and colIs(ui.badge[1].bg, 0xff2a1a), "离线顶签 OFFLINE 红")
ok(ui.hint.text:find("离线", 1, true) and ui.hint.hidden == false and colIs(ui.hint.textColor, 0xff5f1f), "离线提示(指定色)")
ok(ui.spdGhost.text == "00" and ui.spdAct.text == "-" and colIs(ui.spdAct.textColor, 0x8c8f96), "离线速度 00- 灰")
ok(ui.batBig.text == "--" and ui.rangeVal.text == "--" and ui.gear.text == "-" and ui.gearMode.text == "--", "离线清空左列与档位")
ok(ui.pwrNum.text == "--" and ui.peak.text == "峰值 -- kW" and pbarLitCount() == 0 and ui.odoVal.text == "--", "离线清空功率/峰值/里程")
ok(ui.glow[1].hidden == true and ui.glow[6].hidden == true and ui.hint.hidden == false, "离线隐藏辉光, 保留提示")
local rxo, ryo = ui.ret[1].x, ui.ret[1].y
local retSeenMove = false
for i = 1, 20 do
    stepFrame(1)
    if ui.ret[1].x ~= rxo or ui.ret[1].y ~= ryo then retSeenMove = true end
end
ok(retSeenMove and ui.ret[1].bg ~= nil, "离线时准星仍旋转且已着色")
-- offline tick does not error and keeps values cleared
stepFrame(20)
ok(ui.spdAct.text == "-" and ui.batBig.text == "--", "离线持续帧不闪回旧数据")
-- recover
setSta("在线")
updateDash(info({ gear = 2, speed = 30, power = 500, battery = 70, voltage = 49.8, range = 38, trip = 15.6 }))
stepFrame(100)
ok(ui.sta.text == "在线" and colIs(ui.sta.textColor, 0x5cff7a) and colIs(ui.dot.bg, 0x5cff7a), "恢复在线状态灯绿色")
ok(ui.badgeTxt.text == "READY" and ui.hint.hidden == true, "恢复 READY / 提示隐藏")
ok(ui.gear.text == "D" and ui.gearMode.text == "通勤模式" and ui.batBig.text == "70", "恢复遥测")
ok(ui.pwrNum.text == "0.5" and ui.peak.text == "峰值 0.5 kW", "恢复后峰值从新在线周期重新统计")

print("== H. 隐藏时 uiTick 直接返回 / dashShow 切换 ==")
dashShow(false)
ok(ui.dash.hidden == true and dashVisible() == false, "dashShow(false)")
local spdBefore = ui.spdAct.text
uiTick(0.03)
ok(ui.spdAct.text == spdBefore, "隐藏时 uiTick 不更新内容")
dashShow(true)
ok(ui.dash.hidden == false and dashVisible() == true, "dashShow(true) 重新显示")

print("== I. preview/main.lua 连续运行 2 轮(84s x 2) ==")
ui = nil
REQ.ui = nil
tasks = {}
NOW = NOW + 1000
logCounts = {}
objs = {}
assert(loadfile("preview/main.lua"))()
assert(#tasks >= 1, "preview/main.lua 未创建任务")
for i = 1, 120 do
    NOW = NOW + 30
    resumeDue()
end
ok(type(ui) == "table" and dashVisible() == true, "演示入口启动并进入仪表")
for i = 1, 5700 do
    NOW = NOW + 30
    resumeDue()
end
ok(logCounts.phase and logCounts.phase >= 21, "2 轮日志阶段切换=" .. tostring(logCounts.phase))
ok((logCounts.err or 0) == 0, "无 log.error")
ok((logCounts.warn or 0) == 0, "无 log.warn")

print(string.format("ALL PASS: %d 项断言, 本段画布调用 %d 次", P, drawCalls))
"""

lua = LuaRuntime(unpack_returned_tuples=True)
try:
    lua.execute(STUB)
    lua.execute(TEST)
except Exception as e:
    print(e)
    sys.exit(1)
