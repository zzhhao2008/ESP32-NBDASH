-- 干跑: 用 Lua 桩验证 nbdash ui.lua / demo.lua 的调用路径 (不进固件)
local function newObj(kind, parent)
    return { kind = kind, w = 0, h = 0, x = 0, y = 0, text = "", hidden = false }
end
local objs = {}
local function track(o) objs[#objs + 1] = o; return o end

local function chk(n, o)
    if o == nil then error(n .. ": 对象为 nil", 2) end
    if type(o) ~= "table" then error(n .. ": 参数类型错 " .. type(o), 2) end
end

local ALIGN = {}
for _, k in ipairs({ "CENTER", "IN_TOP_LEFT", "IN_TOP_MID", "IN_TOP_RIGHT",
    "IN_LEFT_MID", "IN_BOTTOM_LEFT", "IN_BOTTOM_MID", "IN_BOTTOM_RIGHT",
    "OUT_RIGHT_MID", "OUT_LEFT_MID", "OUT_BOTTOM_MID" }) do ALIGN[k] = k end

local lvgl = {}
for k, v in pairs(ALIGN) do lvgl["ALIGN_" .. k] = v end
lvgl.OBJ_PART_MAIN = 0 lvgl.LABEL_PART_MAIN = 0 lvgl.ARC_PART_BG = 0
lvgl.ARC_PART_INDIC = 1 lvgl.BAR_PART_BG = 0 lvgl.BAR_PART_INDIC = 1
lvgl.STATE_DEFAULT = 0 lvgl.OPA_TRANSP = 0 lvgl.OPA_40 = 100 lvgl.OPA_COVER = 255
lvgl.ANIM_OFF = 0 lvgl.ANIM_ON = 1
lvgl.COLOR_WHITE = 0xffffff

lvgl.scr_act = function() return track(newObj("screen", nil)) end
lvgl.color_hex = function(v) assert(type(v) == "number", "color_hex 需数字"); return v end
lvgl.font_get = function(n) return { font = n } end
lvgl.font_load = function(p) return { path = p } end

lvgl.obj_create = function(p) return track(newObj("obj", p)) end
lvgl.cont_create = function(p) return track(newObj("cont", p)) end
lvgl.arc_create = function(p) return track(newObj("arc", p)) end
lvgl.bar_create = function(p) return track(newObj("bar", p)) end
lvgl.label_create = function(p) return track(newObj("label", p)) end
lvgl.canvas_create = function(p) return track(newObj("canvas", p)) end
lvgl.img_create = function(p) return track(newObj("img", p)) end

lvgl.obj_set_size = function(o, w, h) chk("obj_set_size", o); assert(w and h, "size 缺参"); o.w, o.h = w, h end
lvgl.obj_set_pos = function(o, x, y) chk("obj_set_pos", o); assert(x and y, "pos 缺参"); o.x, o.y = x, y end
lvgl.obj_set_hidden = function(o, b) chk("obj_set_hidden", o); o.hidden = b and true or false end
lvgl.obj_align = function(o, base, al, dx, dy)
    chk("obj_align", o)
    assert(al ~= nil, "obj_align 缺 align")
    assert(type(dx) == "number" and type(dy) == "number", "obj_align 偏移非数字")
    o.align, o.dx, o.dy = al, dx, dy
end

local function styleFn(n)
    return function(o, part, st, v)
        chk(n, o)
        assert(part ~= nil and st ~= nil, n .. " 缺 part/state")
        if v == nil then error(n .. ": 值为 nil", 2) end
    end
end
for _, n in ipairs({ "obj_set_style_local_radius", "obj_set_style_local_bg_color",
    "obj_set_style_local_bg_opa", "obj_set_style_local_border_width",
    "obj_set_style_local_pad_all", "obj_set_style_local_pad_top",
    "obj_set_style_local_pad_bottom", "obj_set_style_local_pad_left",
    "obj_set_style_local_pad_right", "obj_set_style_local_line_width",
    "obj_set_style_local_line_color", "obj_set_style_local_line_rounded",
    "obj_set_style_local_text_color", "obj_set_style_local_text_font",
    "obj_set_style_local_opa_scale" }) do
    lvgl[n] = styleFn(n)
end

lvgl.label_set_text = function(o, s)
    chk("label_set_text", o)
    assert(type(s) == "string", "label_set_text 需要 string, 得到 " .. type(s))
    o.text = s
end
lvgl.arc_set_bg_angles = function(o, a, b) chk("arc_set_bg_angles", o) end
lvgl.arc_set_range = function(o, a, b) chk("arc_set_range", o) end
lvgl.arc_set_value = function(o, v) chk("arc_set_value", o); assert(v, "arc 缺值"); o.value = v end
lvgl.bar_set_range = function(o, a, b) chk("bar_set_range", o) end
lvgl.bar_set_value = function(o, v, an) chk("bar_set_value", o); assert(v, "bar 缺值"); assert(an ~= nil, "bar 缺 anim"); o.value = v end
lvgl.canvas_set_buffer = function(o, buf, w, h, fmt)
    chk("canvas_set_buffer", o); assert(buf and w and h and fmt, "canvas_set_buffer 缺参")
    o.buf, o.bw, o.bh = buf, w, h
end
local draws = 0
lvgl.draw_line_dsc_t = function() return {} end
lvgl.canvas_draw_line = function(o, pts, n, dsc)
    chk("canvas_draw_line", o)
    assert(pts and n == 2, "点数错")
    assert(type(dsc.color) == "number" and type(dsc.width) == "number" and type(dsc.opa) == "number",
        "dsc 字段未赋值")
    assert(dsc.opa >= 0 and dsc.opa <= 255 and dsc.width >= 1, "dsc 越界")
    for i = 1, 2 do
        assert(pts[i][1] == math.floor(pts[i][1]) and pts[i][2] == math.floor(pts[i][2]),
            "坐标必须为整数")
    end
    draws = draws + 1
end

-- 动画: 记录模板, anim_start 时把进度推到终点(模拟播完)
local anims = {}
lvgl.anim_create = function() local a = { n = 0 }; anims[#anims + 1] = a; return a end
lvgl.anim_set_var = function(a, o) chk("anim_set_var", a); assert(o ~= nil, "anim var 为 nil"); a.var = o end
lvgl.anim_set_exec_cb = function(a, cb) chk("anim_set_exec_cb", a); assert(type(cb) == "function", "exec_cb 非函数"); a.cb = cb end
lvgl.anim_set_values = function(a, v0, v1) chk("anim_set_values", a); a.v0, a.v1 = v0, v1 end
lvgl.anim_set_time = function(a, ms) chk("anim_set_time", a); assert(type(ms) == "number" and ms > 0, "时长错") end
lvgl.anim_set_path_str = function(a, p) chk("anim_set_path_str", a); assert(type(p) == "string", "path 非字符串") end
lvgl.anim_start = function(a)
    chk("anim_start", a)
    assert(a.var and a.cb, "动画未配置")
    a.cb(a.var, a.v0 or 0)
    a.cb(a.var, a.v1 or 1000)
end

local zbuff = { HEAP_AUTO = 1, HEAP_PSRAM = 2, HEAP_SRAM = 0 }
zbuff.create = function(tbl, fill, ty)
    assert(type(tbl) == "table" and #tbl == 3, "zbuff.create 参数错")
    local b = { w = tbl[1], h = tbl[2], bit = tbl[3], cleared = 0 }
    function b:clear(v) self.cleared = self.cleared + 1 end
    return b
end

local log = { info = function() end, warn = function() end, error = function() end, debug = function() end }
local mcu = { ticks = function() return 100000 end }
_G.lvgl, _G.zbuff, _G.log, _G.mcu, _G.wdt = lvgl, zbuff, log, mcu, nil

local sys = { taskInit = function() end, wait = function() end, run = function() end,
              timerLoopStart = function() end }
_G.sys = sys
_G.sysplus = {}
_G.require = function(m)
    if m == "sys" then return sys end
    if m == "sysplus" or m == "drv" then return true end
    error("unexpected require " .. tostring(m))
end
_G.qlcd = { init = function() return true end, clear = function() end, lvgl_register = function() end }
_G.pwm = { open = function() end, fade = function() end }

local function load(n) assert(loadfile(n .. ".lua"))() end
load("ui")

print("== build 完成, 元素: " .. (function() local n = 0 for _ in pairs(ui) do n = n + 1 end return n end)())
assert(ui.cont and ui.arc and ui.spd and ui.vBat and ui.pbar and ui.bbar, "关键元素缺失")

local function dump(tag)
    local names = {}
    for k in pairs(ui) do if type(ui[k]) == "table" and ui[k].kind then names[#names + 1] = k end end
    table.sort(names)
    local out = {}
    for _, k in ipairs(names) do
        out[#out + 1] = string.format("%s=%q%s", k, ui[k].text or "", ui[k].hidden and "(隐)" or "")
    end
    print(string.format("[%s] %s", tag, table.concat(out, " ")))
end

dashShow(true)
dump("入场后")

-- 1) 巡航 + 高速闪烁
for i = 1, 30 do
    updateDash({ speed = 46, power = 380, battery = 62, voltage = 47.2, locked = false,
        gear = 3, range = 31.4, trip = 12.6, trip_time = 5000 })
    uiTick(0.033)
end
dump("高速巡航")

-- 2) 刹停回收 + A 档
for i = 1, 40 do
    updateDash({ speed = 0, power = -620, battery = 61, voltage = 47.1, locked = false,
        gear = 0, range = 31.0, trip = 12.8, trip_time = 5120 })
    uiTick(0.033)
end
dump("刹停A档")

-- 3) 锁车 P 档
updateDash({ speed = 0, power = 0, battery = 61, voltage = 47.1, locked = true,
    gear = 3, range = 31.0, trip = 12.8, trip_time = 5120 })
uiTick(0.033)
dump("锁车P档")

-- 4) 断链清空
dashClear("离线, 自动重连中…")
uiTick(0.033)
dump("断链")

-- 5) 字段缺失(只给 speed)
updateDash({ speed = 12 })
for i = 1, 10 do uiTick(0.033) end
dump("缺字段")

