#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
个性化功能干跑（lupa / Lua 5.5）：
  - ui.lua: 启动加载 /ui_theme.json + /ui_images.json；配色实时应用；图片上传/回退/序号递增
  - wlanfuc.lua: GET/POST /theme、POST /upload、GET /img 路由与返回
  - 两阶段重启验证：第二阶段的虚拟文件系统来自第一阶段落盘的文件

用法（在 nbdash/uidesign 下）:
  python previews/_dryrun_custom.py
"""
import json as pyjson
import os
import sys

try:
    import lupa
except ImportError:
    print("需要 lupa: python -m pip install lupa")
    sys.exit(1)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def lua_lit(o):
    if o is None:
        return "nil"
    if o is True:
        return "true"
    if o is False:
        return "false"
    if isinstance(o, (int, float)):
        return repr(o)
    if isinstance(o, str):
        return pyjson.dumps(o, ensure_ascii=False)
    if isinstance(o, (list, tuple)):
        return "{" + ",".join(lua_lit(x) for x in o) + "}"
    if isinstance(o, dict):
        return "{" + ",".join("[" + lua_lit(k) + "]=" + lua_lit(v) for k, v in o.items()) + "}"
    raise TypeError(type(o))


def to_py(v, lupa_mod):
    if lupa_mod.lua_type(v) == "table":
        items = list(v.items())
        if not items:
            return []
        keys = [k for k, _ in items]
        if all(isinstance(k, (int, float)) and k >= 1 for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
            return [to_py(x, lupa_mod) for _, x in sorted(items)]
        return {str(k): to_py(x, lupa_mod) for k, x in items}
    return v


STUB_LUA = r"""
__INIT_VFS = __INIT_VFS or {}
local vfs = __INIT_VFS
_G.__VFS = vfs
io = {
    exists = function(p) return vfs[p] ~= nil end,
    readFile = function(p) return vfs[p] end,
    writeFile = function(p, data)
        if type(p) ~= "string" or type(data) ~= "string" then return false end
        vfs[p] = data
        return true
    end,
    fileSize = function(p) local v = vfs[p]; return v and #v or nil end
}
os.remove = function(p)
    if vfs[p] ~= nil then vfs[p] = nil; return true end
    return nil, "not found"
end

-- 记录表（Python 侧读取断言）
TRACE = {
    textColor = {}, bgColor = {}, lineColor = {}, hidden = {}, text = {}, src = {},
    pos = {}, opa = {}, bgOpa = {}, ids = { n = 0 }
}

local function obj(kind)
    TRACE.ids.n = TRACE.ids.n + 1
    local o = { __kind = kind, __id = TRACE.ids.n }
    setmetatable(o, {
        __index = function(t, k)
            local f = function(...)
                local a = ...
                return a
            end
            rawset(t, k, f)
            return f
        end,
        __tostring = function() return kind .. "#" .. tostring(o.__id) end
    })
    return o
end

local LV = {}
LV.OBJ_PART_MAIN, LV.LABEL_PART_MAIN, LV.ARC_PART_BG, LV.ARC_PART_INDIC = 1, 2, 3, 4
LV.BAR_PART_BG, LV.BAR_PART_INDIC, LV.STATE_DEFAULT = 5, 6, 7
LV.OPA_TRANSP, LV.OPA_COVER, LV.ANIM_OFF = 0, 255, 0
LV.ALIGN_CENTER, LV.ALIGN_IN_TOP_LEFT, LV.ALIGN_IN_TOP_RIGHT = 1, 2, 3
LV.ALIGN_IN_TOP_MID, LV.ALIGN_IN_BOTTOM_LEFT, LV.ALIGN_OUT_RIGHT_MID = 4, 5, 6
LV.ALIGN_IN_LEFT_MID, LV.ALIGN_OUT_BOTTOM_MID = 7, 8

