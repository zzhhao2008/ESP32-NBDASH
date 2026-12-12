-- 干跑：用桩替换 sys / lvgl / zbuff / mcu，跑 300 帧看 nil 调用、参数类型、粒子规模
local calls = {}
local function rec(n) calls[n] = (calls[n] or 0) + 1 end

local function obj() return setmetatable({}, {}) end

local LV = {}
LV.scr_act      = function() return obj() end
LV.label_create = function() return obj() end
LV.img_create   = function() return obj() end
LV.bar_create   = function() return obj() end
LV.canvas_create = function() return obj() end
LV.draw_line_dsc_t = function() return {} end
LV.color_hex = function(v)
    assert(type(v) == "number", "color_hex 需要数字")
    return math.floor(v % 65536)
end
LV.font_get  = function(n) return { name = n } end
LV.font_load = function(p) return { path = p } end

for _, k in ipairs({ "OBJ_PART_MAIN", "LABEL_PART_MAIN", "BAR_PART_BG",
    "BAR_PART_INDIC", "STATE_DEFAULT", "OPA_TRANSP", "OPA_40",
    "ANIM_OFF", "ALIGN_IN_TOP_MID" }) do LV[k] = 1 end

local drawCalls = 0
local names = {
    "obj_set_size", "obj_set_pos", "obj_align", "obj_set_hidden",
    "obj_set_style_local_bg_opa", "obj_set_style_local_bg_color",
    "obj_set_style_local_border_width", "obj_set_style_local_radius",
    "obj_set_style_local_pad_all", "obj_set_style_local_text_font",
    "obj_set_style_local_text_color", "obj_set_auto_realign",
    "label_set_text", "img_set_src", "bar_set_range", "bar_set_value",
    "canvas_set_buffer",
}
for _, n in ipairs(names) do
    LV[n] = function(...)
        rec(n)
        local a1 = ...
        assert(a1 ~= nil, n .. ": 第一个参数是 nil")
        return a1
    end
end

LV.canvas_draw_line = function(cv, pts, cnt, dsc)
    rec("canvas_draw_line")
    drawCalls = drawCalls + 1
    assert(cv ~= nil, "canvas 为 nil")
    assert(pts and #pts == cnt, "points 数量不符")
    for i = 1, cnt do
        assert(type(pts[i][1]) == "number" and pts[i][1] == math.floor(pts[i][1]),
            "点坐标必须是整数")
    end
    for _, f in ipairs({ "color", "width", "opa", "raw_end", "blend_mode",
        "dash_gap", "dash_width", "round_start", "round_end" }) do
        assert(dsc[f] ~= nil, "dsc." .. f .. " 未赋值")
    end
    assert(dsc.opa == math.floor(dsc.opa) and dsc.width == math.floor(dsc.width),
        "opa/width 必须是整数")
    assert(dsc.opa >= 0 and dsc.opa <= 255, "opa 越界")
end

local tick = 0
local mcu = {}
mcu.ticks = function() tick = tick + 1; return tick * 40 end

local zbuff = { HEAP_AUTO = 1, HEAP_PSRAM = 2, HEAP_SRAM = 0 }
zbuff.create = function(tbl, fill, ty)
    assert(type(tbl) == "table" and #tbl == 3, "zbuff.create 参数错")
    local b = { w = tbl[1], h = tbl[2], bit = tbl[3] }
    b.clear = function(self, v) rec("zbuff.clear") end
    return b
end

local log = { info = function() end, warn = function() end, error = function() end }

local taskFn
local waitCount = 0
local maxDrawPerFrame = 0
local frameDraw = 0
local sys = {
    taskInit = function(fn) taskFn = fn end,
    timerLoopStart = function() end,
    wait = function(ms)
        waitCount = waitCount + 1
        if frameDraw > maxDrawPerFrame then maxDrawPerFrame = frameDraw end
        frameDraw = 0
        if waitCount > 300 then error("done", 0) end
    end,
    run = function() end,
}
local wdt = { init = function() end, feed = function() end }

-- 统计每帧画线数：包一层 canvas_draw_line
local rawDraw = LV.canvas_draw_line
LV.canvas_draw_line = function(...)
    frameDraw = frameDraw + 1
    return rawDraw(...)
end

_G.require = function(m)
    if m == "drv" then return true end
    if m == "sys" then return sys end
    if m == "sysplus" then return {} end
    error("unexpected require " .. m)
end
_G.lvgl = LV
_G.zbuff = zbuff
_G.mcu = mcu
_G.log = log
_G.wdt = wdt

assert(loadfile("main.lua"))()
assert(taskFn, "taskInit 未被调用")
local ok, err = pcall(taskFn)
print("跑完:", ok and "OK" or tostring(err))
print("sys.wait 次数:", waitCount, " 单帧最多画线:", maxDrawPerFrame)
local names = {}
for k, v in pairs(calls) do names[#names + 1] = string.format("%s=%d", k, v) end
table.sort(names)
print(table.concat(names, "  "))