-- 6) 隐藏/再显示(入场动画二次触发)
dashShow(false)
dashShow(true)
dump("复显")

print("粒子画线次数: " .. draws)

------------------------------------------------------------
-- demo.lua: 跑 220 帧覆盖全部场景
------------------------------------------------------------
local frames, tasks = 0, {}
local sys2 = {
    taskInit = function(fn) tasks[#tasks + 1] = fn end,
    timerLoopStart = function() end,
    run = function() end,
    wait = function(ms) frames = frames + 1; if frames > 220 then error("DONE", 0) end end
}
_G.sys = sys2
_G.require = function(m)
    if m == "sys" then return sys2 end
    if m == "sysplus" or m == "drv" or m == "ui" then return true end
    error("unexpected require " .. tostring(m))
end
ui = {}
load("ui")
loadfile("demo/demo.lua")()
buildUI() -- demo.lua 里 require "ui" 被打桩, 载入后手动重建界面
for i = 1, #tasks do
    local ok, err = pcall(tasks[i])
    print(string.format("task%d: %s %s", i, ok and "ok" or "stop", tostring(err)))
end
print("demo 帧数: " .. frames)
dump("demo末帧")

for _, t in ipairs({ 2, 8, 16, 22, 27, 32, 38, 45, 50, 57 }) do
    local info, off = DEMO_SNAP(t)
    if off then
        print(string.format("t=%2d 离线", t))
    else
        print(string.format("t=%2d 速%.1f 功%+.0f 电%d%% 压%.1f 档%s 锁%s 续%.1f 里程%.1f 时长%d",
            t, info.speed, math.floor(info.power), info.battery, info.voltage,
            tostring(info.gear), tostring(info.locked), info.range, info.trip, info.trip_time))
    end
end
print("干跑通过")
