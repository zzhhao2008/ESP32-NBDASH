-- 干跑: 用 Lua 桩验证 ui.lua / demo.lua 的调用路径 (不进固件)
local files = {
    tools = arg and arg[1] or nil,
}

local OBJ = {}
local function newObj(kind, parent, name)
    return { kind = kind, name = name or kind, w = 0, h = 0, x = 0, y = 0,
             text = "", hidden = false, base = parent }
end

local function chk(n, o)
    if o == nil then error(n .. ": 对象为 nil", 2) end
    if type(o) ~= "table" then error(n .. ": 对象类型错 " .. type(o), 2) end
end

local ALIGN = {}
for _, k in ipairs({ "CENTER", "IN_TOP_LEFT", "IN_TOP_MID", "IN_TOP_RIGHT",
    "IN_BOTTOM_LEFT", "IN_BOTTOM_MID", "IN_BOTTOM_RIGHT", "OUT_RIGHT_MID",
    "OUT_RIGHT_TOP", "OUT_BOTTOM_MID", "OUT_LEFT_MID" }) do ALIGN[k] = k end

local log = {
    info = function(...) end,
    warn = function(...) end,
    error = function(...) end,
    debug = function(...) end,
}

local screen = newObj("screen", nil, "scr")
screen.w, screen.h = 320, 240

local objs = {}
local function track(o)
    objs[#objs + 1] = o
    return o
end

local lvgl = {}
local function const(name, v) lvgl[name] = v end
const("OBJ_PART_MAIN", 0) const("LABEL_PART_MAIN", 0) const("ARC_PART_BG", 0)
const("ARC_PART_INDIC", 1) const("BAR_PART_BG", 0) const("BAR_PART_INDIC", 1)
const("STATE_DEFAULT", 0) const("OPA_TRANSP", 0) const("OPA_COVER", 255)
const("ANIM_OFF", 0) const("ANIM_ON", 1)
for k, v in pairs(ALIGN) do lvgl["ALIGN_" .. k] = v end

lvgl.scr_act = function() return screen end
lvgl.color_hex = function(v) assert(type(v) == "number", "color_hex 需要数字"); return v end
lvgl.font_get = function(n) return { font = n } end
lvgl.font_load = function(p) return { path = p } end

lvgl.obj_create = function(p, c) return track(newObj("obj", p)) end
lvgl.arc_create = function(p, c) return track(newObj("arc", p)) end
lvgl.bar_create = function(p, c) return track(newObj("bar", p)) end
lvgl.label_create = function(p, c) return track(newObj("label", p)) end
lvgl.img_create = function(p, c) return track(newObj("img", p)) end
lvgl.qrcode_create = function(p, s, a, b) return track(newObj("qr", p)) end
lvgl.qrcode_update = function(o, s) chk("qrcode_update", o); o.qr = s end
lvgl.img_set_src = function(o, s) chk("img_set_src", o); o.src = s end

lvgl.obj_set_size = function(o, w, h) chk("obj_set_size", o); assert(w and h, "size 缺参"); o.w, o.h = w, h end
lvgl.obj_set_pos = function(o, x, y) chk("obj_set_pos", o); assert(x and y, "pos 缺参"); o.x, o.y = x, y end
lvgl.obj_set_hidden = function(o, b) chk("obj_set_hidden", o); o.hidden = b and true or false end

local function alignTo(o, base, al, dx, dy)
    chk("obj_align", o)
    assert(al ~= nil, "obj_align 缺 align")
    assert(type(dx) == "number" and type(dy) == "number", "obj_align 偏移必须是数字")
    o.base, o.align, o.dx, o.dy = base or screen, al, dx, dy
end
lvgl.obj_align = alignTo

local styleFn = function(name)
    return function(o, part, st, v)
        chk(name, o)
        assert(part ~= nil and st ~= nil, name .. " 缺 part/state")
        if v == nil then error(name .. ": 值为 nil", 2) end
    end
end
for _, n in ipairs({ "obj_set_style_local_radius", "obj_set_style_local_bg_color",
    "obj_set_style_local_border_width", "obj_set_style_local_pad_all",
    "obj_set_style_local_pad_top", "obj_set_style_local_pad_bottom",
    "obj_set_style_local_pad_left", "obj_set_style_local_pad_right",
    "obj_set_style_local_bg_opa", "obj_set_style_local_line_width",
    "obj_set_style_local_line_color", "obj_set_style_local_line_rounded",
    "obj_set_style_local_text_color", "obj_set_style_local_text_font" }) do
    lvgl[n] = styleFn(n)
end

lvgl.label_set_text = function(o, s)
    chk("label_set_text", o)
    assert(type(s) == "string", "label_set_text 需要字符串, 得到 " .. type(s))
    o.text = s
end
lvgl.arc_set_bg_angles = function(o, a, b) chk("arc_set_bg_angles", o); o.bg = { a, b } end
lvgl.arc_set_range = function(o, a, b) chk("arc_set_range", o); o.range = { a, b } end
lvgl.arc_set_value = function(o, v) chk("arc_set_value", o); assert(v, "arc_set_value 缺值"); o.value = v end
lvgl.bar_set_range = function(o, a, b) chk("bar_set_range", o); o.range = { a, b } end
lvgl.bar_set_value = function(o, v, an) chk("bar_set_value", o); assert(v, "bar_set_value 缺值"); o.value = v end

_G.lvgl = lvgl
_G.log = log
_G.mcu = { ticks = function() return 123456 end }
_G.fskv = { init = function() end, set = function() end, get = function() end }
_G.wdt = nil
_G.ui = {}
_G.STATUS = { MAC = "A4CF12BEEF01", BAT_MAC = "", BAT_NAME = "DEMO" }
_G.scanResults = {}

local base = "./"
local function load(name) assert(loadfile(base .. name .. ".lua"))() end
load("tools")
load("ui")

print("== build 完成, 元素数: " .. tostring((function() local n = 0 for _ in pairs(ui) do n = n + 1 end return n end)()))
for k, v in pairs(ui) do
    if v.text == nil then print("  ! 元素无 text:", k) end
end

local function dump(tag)
    local names = {}
    for k in pairs(ui) do names[#names + 1] = k end
    table.sort(names)
    local out = {}
    for _, k in ipairs(names) do
        local o = ui[k]
        out[#out + 1] = string.format("%s=%q%s", k, o.text or "", o.hidden and "(隐)" or "")
    end
    print(string.format("[%s] %s", tag, table.concat(out, " ")))
end

-- 1) 在线正常
updateDash({ soc = 78.4, voltage = 76.83, current = 12.42, power = 312,
    charge_state = 1, temp_min = 25.1, temp_max = 28.4, delta = 8,
    soh = 99, cycles = 123, time = 1 })
dump("充电")

-- 2) 放电 + 高温 + 压差大
updateDash({ soc = 12, voltage = 70.2, current = -18.06, power = -1385,
    charge_state = 2, temp_min = 48.0, temp_max = 56.2, delta = 72, time = 2 })
dump("放电告警")

-- 3) 静置
updateDash({ soc = 0, voltage = 68.0, current = 0, power = 0,
    charge_state = 0, temp_min = 26, temp_max = 26, delta = 5, time = 3 })