local M = {}
for _, k in ipairs({ "obj_set_size", "obj_set_pos", "obj_set_style_local_radius",
    "obj_set_style_local_border_width", "obj_set_style_local_pad_all",
    "obj_set_style_local_bg_opa", "obj_set_style_local_text_font",
    "obj_set_style_local_line_width", "obj_set_style_local_line_rounded",
    "obj_align", "arc_set_bg_angles", "arc_set_range", "arc_set_value",
    "bar_set_range", "bar_set_value", "label_set_text", "img_set_src",
    "anim_set_var", "anim_set_exec_cb", "anim_set_values", "anim_set_time",
    "anim_set_path_str", "anim_start", "qrcode_update" }) do
    rawset(LV, k, function(a, ...)
        if k == "label_set_text" then TRACE.text[a] = ...
        elseif k == "img_set_src" then TRACE.src[a] = ...
        elseif k == "obj_set_pos" then TRACE.pos[a] = { ... }
        elseif k == "anim_set_exec_cb" and type(...) == "function" then
            -- 保存回调；anim_start 时同步跑 0 与 1000（按 dryrun_ui 约定）
            a.__cb = ...
        elseif k == "anim_start" and type(a) == "table" and a.__cb then
            a.__cb(nil, 0); a.__cb(nil, 1000)
        end
        return a
    end)
end
local scrObj = obj("scr")
LV.scr_act = function() return scrObj end
LV.cont_create = function(p) return obj("cont") end
LV.obj_create = function(p) return obj("obj") end
LV.label_create = function(p) return obj("label") end
LV.bar_create = function(p) return obj("bar") end
LV.arc_create = function(p) return obj("arc") end
LV.img_create = function(p) return obj("img") end
LV.canvas_create = function(p) return obj("canvas") end
LV.anim_create = function() return obj("anim") end
LV.qrcode_create = function() return obj("qr") end
LV.font_get = function(n) return obj("font") end
LV.font_load = function(p) return obj("fontfile") end
LV.draw_line_dsc_t = function() return {} end
LV.color_hex = function(v) assert(type(v) == "number" and v >= 0 and v <= 0xffffff, "color_hex 需 0xRRGGBB") return v end
LV.obj_set_style_local_text_color = function(o, part, st, c) TRACE.textColor[o] = c; return o end
LV.obj_set_style_local_bg_color = function(o, part, st, c)
    TRACE.bgColor[o] = TRACE.bgColor[o] or {}
    TRACE.bgColor[o][part] = c
    return o
end
LV.obj_set_style_local_line_color = function(o, part, st, c)
    TRACE.lineColor[o] = TRACE.lineColor[o] or {}
    TRACE.lineColor[o][part] = c
    return o
end
LV.obj_set_hidden = function(o, h) TRACE.hidden[o] = h and true or false; return o end
LV.obj_set_style_local_opa_scale = function(o, part, st, v) TRACE.opa[o] = v; return o end
LV.obj_set_style_local_bg_opa = function(o, part, st, v) TRACE.bgOpa[o] = v; return o end
LV.canvas_set_buffer = function(cv, buf, w, h, cf) cv.buf = buf; return cv end
LV.canvas_draw_line = function() end
LV.img_set_src = function(o, src) TRACE.src[o] = src; return o end
setmetatable(LV, {
    __index = function(t, k)
        local f = function(a, ...) return a end
        rawset(t, k, f)
        return f
    end
})
_G.lvgl = LV

_G.zbuff = { HEAP_AUTO = 1, HEAP_SRAM = 0, create = function(tbl, fill, ty)
    local b = { size = tbl[1] * tbl[2] * 2, w = tbl[1], h = tbl[2] }
    function b:len() return self.size end
    function b:clear(v) end
    function b:seek(p) self.pos = p return p end
    function b:write(s) return #s end
    function b:toStr(off, len) return "\137\136" end
    return b
end }

