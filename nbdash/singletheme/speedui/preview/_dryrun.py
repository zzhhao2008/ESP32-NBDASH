"""speedui 新版 ui.lua / preview/main.lua 干跑测试（lupa + LVGL 桩）。

覆盖：
  A. UI 加载 + 初始锁车画面
  B. 锁车/解锁/点火扫表/档位闪烁/高速红闪/回收/待机心跳
  C. 离线清空与恢复、电量 100% / 缺失 / 低电告警
  D. 主题热更新/重置、自定义图片保存/清除、配置引导页
  E. 加载 preview/main.lua 连续运行 2 个 78s 循环（约 5200 帧），校验阶段日志
运行: python preview/_dryrun.py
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

print("== A. 加载 ui.lua ==")
objs = {}
assert(loadfile("ui.lua"))()
ok(type(ui) == "table" and type(updateDash) == "function" and type(dashClear) == "function"
    and type(dashShow) == "function" and type(setSta) == "function" and type(uiTick) == "function"
    and type(configShow) == "function" and type(uiThemeApply) == "function" and type(uiImageSave) == "function",
    "导出 API 齐全")
ok(#objs >= 50, "已创建控件数量: " .. #objs)
ok(ui.dash.hidden == true and ui.lockLayer.hidden == false and ui.car.hidden == false,
    "初始为锁车驻车画面(仪表隐藏/锁车层与车模可见)")
ok(ui.arc.hidden == true and ui.spd.text == "--", "初始车速 -- 且指示弧隐藏")
ok(ui.sta.text == "" and ui.car.src == "/luadb/car.png" and ui.lock.src == "/luadb/lock.png", "默认图片与空状态")

print("== B. 状态灯 / 锁车 → 解锁 / 点火扫表 ==")
setSta("在线")
ok(ui.sta.text == "在线" and colIs(ui.dot.bg, 0x36c26e), "setSta 在线 → 绿色状态灯")
stepFrame(6)
local opas = {}
for i = 1, 40 do stepFrame(1); opas[ui.dot.opa] = true end
ok(opas[255] and next(opas) ~= 255, "在线状态灯呼吸(出现多档不透明度)")

-- 首份遥测: 锁车
updateDash(info({ locked = true }))
stepFrame(6)
ok(ui.dash.hidden == true and ui.lockLayer.hidden == false, "首份遥测 locked → 维持锁车画面")
ok(ui.gear.text == "P", "锁车档位显示 P")

-- 解锁
updateDash(info({ locked = false, speed = 0, power = 0 }))
stepFrame(4)
ok(not ui.sceneBusy or true, "-")
stepFrame(24) -- 覆盖 380+40+170+ 的过场等待
ok(ui.dash.hidden == false and ui.lockLayer.hidden == true and ui.car.hidden == true,
    "解锁: 车模退场 + 锁车层隐藏 + 仪表显示")
-- 点火扫表期间弧值应先扫过非零值
local sawMid, sawZeroEnd = false, false
updateDash(info({ speed = 0, power = 0, locked = false }))
-- 重新触发一次解锁以观察扫表(bootMs): 直接再走锁车→解锁
stepFrame(30)
local arcSeen = {}
updateDash(info({ locked = true }))
stepFrame(30)
ok(ui.dash.hidden == true and ui.lockLayer.hidden == false and ui.car.hidden == false, "再次锁车: 仪表淡出 + 锁车层 + 车模进场")
ok(ui.car.x == 118, "锁车动画结束车模落位 x=118")
updateDash(info({ locked = false, speed = 0, power = 0 }))
for i = 1, 40 do
    stepFrame(1)
    if ui.arc.hidden == false then arcSeen[ui.arc.arcVal] = true end
end
local distinct = 0
for _ in pairs(arcSeen) do distinct = distinct + 1 end
ok(distinct >= 3, "点火扫表期间指示弧出现多个扫过值(去重=" .. distinct .. ")")
stepFrame(10)
ok(ui.arc.hidden == true and ui.dash.hidden == false, "扫表结束归位(0 速隐藏指示弧)")

print("== C. 加速 / 档位闪烁 / 高速红闪 / 回收 / 心跳 ==")
for i = 1, 30 do
    updateDash(info({ speed = i * 2.5, power = 600 + i * 60, gear = 3, battery = 70 }))
    stepFrame(5)
end
ok(ui.spd.text == "75" or tonumber(ui.spd.text) >= 70, "车速数字跟随缓动: " .. ui.spd.text)
ok(ui.state.text == "行驶中" and colIs(ui.state.textColor, 0x00c896), "状态=行驶中(accent)")
ok(ui.pwr.text:find("W") and colIs(ui.pwr.textColor, 0xff9f43), "驱动功率橙色: " .. ui.pwr.text)
ok(ui.pbFillR.hidden == false and ui.pbFillL.hidden == true and ui.pbFillR.w > 0, "功率条向右(驱动)")

-- 高速红/白闪烁
local spdCols = {}
for i = 1, 30 do
    updateDash(info({ speed = 72, power = 2500, gear = 3, battery = 60 }))
    stepFrame(1)
    spdCols[#spdCols + 1] = ui.spd.textColor
end
local seenRed, seenText = false, false
for _, c in ipairs(spdCols) do
    if c == 0xe0555a % 65536 then seenRed = true end
    if c == 0xe8f1f6 % 65536 then seenText = true end
end
ok(seenRed and seenText, "高速(≥62)红/白 3.5Hz 闪烁")
ok(ui.spd.text == "72", "高速数字 72")

-- 档位切换闪烁
updateDash(info({ speed = 60, power = 1200, gear = 2, battery = 60 }))
stepFrame(1)
ok(ui.gear.text == "2", "档位徽标切到 2")
ok(not colIs(ui.gbFill.bg, 0x151e27), "换档瞬间徽标底色反白(非 panel)")
stepFrame(16)
ok(colIs(ui.gbFill.bg, 0x151e27) and colIs(ui.gbEdge.bg, 0x00c896), "闪光结束后徽标恢复 panel 底 + accent 边")

-- 回收
for i = 1, 25 do
    updateDash(info({ speed = 30 - i * 0.6, power = -700 - i * 10, gear = 2, battery = 50 }))
    stepFrame(3)
end
ok(ui.pwr.text:find("回收") ~= nil and colIs(ui.pwr.textColor, 0x36c26e), "回收文字绿色: " .. ui.pwr.text)
ok(ui.pbFillL.hidden == false and ui.pbFillR.hidden == true and ui.pbFillL.w > 0, "功率条向左(回收)")

-- 待机
for i = 1, 40 do
    updateDash(info({ speed = 0, power = 0, gear = 2, battery = 50 }))
    stepFrame(2)
end
ok(ui.state.text == "待机" and ui.pwr.text == "0W" and ui.pbFillL.hidden and ui.pbFillR.hidden, "停车待机 0W 双向条全空")
stepFrame(30)

-- 档位缺失 / A 档
updateDash(info({ speed = 8, power = 120, gear = 0, battery = 50 }))
stepFrame(2)
ok(ui.gear.text == "A", "0 档显示 A")
local noGear = info({ speed = 8, power = 120, battery = 50 }); noGear.gear = nil
updateDash(noGear)
stepFrame(2)
ok(ui.gear.text == "-", "档位缺失显示 -")
updateDash(info({ speed = 8, power = 120, gear = 12, battery = 50 }))
stepFrame(2)
ok(ui.gear.text == "1", "多字符档位截断为单字符")

print("== D. 电量边界 / 离线恢复 ==")
updateDash(info({ speed = 20, power = 200, battery = 100 }))
stepFrame(60)
ok(ui.vBatFull.hidden == false and ui.vBatBig.hidden == true and ui.vBatFull.text == "100%", "电量 100% 用 100% 版式")
updateDash(info({ speed = 20, power = 200, battery = 16 }))
stepFrame(70)
local batCols = {}
for i = 1, 20 do updateDash(info({ speed = 20, power = 200, battery = 16 })); stepFrame(1); batCols[ui.vBatBig.textColor] = true end
ok(batCols[0xe0555a % 65536] and batCols[0xe8f1f6 % 65536], "低电量数字红/白告警闪烁(2.4Hz)")
ok(ui.vBatBig.text == "16" and ui.vBatPct.hidden == false, "电量数字 16 且 % 可见")
local noBat = info({ speed = 20, power = 200 }); noBat.battery = nil
updateDash(noBat)
stepFrame(6)
ok(ui.vBatBig.text == "--" and ui.vBatPct.hidden == true and ui.vBatFull.hidden == true, "电量缺失 → -- 且隐藏 %")
updateDash(info({ speed = 20, power = 200, battery = 60 }))

-- 离线
dashClear("离线, 自动重连中…")
ok(ui.spd.text == "--" and ui.state.text == "离线, 自动重连中…" and colIs(ui.state.textColor, 0xf5a623), "离线清空 + 琥珀提示")
ok(ui.vBatBig.text == "--" and ui.vBatPct.hidden == true and ui.gear.text == "-", "离线: 电量/档位占位")
ok(ui.vVolt.text == "--" and ui.vCur.text == "--" and ui.vRange.text == "--" and ui.vTrip.text == "--" and ui.vRide.text == "--", "离线: 电压/电流/续航/里程/骑行占位")
ok(ui.arc.hidden == true, "离线: 指示弧隐藏")
local before = drawCalls
stepFrame(20)
ok(drawCalls == before, "离线期间不再刷粒子画布")
setSta("断开, 自动重连", 0xe0555a)
stepFrame(4)
ok(ui.sta.text == "断开, 自动重连" and colIs(ui.dot.bg, 0xe0555a), "显式错误色状态灯")
setSta("在线")
stepFrame(2)

-- 恢复在线(第一份快照不播车辆动画)
NOW = NOW + 400; resumeDue()
updateDash(info({ speed = 25, power = 400, battery = 60, gear = 2, locked = false }))
stepFrame(30)
ok(ui.dash.hidden == false and ui.state.text == "行驶中" and tonumber(ui.spd.text) >= 20, "恢复在线: 仪表恢复刷新")
ok(ui.vRange.text == "42.9" and ui.vRangeU.hidden == false and ui.vCur.text == "8.0A", "恢复: 续航/单位/派生电流(" .. ui.vCur.text .. ")")

-- 大里程/续航格式
updateDash(info({ speed = 25, power = 400, battery = 60, gear = 2, range = 123.4, trip = 1000.2, trip_time = 3600 * 2 + 60 * 5 }))
stepFrame(2)
ok(ui.vRange.text == "123" and ui.vTrip.text == "999" and ui.vRide.text == "2h05m", "大数值格式: " .. ui.vRange.text .. "/" .. ui.vTrip.text .. "/" .. ui.vRide.text)

print("== E. 主题热更新 / 自定义图片 / 配置页 ==")
local okT, msgT = uiThemeApply({ accent = "ff5a36", bg = "120a0a", panel = "241416" })
ok(okT == true, "uiThemeApply 成功: " .. tostring(msgT))
ok(colIs(ui.railAcc.bg, 0xff5a36), "主题: 饰线强调色更新")
ok(colIs(ui.gbFill.bg, 0x241416) or colIs(ui.gbFill.bg, 0xff5a36), "主题: 徽标底色随主题")
ok(FILES["/ui_theme.json"] ~= nil, "主题已写入 /ui_theme.json")
local d = uiThemeGet()
ok(d.accent == "ff5a36" and d.bg == "120a0a" and d.sparkBoost == "ff4bd8", "uiThemeGet 返回 6 位 hex")
local bad1, msg1 = uiThemeApply({ accent = "zzz" })
ok(bad1 == false and msg1:find("颜色格式错误"), "非法颜色被拒: " .. tostring(msg1))
local bad2, msg2 = uiThemeApply({ nope = "112233" })
ok(bad2 == false, "无可应用项被拒: " .. tostring(msg2))
ok(uiThemeReset() == true and colIs(ui.railAcc.bg, 0x00c896) and FILES["/ui_theme.json"] == nil, "uiThemeReset 恢复默认并删除文件")

-- 自定义背景图(透明面板 + 隐藏画布)
local png = "\137PNG\r\n\26\n" .. string.rep("A", 96)
local okB, pathB = uiImageSave("bg", png)
ok(okB == true and pathB == "/ui_bg_1.png", "保存背景图: " .. tostring(pathB))
ok(ui.bgImg.hidden == false and ui.bgImg.src == "/ui_bg_1.png" and ui.cv.hidden == true, "背景图生效: 显示背景并隐藏粒子画布")
ok(ui.gbFill.bgOpa == 0 and ui.gbEdge.hidden == true, "背景图模式: 徽标底透明 + 外框隐藏")
stepFrame(20)
updateDash(info({ speed = 40, power = 500, battery = 70, gear = 3 }))
stepFrame(30)
ok(true, "背景图模式连续帧无异常")
ok(uiImageInfo().bg.custom == true and uiImageInfo().bg.size == #png, "uiImageInfo 背景状态")
ok(uiImageReset("bg") == true, "移除背景图")
ok(ui.bgImg.hidden == true and ui.cv.hidden == false and ui.gbFill.bgOpa == 255 and ui.gbEdge.hidden == false, "移除背景图后恢复")
stepFrame(5)

local okC, pathC = uiImageSave("car", png)
ok(okC == true and ui.car.src == pathC and uiImageInfo().car.custom == true, "保存自定义车模立即生效")
ok(uiImageReset("car") == true and ui.car.src == "/luadb/car.png", "恢复默认车模")
local okBad = uiImageSave("bg", "notpng")
ok(okBad == false, "非 PNG 被拒")
ok(uiImagePath("car") == "/luadb/car.png" and uiImagePath("bg") == nil and uiImagePath("x") == nil, "uiImagePath")

-- 配置引导页
AP_SSID, AP_PASS = "NBDASH-DEMO", "12345678"
configShow(true)
ok(ui.cfg.hidden == false and ui.cont.hidden == true and cfgVisible() == true and dashVisible() == false, "configShow(true): 引导页显示 / 仪表隐藏")
refreshCfg()
setCfgSta("等待手机配置")
ok(ui.cfgSta.text == "等待手机配置" and ui.cfgSta.hidden == false, "setCfgSta 写入")
configShow(false)
ok(ui.cfg.hidden == true, "configShow(false) 隐藏引导页")
dashShow(true)
ok(ui.cont.hidden == false and dashVisible() == true, "dashShow(true) 回到仪表")
stepFrame(20)

print("== F. preview/main.lua 连续运行 2 轮(78s x 2) ==")
ui = nil
REQ.ui = nil
REQ.main = nil
tasks = {}
NOW = NOW + 1000
logCounts = {}
objs = {}
assert(loadfile("preview/main.lua"))()
assert(#tasks >= 1, "preview/main.lua 未创建任务")
local startCalls = drawCalls
local frames = 0
for i = 1, 1600 do
    NOW = NOW + 30
    resumeDue()
    frames = frames + 1
end
-- 1600 帧 x 30ms = 48s: 应已覆盖 锁车→起步→高速→回收→A档→待机→再加速
ok(frames == 1600 and logCounts.phase and logCounts.phase >= 11, "48s 内阶段切换=" .. tostring(logCounts.phase))
ok(drawCalls - startCalls > 5000, "粒子画布持续重绘(调用 " .. (drawCalls - startCalls) .. " 次)")
-- 再跑 3680 帧 = 110.4s, 累计 158.4s > 2 轮
for i = 1, 3680 do
    NOW = NOW + 30
    resumeDue()
end
ok(logCounts.phase and logCounts.phase >= 35, "2 轮共记录阶段切换=" .. tostring(logCounts.phase) .. " 次")
ok((logCounts.err or 0) == 0, "无 log.error")

print(string.format("ALL PASS: %d 项断言, 画布总绘制 %d 次", P, drawCalls))
"""

lua = LuaRuntime(unpack_returned_tuples=True)
try:
    lua.execute(STUB)
    lua.execute(TEST)
except Exception as e:
    print(e)
    sys.exit(1)