dump("静置0%")

-- 4) 缺字段(温度/压差/电流缺失)
updateDash({ soc = 55, voltage = 74.1, time = 4 })
dump("缺字段")

-- 5) 在线但 soc 缺失
updateDash({ voltage = 74.1, current = 1.0, power = 74, charge_state = 0, time = 5 })
dump("无SoC")

-- 6) 广播快照
updateDashAdv({ adv_soc = 63.2, adv_voltage = 79.4 })
dump("离线广播")

-- 7) 断链清空
dashClear()
dump("清空")

-- 8) 状态文本
setSta("在线")
setSta("扫描中", 0xf5a623)
setSta(nil)
dump("状态")

-- 9) 首次配置页
startConfigScr()
print("config 页 OK, 对象总数 " .. #objs)
print("干跑通过")

------------------------------------------------------------
-- demo.lua 干跑: 打桩 sys/qlcd/pwm, 跑 160 帧覆盖全部场景
------------------------------------------------------------
local frames = 0
local tasks = {}
local sys = {
    taskInit = function(fn) tasks[#tasks + 1] = fn end,
    timerLoopStart = function() end,
    wait = function(ms)
        frames = frames + 1
        if frames > 160 then error("DONE", 0) end
    end,
    run = function() end,
}
_G.sys = sys
_G.require = function(m)
    if m == "sys" then return sys end
    if m == "sysplus" or m == "drv" or m == "ui" or m == "tools" then return true end
    error("unexpected require " .. tostring(m))
end
_G.wdt = { init = function() end, feed = function() end }
_G.qlcd = { init = function() return true end, clear = function() end, lvgl_register = function() end }
_G.pwm = { open = function() end, fade = function() end }

ui = {}
load("demo")
buildUI() -- demo.lua 里 require "ui" 被打桩, 载入后手动重建界面
for i = 1, #tasks do
    local ok, err = pcall(tasks[i])
    print(string.format("task%d: %s %s", i, ok and "ok" or "stop", tostring(err)))
end
print("demo 帧数: " .. frames)
dump("demo末帧")

-- 抽样检查若干时间点的场景值
for _, t in ipairs({ 0, 7, 20, 34, 44, 50, 55, 59 }) do
    local info, adv = DEMO_SNAP(t)
    if adv then
        print(string.format("t=%2d 离线 adv_soc=%.1f adv_v=%.2f", t, info.adv_soc, info.adv_voltage))
    else
        print(string.format("t=%2d 模式=%d soc=%.1f v=%.2f i=%+.2f p=%+d 温度=%.1f~%.1f 压差=%d",
            t, info.charge_state, info.soc, info.voltage, info.current,
            math.floor(info.power), info.temp_min, info.temp_max, math.floor(info.delta)))
    end
end
print("干跑通过 v2")