LOGS = {}
local function fmtArgs(...)
    local n = select("#", ...)
    local out = {}
    for i = 1, n do out[i] = tostring((select(i, ...))) end
    return table.concat(out, " ")
end
_G.log = {
    info = function(tag, ...) LOGS[#LOGS + 1] = "I/" .. tostring(tag) .. " " .. fmtArgs(...) end,
    warn = function(tag, ...) LOGS[#LOGS + 1] = "W/" .. tostring(tag) .. " " .. fmtArgs(...) end,
    error = function(tag, ...) LOGS[#LOGS + 1] = "E/" .. tostring(tag) .. " " .. fmtArgs(...) end
}

_G.mcu = { ticks = function() return 123456 end }
_G.wdt = nil
_G.sys = {
    taskInit = function(fn)
        local ok, err = pcall(fn)
        if not ok then error("task 异常: " .. tostring(err)) end
    end,
    timerLoopStart = function() end,
    wait = function() end,
    run = function() end
}
_G.require = function(m)
    if m == "drv" then return true end
    error("unexpected require " .. tostring(m))
end

-- wlan / 网络桩
local fskv_store = {}
_G.fskv = {
    init = function() end,
    get = function(k) return fskv_store[k] end,
    set = function(k, v) fskv_store[k] = v; return true end,
    del = function(k) fskv_store[k] = nil; return true end
}
_G.wlan = {
    AP = 0,
    init = function() end,
    getMac = function() return "AABBCC112233" end,
    hostname = function() end,
    setMode = function() end,
    createAP = function() return true end
}
_G.socket = { LWIP_AP = 0, localIP = function() return "192.168.4.1" end }
_G.rtos = { meminfo = function() return { used = 100, total = 200 } end }
_G.crypto = nil
_G.httpsrv = { start = function(port, cb, adapter) _G.SRV_CB = cb; return true end }

-- main.lua 侧全局桩
_G.STATUS = { MAC = "AABBCC112233", BAT_NAME = "", BAT_MAC = "", STA = "在线" }
_G.hist = {}
function record(t) table.insert(hist, 1, tostring(t)) end
function hasCred() return true end
function stateName() return "已就绪" end
_G.scanBusy = false
_G.scanStats = { seen = 0, kept = 0 }
_G.scanResults = {}
function startScan() return true, "ok" end
function getScanResults() return {} end
function applyDevice() return true, "ok" end
function clearDevice() return true end
_G.nbdash = {
    STATE_READY = 3,
    state = function() return 3 end,
    connected = function() return true end,
    info = function()
        return { speed = 36, power = 312, battery = 78, voltage = 48.6, gear = 3,
                 trip = 12.3, trip_time = 4980, range = 42.5, locked = false }
    end
}
function setStatus(t, c) STATUS.STA = t; setSta(t, c) end

_G.ui = {}
assert(loadfile("ui.lua"))()
assert(loadfile("wlanfuc.lua"))()
assert(type(SRV_CB) == "function", "wlanfuc 未启动 httpsrv")
"""

TESTS_LUA = r"""
local function call(method, uri, body)
    local code, headers, resp = SRV_CB(0, method, uri, {}, body)
    return code, headers, resp
end
local function jcall(method, uri, body)
    local code, headers, resp = call(method, uri, body)
    assert(code == 200, "HTTP code " .. tostring(code) .. " for " .. uri)
    return json.decode(resp), headers, resp
end
local function approx(a, b) return math.abs(a - b) < 0.01 end

-- /img 分块协议: 逐块取回并拼装(dev 端按 1KB 分块, 避免 httpsrv 单次响应体过大)
local function b64dec(s)
    local alpha = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local lut = {}
    for i = 1, #alpha do lut[alpha:sub(i, i)] = i - 1 end
    local out = {}
    local i = 1
    while i <= #s do
        local ca = s:sub(i, i)
        local cb = s:sub(i + 1, i + 1)
        local cc = s:sub(i + 2, i + 2)
        local cd = s:sub(i + 3, i + 3)
        local a = lut[ca] or 0
        local b = lut[cb] or 0
        local c = lut[cc] or 0
        local d = lut[cd] or 0
        local n1 = a * 4 + math.floor(b / 16)
        if n1 > 255 then n1 = n1 - 256 end
        out[#out + 1] = string.char(n1)
        if cc ~= "=" then
            out[#out + 1] = string.char((b % 16) * 16 + math.floor(c / 4))
        end
        if cd ~= "=" then
            out[#out + 1] = string.char((c % 4) * 64 + d)
        end
        i = i + 4
    end
    return table.concat(out)
end

local function fetchImg(kind)
    local off, total, buf, guard = 0, nil, {}, 0
    while true do
        guard = guard + 1
        assert(guard < 1000, "img chunk loop too long")
        local j = jcall("GET", "/img?type=" .. kind .. "&off=" .. off)
        assert(j.code == 1, "img chunk code: " .. tostring(j.msg))
        if total == nil then total = j.total end
        assert(j.total == total and j.off == off and j.next and j.next > off, "img chunk meta")
        buf[#buf + 1] = b64dec(j.data)
        off = j.next
        if j.done and off >= total then break end
    end
    local data = table.concat(buf)
    assert(#data == total, "img 拼装长度")
    return data
end

-- 1) 初始 GET /theme：默认配色 + 无自定义图片
local j = jcall("GET", "/theme")
assert(j.code == 1, "GET /theme code: " .. tostring(j.msg))
assert(j.data.bg == "0b1015" and j.data.accent == "00c896" and j.data.sparkBoost == "ff4bd8", "默认配色值")
assert(j.images.car.custom == false and j.images.car.path == "/luadb/car.png", "默认车模 info")
assert(j.images.bg.custom == false and j.images.bg.path == "", "默认背景 info")
assert(TRACE.src[ui.car] == "/luadb/car.png", "启动车模用内置 car.png")
assert(TRACE.hidden[ui.bgImg] == true, "无背景图时应隐藏背景层")
assert(TRACE.bgOpa[ui.tr] == 255 and TRACE.bgOpa[ui.tv] == 255 and TRACE.bgOpa[ui.tb] == 255,
       "无背景图时磁贴应为不透明")
assert(TRACE.hidden[ui.cv] == false, "无背景图时粒子层可见")
print("[1] GET /theme 默认配色 + 默认图片 OK")

-- 2) POST /theme：写入文件 + 实时刷控件
local body = '{"bg":"112233","accent":"ff00aa","panel":"010203","orange":"00ff00"}'
j = jcall("POST", "/theme", body)
assert(j.code == 1 and j.data.bg == "112233" and j.data.orange == "00ff00", "POST /theme 响应")
assert(j.data.track == "1e2a35", "未提交的键保持原值")
assert(type(__VFS["/ui_theme.json"]) == "string" and __VFS["/ui_theme.json"]:find("112233"), "主题已落盘")
assert(TRACE.bgColor[ui.scr][lvgl.OBJ_PART_MAIN] == 0x112233, "页面底色已刷")
assert(TRACE.bgColor[ui.tr][lvgl.OBJ_PART_MAIN] == 0x010203, "磁贴背景已刷")
assert(TRACE.textColor[ui.unit] == 0x74848f, "次文字保持 dim")
assert(TRACE.lineColor[ui.trk][lvgl.ARC_PART_INDIC] == 0x1e2a35, "底槽颜色")

-- 动态读数：先进入仪表并画出功率(312W -> 橙色)，再改 orange → 立即重绘画成新色
updateDash({ speed = 30, power = 312, battery = 78, voltage = 48.6, gear = 3,
             trip = 12.3, trip_time = 4980, range = 42.5, locked = false })
for i = 1, 30 do uiTick(0.05) end
assert(ui.pwr and TRACE.textColor[ui.pwr] == 0x00ff00, "功率文本应使用新 orange")
assert(TRACE.bgColor[ui.pbar][lvgl.BAR_PART_INDIC] == 0x00ff00, "功率条指示色新 orange")
j = jcall("POST", "/theme", '{"orange":"ff8800","track":"223344","dim":"aabbcc"}')
assert(j.code == 1, "二次应用配色")
assert(TRACE.textColor[ui.pwr] == 0xff8800, "运行中改色后功率文本即刻更新(无需重启)")
assert(TRACE.bgColor[ui.pbar][lvgl.BAR_PART_INDIC] == 0xff8800, "运行中改色后功率条即刻更新")
assert(TRACE.bgColor[ui.pbar][lvgl.BAR_PART_BG] == 0x223344, "运行中改色后功率条底槽更新")
assert(TRACE.textColor[ui.unit] == 0xaabbcc, "dim 更新到 km/h 标签")
assert(TRACE.lineColor[ui.trk][lvgl.ARC_PART_INDIC] == 0x223344, "环底槽 track 同步")
print("[2] POST /theme 落盘 + 静态/动态控件实时换肤 OK")

-- 3) 非法颜色被拒绝
j = jcall("POST", "/theme", '{"bg":"zzzzzz"}')
assert(j.code == 0 and j.msg:find("颜色格式错误"), "非法颜色应被拒: " .. tostring(j.msg))
j = jcall("POST", "/theme", 'not-json')
assert(j.code == 0, "非法 JSON 应被拒")
j = jcall("POST", "/theme", '{"foo":"112233"}')
assert(j.code == 0, "未知键应被拒")
print("[3] 主题参数校验 OK")

-- 4) 重置配色
j = jcall("POST", "/theme", '{"reset":1}')
assert(j.code == 1 and j.data.bg == "0b1015", "重置配色响应")
assert(__VFS["/ui_theme.json"] == nil, "重置后删除主题文件")
assert(TRACE.bgColor[ui.tr][lvgl.OBJ_PART_MAIN] == 0x151e27, "重置后磁贴恢复默认")
print("[4] 重置配色 OK")

-- 5) 图片上传校验
local png = "\137PNG\r\n\26\n" .. string.rep("A", 96)
j = jcall("POST", "/upload?type=car", "not a png")
assert(j.code == 0 and j.msg:find("PNG"), "非 PNG 应被拒")
j = jcall("POST", "/upload?type=xxx", png)
assert(j.code == 0, "未知类型应被拒")
j = jcall("GET", "/upload?type=car")
assert(j.code == 0, "GET 上传应被拒")
j = jcall("POST", "/upload?type=car", string.rep("A", 330 * 1024))
assert(j.code == 0 and j.msg:find("过大"), "超大图应被拒")
print("[5] 图片上传参数校验 OK")

-- 6) 上传车模 → 写入 /ui_car_1.png，manifest 更新，LVGL 立即换源，/img 可取回
j = jcall("POST", "/upload?type=car", png)
assert(j.code == 1 and j.images.car.custom == true, "上传车模响应")
assert(__VFS["/ui_car_1.png"] == png, "车模文件写入 /ui_car_1.png")
assert(TRACE.src[ui.car] == "/ui_car_1.png", "车模立即换源")
local man = json.decode(__VFS["/ui_images.json"])
assert(man.car == "/ui_car_1.png" and man.seq == 1, "manifest 车模记录")
assert(fetchImg("car") == png, "/img 分块返回车模 PNG")

-- 二次上传 → 序号递增为 /ui_car_2.png，旧文件删除(避开 LVGL 缓存); 用 >1KB 的二进制图验证多分块拼装
local png2 = "\137PNG\r\n\26\n" .. string.rep("\0\1\254\255\128\127ABC", 200)
j = jcall("POST", "/upload?type=car", png2)
assert(j.code == 1, "二次上传车模")
assert(__VFS["/ui_car_2.png"] == png2 and __VFS["/ui_car_1.png"] == nil, "序号递增且旧文件删除")
assert(TRACE.src[ui.car] == "/ui_car_2.png", "二次上传车模换源")
man = json.decode(__VFS["/ui_images.json"])
assert(man.car == "/ui_car_2.png" and man.seq == 2, "manifest 序号 2")
assert(fetchImg("car") == png2, "多分块 /img 拼装与原始大图一致")
print("[6] 车模上传/递增/缓存规避/预览取回 OK")

-- 7) 上传背景图 → /ui_bg_1.png，背景层显示；重置后隐藏
local bgpng = "\137PNG\r\n\26\n" .. string.rep("C", 160)
j = jcall("POST", "/upload?type=bg", bgpng)
assert(j.code == 1 and j.images.bg.custom == true and j.images.bg.size == #bgpng, "上传背景响应")
assert(__VFS["/ui_bg_3.png"] == bgpng, "背景序号与车模共用递增(seq=3)")
assert(TRACE.src[ui.bgImg] == "/ui_bg_3.png" and TRACE.hidden[ui.bgImg] == false, "背景立即显示")
-- 背景生效: 磁贴透明露出背景图 + 粒子层隐藏(不透明画布不遮背景)
assert(TRACE.bgOpa[ui.tr] == 0 and TRACE.bgOpa[ui.tv] == 0 and TRACE.bgOpa[ui.tb] == 0,
       "背景生效时磁贴应透明")
assert(TRACE.hidden[ui.cv] == true, "背景生效时粒子画布应隐藏")
assert(fetchImg("bg") == bgpng, "分块取回背景 PNG")
j = jcall("POST", "/upload?type=bg&reset=1", "")
assert(j.code == 1 and j.images.bg.custom == false, "重置背景响应")
assert(__VFS["/ui_bg_3.png"] == nil and TRACE.hidden[ui.bgImg] == true, "背景文件删除且隐藏")
assert(TRACE.bgOpa[ui.tr] == 255 and TRACE.hidden[ui.cv] == false,
       "移除背景后磁贴恢复不透明且粒子层恢复")
man = json.decode(__VFS["/ui_images.json"])
assert(man.bg == nil and man.car == "/ui_car_2.png", "manifest 清掉 bg 保留 car")
print("[7] 背景上传/显示/遮罩修复/重置 OK")

-- 8) 恢复默认车模 → 回退内置 car.png
j = jcall("POST", "/upload?type=car&reset=1", "")
assert(j.code == 1 and j.images.car.custom == false and j.images.car.path == "/luadb/car.png", "重置车模响应")
assert(__VFS["/ui_car_2.png"] == nil and TRACE.src[ui.car] == "/luadb/car.png", "车模回退内置")
assert(fetchImg("car") == __VFS["/luadb/car.png"], "/img 分块回退内置图")
-- 无背景时 /img?type=bg → JSON code=0
j = jcall("GET", "/img?type=bg&off=0")
assert(j.code == 0, "无自定义背景时 /img?type=bg 应返回 code=0")
print("[8] 恢复默认图片 + /img 分块回退/无图 OK")

-- 9) 再保存一套主题+图片，留给第二阶段“重启”验证
j = jcall("POST", "/theme", '{"bg":"0a0b0c","panel":"111213","accent":"123456","text":"f0f0f0","dim":"909090","orange":"ffaa00"}')
assert(j.code == 1, "保存重启前主题")
j = jcall("POST", "/upload?type=car", png2)
assert(j.code == 1 and j.images.car.path == "/ui_car_4.png", "重启前车模 /ui_car_4.png")
j = jcall("POST", "/upload?type=bg", bgpng)
assert(j.code == 1 and j.images.bg.path == "/ui_bg_5.png", "重启前背景 /ui_bg_5.png")
print("[9] 重启前落盘 OK")
"""

TESTS_BOOT_LUA = r"""
-- 模拟重启后启动加载：ui.lua 在 require 时读取 /ui_theme.json 与 /ui_images.json
assert(uiThemeGet().bg == "0a0b0c", "重启后加载主题 bg, 实际=" .. tostring(uiThemeGet().bg))
assert(uiThemeGet().accent == "123456", "重启后加载 accent")
assert(uiThemeGet().green == "36c26e", "未保存的键回退默认")
assert(TRACE.bgColor[ui.scr][lvgl.OBJ_PART_MAIN] == 0x0a0b0c, "启动建 UI 直接用自定义底色")
assert(TRACE.bgColor[ui.tr][lvgl.OBJ_PART_MAIN] == 0x111213, "启动建 UI 直接用自定义磁贴色")
assert(TRACE.src[ui.car] == "/ui_car_4.png", "启动加载自定义车模, 实际=" .. tostring(TRACE.src[ui.car]))
assert(TRACE.src[ui.bgImg] == "/ui_bg_5.png", "启动加载自定义背景")
assert(TRACE.hidden[ui.bgImg] == false, "启动背景图可见")
assert(TRACE.bgOpa[ui.tr] == 0 and TRACE.bgOpa[ui.tv] == 0 and TRACE.bgOpa[ui.tb] == 0,
       "启动有背景时磁贴应透明")
assert(TRACE.hidden[ui.cv] == true, "启动有背景时粒子画布应隐藏")
local j = json.decode(select(3, SRV_CB(0, "GET", "/theme", {}, nil)))
assert(j.images.car.custom and j.images.car.path == "/ui_car_4.png", "重启后 /theme images.car")
assert(j.images.bg.custom and j.images.bg.path == "/ui_bg_5.png", "重启后 /theme images.bg")
print("[10] 重启后自动加载自定义配色 + 车辆图 + 背景图 OK")
"""


def boot(initial_vfs, lua_code):
    rt = lupa.LuaRuntime(unpack_returned_tuples=True)
    g = rt.globals()
    rt.execute("__INIT_VFS = " + lua_lit(initial_vfs))

    def enc(v):
        return pyjson.dumps(to_py(v, lupa), ensure_ascii=False, separators=(",", ":"))

    def dec(s):
        lit = lua_lit(pyjson.loads(s))
        rt.execute("__JSON_TMP = " + lit)
        return g.__JSON_TMP

    g.json = rt.table_from({"encode": enc, "decode": dec})
    rt.execute(STUB_LUA)
    rt.execute(lua_code)
    return rt, g


def get_trace(g):
    return g.TRACE


def main():
    os.chdir(ROOT)
    print("=== 阶段 1: 首次启动(空文件系统) ===")
    rt1, g1 = boot({"/luadb/car.png": "BUILTIN"}, TESTS_LUA)
    theme_json = rt1.eval('__VFS["/ui_theme.json"]')
    manifest_json = rt1.eval('__VFS["/ui_images.json"]')
    # Lua 字符串回 Python 可能是 bytes，统一为 str
    if isinstance(theme_json, bytes):
        theme_json = theme_json.decode("utf-8")
    if isinstance(manifest_json, bytes):
        manifest_json = manifest_json.decode("utf-8")
    assert "0a0b0c" in theme_json and "ui_car_4.png" in manifest_json, "阶段1落盘内容异常"

    print("=== 阶段 2: 模拟重启(带阶段 1 落盘文件) ===")
    initial = {
        "/ui_theme.json": theme_json,
        "/ui_images.json": manifest_json,
        "/ui_car_4.png": "\x89PNGdummy",
        "/ui_bg_5.png": "\x89PNGdummy2",
        "/luadb/car.png": "BUILTIN",
    }
    boot(initial, TESTS_BOOT_LUA)
    print("=== 全部通过 ===")


if __name__ == "__main__":
    main()
